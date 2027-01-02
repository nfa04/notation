import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/app/app_services.dart';
import 'package:notes/block_editor/block_editor.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/extensions/extension_service.dart';
import 'package:notes/extensions/extension_store.dart';
import 'package:notes/review/course.dart';
import 'package:notes/review/grades.dart';
import 'package:notes/review/mock_exam.dart';
import 'package:notes/review/study_calendar.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/review/study_schedule.dart';
import 'package:notes/extensions/store_defaults.dart';
import 'package:notes/screens/calendar_view.dart';
import 'package:notes/screens/course_header.dart';
import 'package:notes/screens/dashboard_view.dart';
import 'package:notes/screens/extension_store.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/folder_view.dart';
import 'package:notes/screens/learning_hub.dart';
import 'package:notes/screens/main_shell.dart';
import 'package:notes/screens/mock_exam_screen.dart';
import 'package:notes/screens/review_view.dart';
import 'package:notes/screens/study_plan_detail.dart';
import 'package:notes/screens/study_plan_screen.dart';
import 'package:notes/screens/study_session_screen.dart';
import 'package:notes/screens/week_view.dart';
import 'package:notes/style/app_theme.dart';
import 'package:notes/style/style_service.dart';
import 'package:notes/sync/caldav_remote.dart';
import 'package:notes/sync/caldav_service.dart';
import 'package:notes/sync/device_calendar_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'extensions/extension_store_test.dart' show FakeStore, entryFor, manifestZip, png;
import 'fake_study_calendar.dart';
import 'support/temp_dir.dart';

/// Guards against a screen that never goes still: a repeating animation, a periodic timer or a setState loop that keeps asking for
/// frames while the person does nothing. That drains the battery, and the ink reader waits for 2.5 s of idle, which such a screen
/// never gives it (see the audit of 2026-11-24).
///
/// After a screen has loaded and had two seconds to settle, ten more seconds go by in steps of one second. After each step no frame
/// may be asked for, and over the whole window no widget may be built again.

/// What was built again in the window: a short path (the widget and its parents) -> how often.
final _rebuilt = <String, int>{};

/// The elements built again in the window, kept so that a screen can say which of them are allowed to be (a clock).
final _rebuiltElements = <({String type, List<String> above})>[];

String _typeName(Element e) => e.widget.runtimeType.toString();

void _record(Element e, bool builtOnce) {
  final above = <String>[];
  e.visitAncestorElements((a) {
    above.add(_typeName(a));
    return above.length < 12;
  });
  final path = [_typeName(e), ...above.take(4)].join(' < ');
  _rebuilt[path] = (_rebuilt[path] ?? 0) + 1;
  _rebuiltElements.add((type: _typeName(e), above: above));
}

/// Lets a screen sit still for [seconds] after [warmUp] and checks that it is still. [allowed] says that a rebuilt widget is one the
/// screen may build again (a clock that ticks once a second): it is given the widget's type and the types above it.
///
/// [atLeast]: how many builds the allowed widgets must have had (so that a test of a clock fails if the clock does not run at all).
Future<void> expectStill(WidgetTester tester, {int warmUp = 2, int seconds = 10, bool Function(String type, List<String> above)? allowed, int atLeast = 0, DateTime Function(Duration)? onSecond}) async {
  final frames = <int>[];
  for (var s = 0; s < warmUp; s++) {
    await tester.pump(const Duration(seconds: 1));
    onSecond?.call(Duration(seconds: s + 1));
  }
  _rebuilt.clear();
  _rebuiltElements.clear();
  debugOnRebuildDirtyWidget = _record;
  try {
    for (var s = 0; s < seconds; s++) {
      await tester.pump(const Duration(seconds: 1));
      onSecond?.call(Duration(seconds: warmUp + s + 1));
      if (tester.binding.hasScheduledFrame) frames.add(warmUp + s + 1);
    }
  } finally {
    debugOnRebuildDirtyWidget = null;
  }
  final unexpected = <String, int>{};
  var allowedCount = 0;
  for (final e in _rebuiltElements) {
    if (allowed != null && allowed(e.type, e.above)) {
      allowedCount++;
      continue;
    }
    final path = [e.type, ...e.above.take(4)].join(' < ');
    unexpected[path] = (unexpected[path] ?? 0) + 1;
  }
  expect(frames, isEmpty, reason: 'a frame was still asked for after second(s) $frames of doing nothing');
  expect(unexpected, isEmpty, reason: 'widgets were built again while nothing happened (path: widget < parents, count):\n${unexpected.entries.map((e) => '  ${e.value}x ${e.key}').join('\n')}');
  expect(allowedCount, greaterThanOrEqualTo(atLeast), reason: 'the clock should have ticked');
}

