import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/review/course.dart';
import 'package:notes/review/grades.dart';
import 'package:notes/review/mastery_service.dart';
import 'package:notes/review/mock_exam.dart';
import 'package:notes/screens/course_header.dart';
import 'package:notes/screens/folder_view.dart';
import 'package:notes/sync/caldav_remote.dart';
import 'support/temp_dir.dart';

/// The course screens on a phone (400 logical pixels across, and a narrower 320): nothing overflows or hides its buttons.
void main() {
  setUpAll(AppDatabase.initFfi);

  for (final width in [400.0, 320.0]) {
    testWidgets('the course dialog, a graded part and the course header fit ${width.round()} pixels', (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late NoteRepository repo;
      late CardRepository cards;
      late CourseRepository courses;
      late MasteryService mastery;
      late String folder;
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('course_phone_');
        addTearDown(() => deleteTree(dir));
        final db = await AppDatabase.open(path: '${dir.path}/n.db');
        repo = NoteRepository(db);
        cards = CardRepository(db);
        courses = CourseRepository(repo.settings);
        mastery = MasteryService(cards: cards);
        folder = await repo.createFolder('Introduction to Theoretical Computer Science and Formal Languages');
        final lecture = await repo.createNote(title: 'Lecture 1', folderId: folder);
        await cards.addAll(lecture, const [Flashcard('Q1', 'A1'), Flashcard('Q2', 'A2')]);
        await courses.save(Course(
          folderId: folder,
          term: 'Autumn semester 2026',
          credits: 6,
          teacher: 'Prof. Dr. Maximiliane Musterfrau-Schmidt',
          room: 'Main building, lecture hall 1.201',
          scale: GradeScale.german,
          target: 1.7,
          eventPattern: 'Theoretical Computer Science*',
          parts: [
            const Assessment(id: 'a', name: 'Midterm examination (written)', weight: 40, grade: 2.3),
            Assessment(id: 'b', name: 'Programming assignment with a very long name', kind: 'assignment', weight: 20, due: DateTime.now().add(const Duration(days: 9))),
            const Assessment(id: 'c', name: 'Final examination', weight: 40),
          ],
        ));
        await courses.load();
      });
      final lectureAt = DateTime.now().add(const Duration(days: 1));
      await tester.pumpWidget(MaterialApp(
        home: FolderView(
          repository: repo,
          onOpenNote: (_) {},
          courses: courses,
          cards: cards,
          mastery: mastery,
          exams: MockExamRepository(repo.settings),
          events: (from, to) async => [DayEvent(title: 'Theoretical Computer Science - Lecture', start: lectureAt, end: lectureAt.add(const Duration(hours: 2)), allDay: false, calendarName: 'Uni')],
          onAddTask: (title, due) async {},
        ),
      ));
      for (var i = 0; i < 3; i++) {
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      }
      await tester.pumpAndSettle();
      // (on a phone the folders are listed first: open the course)
      await tester.tap(find.textContaining('Introduction to Theoretical').first);
      await tester.pumpAndSettle();
      for (var i = 0; i < 3; i++) {
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      }
      await tester.pumpAndSettle();
      expect(find.byType(CourseHeader), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'the header');
      // (the header's buttons are on the screen)
      for (final key in ['course-review', 'course-mock-exam', 'course-recall']) {
        await tester.ensureVisible(find.byKey(ValueKey(key)));
        final r = tester.getRect(find.byKey(ValueKey(key)));
        expect(r.left >= 0 && r.right <= width, isTrue, reason: '$key is across the screen: $r');
      }

      await tester.ensureVisible(find.byKey(const ValueKey('course-details')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('course-details')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'the course dialog');
      final dialog = tester.getRect(find.byType(AlertDialog));
      expect(dialog.left >= 0 && dialog.right <= width, isTrue, reason: 'the dialog is across the screen: $dialog');
      for (final key in ['course-term', 'course-credits', 'course-scale', 'course-target', 'course-events', 'course-add-part', 'course-save']) {
        await tester.ensureVisible(find.byKey(ValueKey(key)));
        final r = tester.getRect(find.byKey(ValueKey(key)));
        expect(r.left >= 0 && r.right <= width, isTrue, reason: '$key is across the screen: $r');
      }

      await tester.ensureVisible(find.byKey(const ValueKey('course-add-part')));
      await tester.tap(find.byKey(const ValueKey('course-add-part')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'a graded part');
      for (final key in ['part-name', 'part-weight', 'part-points', 'part-max', 'part-save']) {
        await tester.ensureVisible(find.byKey(ValueKey(key)));
        final r = tester.getRect(find.byKey(ValueKey(key)));
        expect(r.left >= 0 && r.right <= width, isTrue, reason: '$key is across the screen: $r');
      }
      mastery.dispose();
    });
  }
}
