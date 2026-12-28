import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/review/course.dart';
import 'package:notes/review/course_outline.dart';
import 'package:notes/review/deadlines.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/review/timetable.dart';
import 'package:notes/screens/course_header.dart';
import 'package:notes/screens/course_outline_screen.dart';
import 'package:notes/screens/course_plan_actions.dart';
import 'package:notes/screens/deadline_sheet.dart';

import 'fake_study_calendar.dart';
import 'support/fake_model.dart';
import 'support/temp_dir.dart';

/// From the pasted text of an outline to the course, its timetable and its study plan.
void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late CardRepository cards;
  late CourseRepository courses;
  late TimetableRepository timetable;
  late StudyPlanner planner;
  late CourseOutlineHost host;
  late String folder, noteId;
  final now = DateTime.now();
  final examDay = DateTime(now.year, now.month, now.day + 30);
  final later = DateTime(examDay.year, examDay.month, examDay.day + 7);
  String iso(DateTime d) => d.toIso8601String().substring(0, 10);
  String outline(DateTime midterm) => 'Lectures: Tue 10:15-12:00, room B1\nMidterm (30 %): ${iso(midterm)}\nFinal exam (70 %)';

  const failed = 'The model could not read it, so it was read without AI.';

  Future<void> real(WidgetTester tester, [int times = 6]) async {
    for (var i = 0; i < times; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> until(WidgetTester tester, Finder f) async {
    for (var i = 0; i < 100 && f.evaluate().isEmpty; i++) {
      await real(tester, 1);
    }
    expect(f, findsWidgets, reason: 'waited too long');
    await real(tester, 2);
  }

  Future<void> press(WidgetTester tester, String key) async {
    final f = find.byKey(ValueKey(key));
    await until(tester, f);
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pump();
    await real(tester);
  }

  Future<void> open(WidgetTester tester, {FakeModel? model}) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('outline_');
      addTearDown(() => deleteTree(dir));
      final db = await AppDatabase.open(path: '${dir.path}/n.db');
      repo = NoteRepository(db);
      cards = CardRepository(db);
      courses = CourseRepository(repo.settings);
      timetable = TimetableRepository(repo.settings);
      folder = await repo.createFolder('Algebra');
      noteId = await repo.createNote(title: 'Lecture 1', folderId: folder);
      await cards.addAll(noteId, const [Flashcard('Q1', 'A1')]);
      planner = StudyPlanner(repo.settings, cards, TaskRepository(db),
          calendar: FakeStudyCalendar(), readNote: (id) async => NoteShape(noteId: id, title: 'Lecture 1', pdfPages: 20, pdfOutline: const [(title: 'Vectors', level: 1, page: 0)]));
      await planner.load();
    });
    host = CourseOutlineHost(repository: repo, timetable: timetable, ai: model == null ? null : AiService(providers: [model]), planning: CoursePlanning(planner: planner, courses: courses, repository: repo, cards: cards));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
              key: const ValueKey('open'), onPressed: () => showCourseDialog(context, courses, courses.of(folder) ?? Course(folderId: folder), outline: host), child: const Text('open')),
        ),
      ),
    ));
  }

  Future<void> paste(WidgetTester tester, String text) async {
    await press(tester, 'open');
    await press(tester, 'course-outline');
    await press(tester, 'outline-from-paste');
    await tester.enterText(find.byKey(const ValueKey('outline-paste-field')), text);
    await press(tester, 'outline-read');
    await until(tester, find.byKey(const ValueKey('outline-review')));
  }

  testWidgets('Cancel saves nothing', (tester) async {
    await open(tester);
    await paste(tester, outline(examDay));
    await press(tester, 'outline-cancel');
    expect(find.byKey(const ValueKey('course-save')), findsOneWidget);
    expect(courses.of(folder), isNull);
    await tester.runAsync(timetable.load);
    expect(timetable.of(folder), isNull);
  });

  testWidgets('outline, exam, plan, and a corrected outline asks about the plan', (tester) async {
    await open(tester);
    await paste(tester, outline(examDay));
    await press(tester, 'outline-save');
    await until(tester, find.byKey(const ValueKey('outline-plan')));
    expect([for (final p in courses.of(folder)!.parts) p.name], ['Midterm', 'Final exam']);
    expect(timetable.of(folder)!.slots, hasLength(1));
    final id = courses.of(folder)!.parts.first.id;

    await press(tester, 'outline-plan');
    await until(tester, find.byKey(ValueKey('study-note-open-$noteId')));
    await press(tester, 'study-see');
    await press(tester, 'study-approve');
    for (var i = 0; i < 100 && courses.links.isEmpty; i++) {
      await real(tester, 1);
    }
    await tester.pumpAndSettle();
    final plan = planner.plans.single;
    expect(courses.links[plan.id]!.part, id);

    await paste(tester, outline(later));
    await press(tester, 'outline-save');
    final course = courses.of(folder)!;
    expect(course.parts, hasLength(2));
    expect((course.parts.first.id, course.parts.first.due), (id, later));
    expect(timetable.of(folder)!.slots, hasLength(1));
    expect(find.byKey(const ValueKey('outline-plan')), findsNothing);

    showDeadlineSheet(tester.element(find.byKey(const ValueKey('open'))), deadline: Deadline(course, course.parts.first), courseName: 'Algebra', planning: host.planning);
    await until(tester, find.byKey(const ValueKey('deadline-moved')));
  });

  testWidgets('a model that answers well is what the table shows', (tester) async {
    final model = FakeModel('PART | Midterm | exam | 30 | ${iso(examDay)} | Midterm (30 %): ${iso(examDay)}');
    await open(tester, model: model);
    await paste(tester, outline(examDay));
    expect(model.prompts, hasLength(1));
    expect(find.byKey(const ValueKey('outline-part-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('outline-part-1')), findsNothing); // (the rules would have found two)
    expect(find.text(failed), findsNothing);
  });

  testWidgets('an answer with nothing to keep falls back to the rules and says so', (tester) async {
    final model = FakeModel('PART | Free Pass | exam | 100 | | a line that is not there');
    await open(tester, model: model);
    await paste(tester, outline(examDay));
    expect(model.prompts, hasLength(1));
    expect(find.byKey(const ValueKey('outline-part-1')), findsOneWidget);
    expect(find.text(failed), findsOneWidget);
  });

  for (final width in [400.0, 320.0]) {
    testWidgets('the table fits ${width.round()} pixels with large text', (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final reading = readOutline([
        'Autumn 2026\nLecturer: Dr. Ada Quill\nCredits: 6 ECTS\nLectures: Tue and Thu 10:15-12:00, Room HG E 7\nProblem sheets | 10 % | every Monday\nMidterm examination of the first half | 30 % | 12 November\nFinal exam | 90 %'
      ], today: DateTime(2026, 9, 1));
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.5)), child: child!),
        home: CourseOutlineReview(course: Course(folderId: 'f'), reading: reading),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(find.byKey(const ValueKey('outline-weights')), 200, scrollable: find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first);
      expect(tester.takeException(), isNull);
    });
  }
}