/// What package:http throws when the host does not resolve (the app does not depend on that package: this has its shape).
class _ClientException implements Exception {
  final String message;
  final Uri? uri;
  _ClientException(this.message, this.uri);
  @override
  String toString() => 'ClientException: $message, uri=$uri';
}

class _Ticking extends StatefulWidget {
  const _Ticking();
  @override
  State<_Ticking> createState() => _TickingState();
}

class _TickingState extends State<_Ticking> {
  Timer? _t;
  int n = 0;
  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) => setState(() => n++));
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text('$n', textDirection: TextDirection.ltr);
}

/// The message of the failure [run] ends in (and the test goes on).
Future<String> _failureOf(Future<void> Function() run) async {
  try {
    await run();
  } on TestFailure catch (e) {
    return '${e.message}';
  }
  fail('it did not fail');
}

void main() {
  setUpAll(AppDatabase.initFfi);
  tearDown(() => debugOnRebuildDirtyWidget = null);

  void size(WidgetTester tester, [Size s = const Size(1400, 1000)]) {
    tester.view.physicalSize = s;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> real(WidgetTester tester, [int times = 4, int ms = 80]) async {
    for (var i = 0; i < times; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await real(tester, 3, 30);
  }

  // The guard has to be able to fail: three screens that are not still, each in a different way.
  group('the guard itself', () {
    testWidgets('a repeating animation is caught', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Center(child: CircularProgressIndicator()))));
      final failure = await _failureOf(() => expectStill(tester));
      expect(failure, contains('a frame was still asked for'));
    });

    testWidgets('a periodic timer that sets state is caught, with the widget that was built again', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _Ticking()));
      final failure = await _failureOf(() => expectStill(tester));
      expect(failure, allOf(contains('_Ticking'), contains('Text')));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a clock that ticks is let through only where it is allowed', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _Ticking()));
      await expectStill(tester, allowed: (type, above) => true, atLeast: 5);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a still screen passes', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('still'))));
      await expectStill(tester);
    });
  });

  group('the dashboard and the shell', () {
    testWidgets('the dashboard with notes', (tester) async {
      size(tester);
      late NoteRepository repo;
      await tester.runAsync(() async {
        repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
        for (final n in await repo.listNotes()) {
          await repo.deleteNote(n.id);
        }
        for (var i = 0; i < 6; i++) {
          await repo.createNote(title: 'Note $i');
        }
      });
      await tester.pumpWidget(MaterialApp(home: DashboardView(repository: repo, onOpenNote: (_) {}, onJoinSession: () {})));
      await real(tester, 4);
      await tester.pumpAndSettle();
      await expectStill(tester);
      await leave(tester);
    });

    testWidgets('the shell (sidebar, tabs, dashboard)', (tester) async {
      size(tester);
      late NoteRepository notes;
      late TaskRepository tasks;
      late SettingsRepository settings;
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        notes = NoteRepository(db);
        tasks = TaskRepository(db);
        settings = SettingsRepository(db);
        await notes.createNote(title: 'Lecture 1', id: 'n1');
      });
      await tester.pumpWidget(MaterialApp(
        home: MainShellNavigation(services: AppServices(repository: notes, tasks: tasks, caldav: CalDavService(settings, tasks), device: DeviceCalendarService(settings), style: StyleService.inMemory(), appTheme: AppTheme.inMemory())),
      ));
      await real(tester, 5);
      await tester.pumpAndSettle();
      await expectStill(tester);
      await leave(tester);
    });
  });

  group('a note in the editor', () {
    Future<(NoteRepository, String)> makeNote(WidgetTester tester, {String? text}) async {
      late NoteRepository repo;
      late String id;
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        repo = NoteRepository(db);
        id = await repo.createNote(title: 'Idle');
        if (text != null) {
          final note = (await repo.loadNote(id))!;
          note.documentText = text;
          await repo.saveNote(note);
        }
      });
      return (repo, id);
    }

    testWidgets('a notebook note (handwriting page)', (tester) async {
      size(tester);
      final (repo, id) = await makeNote(tester);
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
      await settleEditor(tester);
      expect(find.byKey(const ValueKey('page-0')), findsOneWidget);
      await expectStill(tester);
      await closeEditor(tester);
    });

    testWidgets('a text document, caret not in it', (tester) async {
      size(tester);
      final (repo, id) = await makeNote(tester, text: '# Title\n\nsome **words** in a document\n\n- one\n- two');
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
      await settleEditor(tester);
      await tester.tap(find.text('Document'));
      await tester.pumpAndSettle();
      expect(find.byType(BlockEditor), findsOneWidget);
      await expectStill(tester);
      await closeEditor(tester);
    });

    testWidgets('a text document, caret in it', (tester) async {
      size(tester);
      final (repo, id) = await makeNote(tester, text: '# Title\n\nsome **words** in a document\n\n- one\n- two');
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
      await settleEditor(tester);
      await tester.tap(find.text('Document'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BlockEditor));
      await tester.pump();
      // the caret is in the text (the person tapped it)
      final c = tester.widget<BlockEditor>(find.byType(BlockEditor)).controller;
      expect(c.selection.isValid, isTrue);
      expect(tester.widget<BlockEditor>(find.byType(BlockEditor)).focusNode.hasFocus, isTrue, reason: 'the caret is in the text');
      await expectStill(tester);
      await closeEditor(tester);
    });
  });

  group('the calendar', () {
    testWidgets('month', (tester) async {
      size(tester);
      late TaskRepository repo;
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        await db.delete('tasks');
        repo = TaskRepository(db);
        await repo.createTask('Read chapter 3', dueDate: dayOf(DateTime.now()));
      });
      await tester.pumpWidget(MaterialApp(home: CalendarView(repository: repo)));
      await real(tester, 3, 100);
      await tester.pumpAndSettle();
      expect(find.text('Read chapter 3'), findsWidgets);
      await expectStill(tester);
      await leave(tester);
    });

    testWidgets('week (the calendar screen switched to Week)', (tester) async {
      size(tester);
      late TaskRepository repo;
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        await db.delete('tasks');
        repo = TaskRepository(db);
      });
      await tester.pumpWidget(MaterialApp(home: CalendarView(repository: repo)));
      await real(tester, 3, 100);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Week'));
      await tester.pumpAndSettle();
      expect(find.byType(WeekView), findsOneWidget);
      await expectStill(tester);
      await leave(tester);
    });

    testWidgets('the week view on its own, with events', (tester) async {
      size(tester, const Size(1000, 700));
      final monday = DateTime(2026, 11, 2);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 600,
            child: WeekView(
              weekStart: monday,
              selected: monday,
              today: DateTime(2026, 11, 4),
              events: [
                DayEvent(title: 'Lecture', start: DateTime(2026, 11, 3, 9), end: DateTime(2026, 11, 3, 11), allDay: false, calendarName: 'Uni', color: '#336699'),
                DayEvent(title: 'Trip', start: DateTime(2026, 11, 5), allDay: true, calendarName: 'Private'),
              ],
              tasks: [Task(id: 'd', title: 'Essay due', dueDate: DateTime(2026, 11, 4))],
              onSelectDay: (_) {},
              onToggleTask: (_, _) {},
              onEditTask: (_) {},
              style: StyleService.inMemory(),
              onStyleEvent: (_) {},
              onStyleTask: (_) {},
              onStyleDay: (_) {},
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await expectStill(tester);
      await leave(tester);
    });
  });

  group('learning', () {
    late NoteRepository notes;
    late CardRepository cards;
    late TaskRepository tasks;
    late SettingsRepository settings;
    final now = DateTime(2026, 6, 1, 8);

    Future<void> data(WidgetTester tester, [Future<void> Function()? fill]) => tester.runAsync(() async {
          final db = await AppDatabase.open(path: inMemoryDatabasePath);
          for (final t in ['settings', 'tasks', 'review_cards', 'review_log', 'notes']) {
            await db.delete(t);
          }
          notes = NoteRepository(db);
          settings = SettingsRepository(db);
          cards = CardRepository(db, settings: settings);
          tasks = TaskRepository(db);
          final n = await notes.createNote(title: 'Lecture 3');
          await cards.addAll(n, [for (var i = 0; i < 5; i++) Flashcard('Question $i?', 'Answer $i')], now: now);
          await fill?.call();
        });

    testWidgets('the flashcard review: the front, and after the flip', (tester) async {
      size(tester);
      await data(tester);
      await tester.pumpWidget(MaterialApp(home: ReviewScreen(cards: cards, clock: () => now)));
      await real(tester, 4);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('flashcard')), findsOneWidget);
      expect(find.byKey(const ValueKey('flashcard-back')), findsNothing);
      await expectStill(tester);

      await tester.tap(find.byKey(const ValueKey('flashcard')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('flashcard-back')), findsOneWidget);
      await expectStill(tester);
      await leave(tester);
    });

    testWidgets('the learning hub (cards, and with a planner the exams tab)', (tester) async {
      size(tester, const Size(1000, 1200));
      late StudyPlanner planner;
      await data(tester, () async {
        planner = StudyPlanner(settings, cards, tasks, now: () => now);
        await planner.load();
      });
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, planner: planner, clock: () => now)));
      await real(tester, 5);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('hub-tabs')), findsOneWidget);
      await expectStill(tester);
      await tester.tap(find.byKey(const ValueKey('hub-tab-exams')));
      await tester.pumpAndSettle();
      await expectStill(tester);
      await leave(tester);
    });

    testWidgets('a course page', (tester) async {
      size(tester, const Size(1300, 1000));
      late CourseRepository courses;
      late String folder;
      await data(tester, () async {
        courses = CourseRepository(settings);
        folder = await notes.createFolder('Linear Algebra');
        await notes.createNote(title: 'Lecture 1', folderId: folder);
        await courses.save(Course(folderId: folder, term: 'Autumn 2026', credits: 6, scale: GradeScale.swiss, target: 5, parts: const [Assessment(id: 'a', name: 'Midterm', weight: 40, grade: 5.5)]));
      });
      final lecture = DateTime.now().add(const Duration(days: 2));
      await tester.pumpWidget(MaterialApp(
        home: FolderView(
          repository: notes,
          onOpenNote: (_) {},
          courses: courses,
          cards: cards,
          events: (from, to) async => [DayEvent(title: 'Linear Algebra - Lecture', start: lecture, end: lecture.add(const Duration(hours: 2)), allDay: false, calendarName: 'Uni')],
          onAddTask: (title, due) async {},
        ),
      ));
      await real(tester, 4, 100);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Linear Algebra').first);
      await real(tester, 4, 100);
      await tester.pumpAndSettle();
      expect(find.byType(CourseHeader), findsOneWidget, reason: 'the course page shows its header');
      await expectStill(tester);
      await leave(tester);
    });

    group('study plans', () {
      late FakeStudyCalendar calendar;
      late StudyPlanner planner;
      late String noteId;
      late StudyPlanEntry plan;
      var clockNow = DateTime(2026, 6, 1, 8);

      Future<void> makePlan(WidgetTester tester) async {
        clockNow = DateTime(2026, 6, 1, 8);
        await data(tester, () async {
          calendar = FakeStudyCalendar();
          noteId = (await notes.listNotes()).first.id;
          planner = StudyPlanner(settings, cards, tasks,
              calendar: calendar,
              readNote: (id) async => NoteShape(noteId: id, title: 'Biology notes', pdfPages: 30, pdfOutline: const [(title: 'Cells', level: 1, page: 0), (title: 'Genetics', level: 1, page: 10), (title: 'Evolution', level: 1, page: 20)]),
              now: () => clockNow);
          await planner.load();
          final units = await planner.unitsOf(noteId);
          plan = await planner.approve(await planner.propose(planner.draft(name: 'Biology', exam: DateTime(2026, 6, 15)).copyWith(units: units, cardSources: () => {noteId}, target: const CalendarTarget.makeAt(CalendarPlace.phone))));
        });
      }

      testWidgets('the list of study plans, and a plan opened', (tester) async {
        size(tester, const Size(1000, 1400));
        await makePlan(tester);
        await tester.pumpWidget(MaterialApp(home: StudyPlanScreen(planner: planner, repository: notes, clock: () => clockNow, cards: cards, onOpenNoteAt: (_, _) {})));
        await real(tester, 3);
        await tester.pumpAndSettle();
        expect(find.byKey(ValueKey('study-plan-${plan.id}')), findsOneWidget);
        await expectStill(tester);
        await tester.tap(find.byKey(ValueKey('study-view-${plan.id}')));
        await real(tester, 3);
        await tester.pumpAndSettle();
        expect(find.byType(StudyPlanDetail), findsOneWidget);
        await expectStill(tester);
        await leave(tester);
        planner.dispose();
      });

      testWidgets('a study session: not started, and running (the clock may tick, nothing else)', (tester) async {
        size(tester, const Size(1000, 1400));
        await makePlan(tester);
        final s = planner.plans.single.sessions.firstWhere((s) => s.session.items.any((i) => i.kind == WorkKind.learn));
        clockNow = s.session.start.subtract(const Duration(hours: 2));
        await tester.pumpWidget(MaterialApp(home: StudySessionScreen(planner: planner, planId: plan.id, sessionKey: s.key, cards: cards, clock: () => clockNow)));
        await real(tester, 3);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('session-start')), findsOneWidget);
        await expectStill(tester);

        await tester.tap(find.byKey(const ValueKey('session-start')));
        for (var i = 0; i < 40 && planner.running == null; i++) {
          await real(tester, 1, 40);
        }
        expect(planner.running, isNotNull);
        await real(tester, 2);
        await expectStill(
          tester,
          onSecond: (_) => clockNow = clockNow.add(const Duration(seconds: 1)),
          allowed: (type, above) => type == 'ValueListenableBuilder<int>' || above.contains('ValueListenableBuilder<int>'),
          atLeast: 5,
        );
        await leave(tester);
        planner.dispose();
      });
    });

    testWidgets('a mock exam in progress (the clock may tick, nothing else)', (tester) async {
      size(tester, const Size(900, 1400));
      var now = DateTime(2026, 11, 26, 10);
      late MockExamRepository exams;
      late CourseRepository courses;
      late MockExam exam;
      await data(tester, () async {
        exams = MockExamRepository(notes.settings);
        courses = CourseRepository(notes.settings);
        await courses.save(const Course(folderId: 'f1', scale: GradeScale.swiss));
        exam = MockExam(id: 'e1', courseId: 'f1', title: 'Practice exam: Maths', minutes: 30, cardIds: [for (final c in await cards.all()) c.id], startedAt: now);
        await exams.save(exam);
      });
      await tester.pumpWidget(MaterialApp(home: MockExamScreen(exam: exam, cards: cards, exams: exams, courses: courses, clock: () => now)));
      await real(tester, 4);
      expect(find.byKey(const ValueKey('exam-clock')), findsOneWidget);
      await expectStill(
        tester,
        onSecond: (_) => now = now.add(const Duration(seconds: 1)),
        allowed: (type, above) => type == 'ValueListenableBuilder<Duration>' || above.contains('ValueListenableBuilder<Duration>'),
        atLeast: 5,
      );
      await leave(tester);
    });
  });

  group('the extension store page', () {
    late Directory dir;
    late Map<String, String> saved;
    ExtensionService service() => ExtensionService((k) async => saved[k], (k, v) async => saved[k] = v, directory: () async => Directory('${dir.path}/ext'));

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('idle_store');
      saved = {};
    });
    tearDown(() => deleteTree(dir));

    Future<void> open(WidgetTester tester, ExtensionStoreClient client) async {
      size(tester, const Size(1000, 2000));
      await tester.pumpWidget(MaterialApp(home: ExtensionStorePage(service: service(), client: client)));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    testWidgets('a store with extensions', (tester) async {
      final store = (await tester.runAsync(FakeStore.make))!;
      await tester.runAsync(() => store.publish(sequence: 1, entries: [for (final id in ['alpha', 'beta']) entryFor(id, manifestZip(id))]));
      store.files['/v1/extensions/alpha/logo.png'] = png;
      store.files['/v1/extensions/beta/logo.png'] = png;
      await open(tester, store.client());
      expect(find.byKey(const ValueKey('store-entry-alpha')), findsOneWidget);
      await expectStill(tester);
      await leave(tester);
    });

    // The built-in address (https://store.notation.noelaeby.me) does not resolve yet. Whatever the network layer throws for that, the
    // page says so in plain words, and offers to try again; it does not spin for ever or show the exception.
    for (final (name, error) in <(String, Object)>[
      ('a DNS failure (SocketException)', const SocketException("Failed host lookup: 'store.notation.noelaeby.me'", osError: OSError('Name or service not known', -2))),
      ('a DNS failure as the http layer reports it (a ClientException)', _ClientException("Failed host lookup: 'store.notation.noelaeby.me'", Uri.parse(builtInExtensionStore))),
      ('a DNS failure inside a DioException', DioException.connectionError(requestOptions: RequestOptions(path: builtInExtensionStore), reason: 'Failed host lookup', error: const SocketException("Failed host lookup: 'store.notation.noelaeby.me'"))),
      ('a time out', TimeoutException('no answer')),
    ]) {
      testWidgets('the store cannot be reached: $name', (tester) async {
        var asked = 0;
        Future<Uint8List> fetch(Uri url, int max) async {
          asked++;
          throw error;
        }

        await open(tester, ExtensionStoreClient(base: Uri.parse(builtInExtensionStore), fetch: fetch, publicKeys: extensionStorePublicKeys, memory: MemoryStoreMemory()));
        expect(asked, 1);
        expect(find.byType(CircularProgressIndicator), findsNothing, reason: 'not an endless spinner');
        expect(find.text('The store could not be reached.'), findsOneWidget, reason: 'a plain message');
        expect(find.textContaining('Exception'), findsNothing);
        expect(find.textContaining('SocketException'), findsNothing);
        expect(find.textContaining('lookup'), findsNothing);
        expect(find.textContaining('#0'), findsNothing, reason: 'no stack trace');
        expect(find.byKey(const ValueKey('store-retry')), findsOneWidget);
        await expectStill(tester);

        // trying again asks again, and a second failure shows the same message
        await tester.tap(find.byKey(const ValueKey('store-retry')));
        for (var i = 0; i < 5; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(asked, 2);
        expect(find.byKey(const ValueKey('store-retry')), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        await leave(tester);
      });
    }
  });
}
