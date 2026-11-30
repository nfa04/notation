import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pure_audio/pure_audio.dart';

import 'package:notes/transcript/media_decode_io.dart';
import 'package:notes/transcript/media_pcm.dart';

Future<Float32List> _all(Stream<Float32List> s) async {
  final parts = <Float32List>[];
  await for (final c in s) {
    parts.add(c);
  }
  final out = Float32List(parts.fold(0, (a, b) => a + b.length));
  var at = 0;
  for (final p in parts) {
    out.setAll(at, p);
    at += p.length;
  }
  return out;
}

String _fixture(String name) => '${Directory.current.path}/pure_audio/test/fixtures/$name';

void main() {
  for (final name in ['m_stereo_44k.mp3', 'o_hybrid_stereo.opus', 't_stereo.flac']) {
    test('$name: the isolate gives what decoding here gives (path and bytes)', () async {
      final file = File(_fixture(name));
      final inProcess = await openAudio(MemoryByteSource(file.readAsBytesSync()));
      final expected = await _all(mono16k(inProcess));
      expect(expected, isNotEmpty);

      final viaPath = await openMediaPcm(MemoryByteSource(Uint8List(0)), path: file.path);
      expect(viaPath.codec, inProcess.codec);
      expect(viaPath.sampleRate, inProcess.sampleRate);
      expect(viaPath.channels, inProcess.channels);
      expect(viaPath.seconds, inProcess.seconds);
      expect(await _all(viaPath.chunks()), expected);

      final viaBytes = await openMediaPcm(MemoryByteSource(file.readAsBytesSync()));
      expect(await _all(viaBytes.chunks()), expected);
      expect(activeMediaIsolates, 0);
    });
  }

  test('a damaged file gives the same exception and message', () async {
    final bytes = Uint8List.fromList(List.generate(5000, (i) => (i * 7) & 0xff));
    String? inProcess;
    try {
      await openAudio(MemoryByteSource(bytes));
    } on AudioFormatException catch (e) {
      inProcess = e.message;
    }
    expect(inProcess, isNotNull);
    final tmp = File('${Directory.systemTemp.path}/damaged_${DateTime.now().microsecondsSinceEpoch}.bin')..writeAsBytesSync(bytes);
    addTearDown(() => tmp.deleteSync());
    await expectLater(
        openMediaPcm(MemoryByteSource(Uint8List(0)), path: tmp.path), throwsA(isA<AudioFormatException>().having((e) => e.message, 'message', inProcess)));
    await expectLater(openMediaPcm(MemoryByteSource(bytes)), throwsA(isA<AudioFormatException>().having((e) => e.message, 'message', inProcess)));
    await expectLater(openMediaPcm(MemoryByteSource(Uint8List(0)), path: '${tmp.path}.missing'), throwsA(isA<MediaDecodeError>()));
    expect(activeMediaIsolates, 0);
  });

  test('stopping half way ends the isolate, and not listening at all too', () async {
    final path = _fixture('m_stereo_44k.mp3');
    final pcm = await openMediaPcm(MemoryByteSource(Uint8List(0)), path: path);
    expect(activeMediaIsolates, 1);
    var seen = 0;
    await for (final _ in pcm.chunks()) {
      if (++seen == 2) break;
    }
    expect(seen, 2);
    expect(activeMediaIsolates, 0);

    final unused = await openMediaPcm(MemoryByteSource(Uint8List(0)), path: path);
    expect(activeMediaIsolates, 1);
    await unused.close();
    await unused.close();
    expect(activeMediaIsolates, 0);
  });

  test('the decoder does not run ahead: a slow reader still gets everything', () async {
    final pcm = await openMediaPcm(MemoryByteSource(Uint8List(0)), path: _fixture('t_stereo.flac'));
    var n = 0;
    await for (final _ in pcm.chunks()) {
      n++;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(n, greaterThan(0));
    expect(activeMediaIsolates, 0);
  });
}
