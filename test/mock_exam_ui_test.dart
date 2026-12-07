import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/review/course.dart';
import 'package:notes/review/grades.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/mock_exam.dart';
import 'package:notes/screens/mock_exam_screen.dart';
import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('an exam: questions with a clock, hand in, mark; the wrong ones come back, the result is kept with the course', (tester) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var now = DateTime(2026, 11, 26, 10);
    late CardRepository cards;
    late MockExamRepository exams;
    late CourseRepository courses;
    late NoteRepository repo;
    late MasteryRepository mastery;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('exam_');
      addTearDown(() => deleteTree(dir));
      final db = await AppDatabase.open(path: '${dir.path}/n.db');
      repo = NoteRepository(db);
      cards = CardRepository(db);
      mastery = MasteryRepository(db);
      exams = MockExamRepository(repo.settings);
      courses = CourseRepository(repo.settings);
      await cards.addAll('n1', const [Flashcard('Capital of France?', 'Paris'), Flashcard('2 + 2?', '4'), Flashcard('H2O?', 'Water')], now: now);
      await courses.save(const Course(folderId: 'f1', scale: GradeScale.swiss));
    });
    late List<String> ids;
    await tester.runAsync(() async => ids = [for (final c in await cards.all()) c.id]);
    final exam = MockExam(id: 'e1', courseId: 'f1', title: 'Practice exam: Maths', minutes: 30, cardIds: ids, startedAt: now);
    await tester.runAsync(() => exams.save(exam));
    await tester.pumpWidget(MaterialApp(home: MockExamScreen(exam: exam, cards: cards, exams: exams, courses: courses, mastery: mastery, clock: () => now)));
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    expect(find.text('30:00'), findsOneWidget);
    expect(find.byKey(const ValueKey('exam-solution')), findsNothing, reason: 'no answer while taking the exam');
    await tester.enterText(find.byKey(const ValueKey('exam-answer')), 'my first answer');
    await tester.tap(find.byKey(const ValueKey('exam-flag')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('exam-q-1')));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    expect(tester.widget<TextField>(find.byKey(const ValueKey('exam-answer'))).controller!.text, isEmpty);
    await tester.tap(find.byKey(const ValueKey('exam-hand-in')));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();

    expect(find.byKey(const ValueKey('exam-solution')), findsOneWidget);
    expect((await tester.runAsync(() => exams.load('e1')))!.finished, isTrue, reason: 'kept, so a restart does not lose it');
    // question 1 (the one shown after hand-in): right; the others: wrong and partly
    for (final key in ['exam-mark-right', 'exam-mark-wrong', 'exam-mark-partly']) {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();

    expect(find.text('50 %'), findsOneWidget);
    expect(find.text('That would be a 3.5 on your scale.'), findsOneWidget);
    expect(find.text('2 questions come back in your card reviews.'), findsOneWidget);
    final all = (await tester.runAsync(() => cards.all()))!;
    final reviewed = all.where((c) => c.schedule.lastReview != null).length;
    expect(reviewed, 2, reason: 'the wrong and the partly right card were answered again/hard; the right one is untouched');
    // each marked question is evidence at its card's place: right 1, wrong 0, partly 0.5 (the cards have no page: the note as a whole)
    final log = (await tester.runAsync(() => mastery.all()))!;
    expect({for (final e in log) (e.noteId, e.page, e.kind, e.ref)}, {('n1', null, MasteryEntry.mock, 'e1')});
    expect(log.map((e) => e.score).toList()..sort(), [0.0, 0.5, 1.0]);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    final course = courses.of('f1')!;
    expect(course.parts.single.counts, isFalse);
    expect(course.parts.single.grade, 3.5);
    expect(course.grades.average, isNull, reason: 'a practice exam does not count');
  });
}
