import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/l10n/text.dart' as app;
import 'package:notes/review/course.dart';
import 'package:notes/review/grades.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/mastery_service.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/review/study_progress.dart';
import 'package:notes/review/study_schedule.dart';
import 'package:notes/screens/folder_view.dart';

import 'fake_study_calendar.dart';
import 'support/temp_dir.dart';

/// From a course's exam to its study plan and back.
void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late CardRepository cards;
  late TaskRepository tasks;
  late CourseRepository courses;
  late StudyPlanner planner;
  late MasteryRepository log;
  late MasteryService mastery;
  late String folder, noteId;
  final now = DateTime.now();
  final examDay = DateTime(now.year, now.month, now.day + 20);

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

  Future<void> open(WidgetTester tester, {Size size = const Size(1200, 1600), double textScale = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('course_plan_');
      addTearDown(() => deleteTree(dir));
      final db = await AppDatabase.open(path: '${dir.path}/n.db');
      repo = NoteRepository(db);
      cards = CardRepository(db);
      tasks = TaskRepository(db);
      courses = CourseRepository(repo.settings);
      log = MasteryRepository(db);
      mastery = MasteryService(cards: cards, log: log, delay: const Duration(milliseconds: 10));
      addTearDown(mastery.dispose);
      folder = await repo.createFolder('Algebra');
      noteId = await repo.createNote(title: 'Lecture 1', folderId: folder);
      await cards.addAll(noteId, const [Flashcard('Q1', 'A1'), Flashcard('Q2', 'A2')]);
      planner = StudyPlanner(repo.settings, cards, tasks,
          calendar: FakeStudyCalendar(),
          readNote: (id) async => NoteShape(noteId: id, title: 'Lecture 1', pdfPages: 20, pdfOutline: const [(title: 'Vectors', level: 1, page: 0), (title: 'Matrices', level: 1, page: 10)]));
      planner.mastery = mastery;
      await planner.load();
      await courses.save(Course(folderId: folder, parts: [Assessment(id: 'final', name: 'Final', weight: 60, due: examDay)]));
    });
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)), child: child!),
      home: FolderView(repository: repo, onOpenNote: (_) {}, courses: courses, cards: cards, planner: planner, mastery: mastery, openFolder: ValueNotifier(folder)),
    ));
    await real(tester);
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pump();
  }

  Future<void> approve(WidgetTester tester) async {
    await until(tester, find.byKey(ValueKey('study-note-open-$noteId')));
    await press(tester, find.byKey(const ValueKey('study-see')));
    await until(tester, find.byKey(const ValueKey('study-approve')));
    await press(tester, find.byKey(const ValueKey('study-approve')));
    await until(tester, find.byKey(const ValueKey('course-plan-open-final')));
    await tester.pumpAndSettle();
  }

  final make = find.byKey(const ValueKey('course-plan-make-final'));
  String readiness(WidgetTester tester) => tester.widget<app.Text>(find.byKey(const ValueKey('course-plan-readiness-final'))).data!;

  testWidgets('the header makes a plan with the name, day and notes filled in, links it when it is saved, and its readiness follows the evidence', (tester) async {
    await open(tester);
    await press(tester, make);
    await until(tester, find.byKey(ValueKey('study-note-open-$noteId')));
    expect(tester.widget<TextField>(find.byKey(const ValueKey('study-name'))).controller!.text, 'Algebra · Final');
    expect(find.textContaining(MaterialLocalizations.of(tester.element(find.byKey(const ValueKey('study-exam-day')))).formatMediumDate(examDay)), findsOneWidget);

    // left without saving: nothing is linked
    await tester.pageBack();
    await real(tester);
    await tester.pumpAndSettle();
    expect(courses.of(folder)!.plans, isEmpty);
    expect(courses.links, isEmpty);

    await press(tester, make);
    await approve(tester);
    final plan = planner.plans.single;
    expect(courses.of(folder)!.plans, [plan.id]);
    expect(courses.links[plan.id]!.part, 'final');
    expect(plan.exam, examDay);

    // the first session that learns something is done (the first days may hold only the due cards, which cover no part)
    final learning = plan.sessions.firstWhere((s) => s.session.items.any((i) => i.kind == WorkKind.learn));
    await tester.runAsync(() async {
      await tasks.setDone(learning.taskId!, true);
      await planner.refresh();
    });
    await real(tester);
    int percent() => int.parse(RegExp(r'\d+').firstMatch(readiness(tester))![0]!);
    final covered = percent();
    expect(covered, greaterThan(0));

    Future<int> answered(double score) async {
      await tester.runAsync(() async {
        for (var page = 0; page < 20; page++) {
          await log.add(MasteryEntry.now(noteId, score, page: page, kind: MasteryEntry.mock));
        }
        await mastery.refresh();
      });
      await real(tester);
      final progress = PlanProgress.of(planner.plans.single, DateTime.now(), index: mastery.index);
      expect(progress.recallAtExam, isNotNull);
      expect(percent(), (progress.readiness * 100).round());
      return percent();
    }

    // answers on the note tell how much of what was covered will still be there: well answered is readier than badly answered, and
    // neither is more than was covered
    final well = await answered(1);
    final badly = await answered(0);
    expect(well, lessThanOrEqualTo(covered));
    expect(well, greaterThan(badly));

    // the plan is deleted: no dead link
    await tester.runAsync(() => planner.remove(plan.id));
    await real(tester);
    expect(find.byKey(const ValueKey('course-plan-open-final')), findsNothing);
    expect(make, findsOneWidget);
  });

  testWidgets('a moved exam is asked about, and keeping the plan changes nothing', (tester) async {
    await open(tester);
    await press(tester, make);
    await approve(tester);
    final moved = DateTime(examDay.year, examDay.month, examDay.day + 7);
    await tester.runAsync(() => courses.save(courses.of(folder)!.copyWith(parts: [Assessment(id: 'final', name: 'Final', weight: 60, due: moved)])));
    await real(tester);
    expect(find.byKey(const ValueKey('course-plan-moved-final')), findsOneWidget);
    await press(tester, find.byKey(const ValueKey('course-plan-keep-final')));
    await real(tester);
    expect(find.byKey(const ValueKey('course-plan-moved-final')), findsNothing);
    expect(planner.plans.single.exam, examDay);
  });

  testWidgets('a plan made by hand for the same day is offered instead of a second one', (tester) async {
    await open(tester);
    await tester.runAsync(() async {
      final units = await planner.unitsOf(noteId);
      await planner.approve(await planner.propose(planner.draft(name: 'By hand', exam: examDay).copyWith(units: units)));
    });
    await real(tester);
    await press(tester, make);
    await until(tester, find.byKey(const ValueKey('plan-link')));
    await press(tester, find.byKey(const ValueKey('plan-link')));
    await until(tester, find.byKey(const ValueKey('course-plan-open-final')));
    expect(planner.plans, hasLength(1));
    expect(courses.of(folder)!.plans, [planner.plans.single.id]);
  });

  for (final width in [400.0, 320.0]) {
    testWidgets('the header with a plan and a moved exam fits ${width.round()} pixels with large text', (tester) async {
      await open(tester, size: Size(width, 800), textScale: 1.5);
      await tester.runAsync(() async {
        final units = await planner.unitsOf(noteId);
        final plan = await planner.approve(await planner.propose(planner.draft(name: 'By hand', exam: examDay).copyWith(units: units)));
        await courses.linkPlan(folder, 'final', plan.id, DateTime(examDay.year, examDay.month, examDay.day - 1));
        // (the part was due the day before when it was linked, and the plan is for yet another day than it is now)
        await courses.save(courses.of(folder)!.copyWith(parts: [Assessment(id: 'final', name: 'Final', weight: 60, due: DateTime(examDay.year, examDay.month, examDay.day + 3))]));
      });
      await real(tester);
      await until(tester, find.byKey(const ValueKey('course-plan-keep-final')));
      await tester.ensureVisible(find.byKey(const ValueKey('course-plan-keep-final')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
