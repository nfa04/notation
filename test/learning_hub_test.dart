import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notes/review/course.dart';
import 'package:notes/review/mock_exam.dart';
import 'package:notes/review/quiz_import.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/screens/learning_hub.dart';
import 'package:notes/screens/review_export.dart' show ankiSourcePrefix;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository notes;
  late CardRepository cards;
  late TaskRepository tasks;
  late SettingsRepository settings;
  final now = DateTime(2026, 6, 1, 8);
  const quizText = 'Q: What makes ATP in a cell?\nA) The mitochondrion\nB) The nucleus\nC) The ribosome\nD) The membrane\nAnswer: A\nWhy: it does.';

  Future<void> data(WidgetTester tester, Future<void> Function() fill) => tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        for (final t in ['settings', 'tasks', 'review_cards', 'review_log', 'notes', 'folders', 'note_ai']) {
          await db.delete(t);
        }
        notes = NoteRepository(db);
        settings = SettingsRepository(db);
        cards = CardRepository(db, settings: settings);
        tasks = TaskRepository(db);
        await fill();
      });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> openTab(WidgetTester tester, String name) async {
    await tester.ensureVisible(find.byKey(ValueKey('hub-tab-$name')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('hub-tab-$name')));
    await settle(tester);
  }

  void size(WidgetTester tester, double width, [double height = 800]) {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  for (final width in [320.0, 400.0]) {
    testWidgets('every tab fits and scrolls at $width px, with no courses and no AI', (tester) async {
      size(tester, width, 640);
      late StudyPlanner planner;
      late String lecture;
      final courses = <CourseRepository>[];
      await data(tester, () async {
        planner = StudyPlanner(settings, cards, tasks, now: () => now);
        await planner.load();
        courses.add(CourseRepository(settings));
        lecture = await notes.createNote(title: 'A lecture with a title that is far too long for a narrow phone screen');
        await cards.addAll(lecture, const [Flashcard('Q1', 'A1')], now: now);
        await notes.ai.put(NoteAiRow(noteId: lecture, kind: 'quiz', content: quizText, createdAt: now));
      });
      final graphs = GraphService(notes);
      final opened = <int>[];
      var made = 0;
      await tester.pumpWidget(MaterialApp(
          home: LearningHub(repository: notes, cards: cards, planner: planner, courses: courses.single, graphs: graphs, exams: MockExamRepository(settings), onOpenGraph: opened.add, onNewGraph: () => made++, clock: () => now)));
      await settle(tester);
      expect(find.byKey(const ValueKey('hub-course-filter')), findsNothing, reason: 'no courses: no filter');
      expect(find.byKey(const ValueKey('hub-new-course')), findsOneWidget);
      for (final tab in ['today', 'cards', 'quizzes', 'exams', 'maps']) {
        await openTab(tester, tab);
        expect(tester.takeException(), isNull, reason: tab);
      }
      expect(find.byKey(const ValueKey('hub-no-maps')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('hub-new-maps')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('hub-new-blank-map')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('hub-new-map')));
      await tester.pumpAndSettle();
      expect(made, 1);

      await openTab(tester, 'quizzes');
      await tester.tap(find.byKey(ValueKey('hub-saved-${noteQuizId(lecture, quizText)}')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('quiz-start')));
      await settle(tester);
      expect(find.byKey(const ValueKey('quiz-choice-0')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a course narrows every tab to what is in its folder', (tester) async {
    size(tester, 400, 900);
    late StudyPlanner planner;
    late CourseRepository courses;
    late String folder, sub, inside, outside;
    await data(tester, () async {
      planner = StudyPlanner(settings, cards, tasks, now: () => now);
      await planner.load();
      courses = CourseRepository(settings);
      folder = await notes.createFolder('Biology');
      sub = await notes.createFolder('Cells', parentId: folder);
      inside = await notes.createNote(title: 'Mitochondria', folderId: sub);
      outside = await notes.createNote(title: 'Poetry');
      await cards.addAll(inside, const [Flashcard('Q1', 'A1')], now: now);
      await cards.addAll(outside, const [Flashcard('Q2', 'A2'), Flashcard('Q3', 'A3')], now: now);
      await cards.addAll(CardRepository.graphSource, const [Flashcard('Q4', 'A4')], now: now);
      await notes.ai.put(NoteAiRow(noteId: inside, kind: 'quiz', content: quizText, createdAt: now));
      await notes.ai.put(NoteAiRow(noteId: outside, kind: 'quiz', content: quizText, createdAt: now));
      await courses.save(Course(folderId: folder));
    });
    await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, planner: planner, courses: courses, clock: () => now)));
    await settle(tester);
    expect(find.text('4 cards to review'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('hub-course-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('hub-filter-$folder')));
    await settle(tester);
    expect(find.text('1 card to review'), findsOneWidget);
    await openTab(tester, 'cards');
    expect(find.byKey(ValueKey('deck-$inside')), findsOneWidget);
    expect(find.byKey(ValueKey('deck-$outside')), findsNothing);
    expect(find.byKey(const ValueKey('deck-${CardRepository.graphSource}')), findsNothing, reason: 'unassigned: only under All');
    await openTab(tester, 'quizzes');
    expect(find.byKey(ValueKey('hub-saved-${noteQuizId(inside, quizText)}')), findsOneWidget);
    expect(find.byKey(ValueKey('hub-saved-${noteQuizId(outside, quizText)}')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('hub-course-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hub-filter-all')));
    await settle(tester);
    expect(find.byKey(ValueKey('hub-saved-${noteQuizId(outside, quizText)}')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('hub-search-quizzes')), 'mito');
    await tester.pump();
    expect(find.byKey(ValueKey('hub-saved-${noteQuizId(inside, quizText)}')), findsOneWidget);
    expect(find.byKey(ValueKey('hub-saved-${noteQuizId(outside, quizText)}')), findsNothing);
  });

  testWidgets('a course is made from the hub with a new folder, and one without its folder is only removed by hand', (tester) async {
    size(tester, 400, 900);
    late CourseRepository courses;
    await data(tester, () async {
      courses = CourseRepository(settings);
      await courses.save(const Course(folderId: 'not-here-yet'));
    });
    await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, courses: courses, clock: () => now)));
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('hub-course-filter')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hub-filter-not-here-yet')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('hub-filter-new')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('pick-folder-new')));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('course-folder-name')), 'Chemistry');
    await tester.tap(find.byKey(const ValueKey('course-folder-create')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('course-save')));
    await settle(tester);
    expect(courses.courses.length, 2);

    await tester.tap(find.byKey(const ValueKey('hub-course-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hub-filter-manage')));
    await settle(tester);
    expect(find.text('Chemistry'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hub-course-remove-not-here-yet')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('course-remove-confirm')));
    await settle(tester);
    expect(courses.courses.keys, isNot(contains('not-here-yet')));
  });

  group('the learning hub', () {
    testWidgets('lists the cards by where they came from, with what is due, and reviews one source', (tester) async {
      tester.view.physicalSize = const Size(1000, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await data(tester, () async {
        final lecture = await notes.createNote(title: 'Lecture 3');
        await cards.addAll(lecture, const [Flashcard('Q1', 'A1'), Flashcard('Q2', 'A2')], now: now);
        await cards.addAll('${ankiSourcePrefix}Verbs', const [Flashcard('ser', 'to be')], now: now.add(const Duration(days: 3)));
        await cards.addAll(CardRepository.graphSource, const [Flashcard('ATP?', 'Energy')], now: now);
      });
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, clock: () => now)));
      await settle(tester);

      expect(find.text('3 cards to review'), findsOneWidget, reason: 'today: every card that is due');
      expect(find.text('Lecture 3'), findsNothing, reason: 'the decks are in their own tab');
      expect(find.byKey(const ValueKey('hub-tab-exams')), findsNothing, reason: 'no calendar, no plans');
      expect(find.byKey(const ValueKey('hub-tab-maps')), findsNothing, reason: 'no graph');
      expect(find.byKey(const ValueKey('hub-course-filter')), findsNothing);
      await openTab(tester, 'cards');
      expect(find.text('Lecture 3'), findsOneWidget);
      expect(find.text('Anki: Verbs'), findsOneWidget);
      expect(find.text('Facts of the graph (older cards)'), findsOneWidget);
      expect(find.text('2 cards · 2 due'), findsOneWidget);
      expect(find.text('1 card · none due'), findsOneWidget, reason: 'the Anki card is due in three days');

      final lecture = (await tester.runAsync(() => notes.listNotes()))!.single.id;
      await tester.tap(find.byKey(ValueKey('deck-$lecture')));
      await settle(tester);
      expect(find.text('2 left'), findsOneWidget, reason: 'only the cards of that note');
    });

    testWidgets('a deck can be deleted from its menu, and a card while it is reviewed', (tester) async {
      tester.view.physicalSize = const Size(1000, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late String lecture;
      await data(tester, () async {
        lecture = await notes.createNote(title: 'Lecture 3');
        await cards.addAll(lecture, const [Flashcard('Q1', 'A1'), Flashcard('Q2', 'A2')], now: now);
        await cards.addAll('${ankiSourcePrefix}Verbs', const [Flashcard('ser', 'to be'), Flashcard('estar', 'to be (now)')], now: now);
      });
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, clock: () => now)));
      await settle(tester);
      await openTab(tester, 'cards');

      await tester.tap(find.byKey(ValueKey('deck-menu-$lecture')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('deck-delete-$lecture')));
      await tester.pumpAndSettle();
      expect(find.text('Delete the 2 cards of "Lecture 3"?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('deck-delete-confirm')));
      await settle(tester);
      expect(await tester.runAsync(() => cards.count(source: lecture)), 0);
      expect(find.text('Lecture 3'), findsNothing);
      expect((await tester.runAsync(() => notes.listNotes()))!.length, 1, reason: 'the note stays');

      await tester.tap(find.byKey(const ValueKey('deck-${ankiSourcePrefix}Verbs')));
      await settle(tester);
      expect(find.text('2 left'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('review-delete-card')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('review-delete-confirm')));
      await settle(tester);
      expect(find.text('1 left'), findsOneWidget);
      expect(await tester.runAsync(() => cards.count(source: '${ankiSourcePrefix}Verbs')), 1);
    });

    testWidgets('how often cards come back is set with a slider and kept', (tester) async {
      tester.view.physicalSize = const Size(1000, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await data(tester, () async {});
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, clock: () => now)));
      await settle(tester);
      await openTab(tester, 'cards');
      await tester.tap(find.byKey(const ValueKey('hub-retention')));
      await settle(tester);
      expect(find.text('Remembered: 90 %'), findsOneWidget);
      expect(find.text('The usual choice (90 %).'), findsOneWidget);
      // the far right end of the slider: the most there is
      final slider = tester.getRect(find.byKey(const ValueKey('retention-slider')));
      await tester.tapAt(Offset(slider.right - 2, slider.center.dy));
      await tester.pump();
      expect(find.text('Remembered: 97 %'), findsOneWidget);
      expect(find.textContaining('Many reviews'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('retention-save')));
      await settle(tester);
      expect(await tester.runAsync(() => settings.get(CardRepository.retentionKey)), '0.97');
      expect(cards.fsrs.retention, 0.97);
    });

    testWidgets('with no cards it says how to get some, and with a planner it offers a plan', (tester) async {
      tester.view.physicalSize = const Size(1000, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late StudyPlanner planner;
      await data(tester, () async {
        planner = StudyPlanner(settings, cards, tasks, now: () => now);
        await planner.load();
      });
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, planner: planner, clock: () => now)));
      await settle(tester);
      expect(find.byKey(const ValueKey('hub-nothing-due')), findsOneWidget);
      expect(find.byKey(const ValueKey('study-plans-empty')), findsNothing, reason: 'today is shown first');
      await openTab(tester, 'cards');
      expect(find.byKey(const ValueKey('hub-no-cards')), findsOneWidget);
      await openTab(tester, 'exams');
      expect(find.byKey(const ValueKey('hub-no-cards')), findsNothing);
      expect(find.byKey(const ValueKey('study-plans-empty')), findsOneWidget);
      expect(find.byKey(const ValueKey('new-study-plan')), findsOneWidget);
    });
  });

  group('the "Learn today" row', () {
    testWidgets('is not there when nothing is due, and counts the cards and opens the hub when some are', (tester) async {
      await data(tester, () async {});
      var opened = 0;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: LearnTodayRow(cards: cards, repository: notes, onOpenHub: () => opened++, clock: () => now))));
      await settle(tester);
      expect(find.byKey(const ValueKey('learn-today')), findsNothing);

      await tester.runAsync(() => cards.addAll('n1', const [Flashcard('Q', 'A'), Flashcard('Q2', 'A2')], now: now));
      await settle(tester);
      expect(find.text('Learn today'), findsOneWidget);
      expect(find.text('2 cards to review'), findsOneWidget);
      expect(find.byKey(const ValueKey('learn-today-review')), findsOneWidget, reason: 'no session today: the button reviews the cards');
      await tester.tap(find.text('Learn today'));
      expect(opened, 1);
    });
  });
}
