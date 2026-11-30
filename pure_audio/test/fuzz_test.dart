@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pure_audio/pure_audio.dart';
import 'package:test/test.dart';

/// Hostile input: every fixture is damaged in many ways (flipped bytes, cut files, runs of 0x00 / 0xFF, and the length, size and count
/// fields of its container and codec set to absurd values). Decoding it all (`blocks()` and `mono16k`) must end within a few seconds
/// without taking much memory, and may only fail with an [AudioFormatException].
///
/// Every case has a fixed seed (the fixture name and the case number), so a failure repeats: FUZZ_ONLY=name FUZZ_CASE=n runs one.
/// FUZZ_ITERATIONS=n sets the number of cases per fixture (default 40, about half a minute; thousands for a real hunt).
/// FUZZ_DUMP=dir writes every failing input to that directory.

const _timeout = Duration(seconds: 5);
// A fixture is at most 220 KB: decoding it must never need this much more memory than the process had before.
const _memoryLimit = 600 * 1024 * 1024;

int _hash(String s) {
  var h = 0x811C9DC5;
  for (final c in s.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0x7FFFFFFF;
  }
  return h;
}

class _Field {
  final int at, width;
  final bool big;
  const _Field(this.at, this.width, this.big);
}

const _mp4Containers = {'moov', 'trak', 'mdia', 'minf', 'stbl', 'moof', 'traf', 'mvex', 'edts', 'dinf', 'udta'};
const _mkvMasters = {0x18538067, 0x1654AE6B, 0xAE, 0xE1, 0x1549A966, 0x1F43B675, 0xA0};

/// The places in [b] that hold a length, size, count or flag of the container or codec.
List<_Field> _fields(String name, Uint8List b) {
  final out = <_Field>[];
  final ext = name.substring(name.lastIndexOf('.') + 1);
  final d = ByteData.sublistView(b);
  void u32(int at, bool big) {
    if (at >= 0 && at + 4 <= b.length) out.add(_Field(at, 4, big));
  }

  void byteAt(int at) {
    if (at >= 0 && at < b.length) out.add(_Field(at, 1, true));
  }

  switch (ext) {
    case 'mp4' || 'm4a':
      void walk(int from, int to, int depth) {
        var p = from;
        while (p + 8 <= to && depth < 8) {
          final size = d.getUint32(p);
          final type = String.fromCharCodes(b, p + 4, p + 8);
          u32(p, true);
          for (var k = 4; k <= 40; k += 4) {
            u32(p + 8 + k, true);
          }
          for (var k = 0; k < 32; k++) {
            byteAt(p + 8 + k);
          }
          final end = size < 8 || p + size > to ? to : p + size;
          if (_mp4Containers.contains(type)) {
            walk(p + 8, end, depth + 1);
          } else if (type == 'stsd') {
            walk(p + 16, end, depth + 1);
          } else if (type == 'mp4a' || type == 'Opus' || type == 'wave') {
            walk(p + 8 + (type == 'wave' ? 0 : 28), end, depth + 1);
          }
          if (size < 8) break;
          p += size;
        }
      }

      walk(0, b.length, 0);
    case 'mkv' || 'mka' || 'webm':
      (int, int)? vint(int at, bool marker) {
        if (at >= b.length) return null;
        var len = 1, mask = 0x80;
        while (len <= 8 && (b[at] & mask) == 0) {
          len++;
          mask >>= 1;
        }
        if (len > 8 || at + len > b.length) return null;
        var v = marker ? b[at] : b[at] & (mask - 1);
        for (var i = 1; i < len; i++) {
          v = (v << 8) | b[at + i];
        }
        return (v, len);
      }

      void walk(int from, int to, int depth) {
        var p = from;
        while (p + 2 <= to && depth < 8) {
          final id = vint(p, true);
          if (id == null) return;
          final sz = vint(p + id.$2, false);
          if (sz == null) return;
          out.add(_Field(p + id.$2, sz.$2, true));
          final start = p + id.$2 + sz.$2;
          for (var k = 0; k < 8; k++) {
            byteAt(start + k);
          }
          final end = start + sz.$1 > to ? to : start + sz.$1;
          if (_mkvMasters.contains(id.$1)) walk(start, end, depth + 1);
          if (sz.$1 < 0 || end <= p) return;
          p = end;
        }
      }

      walk(0, b.length, 0);
    case 'ogg' || 'opus':
      for (var p = 0; p + 27 <= b.length; p++) {
        if (b[p] == 0x4F && b[p + 1] == 0x67 && b[p + 2] == 0x67 && b[p + 3] == 0x53) {
          for (var k = 4; k < 27; k++) {
            byteAt(p + k);
          }
          out.add(_Field(p + 6, 4, false));
          out.add(_Field(p + 10, 4, false));
          final n = b[p + 26];
          for (var k = 0; k < n && p + 27 + k < b.length; k++) {
            byteAt(p + 27 + k);
          }
          byteAt(p + 27 + n); // the first byte of the packet (the TOC byte of Opus)
          byteAt(p + 28 + n);
        }
      }
    case 'flac':
      var p = 4;
      while (p + 4 <= b.length) {
        final size = (b[p + 1] << 16) | (b[p + 2] << 8) | b[p + 3];
        byteAt(p);
        out.add(_Field(p + 1, 3, true));
        for (var k = 0; k < 34 && p == 4; k++) {
          byteAt(p + 4 + k);
        }
        if (b[p] & 0x80 != 0) break;
        p += 4 + size;
      }
      for (var i = p; i + 8 < b.length; i++) {
        if (b[i] == 0xFF && (b[i + 1] & 0xFE) == 0xF8) {
          for (var k = 2; k < 8; k++) {
            byteAt(i + k);
          }
        }
      }
    case 'wav':
      var p = 12;
      while (p + 8 <= b.length) {
        out.add(_Field(p + 4, 4, false));
        for (var k = 0; k < 28; k++) {
          byteAt(p + 8 + k);
        }
        final size = d.getUint32(p + 4, Endian.little);
        p += 8 + size + (size & 1);
        if (size > b.length) break;
      }
    case 'aac':
      for (var i = 0; i + 8 < b.length; i++) {
        if (b[i] == 0xFF && (b[i + 1] & 0xF0) == 0xF0) {
          for (var k = 1; k < 7; k++) {
            byteAt(i + k);
          }
        }
      }
    case 'mp3':
      for (var i = 0; i + 8 < b.length; i++) {
        if (b[i] == 0xFF && (b[i + 1] & 0xE0) == 0xE0) {
          for (var k = 1; k < 24; k++) {
            byteAt(i + k);
          }
        }
      }
  }
  return out;
}

