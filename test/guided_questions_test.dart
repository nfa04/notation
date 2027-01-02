import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/graph/study.dart';
import 'package:notes/l10n/language.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/quiz.dart';
import 'package:notes/review/routine.dart';
import 'package:notes/review/session_flow.dart';
import 'package:notes/review/step_questions.dart';
import 'package:notes/review/study_generate.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/review/study_practice.dart';
import 'package:notes/review/study_schedule.dart';
import 'package:notes/screens/quiz_runner.dart';
import 'package:notes/screens/study_session_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _document = '# Cells\nA cell is the unit of life and has a membrane around it.\n\n# Genetics\nGenes are made of DNA and are passed on to children.\n\n# Evolution\nSpecies change over many generations by selection.\n';

/// What the fake model answers: two choice questions (the right one is always the first) and two written ones, each different in every call.
String _answer(AiPrompt p, int n) {
  if (p.system.contains('multiple-choice')) {
    return 'Q: What makes ATP in cell $n?\nA) The mitochondrion\nB) The nucleus\nAnswer: A\nWhy: it does.\n\nQ: What makes energy in cell $n?\nA) The mitochondrion\nB) The nucleus\nAnswer: A';
  }
  return 'Q: Why does cell $n need mitochondria?\nA: They make ATP in the cell. [1]\n\nQ: Where is the DNA of cell $n kept?\nA: In the nucleus of the cell. [1]';
}

class _Facts implements StudyFactSource, StudyQuestions {
  final QuestionSource? source;
  _Facts(this.source);

  @override
  QuestionSource? get questions => source;
  @override
  bool get canQuiz => true;
  @override
  Future<bool> kept(String key) async => await source!.quizzes.findByKey(key) != null;
  @override
  Future<List<FactSpot>> facts() async => const [];
  @override
  Future<void> quiz(BuildContext context, String title, List<StudyFact> facts, {CardRepository? cards, MasteryRepository? mastery, String? key}) async {}
}

