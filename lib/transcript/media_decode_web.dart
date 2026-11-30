import 'dart:typed_data';

import 'package:pure_audio/pure_audio.dart';

import 'media_pcm.dart';

/// The web has no isolates: the file is decoded where it is called, piece by piece.
Future<MediaPcm> openMediaPcm(ByteSource source, {String? path}) async => _InProcess(await openAudio(source));

class _InProcess implements MediaPcm {
  final PcmSource _audio;
  _InProcess(this._audio);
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