const _hugeValues = [0, 1, 2, 0x7F, 0x80, 0xFF, 0x7FFF, 0x8000, 0xFFFF, 0x7FFFFFFF, 0x80000000, 0xFFFFFFFE, 0xFFFFFFFF, 0x00FFFFFF, 0x01000000, 0x10000000];

Uint8List _mutate(String name, Uint8List original, int index) {
  final rng = math.Random(_hash(name) * 7919 + index);
  var b = Uint8List.fromList(original);
  final fields = _fields(name, original);
  final kind = index % 6;

  void setField(_Field f, int v) {
    for (var i = 0; i < f.width; i++) {
      final shift = f.big ? (f.width - 1 - i) * 8 : i * 8;
      b[f.at + i] = shift >= 32 ? (v < 0 ? 0xFF : 0) : (v >> shift) & 0xFF;
    }
  }

  void targeted(int count) {
    if (fields.isEmpty) return;
    for (var i = 0; i < count; i++) {
      final f = fields[rng.nextInt(fields.length)];
      final v = rng.nextInt(3) == 0 ? rng.nextInt(1 << 32) : _hugeValues[rng.nextInt(_hugeValues.length)];
      setField(f, rng.nextInt(8) == 0 ? -1 : v); // -1: all ones, even for an 8 byte field
    }
  }

  switch (kind) {
    case 0: // random byte flips
      for (var i = 0, n = 1 + rng.nextInt(24); i < n; i++) {
        b[rng.nextInt(b.length)] = rng.nextInt(256);
      }
    case 1: // truncation
      b = Uint8List.sublistView(b, 0, rng.nextInt(b.length + 1));
    case 2: // runs of zero or 0xFF
      for (var i = 0, n = 1 + rng.nextInt(3); i < n; i++) {
        final at = rng.nextInt(b.length);
        final len = 1 + rng.nextInt(rng.nextBool() ? 16 : 3000);
        final v = rng.nextBool() ? 0 : 0xFF;
        for (var k = at; k < at + len && k < b.length; k++) {
          b[k] = v;
        }
      }
    case 3: // size and count fields
      targeted(1 + rng.nextInt(3));
    case 4: // dense damage in the headers (codec set up data: Vorbis codebooks, AAC and Opus settings, tables of MP4 and Matroska)
      final span = math.min(b.length, 600 + rng.nextInt(5400));
      for (var i = 0, n = 1 + rng.nextInt(10); i < n; i++) {
        b[rng.nextInt(span)] = rng.nextInt(256);
      }
    case _: // fields, then a cut
      targeted(1 + rng.nextInt(2));
      b = Uint8List.sublistView(b, 0, math.max(1, b.length - rng.nextInt(b.length ~/ 2 + 1)));
  }
  return b;
}

