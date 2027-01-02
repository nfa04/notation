import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/review/study_practice.dart';
import 'package:notes/review/study_schedule.dart';
import 'package:notes/graph/study.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  test('a big deck is learnt in pieces: only so many new cards a day, the cards already seen are all due', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    await db.delete('review_cards');
    await db.delete('review_log');
    await db.delete('settings');
    final cards = CardRepository(db, settings: SettingsRepository(db));
    final day = DateTime(2026, 3, 1, 9);
    await cards.addAll('big', [for (var i = 0; i < 80; i++) Flashcard('q$i?', 'a$i')], now: day);
    await cards.addAll('small', [for (var i = 0; i < 3; i++) Flashcard('s$i?', 'b$i')], now: day);

    expect(await cards.newPerDay(), CardRepository.defaultNewPerDay);
    final first = await cards.due(now: day, source: 'big');
    expect(first.length, 20);
    expect(first.first.card.front, 'q0?', reason: 'in the order they were made');
    expect(await cards.dueCount(now: day, source: 'big'), 20);
    expect(await cards.dueCount(now: day), 23, reason: 'each deck has its own share');
    expect(await cards.newWaiting(now: day, source: 'big'), 60);
    expect((await cards.due(now: day, source: 'big', allNew: true)).length, 80);

    // ten answered today: ten more new ones today, not twenty
    for (final c in first.take(10)) {
      await cards.review(c, Recall.good, now: day.add(const Duration(minutes: 5)));
    }
    final later = day.add(const Duration(hours: 1));
    final rest = await cards.due(now: later, source: 'big');
    expect(rest.where((c) => c.schedule.reps == 0).length, 10);
    expect(await cards.dueCount(now: later, source: 'big'), rest.length);

    // the next day a new twenty
    final next = DateTime(2026, 3, 2, 9);
    expect((await cards.due(now: next, source: 'big')).where((c) => c.schedule.reps == 0).length, 20);

    // the setting, and a limit given by a study plan
    await cards.setNewPerDay(40);
    expect(await cards.newPerDay(), 40);
    expect((await cards.due(now: next, source: 'big')).where((c) => c.schedule.reps == 0).length, 40);
    expect((await cards.due(now: next, source: 'big', newLimit: 70)).where((c) => c.schedule.reps == 0).length, 70);
    await db.close();
  });

  test('a deck can be deleted, and a single card', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    await db.delete('review_cards');
    final cards = CardRepository(db);
    await cards.addAll('a', const [Flashcard('one?', '1'), Flashcard('two?', '2')]);
    await cards.addAll('b', const [Flashcard('three?', '3')]);
    await cards.removeSource('a');
    expect(await cards.count(source: 'a'), 0);
    final b = await cards.all(source: 'b');
    await cards.remove(b.single.id);
    expect(await cards.count(), 0);
    await db.close();
  });

  test('a quiz of many facts is cut in steps; each step quizzes its own facts', () {
    expect(quizSteps(2), 0);
    expect(quizSteps(3), 1);
    expect(quizSteps(5), 1);
    expect(quizSteps(12), 3);
    expect(quizSteps(80), quizStepsMax);
    final facts = [for (var i = 0; i < 12; i++) StudyFact('t', 'f$i')];
    final steps = [for (final (k, _, from, to) in practiceMinutes((mistakes: 0, quizzes: 3))) if (k == WorkKind.quiz) quizStep(facts, from, to)];
    expect(steps.length, 3);
    expect([for (final s in steps) ...s].map((f) => f.sentence), [for (final f in facts) f.sentence], reason: 'every fact once');
    expect(quizStep(facts, 0, 1), facts);
    expect(itemText(const SessionItem(WorkKind.quiz, unitId: 'u', from: 1 / 3, to: 2 / 3, minutes: 10), null), contains('(step 2 of 3)'));
  });
}
