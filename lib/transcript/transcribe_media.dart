import 'dart:typed_data';

import 'package:pure_audio/pure_audio.dart';

import '../speech/speech_to_text.dart';
import 'media_decode_io.dart' if (dart.library.js_interop) 'media_decode_web.dart';
import '../models/transcript.dart';

/// What Whisper heard in an audio or video file: decoded in plain Dart (AAC, MP3, FLAC, WAV; in MP4, M4A, MOV or alone), piece by
/// piece, so a long recording needs little memory. The times come from the model. [progress] gets (seconds done, seconds in all or
/// null if the file does not say). With a [path] (native) the file is opened and decoded on another isolate, which is held a few seconds
/// ahead of the model; [source] is then not read. Throws an [AudioFormatException] with a plain sentence when the file cannot be read.
Future<Transcript> transcribeMedia(
  SpeechToText speech,
  ByteSource source, {
  required String name,
  String? language,
  void Function(double done, double? total)? progress,
  void Function(List<TranscriptSegment> soFar)? onSegments,
  bool Function()? shouldStop,
  String? path,
}) async {
  final audio = await openMediaPcm(source, path: path);
  final total = audio.seconds;
  try {
  final segments = await speech.transcribeTimedStream(
    audio.chunks(),
    language: language,
    onSegments: onSegments,
    progress: (s) => progress?.call(s, total),
    shouldStop: shouldStop,
  );
  return Transcript(title: name.replaceFirst(RegExp(r'\.[A-Za-z0-9]{1,5}$'), ''), source: name, language: speech.language ?? '', segments: segments);
  } finally {
    await audio.close();
  }
}

/// A [ByteSource] over bytes in memory.
ByteSource memorySource(Uint8List bytes) => MemoryByteSource(bytes);