void main() {
  setUpAll(AppDatabase.initFfi);
  tearDown(() => AppLanguage.instance = AppLanguage.inMemory());

  late Database db;
  late NoteRepository notes;
  late CardRepository cards;
  late StudyPlanner planner;
  late QuizRepository quizzes;
  late String noteId, otherId;
  late StudyPlanEntry plan;
  late BookedSession session;
  var now = DateTime(2026, 6, 1, 8);
  var modelOn = true;
  var modelCalls = 0;
  Completer<void>? gate;
  AiCancel? lastCancel;

  Future<String> model(AiPrompt p, {int maxTokens = 0, AiCancel? cancel}) async {
    modelCalls++;
    lastCancel = cancel;
    final n = modelCalls;
    if (gate != null) await gate!.future;
    return _answer(p, n);
  }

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

  /// The answer of [read], a read of the database while the session is open. The session writes its quizzes in the background: a transaction it began in the fake zone only goes on
  /// with pumps, so a read that waited for it inside runAsync would wait for ever.
  Future<T> fromDb<T>(WidgetTester tester, Future<T> Function() read) async {
    late T out;
    var done = false;
    unawaited(read().then((v) {
      out = v;
      done = true;
    }));
    await until(tester, () => done);
    return out;
  }

  Finder key(String k) => find.byKey(ValueKey(k));

  /// Takes the session away and lets what it was writing end: the tests share one database, and a transaction left open would hold it for the next one.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    // (a query has to wait for the database: its answer says that no transaction holds it)
    await fromDb(tester, () => db.rawQuery('SELECT 1'));
  }
  bool has(String k) => key(k).evaluate().isNotEmpty;
  String stepName(WidgetTester tester) => tester.widget<Text>(find.descendant(of: key('guided-step-name'), matching: find.byType(Text), matchRoot: true).first).data!;

  Future<int> rows(String table) async => (await db.rawQuery('select count(*) c from $table')).first['c'] as int;

  /// The note, a plan with a session that learns something and a routine of [steps]; a second note with cards that are due when [earlier].
  Future<void> setUpSession(WidgetTester tester, List<RoutineStep> steps, {Size size = const Size(900, 1000), bool earlier = false, bool dropCards = false, bool onlyOwnSession = true}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    now = DateTime(2026, 6, 1, 8);
    modelOn = true;
    modelCalls = 0;
    gate = null;
    lastCancel = null;
    await tester.runAsync(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      for (final t in ['settings', 'tasks', 'review_cards', 'notes', 'learning_items', 'mastery_log']) {
        await db.delete(t);
      }
      notes = NoteRepository(db);
      cards = CardRepository(db);
      quizzes = QuizRepository(cards.learning);
      noteId = await notes.createNote(title: 'Biology notes');
      await notes.saveNote(NoteData(id: noteId, title: 'Biology notes', documentText: _document));
      otherId = await notes.createNote(title: 'Chemistry notes');
      await notes.saveNote(NoteData(id: otherId, title: 'Chemistry notes', documentText: _document.replaceAll('Cells', 'Atoms')));
      await cards.addAll(noteId, [for (var i = 0; i < 4; i++) Flashcard('What makes ATP $i?', 'The mitochondrion makes ATP in cell $i')], now: now);
      if (earlier) {
        await cards.addAll(otherId, [for (var i = 0; i < 3; i++) Flashcard('What is an atom $i?', 'The smallest part of an element $i')], now: now.subtract(const Duration(days: 20)));
        for (final c in await cards.all(source: otherId)) {
          await cards.review(c, Recall.good, now: now.subtract(const Duration(days: 10)));
        }
      }
      final source = QuestionSource(
        quizzes: quizzes,
        notes: notes,
        model: () => modelOn ? model : null,
        noteTitles: () async => {noteId: 'Biology notes', otherId: 'Chemistry notes'},
        mastery: MasteryRepository(db),
      );
      planner = StudyPlanner(SettingsRepository(db), cards, TaskRepository(db),
          readNote: (id) async => NoteShape(noteId: id, title: id == noteId ? 'Biology notes' : 'Chemistry notes', documentText: id == noteId ? _document : _document.replaceAll('Cells', 'Atoms')), now: () => now)
        ..noteRepository = notes
        ..facts = _Facts(source);
      await planner.load();
      final units = [for (final u in [...await planner.unitsOf(noteId), if (earlier) ...await planner.unitsOf(otherId)]) u.copyWith(minutes: math.max(u.minutes, 5))]; // (a part is at least 5 minutes here: with less, one session holds parts of both notes)
      // (the parts of the other note are learnt already: they are in no session, so they are earlier material in every one)
      final learnt = {for (final u in units) if (u.noteId == otherId) u.id: (learned: 1.0, reviewed: 1.0)};
      final draft = planner.draft(name: 'Science', exam: DateTime(2026, 6, 12)).copyWith(
          progress: learnt, units: units, cardSources: () => {noteId, if (earlier) otherId}, material: {for (final u in units) u.id: UnitMaterial(points: ['The point of ${u.title}.'], cards: 2)});
      plan = await planner.approve(await planner.propose(draft));
      // (the session of the plan that quizzes the parts of the first note: the parts of the other one are earlier material)
      session = plan.sessions.firstWhere((s) => s.session.items.any((i) => i.kind == WorkKind.quiz && plan.unit(i.unitId!)!.noteId == noteId));
      now = session.session.start;
      if (dropCards) await db.delete('review_cards');
      await planner.routines.save(Routine(id: Routine.guided, steps: steps));
    });
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => openStudySession(context, planner, plan.id, session.key, cards: cards, clock: () => now),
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
    await real(tester, 2); // (a spinner never settles)
  }

  Future<void> press(WidgetTester tester, String button) async {
    final before = has('guided-step-name') ? stepName(tester) : null;
    await tester.tap(key(button));
    await tester.pump();
    await until(tester, () => !has('guided-step-name') || stepName(tester) != before);
    await real(tester, 2);
  }

  /// The first part of the session (the one that gets the questions of earlier material).
  StudyUnit unitOfSession() => partsOfSession(session.session.items, plan.unit).first.unit;

  /// Answers every question that comes wrong (the right choice is the first, written answers are marked wrong).
  Future<int> answerAllWrong(WidgetTester tester) async {
    var asked = 0;
    while (has('quiz-position') && asked < 30) {
      if (has('quiz-choice-0')) {
        await tester.tap(key('quiz-choice-1'));
      } else {
        await tester.tap(key('quiz-show'));
        await tester.pump();
        await tester.tap(key('quiz-self-wrong'));
      }
      // (a counted wrong answer is written as evidence and as a card with the place it cites, more steps of the database than a number of rounds is sure to cover)
      await until(tester, () => has('quiz-next'));
      await tester.tap(key('quiz-next'));
      await real(tester, 3);
      asked++;
    }
    return asked;
  }

  Future<SavedQuiz> kept(WidgetTester tester, String k) async {
    final id = await fromDb(tester, () => quizzes.findByKey(k));
    expect(id, isNotNull, reason: k);
    return (await fromDb<SavedQuiz?>(tester, () => quizzes.load(id!)))!;
  }

  String keyOf(StudyUnit u, [String suffix = '']) => '${quizKeyOf(plan.id, u.id)}$suffix';

  testWidgets('a whole session: the warm-up is written while the summary is read, leaves nothing behind, and the quiz asks it again and counts', (tester) async {
    await setUpSession(tester, [RoutineStep(StepKind.warmup, count: 6), RoutineStep(StepKind.quiz, count: 6)]);
    await open(tester);
    final unit = unitOfSession();
    expect(stepName(tester), endsWith('Warm-up'));
    await until(tester, () => has('guided-ready-warm-today-${unit.id}'));
    final warm = await kept(tester, keyOf(unit, ':warm'));
    expect(warm.questions, hasLength(2));
    expect(warm.quiz.wrongToCards, isFalse);
    final cardsBefore = await fromDb(tester, () => rows('review_cards'));

    await tester.tap(key('guided-start-warm-today-${unit.id}'));
    await real(tester, 3);
    await until(tester, () => has('quiz-position'));
    expect(has('quiz-start'), isFalse, reason: 'it starts at once');
    expect(await answerAllWrong(tester), 2);
    expect(find.byType(QuizRunnerScreen), findsOneWidget);
    Navigator.of(tester.element(find.byType(QuizRunnerScreen))).pop();
    await real(tester, 3);
    await real(tester, 3);
    expect(await fromDb(tester, () => rows('mastery_log')), 0, reason: 'a warm-up writes no evidence');
    expect(await fromDb(tester, () => rows('review_cards')), cardsBefore, reason: 'and makes no cards');
    expect(planner.running!.gone, contains('warmup'), reason: 'the step is gone through now');

    await press(tester, 'guided-skip');
    expect(stepName(tester), endsWith('Quiz'));
    await until(tester, () => has('guided-ready-quiz-${unit.id}'));
    final quiz = await kept(tester, keyOf(unit, ':again'));
    expect(quiz.questions, hasLength(3), reason: 'two a part are asked of 6 in all: the warm-up\'s two and one new');
    for (final q in warm.questions) {
      expect(quiz.questions.map((x) => x.prompt), contains(q.prompt), reason: 'the warm-up questions come again');
    }
    expect(quiz.quiz.wrongToCards, isTrue);

    await tester.tap(key('guided-start-quiz-${unit.id}'));
    await real(tester, 3);
    await until(tester, () => has('quiz-position'));
    await answerAllWrong(tester);
    Navigator.of(tester.element(find.byType(QuizRunnerScreen))).pop();
    await real(tester, 3);
    await real(tester, 3);
    expect(await fromDb(tester, () => rows('mastery_log')), greaterThan(0), reason: 'the quiz counts');
    expect(await fromDb(tester, () => rows('review_cards')), greaterThan(cardsBefore));
    await close(tester);
  });

  testWidgets('without "again" the quiz is made of new questions only', (tester) async {
    await setUpSession(tester, [RoutineStep(StepKind.warmup, count: 6), RoutineStep(StepKind.quiz, count: 6, again: false)]);
    await open(tester);
    final unit = unitOfSession();
    await until(tester, () => has('guided-ready-warm-today-${unit.id}'));
    final warm = await kept(tester, keyOf(unit, ':warm'));
    await press(tester, 'guided-next');
    await until(tester, () => has('guided-ready-quiz-${unit.id}'));
    final quiz = await kept(tester, keyOf(unit));
    for (final q in warm.questions) {
      expect(quiz.questions.map((x) => x.prompt), isNot(contains(q.prompt)));
    }
    await close(tester);
  });

  testWidgets('earlier material counts: a warm-up of both kinds is two quizzes, only the earlier one leaves evidence', (tester) async {
    await setUpSession(tester, [RoutineStep(StepKind.warmup, count: 6, from: WarmupFrom.both)], earlier: true);
    await open(tester);
    final unit = unitOfSession();
    await until(tester, () => has('guided-ready-warm-earlier-${unit.id}') && has('guided-ready-warm-today-${unit.id}'));
    final today = await kept(tester, keyOf(unit, ':warm'));
    final earlier = await kept(tester, keyOf(unit, ':warm-earlier'));
    expect(today.questions, hasLength(1), reason: 'three of today\'s are shared between the three parts');
    expect(earlier.questions, hasLength(3));
    expect(earlier.questions.every((q) => q.noteId == otherId), isTrue);
    expect(earlier.quiz.wrongToCards, isTrue);

    await tester.tap(key('guided-start-warm-today-${unit.id}'));
    await real(tester, 3);
    await until(tester, () => has('quiz-position'));
    await answerAllWrong(tester);
    Navigator.of(tester.element(find.byType(QuizRunnerScreen))).pop();
    await real(tester, 3);
    await real(tester, 3);
    expect(await fromDb(tester, () => rows('mastery_log')), 0);

    await tester.tap(key('guided-start-warm-earlier-${unit.id}'));
    await real(tester, 3);
    await until(tester, () => has('quiz-position'));
    await answerAllWrong(tester);
    Navigator.of(tester.element(find.byType(QuizRunnerScreen))).pop();
    await real(tester, 3);
    await real(tester, 3);
    final evidence = await fromDb(tester, () => db.query('mastery_log'));
    expect(evidence, hasLength(3));
    expect(evidence.every((r) => r['note_id'] == otherId), isTrue);
    await close(tester);
  });

  testWidgets('without a model the questions are made of the flashcards', (tester) async {
    await setUpSession(tester, [RoutineStep(StepKind.warmup, count: 6), RoutineStep(StepKind.quiz, count: 6)]);
    modelOn = false;
    await open(tester);
    final unit = unitOfSession();
    await until(tester, () => has('guided-ready-warm-today-${unit.id}'));
    expect(modelCalls, 0);
    final warm = await kept(tester, keyOf(unit, ':warm'));
    expect(warm.questions, hasLength(2));
    expect(warm.questions, hasLength(2));
    expect(warm.questions.every((q) => q.prompt.startsWith('What makes ATP') && q.type == QuizType.free), isTrue);
    await press(tester, 'guided-next');
    await until(tester, () => has('guided-ready-quiz-${unit.id}'));
    await close(tester);
  });

  testWidgets('with nothing to ask the warm-up is passed over, and the quiz says so and offers to write questions', (tester) async {
    await setUpSession(tester, [RoutineStep(StepKind.warmup), RoutineStep(StepKind.quiz)], dropCards: true);
    modelOn = false;
    await open(tester);
    final unit = unitOfSession();
    expect(stepName(tester), endsWith('Quiz'), reason: 'the warm-up has nothing to ask and is passed over');
    await until(tester, () => has('guided-write-quiz-${unit.id}'));
    expect(find.textContaining('There are no questions for this yet'), findsWidgets);
    await tester.tap(key('guided-write-quiz-${unit.id}'));
    await real(tester, 3);
    await real(tester, 3);
    expect(has('quiz-add-question'), isTrue);
    final made = await fromDb(tester, () => findQuiz(quizzes, keyOf(unit, ':again'), empty: true));
    expect(made, isNotNull, reason: 'an empty quiz for the step was made and opened in the editor');
    await close(tester);
  });

  testWidgets('a quiz that is not finished writing is waited for in plain sight, can be skipped, and is there when it is done', (tester) async {
    await setUpSession(tester, [RoutineStep(StepKind.warmup, count: 6), RoutineStep(StepKind.quiz, count: 6)]);
    gate = Completer<void>();
    await open(tester);
    final unit = unitOfSession();
    await until(tester, () => has('guided-working-warm-today-${unit.id}'));
    expect(has('guided-stop-warm-today-${unit.id}'), isTrue);
    expect(has('guided-start-warm-today-${unit.id}'), isFalse);
    gate!.complete();
    await until(tester, () => has('guided-ready-warm-today-${unit.id}'));
    await close(tester);
  });

  testWidgets('a stopped job can be tried again', (tester) async {
    await setUpSession(tester, [RoutineStep(StepKind.warmup, count: 6)]);
    gate = Completer<void>();
    await open(tester);
    final unit = unitOfSession();
    await until(tester, () => has('guided-working-warm-today-${unit.id}'));
    await tester.tap(key('guided-stop-warm-today-${unit.id}'));
    await real(tester, 2);
    expect(lastCancel!.cancelled, isTrue);
    expect(has('guided-retry-warm-today-${unit.id}'), isTrue);
    gate!.complete();
    gate = null;
    await real(tester, 3);
    await tester.tap(key('guided-retry-warm-today-${unit.id}'));
    await until(tester, () => has('guided-ready-warm-today-${unit.id}'));
    await close(tester);
  });

  testWidgets('leaving the session stops the model', (tester) async {
    await setUpSession(tester, [RoutineStep(StepKind.warmup, count: 6), RoutineStep(StepKind.quiz)]);
    gate = Completer<void>();
    await open(tester);
    await until(tester, () => lastCancel != null);
    expect(lastCancel!.cancelled, isFalse);
    await tester.pageBack();
    await real(tester, 12); // (the screen goes when it has slid away)
    expect(lastCancel!.cancelled, isTrue);
    gate!.complete();
    await real(tester, 3);
    final unit = unitOfSession();
    expect(await fromDb(tester, () => quizzes.findByKey(keyOf(unit, ':warm'))), isNull, reason: 'nothing was kept of what was stopped');
    await close(tester);
  });

  testWidgets('a quiz made before is taken again, with no model', (tester) async {
    await setUpSession(tester, [RoutineStep(StepKind.quiz)]);
    final unit = unitOfSession();
    await fromDb(tester, () => quizzes.create(
        name: 'Mine', key: keyOf(unit), questions: [const QuizItem(type: QuizType.free, prompt: 'My own question?', answer: 'Yes', noteId: null)]));
    modelOn = false;
    await open(tester);
    await until(tester, () => has('guided-ready-quiz-${unit.id}'));
    expect(modelCalls, 0);
    expect(find.text('1 question is ready.'), findsOneWidget);
    await close(tester);
  });

  for (final language in ['en', 'de']) {
    testWidgets('the question steps fit a screen 320 wide ($language)', (tester) async {
      AppLanguage.instance = AppLanguage.inMemory(language);
      await setUpSession(tester, [RoutineStep(StepKind.warmup, count: 6, from: WarmupFrom.both), RoutineStep(StepKind.quiz, count: 4)], size: const Size(320, 640), earlier: true);
      gate = Completer<void>();
      await open(tester);
      final unit = unitOfSession();
      await until(tester, () => has('guided-working-warm-today-${unit.id}'));
      expect(tester.takeException(), isNull);
      gate!.complete();
      await until(tester, () => has('guided-ready-warm-today-${unit.id}'));
      await tester.dragUntilVisible(key('guided-ask-warm-earlier-${unit.id}'), find.byType(ListView).last, const Offset(0, -100)); // (the next tile is below the fold)
      await real(tester, 2);
      await until(tester, () => has('guided-ready-warm-earlier-${unit.id}'));
      expect(tester.takeException(), isNull);
      await press(tester, 'guided-next');
      await until(tester, () => has('guided-ready-quiz-${unit.id}'));
      expect(tester.takeException(), isNull);
      await tester.tap(key('guided-start-quiz-${unit.id}'));
      await real(tester, 3);
      await until(tester, () => has('quiz-position'));
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  }
}
