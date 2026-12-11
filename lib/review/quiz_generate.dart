import 'dart:math' as math;

import '../ai/ai_prompt.dart';
import '../ai/note_ai.dart';
import '../ai/text_provider.dart';
import '../data/note_repository.dart';
import '../graph/study.dart';
import 'quiz.dart';

/// Writes questions of saved quizzes with a model, from facts (of a note's passages, of cards or of a knowledge graph).

/// What the model answers to a request.
typedef QuizModel = Future<String> Function(AiPrompt prompt, {int maxTokens, AiCancel? cancel});

/// What can be asked for: the kinds the answers of the prompts can be read as.
const generatedQuizTypes = [QuizType.choice, QuizType.free];

/// The facts of [facts] that are not of a locked note: a quiz is kept unencrypted.
Future<List<StudyFact>> unlockedFacts(NoteRepository notes, Iterable<StudyFact> facts) async {
  final locked = <String, bool>{};
  final out = <StudyFact>[];
  for (final f in facts) {
    final id = f.noteId;
    if (id == null || !(locked[id] ??= await notes.locks.lockModeOf(id) != 0)) out.add(f);
  }
  return out;
}

/// [facts] cut into requests of at most [studyBatch] facts and [budget] characters, no more of them than [count], spread over all.
List<List<StudyFact>> _batches(List<StudyFact> facts, int count, int budget) {
  final all = <List<StudyFact>>[];
  var size = 0;
  for (final f in facts) {
    if (all.isEmpty || all.last.length >= studyBatch || size + f.line.length > budget) {
      all.add([]);
      size = 0;
    }
    all.last.add(f);
    size += f.line.length;
  }
  if (all.length <= count) return all;
  return [for (var i = 0; i < count; i++) all[i * all.length ~/ count]];
}

/// Asks the model about [facts] in batches until there are [count] of what [read] finds in the answers, without one twice (by [same]).
Future<List<T>> _write<T>(QuizModel model, List<StudyFact> facts, int count, AiCancel cancel,
    {required int budget, required int tokens, required AiPrompt Function(List<StudyFact>, int) prompt, required List<T> Function(String, List<StudyFact>) read, required String Function(T) same}) async {
  final out = <T>[];
  final batches = _batches(facts, count, budget);
  if (batches.isEmpty) return out;
  final per = (count / batches.length).ceil().clamp(1, 12);
  for (final b in batches) {
    if (cancel.cancelled || out.length >= count) break;
    final answer = await model(prompt(b, per), maxTokens: tokens * per + 150, cancel: cancel);
    for (final x in read(answer, b)) {
      if (!out.any((o) => same(o) == same(x))) out.add(x);
    }
  }
  return out.take(count).toList();
}

/// Cards or written-answer questions the model made of [facts], each with the fact it cites.
Future<List<CitedCard>> writeCited(QuizModel model, List<StudyFact> facts, int count, AiPrompt Function(List<StudyFact>, int) prompt, AiCancel cancel, {int budget = 6000}) =>
    _write(model, facts, count, cancel, budget: budget, tokens: 140, prompt: prompt, read: parseCitedCards, same: (c) => c.card.front);

Future<List<QuizItem>> _choices(QuizModel model, List<StudyFact> facts, int count, AiCancel cancel, int budget) => _write(
      model,
      facts,
      count,
      cancel,
      budget: budget,
      tokens: 150,
      prompt: (b, per) => noteQuizPrompt(factList(b), per),
      read: (answer, b) => [
        for (final q in parseQuiz(answer))
          if (factByOverlap('${q.question} ${q.choices[q.answer]}', b) case final fact)
            QuizItem(type: QuizType.choice, prompt: q.question, options: q.choices, correct: [q.answer], explanation: q.why, noteId: fact?.noteId, page: fact?.page),
      ],
      same: (q) => q.prompt,
    );

/// [count] questions on [facts] of the kinds [types] (of [generatedQuizTypes]), shared between them; empty: the model wrote none that can
/// be read, or it was stopped. [budget] is how many characters of facts go into one request.
Future<List<QuizItem>> generateQuestions(QuizModel model, List<StudyFact> facts, int count, Set<QuizType> types, AiCancel cancel, {int budget = 6000}) async {
  final choice = types.contains(QuizType.choice), written = types.contains(QuizType.free);
  final choices = !choice ? 0 : (written ? count ~/ 2 : count);
  final out = <QuizItem>[if (choices > 0) ...await _choices(model, facts, choices, cancel, budget)];
  final rest = written ? math.max(0, count - out.length) : 0;
  if (rest > 0 && !cancel.cancelled) {
    for (final c in await writeCited(model, facts, rest, quizPrompt, cancel, budget: budget)) {
      out.add(QuizItem(type: QuizType.free, prompt: c.card.front, answer: c.card.back, noteId: c.fact?.noteId, page: c.fact?.page));
    }
  }
  return cancel.cancelled ? const [] : [for (final q in out) if (askable(q)) q];
}
