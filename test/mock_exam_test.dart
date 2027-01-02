import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/review/mock_exam.dart';

import 'support/temp_dir.dart';

/// Fails to write as often as [failures] says.
class _Flaky extends MockExamRepository {
  int failures = 0;
  _Flaky(super.settings);

  @override
  Future<void> save(MockExam e, {MockExam? since}) async {
    if (failures > 0) {
      failures--;
      throw const FileSystemException('the disk is full');
    }
    await super.save(e, since: since);
  }
}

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

  test('what a failed save did not keep is written by the next one, also of saves that overlap', () async {
    AppDatabase.initFfi();
    final dir = await Directory.systemTemp.createTemp('exam_saves_');
    final db = await AppDatabase.open(path: '${dir.path}/n.db');
    addTearDown(() async {
      await db.close();
      await deleteTree(dir);
    });
    final exams = _Flaky(SettingsRepository(db));
    const exam = MockExam(id: 'e', title: 'T', minutes: 30, cardIds: ['c0', 'c1', 'c2']);
    await exams.save(exam);
    final saves = MockExamSaves(exams, exam);

    final first = exam.copyWith(answers: {'c0': 'one'});
    exams.failures = 1;
    final failed = expectLater(saves.save(first), throwsA(isA<FileSystemException>()));
    // asked for before the first is done
    final second = first.copyWith(answers: {...first.answers, 'c1': 'two'});
    await Future.wait([failed, saves.save(second)]);
    expect((await exams.load('e'))!.answers, {'c0': 'one', 'c1': 'two'});

    exams.failures = 1;
    final third = second.copyWith(answers: {...second.answers, 'c2': 'three'});
    await expectLater(saves.save(third), throwsA(isA<FileSystemException>()));
    await saves.save(third);
    expect((await exams.load('e'))!.answers, {'c0': 'one', 'c1': 'two', 'c2': 'three'});
  });
}
