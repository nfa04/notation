import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:pure_audio/pure_audio.dart';

import 'media_pcm.dart';
import 'media_source_io.dart';

/// How many decoder isolates are alive right now (the tests look at it: it must come back to zero).
@visibleForTesting
int activeMediaIsolates = 0;

/// How many blocks (about a second of sound each) the decoder may be ahead of the reader.
const _creditsAhead = 4;

/// Opens [source] for decoding on another isolate: the container is parsed, decoded and resampled there, so a hostile file cannot keep the
/// screen busy. With a [path] the isolate opens the file itself (nothing of it is sent); with only bytes in a [MemoryByteSource] they are
/// sent once (moved, not copied twice). Any other source is decoded here. The decoder is held to [_creditsAhead] blocks ahead of the reader.
Future<MediaPcm> openMediaPcm(ByteSource source, {String? path}) async {
  TransferableTypedData? bytes;
  if (path == null) {
    if (source is! MemoryByteSource) return _Direct(await openAudio(source));
    bytes = TransferableTypedData.fromList([source.bytes]);
  }
  return _Remote.start(_Job(path, bytes));
}

class _Direct implements MediaPcm {
  final PcmSource _audio;
  _Direct(this._audio);
  @override
  String get codec => _audio.codec;
  @override
  int get sampleRate => _audio.sampleRate;
  @override
  int get channels => _audio.channels;
  @override
  double? get seconds => _audio.seconds;
  @override
  Stream<Float32List> chunks() => mono16k(_audio);
  @override
  Future<void> close() async {}
}

/// What the isolate is given: plain data only (never an object of the screen or the model).
class _Job {
  final String? path;
  final TransferableTypedData? bytes;
  _Job(this.path, this.bytes);
}

class _Start {
  final SendPort out;
  final String? path;
  final TransferableTypedData? bytes;
  const _Start(this.out, this.path, this.bytes);
}

class _Remote implements MediaPcm {
  final Isolate _isolate;
  final SendPort _commands;
  final StreamIterator<dynamic> _events;
  final ReceivePort _port;
  final ReceivePort _exit;
  final Completer<void> _exited = Completer<void>();
  @override
  final String codec;
  @override
  final int sampleRate;
  @override
  final int channels;
  @override
  final double? seconds;
  bool _closing = false;
  Future<void>? _closed;

  _Remote._(this._isolate, this._commands, this._events, this._port, this._exit, this.codec, this.sampleRate, this.channels, this.seconds) {
    _exit.listen((_) {
      if (!_exited.isCompleted) _exited.complete();
    });
  }

  static Future<_Remote> start(_Job job) async {
    final port = ReceivePort();
    final exit = ReceivePort();
    final events = StreamIterator<dynamic>(port);
    final Isolate isolate;
    activeMediaIsolates++;
    try {
      isolate = await Isolate.spawn(_decodeEntry, _Start(port.sendPort, job.path, job.bytes), onExit: exit.sendPort, errorsAreFatal: true);
    } catch (_) {
      activeMediaIsolates--;
      port.close();
      exit.close();
      rethrow;
    }
    _Remote? made;
    try {
      if (!await events.moveNext()) throw const MediaDecodeError('The decoder stopped unexpectedly.');
      final commands = events.current as SendPort;
      if (!await events.moveNext()) throw const MediaDecodeError('The decoder stopped unexpectedly.');
      final m = events.current as List;
      if (m[0] == 'error') throw _errorOf(m);
      made = _Remote._(isolate, commands, events, port, exit, m[1] as String, m[2] as int, m[3] as int, m[4] as double?);
      return made;
    } catch (_) {
      // before the object exists nothing else will end the isolate
      isolate.kill(priority: Isolate.immediate);
      await exit.first.timeout(const Duration(seconds: 2), onTimeout: () => null);
      activeMediaIsolates--;
      await events.cancel();
      port.close();
      exit.close();
      rethrow;
    }
  }

  static Object _errorOf(List m) => m[1] == 'format' ? AudioFormatException(m[2] as String) : MediaDecodeError(m[2] as String);

  @override
  Stream<Float32List> chunks() async* {
    try {
      if (_closing) return;
      _commands.send(_creditsAhead);
      while (await _events.moveNext()) {
        final m = _events.current;
        if (m == null) throw const MediaDecodeError('The decoder stopped unexpectedly.');
        m as List;
        switch (m[0]) {
          case 'chunk':
            yield (m[1] as TransferableTypedData).materialize().asFloat32List();
            if (_closing) return;
            _commands.send(1);
          case 'done':
            return;
          case 'error':
            throw _errorOf(m);
        }
      }
    } finally {
      await close();
    }
  }

  @override
  Future<void> close() => _closed ??= _shutDown();

  Future<void> _shutDown() async {
    _closing = true;
    _commands.send('stop');
    // the isolate closes its file and ends itself; if it is in the middle of a long stretch of decoding it is stopped from outside
    await _exited.future.timeout(const Duration(milliseconds: 150), onTimeout: () {
      _isolate.kill(priority: Isolate.immediate);
    });
    await _exited.future.timeout(const Duration(seconds: 5), onTimeout: () {});
    activeMediaIsolates--;
    _port.close();
    _exit.close();
  }
}

/// The entry of the decoder isolate: a top-level function that is given plain data only.
Future<void> _decodeEntry(_Start start) async {
  final out = start.out;
  final commands = ReceivePort();
  out.send(commands.sendPort);
  var credits = 0;
  var stopped = false;
  Completer<void>? wake;
  commands.listen((m) {
    if (m == 'stop') {
      stopped = true;
    } else if (m is int) {
      credits += m;
    }
    final w = wake;
    wake = null;
    if (w != null && !w.isCompleted) w.complete();
  });
  ByteSource? source;
  try {
    source = start.path != null ? await openFileSource(start.path!) : MemoryByteSource(start.bytes!.materialize().asUint8List());
    final audio = await openAudio(source);
    out.send(['meta', audio.codec, audio.sampleRate, audio.channels, audio.seconds]);
    await for (final chunk in mono16k(audio)) {
      while (credits <= 0 && !stopped) {
        wake = Completer<void>();
        await wake!.future;
      }
      if (stopped) break;
      credits--;
      out.send(['chunk', TransferableTypedData.fromList([chunk])]);
    }
    if (!stopped) out.send(['done']);
  } on AudioFormatException catch (e) {
    out.send(['error', 'format', e.message]);
  } catch (e) {
    out.send(['error', 'other', e.toString()]);
  } finally {
    await source?.close();
    commands.close();
  }
}