/// Decodes everything in the bytes; sends 'ok', 'format' (an AudioFormatException) or a description of the failure.
Future<void> _worker(List<Object> args) async {
  final port = args[0] as SendPort;
  final bytes = args[1] as Uint8List;
  try {
    final a = await openAudio(MemoryByteSource(bytes));
    await for (final _ in a.blocks()) {}
    final b = await openAudio(MemoryByteSource(bytes));
    await for (final _ in mono16k(b)) {}
    port.send('ok');
  } on AudioFormatException {
    port.send('format');
  } catch (e, st) {
    final lines = st.toString().split('\n').take(6).join('\n');
    port.send('${e.runtimeType}: ${e.toString().split('\n').first}\n$lines');
  }
}

Future<String> _run(Uint8List bytes) async {
  final port = ReceivePort();
  final isolate = await Isolate.spawn(_worker, [port.sendPort, bytes], errorsAreFatal: true);
  final done = Completer<String>();
  final sub = port.listen((m) {
    if (!done.isCompleted) done.complete(m as String);
  });
  final start = ProcessInfo.currentRss;
  final watch = Stopwatch()..start();
  final timer = Timer.periodic(const Duration(milliseconds: 15), (_) {
    if (done.isCompleted) return;
    if (ProcessInfo.currentRss - start > _memoryLimit) {
      done.complete('MEMORY: ${(ProcessInfo.currentRss - start) >> 20} MB more than at the start');
    } else if (watch.elapsed > _timeout) {
      done.complete('TIMEOUT: more than ${_timeout.inSeconds} s');
    }
  });
  final r = await done.future;
  timer.cancel();
  await sub.cancel();
  port.close();
  isolate.kill(priority: Isolate.immediate);
  return r;
}

void main() {
  final iterations = int.tryParse(Platform.environment['FUZZ_ITERATIONS'] ?? '') ?? 40;
  final only = Platform.environment['FUZZ_ONLY'];
  final onlyCase = int.tryParse(Platform.environment['FUZZ_CASE'] ?? '');
  final dump = Platform.environment['FUZZ_DUMP'];
  final log = Platform.environment['FUZZ_LOG']; // the case that is running is written here (to find one that hangs)
  final names = [
    for (final f in Directory('test/fixtures').listSync())
      if (f is File && !f.path.endsWith('.gz') && !f.path.endsWith('.sh')) f.path.split('/').last
  ]..sort();

  for (final name in names) {
    if (only != null && name != only) continue;
    test('damaged copies of $name end cleanly', () async {
      final original = File('test/fixtures/$name').readAsBytesSync();
      final failures = <String>[];
      final cases = onlyCase != null ? [onlyCase] : [for (var i = 0; i < iterations; i++) i];
      for (final i in cases) {
        final input = _mutate(name, original, i);
        if (log != null) File(log).writeAsStringSync('$name case $i\n', mode: FileMode.append, flush: true);
        final watch = Stopwatch()..start();
        final r = await _run(input);
        if (watch.elapsedMilliseconds > 2000) stdout.writeln('slow: $name case $i took ${watch.elapsedMilliseconds} ms ($r)');
        if (r != 'ok' && r != 'format') {
          failures.add('case $i (${input.length} bytes): $r');
          if (dump != null) {
            Directory(dump).createSync(recursive: true);
            File('$dump/$name.$i.bin').writeAsBytesSync(input);
          }
        }
      }
      expect(failures, isEmpty, reason: 'FUZZ_ONLY=$name FUZZ_CASE=n repeats a case');
    }, timeout: const Timeout(Duration(minutes: 30)));
  }
}
