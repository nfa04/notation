import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/review/quiz.dart';
import 'package:notes/review/routine.dart';
import 'package:notes/review/step_questions.dart';
import 'package:notes/review/study_material.dart';

ReviewCard card(String id, String source, {int? page, CardSchedule schedule = const CardSchedule(), String? back}) =>
    ReviewCard(id: id, source: source, card: Flashcard('Q $id?', back ?? 'A $id', page: page), schedule: schedule);

const unitA = StudyUnit(id: 'a', noteId: 'noteA', title: 'A', fromPage: 0, toPage: 3, minutes: 10);
const unitB = StudyUnit(id: 'b', noteId: 'noteB', title: 'B', fromPage: 0, toPage: 3, minutes: 10);

void main() {
  final now = DateTime(2026, 6, 1, 8);

  test('the warm-up splits its questions between today and earlier by what there is', () {
    expect(splitWarmup(WarmupFrom.today, 3, today: true, earlier: true), (3, 0));
    expect(splitWarmup(WarmupFrom.earlier, 3, today: true, earlier: true), (0, 3));
    expect(splitWarmup(WarmupFrom.earlier, 3, today: true, earlier: false), (0, 0), reason: 'nothing earlier: nothing is asked');
    expect(splitWarmup(WarmupFrom.both, 3, today: true, earlier: true), (2, 1));
    expect(splitWarmup(WarmupFrom.both, 4, today: true, earlier: true), (2, 2));
    expect(splitWarmup(WarmupFrom.both, 1, today: true, earlier: true), (1, 0));
    expect(splitWarmup(WarmupFrom.both, 4, today: true, earlier: false), (4, 0), reason: 'the first lesson has no earlier material');
    expect(splitWarmup(WarmupFrom.both, 4, today: false, earlier: true), (0, 4));
  });

  test('earlier cards: those due (the longest overdue first), then the weak ones; never those never seen, of other parts, or mistakes', () {
    final cards = [
      card('new', 'noteB', page: 1), // never seen
      card('later', 'noteB', page: 1, schedule: CardSchedule(reps: 2, interval: 4, due: now.add(const Duration(days: 3)))), // fine and not due
      card('weak', 'noteB', page: 1, schedule: CardSchedule(reps: 2, interval: 4, lapses: 2, due: now.add(const Duration(days: 3)))),
      card('due1', 'noteB', page: 1, schedule: CardSchedule(reps: 1, interval: 1, due: now.subtract(const Duration(days: 1)))),
      card('due2', 'noteB', page: 2, schedule: CardSchedule(reps: 1, interval: 1, due: now.subtract(const Duration(days: 5)))),
      card('other', 'noteC', page: 1, schedule: CardSchedule(reps: 1, interval: 1, due: now.subtract(const Duration(days: 9)))),
      card('outside', 'noteB', page: 9, schedule: CardSchedule(reps: 1, interval: 1, due: now.subtract(const Duration(days: 9)))),
      ReviewCard(id: 'mistake', source: 'noteB', card: const Flashcard('Find the mistake in this line of working:\nx = 1', 'x = 2', page: 1), schedule: CardSchedule(reps: 1, interval: 1, due: now.subtract(const Duration(days: 9)))),
    ];
    expect([for (final c in pickEarlierCards(cards, const [unitB], now, 10)) c.id], ['due2', 'due1', 'weak']);
    expect([for (final c in pickEarlierCards(cards, const [unitB], now, 2)) c.id], ['due2', 'due1']);
    expect(pickEarlierCards(cards, const [unitA], now, 10), isEmpty);
  });

  test('the cards of today come weakest first, and become questions with a written answer', () {
    final cards = [
      card('1', 'noteA', page: 0),
      card('2', 'noteA', page: 1, schedule: const CardSchedule(lapses: 3, reps: 4)),
      card('3', 'noteA', page: 2, schedule: const CardSchedule(lapses: 1, reps: 4)),
      card('x', 'noteA', page: 8), // outside the part
      card('y', 'noteB', page: 1),
    ];
    final mine = todayCards(unitA, cards);
    expect([for (final c in mine) c.id], ['2', '3', '1']);
    final questions = cardQuestions(mine, 2);
    expect(questions.map((q) => q.prompt), ['Q 2?', 'Q 3?']);
    expect(questions.every((q) => q.type == QuizType.free && askable(q)), isTrue);
    expect((questions.first.noteId, questions.first.page, questions.first.answer), ('noteA', 1, 'A 2'));
    // (a card of the graph has no note: nothing is kept for it as evidence)
    expect(cardQuestions([card('g', CardRepository.graphSource, page: 1)], 5).single.noteId, isNull);
    // (the same question twice is asked once)
    expect(cardQuestions([card('1', 'noteA'), card('1', 'noteA')], 5), hasLength(1));
  });
}
