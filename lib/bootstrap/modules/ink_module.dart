import 'dart:async';

import '../../images/subject_service.dart';
import '../../ink/adapter_auto_training.dart';
import '../../ink/glm_ocr_service.dart';
import '../../ink/glm_word_bias.dart';
import '../../ink/hand_synth.dart' show HandProfile;
import '../../ink/handwriting_service.dart';
import '../../ink/ink_training.dart' show RepositoryGlmTrainingPairs;
import '../../ink/math_service.dart';
import '../../ink/paddle_vl_service.dart';
import '../../scan/ocr_service.dart';
import '../../screens/hand_calibration_screen.dart' show currentHandProfile;
import '../../speech/speech_to_text.dart';
import '../../data/settings_repository.dart';
import '../../data/note_repository.dart';
import '../../spelling/spell_service.dart';

/// What reads handwriting, formulas, pictures and speech on the device.
class InkModule {
  final SpeechToText speech;
  final MathService math;
  final OcrService ocr;
  final HandwritingService handwriting;
  final SubjectService subject;
  final void Function() followDictionaries;

  InkModule._(this.speech, this.math, this.ocr, this.handwriting, this.subject, this.followDictionaries);

  factory InkModule({required SettingsRepository settings, required NoteRepository repository, required SpellService spell}) {
    final speech = SpeechToText(settings: settings);
    final math = MathService(readSetting: settings.get, writeSetting: settings.set);
    final ocr = OcrService(settings.get, settings.set);
    // the handwriting reader, and the training of the person's adapter: by itself once enough corrections came, while charging and quiet
    // (see AdapterAutoTraining), on the lines the person corrected
    final handwriting = HandwritingService(
      paddle: PaddleVlService(),
      // the words the reader keeps to: what the person typed (twice at least, so a slip is not learnt), their dictionary words and the
      // common words of the languages they turned on
      glm: GlmOcrService(
        personalWords: () async => [...GlmWordBias.wordsOf(await repository.text.typedTexts()), ...await spell.knownWords()],
        // the dictionary re-pick of unsure words (see GlmRepick): null for a word the spell check knows (or while no dictionary is on), else
        // its suggestions; a handwritten noun in a German dictionary may be written small, so the capitalised form counts as known too
        wordCheck: (letters) async {
          if (!spell.active) return null;
          final checker = spell.checker;
          if (checker.isCorrect(letters) || checker.isCorrect(letters[0].toUpperCase() + letters.substring(1).toLowerCase())) return null;
          return checker.suggestions(letters, max: 16);
        },
      ),
      readSetting: settings.get,
      writeSetting: settings.set,
      trainingPairs: RepositoryGlmTrainingPairs(repository.text),
      autoTraining: (h) => AdapterAutoTraining(trainer: () => h.trainer, lines: h.trainingLines, readSetting: settings.get, writeSetting: settings.set)..start(),
    );
    // the question the reader asks follows the spelling dictionaries (German, English, else the plain one); a change makes the readings of
    // the lines come again a burst at a time, like a new adapter (the reader's tag has the prompt in it)
    void followDictionaries() => handwriting.glm.usePromptFor(spell.enabled);
    handwriting.glm.waitForPrompt(); // (no reading, no judging of old ones, until the dictionaries are known: see waitForPrompt)
    spell.addListener(followDictionaries);
    // the person's hand for "Write in my hand" (the editor's button follows it; the calibration sheet sets it anew), read once here and not
    // from the editor's build, where the read would queue the note's saves behind it
    unawaited(settings.get(HandProfile.settingsKey).then((t) => currentHandProfile.value = HandProfile.fromJsonText(t), onError: (Object _) {}));
    final subject = SubjectService();
    return InkModule._(speech, math, ocr, handwriting, subject, followDictionaries);
  }
}
