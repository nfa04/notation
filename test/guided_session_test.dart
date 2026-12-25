import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/graph/study.dart';
import 'package:notes/l10n/language.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/routine.dart';
import 'package:notes/review/session_flow.dart';
import 'package:notes/review/study_generate.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/review/study_practice.dart';
import 'package:notes/review/study_schedule.dart';
import 'package:notes/screens/guided_session.dart';
import 'package:notes/screens/note_pages.dart';
import 'package:notes/screens/review_view.dart';
import 'package:notes/screens/study_session_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _document = '# Cells\nA cell is the unit of life and has a membrane around it.\n\n# Genetics\nGenes are made of DNA and are passed on to children.\n\n# Evolution\nSpecies change over many generations by selection.\n';

void main() {
  setUpAll(AppDatabase.initFfi);
  tearDown(() => AppLanguage.instance = AppLanguage.inMemory());

  late NoteRepository notes;
  late CardRepository cards;
  late StudyPlanner planner;
  late String noteId;
  late StudyPlanEntry plan;
  late BookedSession session;
  var now = DateTime(2026, 6, 1, 8);
  final opened = <(String, int?)>[];
  final facts = _Facts();

  Future<void> real(WidgetTester tester, [int times = 6]) async {
    for (var i = 0; i < times; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await real(tester, 1);
    }
    expect(done(), isTrue, reason: 'waited too long');
    await real(tester, 2);
  }

  Finder key(String k) => find.byKey(ValueKey(k));
  bool has(String k) => key(k).evaluate().isNotEmpty;

  /// The note, a plan with a session that learns something, and a screen with a button that opens it.
  Future<void> setUpSession(WidgetTester tester, {Size size = const Size(900, 1000), bool pages = false}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    now = DateTime(2026, 6, 1, 8);
    opened.clear();
    facts.asked.clear();
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      for (final t in ['settings', 'tasks', 'review_cards', 'notes', 'learning_items']) {
        await db.delete(t);
      }
      notes = NoteRepository(db);
      cards = CardRepository(db);
      noteId = await notes.createNote(title: 'Biology notes');
      await notes.saveNote(NoteData(id: noteId, title: 'Biology notes', documentText: pages ? '' : _document));
      await cards.addAll(noteId, [for (var i = 0; i < 4; i++) Flashcard('Question $i?', 'Answer $i')], now: now);
      planner = StudyPlanner(SettingsRepository(db), cards, TaskRepository(db),
          readNote: (id) async => NoteShape(noteId: id, title: 'Biology notes', documentText: pages ? '' : _document, notebookPages: pages ? 6 : 0), now: () => now)
        ..noteRepository = notes
        ..facts = facts;
      await planner.load();
      final units = await planner.unitsOf(noteId);
      final draft = planner.draft(name: 'Biology', exam: DateTime(2026, 6, 12)).copyWith(
          units: units, cardSources: () => {noteId}, material: {for (final u in units) u.id: UnitMaterial(points: ['The point of ${u.title}.'], cards: 2)});
      plan = await planner.approve(await planner.propose(draft));
      session = plan.sessions.firstWhere((s) => s.session.items.any((i) => i.kind == WorkKind.learn));
      now = session.session.start;
    });
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => openStudySession(context, planner, plan.id, session.key, cards: cards, onOpenNoteAt: (id, page) => opened.add((id, page)), clock: () => now),
            child: const Text('go'),
          ),
        ),
      ),
    ));
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.text('go'));
    await tester.pump();
    await until(tester, () => has('guided-next'));
    await tester.pumpAndSettle();
  }

  String stepName(WidgetTester tester) => tester.widget<Text>(find.descendant(of: key('guided-step-name'), matching: find.byType(Text), matchRoot: true).first).data!;

  Future<void> press(WidgetTester tester, String button) async {
    final before = has('guided-step-name') ? stepName(tester) : null;
    await tester.tap(key(button));
    await tester.pump();
    await until(tester, () => !has('guided-step-name') || stepName(tester) != before);
    await tester.pumpAndSettle();
  }

  String counter(WidgetTester tester) => tester.widget<Text>(find.descendant(of: key('slide-counter'), matching: find.byType(Text), matchRoot: true).first).data!;

  int itemOf(WorkKind kind) => session.session.items.indexWhere((i) => i.kind == kind);

  testWidgets('a whole session step by step: summary, pages, cards, quiz, and the report with what was gone through ticked', (tester) async {
    await setUpSession(tester);
    await open(tester);
    final learned = session.session.items[itemOf(WorkKind.learn)];
    final unit = plan.unit(learned.unitId!)!;
    expect(stepName(tester), startsWith('Step 1 of '));
    expect(stepName(tester), endsWith('Slides'), reason: 'the slides are read first');
    await until(tester, () => find.textContaining(unit.title == 'Cells' ? 'unit of life' : 'are').evaluate().isNotEmpty);
    expect(find.text('00:00'), findsOneWidget);

    await press(tester, 'guided-next');
    expect(planner.running?.key, session.key, reason: 'going on starts the clock');
    expect(stepName(tester), endsWith('Overview'), reason: 'the summary comes after the slides');
    expect(find.textContaining('The point of ${unit.title}.'), findsOneWidget);
    now = now.add(const Duration(minutes: 7));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('07:00'), findsOneWidget);

    await press(tester, 'guided-next');
    expect(stepName(tester), endsWith('Flashcards'));
    expect(find.text('4 flashcards are due'), findsOneWidget);
    await tester.tap(key('guided-review'));
    await until(tester, () => find.byType(ReviewScreen).evaluate().isNotEmpty);
    Navigator.of(tester.element(find.byType(ReviewScreen))).pop();
    await tester.pumpAndSettle();
    await real(tester, 3);

    await press(tester, 'guided-next');
    expect(stepName(tester), endsWith('Quiz'));
    await tester.tap(key('guided-quiz-${unit.id}'));
    await until(tester, () => facts.asked.isNotEmpty);

    // Back goes a step back, Skip goes on without ticking
    await press(tester, 'guided-back');
    expect(stepName(tester), endsWith('Flashcards'));
    await press(tester, 'guided-next');

    while (has('guided-next')) {
      await press(tester, 'guided-next');
    }
    expect(find.text('How did it go?'), findsOneWidget);
    expect(tester.widget<TextField>(key('session-minutes')).controller!.text, '7');
    for (final kind in [WorkKind.learn, WorkKind.cards, WorkKind.quiz]) {
      final i = itemOf(kind);
      if (i < 0) continue;
      expect(tester.widget<CheckboxListTile>(key('session-done-$i')).value, isTrue, reason: '$kind');
    }
    await tester.ensureVisible(key('session-save'));
    await tester.tap(key('session-save'));
    await until(tester, () => has('session-saved'));
    expect(planner.plans.single.sessions.firstWhere((s) => s.key == session.key).report!.done, contains(itemOf(WorkKind.learn)));
    expect(planner.running, isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a skipped step is not ticked, and the session comes back at the step it was left at', (tester) async {
    await setUpSession(tester);
    await open(tester);
    await press(tester, 'guided-skip'); // the pages
    await press(tester, 'guided-next'); // the summary
    expect(stepName(tester), endsWith('Flashcards'));
    expect(planner.running!.checked, isNot(contains(itemOf(WorkKind.learn))));

    await tester.pageBack();
    await tester.pumpAndSettle();
    await open(tester);
    expect(stepName(tester), endsWith('Flashcards'));
    expect(planner.running!.gone, {'overview'});

    // also after a restart: the place is kept on this device
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.runAsync(planner.load);
    await open(tester);
    expect(stepName(tester), endsWith('Flashcards'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the note opens in the editor from the pages, the clock goes on, and the session resumes there', (tester) async {
    await setUpSession(tester, pages: true);
    await open(tester);
    final learned = session.session.items[itemOf(WorkKind.learn)];
    final unit = plan.unit(learned.unitId!)!;
    await until(tester, () => find.byType(NotePagesBuilder).evaluate().isNotEmpty);
    expect(find.byKey(ValueKey('preview-page-${unit.fromPage!}')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    final left = counter(tester);
    expect(left, startsWith('2 / '));

    // the list and back keep the slide
    await tester.tap(key('guided-list'));
    await tester.pumpAndSettle();
    await tester.tap(key('session-guided'));
    await tester.pump();
    await until(tester, () => has('slide-counter'));
    await tester.pumpAndSettle();
    expect(counter(tester), left);
    await tester.tap(key('guided-open-${unit.id}'));
    await real(tester, 3);
    await tester.pumpAndSettle();
    expect(opened.single.$1, noteId);
    expect(opened.single.$2, unit.fromPage! + 1, reason: 'at the slide in view');
    expect(find.text('go'), findsOneWidget);
    expect(planner.running?.key, session.key);
    await open(tester);
    expect(stepName(tester), endsWith('Slides'));
    await until(tester, () => has('slide-counter'));
    expect(counter(tester), left, reason: 'back from the editor at the same slide');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('forward past the last slide goes to the next step, and Back comes to the slide that was left', (tester) async {
    await setUpSession(tester, pages: true);
    await open(tester);
    await until(tester, () => has('slide-counter'));
    final total = int.parse(counter(tester).split('/ ').last);
    for (var i = 1; i < total; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
    }
    expect(counter(tester), '$total / $total');
    expect(stepName(tester), endsWith('Slides'));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await until(tester, () => stepName(tester).endsWith('Overview'));
    await tester.pumpAndSettle();
    expect(planner.running?.gone, contains('slides'), reason: 'as with Next');

    await press(tester, 'guided-back');
    await until(tester, () => has('slide-counter'));
    expect(counter(tester), '$total / $total');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the parts are one deck, and the buttons are those of the part in view', (tester) async {
    await setUpSession(tester);
    final units = (await tester.runAsync(() => planner.unitsOf(noteId)))!;
    await tester.pumpWidget(MaterialApp(
      home: GuidedSession(
        title: 'Deck',
        run: MemoryGuidedRun(clock: () => now),
        planner: planner,
        parts: [GuidedPart(units[0]), GuidedPart(units[1])],
        material: (_) => null,
        quizKey: (u, from, to) => 'deck:${u.id}',
        onOpenNote: (id, page) => opened.add((id, page)),
        onFinish: () {},
        clock: () => now,
      ),
    ));
    await tester.pump();
    await until(tester, () => has('slide-counter'));
    await tester.pumpAndSettle();
    expect(counter(tester), '1 / 2');
    expect(key('guided-open-${units[0].id}'), findsOneWidget);
    await tester.tap(key('slide-next'));
    await tester.pumpAndSettle();
    expect(counter(tester), '2 / 2');
    expect(key('guided-open-${units[0].id}'), findsNothing);
    await tester.tap(key('guided-open-${units[1].id}'));
    await tester.pumpAndSettle();
    expect(opened.single.$1, noteId);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the routine can be switched while studying, and the list is one tap away', (tester) async {
    await setUpSession(tester);
    await open(tester);
    await tester.tap(key('guided-routines'));
    await tester.pumpAndSettle();
    await tester.tap(key('guided-routine-${Routine.drill}'));
    await tester.pump();
    await until(tester, () => has('guided-next') && stepName(tester).endsWith('Quiz'));
    await tester.pumpAndSettle();

    await tester.tap(key('guided-list'));
    await tester.pumpAndSettle();
    expect(key('session-item-${itemOf(WorkKind.learn)}'), findsOneWidget);
    await tester.tap(key('session-guided'));
    await tester.pump();
    await until(tester, () => has('guided-next'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the routine of a plan is kept with it, through its changes and a new proposal', (tester) async {
    await setUpSession(tester);
    await tester.runAsync(() async {
      await planner.setRoutine(plan.id, Routine.quick);
      expect(StudyPlanEntry.fromJson(planner.plans.single.toJson())!.routine, Routine.quick);
      await planner.approve(await planner.propose(planner.plans.single));
    });
    expect(planner.plans.single.routine, Routine.quick);
    await open(tester);
    expect(stepName(tester), endsWith('Flashcards'));
    await tester.pumpWidget(const SizedBox());
  });

  for (final language in ['en', 'de']) {
    testWidgets('every step fits a screen 320 wide ($language)', (tester) async {
      AppLanguage.instance = AppLanguage.inMemory(language);
      await setUpSession(tester, size: const Size(320, 640));
      await tester.runAsync(() => planner.routines.save(Routine(id: Routine.guided, steps: [...Routine.builtInOf(Routine.guided)!.steps, RoutineStep(StepKind.own, text: 'Say it in your own words, then have a short break.')])));
      await open(tester);
      var steps = 0;
      while (has('guided-next')) {
        expect(tester.takeException(), isNull, reason: stepName(tester));
        await press(tester, 'guided-next');
        steps++;
      }
      expect(steps, greaterThan(3));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final size in [const Size(320, 640), const Size(640, 360)]) {
    testWidgets('the slides step fits ${size.width.round()} x ${size.height.round()} with large text', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await setUpSession(tester, size: size, pages: true);
      await open(tester);
      await until(tester, () => has('slide-counter'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(key('slide-grid'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('StepKind.coach renders guided-coach-step and invokes onWalkThrough with focusTopic', (tester) async {
    await setUpSession(tester, pages: true);
    final learned = session.session.items[itemOf(WorkKind.learn)];
    final unit = plan.unit(learned.unitId!)!;
    String? walkedNote;
    (int, int)? walkedRange;
    String? walkedTopic;

    await tester.pumpWidget(MaterialApp(
      home: GuidedSession(
        title: 'Coach session',
        run: MemoryGuidedRun(clock: () => now),
        planner: planner,
        routine: Routine.coached,
        parts: [GuidedPart(unit)],
        material: (_) => null,
        quizKey: (u, from, to) => 'coach:${u.id}',
        onWalkThrough: (noteId, range, {focusTopic}) {
          walkedNote = noteId;
          walkedRange = range;
          walkedTopic = focusTopic;
        },
        onFinish: () {},
        clock: () => now,
      ),
    ));
    await tester.pump();
    await until(tester, () => has('guided-coach-step-${unit.id}'));
    await tester.pumpAndSettle();

    expect(stepName(tester), endsWith('Coach'));
    await tester.tap(key('guided-coach-step-${unit.id}'));
    await tester.pumpAndSettle();

    expect(walkedNote, unit.noteId);
    expect(walkedRange, pagesOfShare(unit, 0, 1));
    expect(walkedTopic, unit.title);
    await tester.pumpWidget(const SizedBox());
  });
}

class _Facts implements StudyFactSource {
  final asked = <String>[];

  @override
  bool get canQuiz => true;

  @override
  Future<bool> kept(String key) async => false;

  @override
  Future<List<FactSpot>> facts() async => const [];

  @override
  Future<void> quiz(BuildContext context, String title, List<StudyFact> facts, {CardRepository? cards, MasteryRepository? mastery, String? key}) async => asked.add(title);
}
