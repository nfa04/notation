import '../data/audio_repository.dart';
import '../data/card_repository.dart';
import '../data/learning_repository.dart';
import '../data/note_data.dart';
import '../data/note_repository.dart';
import '../graph/study.dart';
import '../l10n/language.dart';
import '../review/quiz.dart';
import '../review/quiz_generate.dart';
import '../transcript/spoken.dart';
import 'ai_prompt.dart';
import 'ai_service.dart';
import 'document_index.dart';
import 'note_ai.dart';
import 'text_provider.dart';

/// The things that can be made of one recording.
enum SpeechMake { summary, flashcards, quiz }

/// What is made of what was said in one recording, only when the person asks: a summary, flashcards and quiz questions. Each rests on
/// moments of the recording (`CitedPlace.momentAnchor`). Nothing is made of the recordings of a locked note, open or not.
class SpokenMaker {
  final NoteRepository notes;
  final AiService ai;

  SpokenMaker(this.notes, this.ai);

  /// How many moments a summary names at most.
  static const maxMoments = 8;

  Future<List<SpokenPassage>> _passages(String noteId, String audioId) async {
    final all = await AudioRepository.of(notes.database)?.spokenOf(noteId) ?? const <SpokenPassage>[];
    final out = [for (final p in all) if (p.audioId == audioId) p];
    if (out.isEmpty) throw StateError(tr('There is nothing written down of this recording.'));
    return out;
  }

  /// (asked again before anything is kept: the note may have been locked while the model wrote)
  Future<void> _stillOpen(String noteId, AiCancel cancel) async {
    if (cancel.cancelled) throw StateError(tr('(stopped)'));
    if (await notes.locks.lockModeOf(noteId) != 0) throw StateError(tr('Nothing is made of what was said in a locked note.'));
  }

  Future<String> _ask(AiPrompt prompt, {int maxTokens = 1200, AiCancel? cancel}) {
    final provider = ai.provider ?? (throw StateError(tr('No AI provider is set up.')));
    return AiService.completeWhole(provider, prompt, maxTokens: maxTokens, cancel: cancel);
  }

  static CitedPlace _moment(SpokenPassage p) => CitedPlace(p.noteId, anchor: CitedPlace.momentAnchor(p.audioId, p.startMs));

  /// The moments [text] takes its words from: the passages that share the most with it, in the order of the recording.
  static List<CitedPlace> _momentsOf(String text, List<SpokenPassage> passages) {
    final said = searchTerms(text).toSet();
    final shared = [for (final p in passages) searchTerms(p.text).toSet().where(said.contains).length];
    final order = [for (var i = 0; i < passages.length; i++) if (shared[i] >= 3) i]..sort((a, b) => shared[b].compareTo(shared[a]));
    final chosen = (order.isEmpty ? [0] : order.take(maxMoments).toList())..sort();
    return [for (final i in chosen) _moment(passages[i])];
  }

  /// Makes a summary of the recording and keeps it with the note, under "Made".
  Future<void> summary(String noteId, String audioId, AiCancel cancel) async {
    final passages = await _passages(noteId, audioId);
    final index = DocumentIndex([for (final p in passages) DocChunk(p.label, null, p.text)]);
    // (a long recording is read part by part: the model is never given more than it can take in)
    final read = index.totalChars <= ai.contextChars ? index.select('', ai.contextChars).text : await ai.condense(AiService.evenly(index.parts(ai.contextChars)), budget: ai.contextChars, cancel: cancel);
    final prompt = AiTask.noteSummary.template.fill({'passages': 'What was said in a recording, written down by a model (a word can be wrong):\n$read', 'length': NoteAi.summaryLengthPhrase(200)});
    final text = (await _ask(prompt, maxTokens: 1200, cancel: cancel)).trim();
    await _stillOpen(noteId, cancel);
    if (text.isEmpty) throw StateError(tr('The model gave no answer.'));
    final provider = ai.provider!;
    await keepMade(notes, NoteAiKind.summary.id, text, _momentsOf(text, passages), noteId: noteId, model: provider is SelectableModels ? (provider as SelectableModels).selectedModelId : provider.id);
  }

  List<StudyFact> _facts(List<SpokenPassage> passages) => [for (final p in passages) StudyFact('', p.text, noteId: p.noteId)];

  /// Makes up to [count] flashcards of the recording and keeps them for review; the answer is how many are new.
  Future<int> flashcards(CardRepository cards, String noteId, String audioId, AiCancel cancel, {int count = 8}) async {
    final passages = await _passages(noteId, audioId);
    final facts = _facts(passages);
    final made = await writeCited(_ask, facts, count, cardsFromFactsPrompt, cancel, budget: ai.contextChars);
    await _stillOpen(noteId, cancel);
    if (made.isEmpty) throw StateError(tr('The model did not make any flashcards. Try again.'));
    var added = 0;
    for (final c in made) {
      final at = c.fact == null ? -1 : facts.indexOf(c.fact!);
      added += await cards.addAll(noteId, [c.card], anchor: at < 0 ? '' : _moment(passages[at]).anchor);
    }
    return added;
  }

  /// Makes a quiz of the recording, named [name], and keeps it; the answer is how many questions it has.
  Future<int> quiz(String noteId, String audioId, String name, AiCancel cancel, {int count = 6}) async {
    final passages = await _passages(noteId, audioId);
    final facts = _facts(passages);
    final questions = await generateQuestions(_ask, facts, count, const {QuizType.choice}, cancel, budget: ai.contextChars);
    await _stillOpen(noteId, cancel);
    if (questions.isEmpty) throw StateError(tr('The AI did not write any usable questions. Try again.'));
    final cited = <QuizItem>[];
    for (final q in questions) {
      final fact = factByOverlap('${q.prompt} ${q.correct.isEmpty || q.correct.first >= q.options.length ? q.answer : q.options[q.correct.first]}', facts);
      final at = fact == null ? -1 : facts.indexOf(fact);
      cited.add(QuizItem(
          type: q.type, prompt: q.prompt, options: q.options, correct: q.correct, answer: q.answer, explanation: q.explanation, noteId: noteId, anchor: at < 0 ? '' : _moment(passages[at]).anchor));
    }
    await QuizRepository(LearningRepository(notes.database)).create(name: name, origin: Quiz.generated, questions: cited);
    return cited.length;
  }
}
