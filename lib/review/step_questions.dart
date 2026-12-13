/// Where the questions of the warm-up and the quiz of a guided session come from, and how they are kept: as saved quizzes (see
/// [QuizRepository]) that are made once for a key, so that they can be edited and taken again. Nothing here shows anything.
library;

import 'dart:math' as math;

import '../ai/flashcards.dart';
import '../ai/text_provider.dart';
import '../algebra/mistake_card.dart';
import '../data/card_repository.dart';
import '../data/note_repository.dart';
import '../graph/study.dart';
import 'mastery_repository.dart';
import 'quiz.dart';
import 'quiz_generate.dart';
import 'routine.dart';
import 'study_material.dart';
import 'study_practice.dart';

/// What the questions are made with: where saved quizzes are kept, the notes (to leave locked ones out), the model that writes questions
/// (null: none now) and where a counting quiz leaves its evidence.
class QuestionSource {
  final QuizRepository quizzes;
  final NoteRepository notes;

  /// Asked each time something is made, so that a model that became ready is used.
  final QuizModel? Function() model;

  /// How many characters of facts go into one request.
  final int budget;

  /// How many requests may go out at once.
  final int parallel;
  final MasteryRepository? mastery;

  /// The notes that are there (id -> title).
  final Future<Map<String, String>> Function() noteTitles;

  const QuestionSource({required this.quizzes, required this.notes, required this.model, required this.noteTitles, this.mastery, this.budget = 6000, this.parallel = 1});

  Future<bool> kept(String key) async => await quizzes.findByKey(key) != null;
}

/// How many warm-up questions are asked of today's material and of earlier material (one of them 0 where there is none of that kind).
(int today, int earlier) splitWarmup(WarmupFrom from, int count, {required bool today, required bool earlier}) {
  switch (from) {
    case WarmupFrom.today:
      return (today ? count : 0, 0);
    case WarmupFrom.earlier:
      return (0, earlier ? count : 0);
    case WarmupFrom.both:
      if (today && earlier) return count < 2 ? (count, 0) : ((count + 1) ~/ 2, count ~/ 2);
      return (today ? count : 0, earlier ? count : 0);
  }
}

/// Whether a card can be asked as a question with an answer (not a line of maths found wrong, not a picture to uncover).
bool _askable(ReviewCard c) => !isMistakeCard(c.card.front) && RegionCard.of(c.card) == null && c.card.faces.$1.trim().isNotEmpty && c.card.faces.$2.trim().isNotEmpty;

/// The cards of [u] that can be asked, the weakest first (most forgotten, then the lowest ease; the order they were made in otherwise).
List<ReviewCard> todayCards(StudyUnit u, Iterable<ReviewCard> cards) {
  final mine = [for (final c in cards) if (_askable(c) && inUnit(u, c.source, c.card.page)) c];
  final order = {for (final (i, c) in mine.indexed) c.id: i};
  return mine..sort((a, b) {
    final lapses = b.schedule.lapses.compareTo(a.schedule.lapses);
    if (lapses != 0) return lapses;
    final ease = a.schedule.ease.compareTo(b.schedule.ease);
    return ease != 0 ? ease : order[a.id]!.compareTo(order[b.id]!);
  });
}

/// Up to [count] cards of the earlier parts [units] that are due or weak (forgotten before), the ones overdue longest first, then the
/// weak ones. A card never seen is not earlier material.
List<ReviewCard> pickEarlierCards(Iterable<ReviewCard> cards, List<StudyUnit> units, DateTime now, int count) {
  final due = <ReviewCard>[], weak = <ReviewCard>[];
  for (final c in cards) {
    final s = c.schedule;
    if (!_askable(c) || (s.reps == 0 && s.lapses == 0 && s.due == null)) continue;
    if (!units.any((u) => inUnit(u, c.source, c.card.page))) continue;
    if (s.due != null && !s.due!.isAfter(now)) {
      due.add(c);
    } else if (s.lapses > 0) {
      weak.add(c);
    }
  }
  due.sort((a, b) => a.schedule.due!.compareTo(b.schedule.due!));
  weak.sort((a, b) => b.schedule.lapses.compareTo(a.schedule.lapses));
  return [...due, ...weak].take(count).toList();
}

/// [cards] as questions with a written answer (the sort of question needs no model to be made).
List<QuizItem> cardQuestions(Iterable<ReviewCard> cards, int count) {
  final seen = <String>{};
  final out = <QuizItem>[];
  for (final c in cards) {
    if (out.length >= count) break;
    final (front, back) = c.card.faces;
    if (!seen.add(front)) continue;
    final note = c.source == CardRepository.graphSource || c.source == CardRepository.pictureSource ? null : c.source;
    out.add(QuizItem(type: QuizType.free, prompt: front, answer: back, noteId: note, page: note == null ? null : c.card.page));
  }
  return out;
}

/// [cards] without those of locked notes (a saved quiz is kept unencrypted).
Future<List<ReviewCard>> unlockedCards(NoteRepository notes, Iterable<ReviewCard> cards) async {
  final locked = <String, bool>{};
  final out = <ReviewCard>[];
  for (final c in cards) {
    final id = c.source;
    final isNote = id != CardRepository.graphSource && id != CardRepository.pictureSource;
    if (!isNote || !(locked[id] ??= await notes.locks.lockModeOf(id) != 0)) out.add(c);
  }
  return out;
}

/// The saved quiz kept for [key] (an empty one made to be written is taken again); null: none.
Future<String?> findQuiz(QuizRepository quizzes, String key, {bool empty = false}) async {
  final found = await quizzes.findByKey(key);
  if (found != null || !empty) return found;
  return [for (final q in await quizzes.all()) if (q.quiz.key == key) q.quiz.id].firstOrNull;
}

/// The id of the quiz kept for [key], made now when there is none: [count] questions, the [extra] ones first (copies of questions asked
/// before), the others written by the model from [facts], or else made of [cards]. Facts and cards of locked notes are left out.
/// Null: nothing could be asked (no model and no cards, or the model was stopped or wrote nothing).
Future<String?> makeKeptQuiz(
  QuestionSource source, {
  required String key,
  required String name,
  required int count,
  required Future<List<StudyFact>> Function() facts,
  required Future<List<ReviewCard>> Function() cards,
  required AiCancel cancel,
  bool wrongToCards = true,
  List<QuizItem> extra = const [],
}) async {
  final found = await source.quizzes.findByKey(key);
  if (found != null) return found;
  final fresh = extra.isEmpty ? count : math.max(count - extra.length, (count + 1) ~/ 2);
  var made = <QuizItem>[];
  final model = source.model();
  if (model != null) {
    final open = await unlockedFacts(source.notes, await facts());
    if (cancel.cancelled) return null;
    if (open.isNotEmpty) made = await generateQuestions(model, open, fresh, generatedQuizTypes.toSet(), cancel, budget: source.budget, parallel: source.parallel);
    if (cancel.cancelled) return null;
  }
  if (made.isEmpty) made = cardQuestions(await unlockedCards(source.notes, await cards()), fresh);
  final prompts = {for (final q in extra) q.prompt};
  final all = [...extra, for (final q in made) if (!prompts.contains(q.prompt)) q];
  if (all.isEmpty || cancel.cancelled) return null;
  return source.quizzes.create(name: name, origin: Quiz.plan, key: key, wrongToCards: wrongToCards, questions: all);
}
