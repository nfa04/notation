import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/ai/spaced_repetition.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/review/mock_exam.dart';

void main() {
  final now = DateTime(2026, 11, 26, 10);
  ReviewCard card(String id, {CardSchedule s = const CardSchedule()}) => ReviewCard(id: id, source: 'n', card: Flashcard('Q$id', 'A$id'), schedule: s);

  test('an exam goes to JSON and back, with its answers and marks', () {
    final e = MockExam(id: 'e1', courseId: 'f1', title: 'Midterm practice', minutes: 45, cardIds: const ['a', 'b'], startedAt: now, answers: const {'a': 'x'}, flagged: const {'b'}, marks: const {'a': Mark.right});
    final back = MockExam.fromJson(e.toJson())!;
    expect([back.title, back.minutes, back.cardIds, back.startedAt, back.answers, back.flagged, back.marks], ['Midterm practice', 45, ['a', 'b'], now, {'a': 'x'}, {'b'}, {'a': Mark.right}]);
    expect(MockExam.fromJson({'id': 'x'}), isNull);
  });

  test('the clock runs from the start, and the score counts right and half for partly once all are marked', () {
    final e = MockExam(id: 'e', title: 't', minutes: 30, cardIds: const ['a', 'b', 'c'], startedAt: now);
    expect(e.remaining(now.add(const Duration(minutes: 10))), const Duration(minutes: 20));
    expect(e.remaining(now.add(const Duration(minutes: 40))).isNegative, isTrue);
    expect(e.score, isNull);
    final done = e.copyWith(marks: {'a': Mark.right, 'b': Mark.partly, 'c': Mark.wrong});
    expect(done.score, 0.5);
  });

  test('questions favour weak and due cards, are never repeated, and are repeatable by seed', () {
    final weak = CardSchedule(interval: 5, reps: 3, lapses: 3, due: now, stability: 3, difficulty: 8, lastReview: now.subtract(const Duration(days: 5)));
    final known = CardSchedule(interval: 60, reps: 6, due: now.add(const Duration(days: 40)), stability: 60, difficulty: 3, lastReview: now.subtract(const Duration(days: 20)));
    final cards = [for (var i = 0; i < 10; i++) card('w$i', s: weak), for (var i = 0; i < 10; i++) card('k$i', s: known)];
    var weakCount = 0;
    for (var seed = 0; seed < 50; seed++) {
      final q = pickQuestions(cards, 8, now: now, seed: seed);
      expect(q.map((c) => c.id).toSet(), hasLength(8));
      weakCount += q.where((c) => c.id.startsWith('w')).length;
    }
    expect(weakCount / 400, greaterThan(0.7), reason: 'weak cards weigh 4.5 against 1');
    expect(pickQuestions(cards, 5, now: now, seed: 3).map((c) => c.id), pickQuestions(cards, 5, now: now, seed: 3).map((c) => c.id));
    expect(pickQuestions(cards.take(3).toList(), 8, now: now), hasLength(3));
  });
}
