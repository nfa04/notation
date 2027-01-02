import '../../audio/lecture_recorder.dart';
import '../../features/feature.dart';
import '../../ink/ink_recognizer.dart' show HandwritingStatus;
import '../../ink/note_ink_reader.dart';
import '../../search/background_ink_reader.dart';
import '../../search/ink_indexer.dart' show inkIndexSetting;
import '../../transcript/recording_transcriber.dart';
import '../../transcript/recording_transcription.dart';
import '../../data/audio_repository.dart';
import '../../speech/speech_to_text.dart';
import '../../data/note_repository.dart';
import '../../ai/ai_switch.dart';
import '../../ink/handwriting_service.dart';
import '../../ink/math_service.dart';

/// What is done while the app is left alone: the notes are read and the recordings written down, neither beside the other.
class BackgroundModule {
  final RecordingTranscription transcription;
  final BackgroundInkReading inkReading;

  BackgroundModule._(this.transcription, this.inkReading);

  factory BackgroundModule({required AudioRepository audio, required SpeechToText speech, required NoteRepository repository, required AiSwitch aiSwitch, required FeatureSettings features, required HandwritingService handwriting, required MathService math, required UserActivity userActivity}) {
    // (and after them the lecture recordings are written down, under the same rule; neither runs beside the other)
    late final BackgroundInkReading inkReading;
    final transcription = RecordingTranscription(
      audio: audio,
      transcriber: WhisperRecordingTranscriber(speech),
      wanted: () async => aiSwitch.enabled && features.on(Feature.audio) && await repository.settings.get(transcribeRecordingsSetting) == '1',
      busy: () => NoteInkReader.anyOpen || LectureRecorder.anyRecording || inkReading.running,
      activity: userActivity,
    );
    inkReading = BackgroundInkReading(
      repository: repository,
      editorOpen: () => NoteInkReader.anyOpen || transcription.running,
      read: handwriting.recognize,
      readMath: math.recognize,
      mathReady: () => math.status == HandwritingStatus.installed,
      readerTag: handwriting.readerTag,
      canRead: () => aiSwitch.enabled && features.on(Feature.handwriting) && handwriting.status == HandwritingStatus.installed,
      wanted: () async => await repository.settings.get(inkIndexSetting) != '0',
      activity: userActivity,
    );
    return BackgroundModule._(transcription, inkReading);
  }
}
