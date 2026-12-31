import 'dart:io';
import 'dart:typed_data';

import 'package:pure_audio/pure_audio.dart';
import 'package:test/test.dart';

/// Damaged and hostile files, each reduced to the one place that was wrong: a number in the file that the decoder believed. They are
/// made from the fixtures by patching bytes (or built by hand), and must end with an [AudioFormatException] or a finished decode; never
/// with another kind of error, a hang or an allocation that the file does not justify.

Uint8List fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

int find(Uint8List b, List<int> pattern, [int from = 0]) {
  outer:
  for (var i = from; i + pattern.length <= b.length; i++) {
    for (var k = 0; k < pattern.length; k++) {
      if (b[i + k] != pattern[k]) continue outer;
    }
    return i;
  }
  throw StateError('pattern not in the file');
}

int findText(Uint8List b, String text, [int from = 0]) => find(b, text.codeUnits, from);

Uint8List patched(Uint8List b, Map<int, List<int>> changes) {
  final out = Uint8List.fromList(b);
  changes.forEach((at, bytes) => out.setAll(at, bytes));
  return out;
}

/// A source that, like a file, allocates what it is asked to read: a request beyond the end of the file is a failure of the test.
class StrictSource extends MemoryByteSource {
  StrictSource(super.bytes);

  @override
  Future<Uint8List> read(int offset, int count) async {
    if (offset >= 0 && count > bytes.length - offset + 1000 && count > 1 << 20) throw StateError('a read of $count bytes from a file of ${bytes.length}');
    return super.read(offset, count);
  }
}

/// Opens and decodes everything (as `blocks()` and as `mono16k`); the result is true when the file could be read, false when it said
/// that it cannot be (an [AudioFormatException]).
Future<bool> drain(Uint8List bytes) async {
  try {
    final a = await openAudio(StrictSource(bytes));
    await for (final _ in a.blocks()) {}
    final b = await openAudio(StrictSource(bytes));
    await for (final _ in mono16k(b)) {}
    return true;
  } on AudioFormatException {
    return false;
  }
}

/// The file must be refused with an [AudioFormatException] (not decoded, not another error).
Future<void> expectRefused(Uint8List bytes) async => expect(await drain(bytes), isFalse);

