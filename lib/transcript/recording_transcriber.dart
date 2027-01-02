import 'dart:typed_data';

import 'package:pure_audio/pure_audio.dart' show MemoryByteSource;

import '../speech/speech_to_text.dart';
import '../speech/whisper_audio.dart' show whisperSampleRate;
import 'media_decode_io.dart' if (dart.library.js_interop) 'media_decode_web.dart';
import '../models/transcript.dart';

/// What writes down a recording for `RecordingTranscription` (Whisper in the app, a script in the tests).
abstract class RecordingTranscriber {
  /// Whether the model is here. Nothing is ever downloaded to make it so.
  bool get ready;

  /// The model that writes.
  String get model;

  /// Writes down [wav] from [from] seconds on, in [language] (null: the one of the settings, or found out). After every piece [onPiece] is
  /// told everything heard from [from] on (times from the start of the recording), up to where the recording is done, and the language
  /// ('' while not known). It ends early when [shouldStop] says so.
  Future<void> transcribe(Uint8List wav,
      {required double from, String? language, required void Function(List<TranscriptSegment> heard, double done, String language) onPiece, required bool Function() shouldStop});
}

/// The blocks of [chunks] without the first [count] samples.
Stream<Float32List> skipSamples(Stream<Float32List> chunks, int count) async* {
  var left = count;
  await for (final chunk in chunks) {
    if (left >= chunk.length) {
      left -= chunk.length;
      continue;
    }
    yield left > 0 ? Float32List.sublistView(chunk, left) : chunk;
    left = 0;
  }
}

/// [RecordingTranscriber] on the Whisper path of the transcripts of files. The sound comes as bytes (an hour is 29 MB), so no file is held
/// open while the model works and a recording can be removed or locked at any time.
class WhisperRecordingTranscriber implements RecordingTranscriber {
  final SpeechToText speech;
  WhisperRecordingTranscriber(this.speech);

  @override
  bool get ready => speech.installed;

  @override
  String get model => speech.spec.id;

  @override
  Future<void> transcribe(Uint8List wav,
      {required double from, String? language, required void Function(List<TranscriptSegment> heard, double done, String language) onPiece, required bool Function() shouldStop}) async {
    final audio = await openMediaPcm(MemoryByteSource(wav));
    try {
      var heard = const <TranscriptSegment>[];
      var spoken = language ?? speech.language ?? '';
      await speech.transcribeTimedStream(
        skipSamples(audio.chunks(), (from * whisperSampleRate).round()),
        language: language,
        onLanguage: (l) => spoken = l,
        onSegments: (s) => heard = s,
        progress: (done) => onPiece([for (final s in heard) TranscriptSegment(from + s.start, from + s.end, s.text)], from + done, spoken),
        shouldStop: shouldStop,
      );
    } finally {
      await audio.close();
    }
  }
}