Uint8List be32(int v) => Uint8List.fromList([(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255]);

void main() {
  group('MP4', () {
    test('a moov box of 4 GB in a file of 20 KB is refused, not read', () async {
      final b = fixture('aac_mono_22k.m4a');
      final at = findText(b, 'moov') - 4;
      await expectRefused(patched(b, {at: be32(0xFFFFFFF0)}));
      await expectRefused(patched(b, {at: [0, 0, 0, 1], at + 8: [0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]}));
    });

    test('a sample table that counts more samples than the file has bytes is refused', () async {
      final b = fixture('aac_mono_22k.m4a');
      final stsz = findText(b, 'stsz') + 4; // version + flags, sample size, count
      await expectRefused(patched(b, {stsz + 4: be32(1), stsz + 8: be32(0xFFFFFFFF)})); // all samples of one byte
      await expectRefused(patched(b, {stsz + 4: be32(0), stsz + 8: be32(0xFFFFFFFF)})); // all of different sizes
      await expectRefused(patched(b, {stsz + 4: be32(0x7FFFFFFF), stsz + 8: be32(4)})); // one sample of 2 GB
      final stco = findText(b, 'stco') + 4;
      await expectRefused(patched(b, {stco + 4: be32(0xFFFFFFFF)}));
      final stsc = findText(b, 'stsc') + 4;
      await expectRefused(patched(b, {stsc + 4: be32(0xFFFFFFFF)}));
    });

    test('chunk runs that go backwards or start at chunk 0 are refused', () async {
      final b = fixture('aac_mono_22k.m4a');
      final stsc = findText(b, 'stsc') + 4;
      expect(await drain(patched(b, {stsc + 8: be32(0)})), isFalse);
      expect(await drain(patched(b, {stsc + 8: be32(0xFFFFFFFF)})), isFalse);
    });

    test('a fragment that counts four billion samples is refused', () async {
      final b = fixture('f_aac.mp4');
      final trun = findText(b, 'trun') + 4; // version + flags, count
      await expectRefused(patched(b, {trun + 4: be32(0xFFFFFFFF)}));
      // (and a count that the box is too short for)
      await expectRefused(patched(b, {trun + 4: be32(100000)}));
    });

    test('boxes that are cut off in the middle of a number end cleanly', () async {
      for (final (file, type) in [('aac_mono_22k.m4a', 'tkhd'), ('aac_mono_22k.m4a', 'mdhd'), ('aac_mono_22k.m4a', 'stsd'), ('aac_mono_22k.m4a', 'esds'), ('aac_mono_22k.m4a', 'stsz'), ('f_opus.mp4', 'tfhd'), ('f_opus.mp4', 'trex'), ('f_aac.mp4', 'trun')]) {
        final b = fixture(file);
        final at = findText(b, type) - 4;
        for (final size in [8, 9, 12, 16]) {
          // (the box now ends early: what follows it is read as the next box)
          await drain(patched(b, {at: be32(size)}));
        }
      }
    });

    test('an esds box that ends in the middle of its descriptors ends cleanly', () async {
      final b = fixture('aac_mono_22k.m4a');
      final at = findText(b, 'esds') - 4;
      for (var size = 12; size < 40; size++) {
        await drain(patched(b, {at: be32(size)}));
      }
    });
  });

  group('Matroska', () {
    Uint8List ebml(List<int> id, List<int> body) {
      // (a size of 8 bytes, so that any size fits)
      final n = body.length;
      return Uint8List.fromList([...id, 0x01, 0, 0, 0, (n >> 24) & 255, (n >> 16) & 255, (n >> 8) & 255, n & 255, ...body]);
    }

    Uint8List mkv({List<int>? block, List<int> rate = const [0x40, 0xE5, 0x88, 0x80, 0, 0, 0, 0], List<int> channels = const [2]}) {
      final audio = ebml([0xE1], [...ebml([0xB5], rate), ...ebml([0x9F], channels)]);
      final track = ebml([0xAE], [...ebml([0xD7], [1]), ...ebml([0x83], [2]), ...ebml([0x86], 'A_MPEG/L3'.codeUnits), ...audio]);
      final tracks = ebml([0x16, 0x54, 0xAE, 0x6B], track);
      final cluster = ebml([0x1F, 0x43, 0xB6, 0x75], [...ebml([0xE7], [0]), if (block != null) ...ebml([0xA3], block)]);
      return Uint8List.fromList([...ebml([0x1A, 0x45, 0xDF, 0xA3], []), ...ebml([0x18, 0x53, 0x80, 0x67], [...tracks, ...cluster])]);
    }

    test('the builder makes a file that is read', () async {
      expect(await drain(mkv(block: [0x81, 0, 0, 0, 1, 2, 3])), isTrue);
    });

    test('a laced block that is cut off before its lacing numbers ends cleanly', () async {
      for (final lacing in [0x02, 0x06, 0x04]) {
        expect(await drain(mkv(block: [0x81, 0, 0, lacing])), isTrue, reason: 'lacing $lacing, no count');
        expect(await drain(mkv(block: [0x81, 0, 0, lacing, 5])), isTrue, reason: 'lacing $lacing, count only');
        expect(await drain(mkv(block: [0x81, 0, 0, lacing, 5, 0xFF, 0xFF])), isTrue, reason: 'lacing $lacing, size run');
        expect(await drain(mkv(block: [0x81, 0, 0, lacing, 5, 0x40])), isTrue, reason: 'lacing $lacing, cut number');
      }
      expect(await drain(mkv(block: [0x01])), isTrue); // a track number that is cut off
    });

    test('a sampling frequency that is not a number, or not a rate, is refused', () async {
      await expectRefused(mkv(rate: [0x7F, 0xF8, 0, 0, 0, 0, 0, 0], block: [0x81, 0, 0, 0, 1])); // NaN
      await expectRefused(mkv(rate: [0x7F, 0xF0, 0, 0, 0, 0, 0, 0], block: [0x81, 0, 0, 0, 1])); // infinity
      await expectRefused(mkv(rate: [0x41, 0xEF, 0xFF, 0xFF, 0xE0, 0, 0, 0], block: [0x81, 0, 0, 0, 1])); // 4 billion
      await expectRefused(mkv(rate: [0, 0, 0, 0, 0, 0, 0, 0], block: [0x81, 0, 0, 0, 1])); // 0
    });

    test('a number of channels of 255, or of 2^55, is refused (it was one list of samples for each)', () async {
      await expectRefused(mkv(channels: [255], block: [0x81, 0, 0, 0, 1]));
      await expectRefused(mkv(channels: [0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF], block: [0x81, 0, 0, 0, 1]));
      await expectRefused(mkv(channels: [0], block: [0x81, 0, 0, 0, 1]));
    });

    test('a duration that is not 4 or 8 bytes long ends cleanly', () async {
      final b = fixture('k_aac.mkv');
      final at = find(b, [0x44, 0x89]); // the Duration element: id, size
      expect(b[at + 2] & 0x80, isNot(0));
      for (final size in [0x81, 0x83, 0x85, 0x87]) {
        await drain(patched(b, {at + 2: [size]}));
      }
    });
  });

  group('Ogg', () {
    test('a position of the last page that is all ones but one ends cleanly', () async {
      for (final name in ['v_mono.ogg', 'o_celt_stereo.opus', 'o_hybrid_mono.opus']) {
        final b = fixture(name);
        var last = -1;
        for (var i = 0; i + 4 <= b.length; i++) {
          if (b[i] == 0x4F && b[i + 1] == 0x67 && b[i + 2] == 0x67 && b[i + 3] == 0x53) last = i;
        }
        await drain(patched(b, {last + 6: [0xFE, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F]}));
        await drain(patched(b, {last + 6: [0, 0, 0, 0, 0, 0, 0, 0x80]}));
      }
    });
  });

  group('Vorbis', () {
    test('a codebook with 18692 dimensions is refused (the power of its lookup wrapped around into a division by zero)', () async {
      final b = fixture('v_mono.ogg');
      final at = find(b, [0x42, 0x43, 0x56, 4, 0, 0x51, 0, 0]);
      await expectRefused(patched(b, {at + 3: [0x04, 0x49]}));
    });

    test('a codebook of 16 million entries with a lookup is refused, not allocated', () async {
      final b = fixture('v_mono.ogg');
      final at = find(b, [0x42, 0x43, 0x56, 4, 0, 0x51, 0, 0]);
      await expectRefused(patched(b, {at + 3: [0xFF, 0xFF], at + 5: [0xFF, 0xFF, 0xFF]}));
    });

    test('a file cut anywhere in its headers ends cleanly', () async {
      final b = fixture('v_mono.ogg');
      for (var n = 40; n < 4000; n += 53) {
        await drain(Uint8List.sublistView(b, 0, n));
      }
    });
  });

  group('WAV', () {
    test('a format chunk that is shorter than a format is refused', () async {
      final b = fixture('t_24.wav');
      final at = findText(b, 'fmt ') + 4;
      for (final size in [0, 2, 15]) {
        await expectRefused(patched(b, {at: [size, 0, 0, 0]}));
      }
    });

    test('65535 channels, or a rate of 0, are refused', () async {
      final b = fixture('t_24.wav');
      final at = findText(b, 'fmt ') + 8;
      await expectRefused(patched(b, {at + 2: [0xFF, 0xFF]}));
      await expectRefused(patched(b, {at + 2: [0, 0]}));
      await expectRefused(patched(b, {at + 4: [0, 0, 0, 0]}));
      await expectRefused(patched(b, {at + 4: [0xFF, 0xFF, 0xFF, 0xFF]}));
    });

    test('a data chunk of 4 GB in a small file is read as far as the file goes', () async {
      final b = fixture('t_24.wav');
      final at = findText(b, 'data') + 4;
      expect(await drain(patched(b, {at: [0xFE, 0xFF, 0xFF, 0xFF]})), isTrue);
    });
  });

  group('FLAC', () {
    final head = Uint8List.fromList(fixture('t_mono.flac').sublist(0, 42))..[4] = 0x80; // fLaC + STREAMINFO as the last metadata block

    int crc8(List<int> bytes) {
      var crc = 0;
      for (final b in bytes) {
        crc ^= b;
        for (var k = 0; k < 8; k++) {
          crc = (crc & 0x80) != 0 ? ((crc << 1) ^ 7) & 255 : (crc << 1) & 255;
        }
      }
      return crc;
    }

    /// A mono frame of [samples] samples (1..256), 16 bit, with the subframe bytes [sub] and a zero frame CRC.
    List<int> frame(int samples, List<int> sub) {
      final header = [0xFF, 0xF8, 0x60, 0x08, 0x00, samples - 1]; // 8 bit block size, rate and bits from the STREAMINFO
      return [...header, crc8(header), ...sub, 0, 0];
    }

    test('the builder makes frames that are read', () async {
      final bytes = Uint8List.fromList([...head, ...frame(4, [0x00, 0x12, 0x34])]); // a constant subframe
      final a = await openAudio(MemoryByteSource(bytes));
      var n = 0;
      await for (final block in a.blocks()) {
        n += block[0].length;
      }
      expect(n, 4);
    });

    test('a prediction order that is longer than the block ends cleanly', () async {
      // subframe: type 63 = LPC of order 32 in a block of 4 samples
      final bytes = Uint8List.fromList([...head, ...frame(4, [0x7E, ...List.filled(40, 0)])]);
      expect(await drain(bytes), isTrue);
    });

    test('a sample size of no bits (all wasted) ends cleanly', () async {
      // subframe: constant, wasted bits flag set, then a unary number of 30 zeros: 16 - 31 bits are left
      final bytes = Uint8List.fromList([...head, ...frame(4, [0x01, 0, 0, 0, 0x02, 0, 0, 0])]);
      expect(await drain(bytes), isTrue);
    });

    test('a damaged frame in front of a lot of sound does not stop the decoder', () async {
      // (it used to ask the same buffer again and again when the frame at its start was bad and more than 200 KB were behind it)
      final good = fixture('t_stereo.flac');
      var start = 4;
      while (true) {
        final last = good[start] & 0x80 != 0;
        start += 4 + ((good[start + 1] << 16) | (good[start + 2] << 8) | good[start + 3]);
        if (last) break;
      }
      final body = good.sublist(start);
      final bytes = BytesBuilder()..add(good.sublist(0, start));
      for (var i = 0; i < 3; i++) {
        bytes.add(body);
      }
      final all = bytes.toBytes();
      all[start + 6] = 0x08; // the first subframe has a reserved type: an error inside a frame, with 380 KB behind it
      final a = await openAudio(MemoryByteSource(all));
      var n = 0;
      await for (final block in a.blocks().timeout(const Duration(seconds: 20))) {
        n += block[0].length;
      }
      expect(n, greaterThan(0));
    });

    test('frames are handed on one by one: a file of tiny frames of 65536 samples does not pile up in memory', () async {
      // (a constant subframe of 65536 samples is 13 bytes; 20000 of them are 260 KB and 1.3 billion samples)
      final header = [0xFF, 0xF8, 0x70, 0x08, 0x00, 0xFF, 0xFF];
      final one = [...header, crc8(header), 0x00, 0x00, 0x01, 0, 0];
      final bytes = BytesBuilder()..add(head);
      for (var i = 0; i < 20000; i++) {
        bytes.add(one);
      }
      final a = await openAudio(MemoryByteSource(bytes.toBytes()));
      final before = ProcessInfo.currentRss;
      var blocks = 0;
      await for (final _ in a.blocks()) {
        if (++blocks == 3) break;
      }
      expect(blocks, 3);
      expect(ProcessInfo.currentRss - before, lessThan(300 * 1024 * 1024));
    });
  });

  group('the resampler', () {
    test('rates that cannot be real are refused', () {
      expect(() => Resampler(0, 16000), throwsA(isA<AudioFormatException>()));
      expect(() => Resampler(4000000000, 16000), throwsA(isA<AudioFormatException>()));
      expect(() => Resampler(-5, 16000), throwsA(isA<AudioFormatException>()));
    });
  });

  group('byte sources', () {
    test('a read with a negative or zero count, or from before the start, gives nothing', () async {
      final s = MemoryByteSource(Uint8List(100));
      expect(await s.read(10, -5), isEmpty);
      expect(await s.read(10, 0), isEmpty);
      expect(await s.read(-1, 5), isEmpty);
      expect(await s.read(95, 1 << 62), hasLength(5));
    });
  });

  group('limits', () {
    test('a single piece of a huge file that is bigger than any real one is refused, not read', () async {
      final s = GuardedByteSource(_Huge());
      expect(s.read(0, maxPieceBytes + 1), throwsA(isA<AudioFormatException>()));
      expect(await s.read(0, 10), hasLength(10));
    });

    test('more sound than the longest that is read ends with an AudioFormatException', () async {
      // two hours of silence at 8000 Hz, a minute at a time
      expect(mono16k(_Silence(120), maxSeconds: 3600).drain<void>(), throwsA(isA<AudioFormatException>()));
      await mono16k(_Silence(2), maxSeconds: 3600).drain<void>();
    });
  });
}

/// A file of 4 GB that only says so.
class _Huge implements ByteSource {
  @override
  int get length => 1 << 32;
  @override
  Future<Uint8List> read(int offset, int count) async => Uint8List(count);
  @override
  Future<void> close() async {}
}

class _Silence implements PcmSource {
  final int minutes;
  _Silence(this.minutes);
  @override
  String get codec => 'pcm';
  @override
  int get sampleRate => 8000;
  @override
  int get channels => 1;
  @override
  double? get seconds => null;
  @override
  Stream<List<Float64List>> blocks() async* {
    for (var i = 0; i < minutes; i++) {
      yield [Float64List(60 * sampleRate)];
    }
  }
}
