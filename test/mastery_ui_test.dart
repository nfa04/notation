import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/repo_changes.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/graph/graph_model.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notes/graph/study.dart';
import 'package:notes/l10n/text.dart' as app;
import 'package:notes/review/course.dart';
import 'package:notes/review/mastery.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/mastery_service.dart';
import 'package:notes/review/mock_exam.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/review/study_practice.dart';
import 'package:notes/screens/course_header.dart';
import 'package:notes/screens/graph_view.dart';
import 'package:notes/screens/learning_hub.dart';
import 'package:notes/screens/mastery_widgets.dart';
import 'package:notes/screens/review_view.dart';
import 'package:notes/screens/study_plan_detail.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'fact_writer_fake.dart';
import 'package:notes/screens/mock_exam_screen.dart';

/// A quiz source that records what it was asked to quiz.
class _Facts implements StudyFactSource {
  final String noteId;
  final quizzes = <String>[];
  _Facts(this.noteId);

  @override
  bool get canQuiz => true;

  @override
  Future<bool> kept(String key) async => false;

  @override
  Future<List<FactSpot>> facts() async => [(noteId: noteId, page: 2, fact: StudyFact('ATP', 'ATP carries energy', noteId: noteId, page: 2))];

  @override
  Future<void> quiz(BuildContext context, String title, List<StudyFact> facts, {CardRepository? cards, MasteryRepository? mastery, String? key}) async => quizzes.add(title);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  final now = DateTime(2026, 6, 1, 8);
  late NoteRepository notes;
  late CardRepository cards;
  late MasteryRepository log;
  late MasteryService mastery;
  late StudyPlanner planner;
  late GraphService graphs;
  late String noteId;
  late int graphId;
  late String lowCard, highCard;

  /// A note with a card on page 2 (what was answered badly there) and one on page 12 (nothing known), a plan with a part for pages
  /// 0-9 ("Cells") and one for pages 10-19 ("Genes"), and a graph of facts with a topic in each part.
  Future<void> data(WidgetTester tester, {bool evidence = true, bool second = true}) => tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        for (final t in ['settings', 'tasks', 'review_cards', 'review_log', 'notes', 'saved_graphs', 'mastery_log']) {
          await db.delete(t);
        }
        notes = NoteRepository(db);
        final settings = SettingsRepository(db);
        cards = CardRepository(db, settings: settings);
        log = MasteryRepository(db);
        noteId = await notes.createNote(title: 'Biology');
        await cards.addAll(noteId, const [Flashcard('Q low', 'A', page: 2), Flashcard('Q high', 'A', page: 12)], now: now);
        final all = await cards.all(source: noteId);
        lowCard = all.firstWhere((c) => c.card.page == 2).id;
        highCard = all.firstWhere((c) => c.card.page == 12).id;
        if (evidence) await log.add(MasteryEntry(id: 'm1', noteId: noteId, page: 2, at: now.subtract(const Duration(days: 2)), score: 0.1, kind: MasteryEntry.quiz));
        final units = [
          StudyUnit(id: 'u1', noteId: noteId, title: 'Cells', fromPage: 0, toPage: 9, minutes: 30),
          StudyUnit(id: 'u2', noteId: noteId, title: 'Genes', fromPage: 10, toPage: 19, minutes: 30, included: second),
        ];
        await settings.set('${StudyPlanner.planPrefix}p1', jsonEncode(StudyPlanEntry(id: 'p1', name: 'Biology exam', exam: DateTime(2026, 6, 10), units: units).toJson()));
        final tasks = TaskRepository(db);
        mastery = MasteryService(cards: cards, log: log);
        await mastery.refresh();
        planner = StudyPlanner(settings, cards, tasks, now: () => now);
        await planner.load();
        planner.mastery = mastery;
        GraphNode node(String id, GraphNodeKind kind, int cluster, double x, double y, {String label = '', int? page}) =>
            GraphNode(id: id, kind: kind, label: label.isEmpty ? id : label, detail: kind == GraphNodeKind.fact ? 'A fact about $label' : '', noteId: kind == GraphNodeKind.fact ? noteId : null, page: page, cluster: cluster, x: x, y: y, size: 2);
        final graph = KnowledgeGraph(
          mode: 'facts',
          builtAt: now,
          nodes: [
            node('t0', GraphNodeKind.topic, 0, 100, 100, label: 'Cell topic'),
            node('f0', GraphNodeKind.fact, 0, 160, 140, label: 'ATP', page: 2),
            node('t1', GraphNodeKind.topic, 1, 400, 300, label: 'Gene topic'),
            node('f1', GraphNodeKind.fact, 1, 440, 330, label: 'DNA', page: 12),
          ],
          edges: const [],
          clusters: const [GraphCluster(0, 'Cell topic', 2), GraphCluster(1, 'Gene topic', 2)],
        );
        graphId = await notes.knowledge.saveGraph(name: 'Biology graph', mode: 'facts', folderId: null, payload: graph.encode());
        graphs = GraphService(notes);
      });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  void phone(WidgetTester tester, [Size size = const Size(1000, 1400)]) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  group('the plan', () {
    testWidgets('shows each part with its recall on the exam day, the topics inside it, and practises it with its due cards', (tester) async {
      phone(tester);
      await data(tester);
      final facts = _Facts(noteId);
      planner.facts = facts;
      final shown = <(String, String, int)>[];
      await tester.pumpWidget(MaterialApp(
          home: StudyPlanDetail(planner: planner, planId: 'p1', clock: () => now, cards: cards, mastery: mastery, graphs: graphs, onShowInGraph: (p, u, g) => shown.add((p, u, g)))));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('plan-tab-parts')));
      await settle(tester);

      final cells = tester.widget<app.Text>(find.byKey(const ValueKey('plan-part-recall-text-u1'))).data!;
      expect(cells, startsWith('Recall on exam day'));
      expect(cells, endsWith('Weak'), reason: 'a part answered badly is marked');
      expect(tester.widget<app.Text>(find.byKey(const ValueKey('plan-part-recall-text-u2'))).data, 'Not tested yet', reason: 'unknown is not 0');
      expect(find.byKey(ValueKey('plan-part-topic-u1-$graphId-0')), findsOneWidget);
      expect(find.byKey(ValueKey('plan-part-topic-u1-$graphId-1')), findsNothing, reason: 'that topic is in the other part');
      expect(find.byKey(ValueKey('plan-part-topic-u2-$graphId-1')), findsOneWidget);

      // Practise goes through the due cards of the part's pages only, then offers the quiz
      await tester.ensureVisible(find.byKey(const ValueKey('plan-part-practise-u1')));
      await tester.tap(find.byKey(const ValueKey('plan-part-practise-u1')));
      await settle(tester);
      expect(tester.widget<ReviewScreen>(find.byType(ReviewScreen)).cardIds, {lowCard});
      expect(find.text('Q low'), findsOneWidget);
      await tester.pageBack();
      await settle(tester);
      expect(find.byKey(const ValueKey('practise-quiz')), findsNothing, reason: 'Practise never starts a quiz');
      expect(facts.quizzes, isEmpty);
      await tester.tap(find.byKey(const ValueKey('plan-part-quiz-u1')));
      await settle(tester);
      expect(facts.quizzes, ['Cells']);

      // Show in graph hands the plan, the part and the graph over
      await tester.ensureVisible(find.byKey(const ValueKey('plan-part-graph-u2')));
      await tester.tap(find.byKey(const ValueKey('plan-part-graph-u2')));
      expect(shown, [('p1', 'u2', graphId)]);
      mastery.dispose();
    });

    testWidgets('has no Show in graph without the graph, and no recall without evidence', (tester) async {
      phone(tester);
      await data(tester, evidence: false);
      await tester.pumpWidget(MaterialApp(home: StudyPlanDetail(planner: planner, planId: 'p1', clock: () => now, cards: cards, mastery: mastery)));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('plan-tab-parts')));
      await settle(tester);
      expect(find.byKey(const ValueKey('plan-part-graph-u1')), findsNothing);
      expect(tester.widget<app.Text>(find.byKey(const ValueKey('plan-part-recall-text-u1'))).data, 'Not tested yet');
      expect(find.byKey(const ValueKey('plan-part-practise-u1')), findsOneWidget);
      mastery.dispose();
    });
  });

  group('the graph', () {
    Widget view({ValueNotifier<GraphFocus?>? focus, bool withMastery = true}) => MaterialApp(
        home: GraphView(service: graphs, onOpen: (_, _) {}, cards: cards, masteryService: withMastery ? mastery : null, planner: withMastery ? planner : null, focus: focus, clock: () => now));

    Color? dot(WidgetTester tester, int topic) => tester.widget<CircleAvatar>(find.descendant(of: find.byKey(ValueKey('graph-topic-$topic')), matching: find.byType(CircleAvatar))).backgroundColor;

    Set<int>? faded(WidgetTester tester) {
      final paints = tester.widgetList<CustomPaint>(find.descendant(of: find.byKey(const ValueKey('graph-canvas')), matching: find.byType(CustomPaint))).where((c) => c.painter.runtimeType.toString() == '_GraphPainter');
      return (paints.single.painter as dynamic).faded as Set<int>?;
    }

    testWidgets('has no lens without what is known', (tester) async {
      phone(tester, const Size(1500, 900));
      await data(tester);
      await tester.pumpWidget(view(withMastery: false));
      await settle(tester);
      expect(find.byKey(const ValueKey('graph-canvas')), findsOneWidget);
      expect(find.byKey(const ValueKey('graph-lens')), findsNothing);
      mastery.dispose();
    });

    testWidgets('the lens colours topics by recall, dims those outside the plan, and the topic panel says what is due', (tester) async {
      phone(tester, const Size(1500, 900));
      await data(tester, second: false);
      await tester.pumpWidget(view());
      await settle(tester);
      expect(find.byKey(const ValueKey('graph-lens-bar')), findsNothing);
      expect(faded(tester), isNull, reason: 'no lens: no colours of its own');
      await tester.tap(find.byKey(const ValueKey('graph-lens')));
      await tester.pump();
      expect(find.byKey(const ValueKey('graph-lens-bar')), findsOneWidget);
      final scheme = Theme.of(tester.element(find.byKey(const ValueKey('graph-lens-bar')))).colorScheme;
      final known = mastery.index.recallAt([Place(noteId, 2)], now).recall;
      expect(known, isNotNull);
      expect(dot(tester, 0), recallColor(known, scheme, Brightness.light), reason: 'a colour by what the one wrong answer left');
      expect(dot(tester, 0), isNot(recallColor(null, scheme, Brightness.light)));
      expect(dot(tester, 1), recallColor(null, scheme, Brightness.light), reason: 'nothing known: grey');
      expect(faded(tester), isEmpty, reason: 'today: nothing is outside');

      // the plan's exam day: the topic with no place in the plan's included parts is dimmed
      await tester.tap(find.byKey(const ValueKey('graph-lens-plan')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Exam day: Biology exam').last);
      await tester.pumpAndSettle();
      expect(faded(tester), {1});
      expect(find.text('Faded: not in the plan'), findsOneWidget);

      // the topic's panel: recall, due cards, where it is in the plan, and the cards of its places to go through
      await tester.tap(find.byKey(const ValueKey('graph-topic-0')));
      await tester.pumpAndSettle();
      expect(tester.widget<app.Text>(find.byKey(const ValueKey('graph-recall'))).data, startsWith('Recall '));
      expect(tester.widget<app.Text>(find.byKey(const ValueKey('graph-recall'))).data, endsWith('· 1 due · 0 weak'));
      expect(tester.widget<app.Text>(find.byKey(const ValueKey('graph-in-plan-p1'))).data, 'In plan Biology exam: Cells');
      expect(find.byKey(const ValueKey('graph-recall-exam')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('graph-review-due')));
      await settle(tester);
      expect(tester.widget<ReviewScreen>(find.byType(ReviewScreen)).cardIds, {lowCard});
      await tester.pageBack();
      await settle(tester);

      // a topic nothing was tried in
      await tester.tap(find.byKey(const ValueKey('graph-topic-0'))); // (off)
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('graph-topic-1')));
      await tester.pumpAndSettle();
      expect(tester.widget<app.Text>(find.byKey(const ValueKey('graph-recall'))).data, 'Not tested yet');
      expect(find.byKey(const ValueKey('graph-in-plan-p1')), findsNothing, reason: 'it is not in an included part');
      mastery.dispose();
    });

    testWidgets('a part asked for by a plan turns the lens to the plan and chooses its topic', (tester) async {
      phone(tester, const Size(1500, 900));
      await data(tester);
      final focus = ValueNotifier<GraphFocus?>(GraphFocus('p1', 'u2', graphId: graphId));
      await tester.pumpWidget(view(focus: focus));
      await settle(tester);
      expect(focus.value, isNull, reason: 'taken');
      expect(find.byKey(const ValueKey('graph-lens-bar')), findsOneWidget);
      expect(tester.widget<ListTile>(find.byKey(const ValueKey('graph-topic-1'))).selected, isTrue);
      expect(tester.widget<DropdownButton<String?>>(find.byKey(const ValueKey('graph-lens-plan'))).value, 'p1');
      expect(faded(tester), isEmpty, reason: 'both parts are in the plan');
      // and the same when the graph is already there
      focus.value = GraphFocus('p1', 'u1');
      await tester.pump();
      expect(tester.widget<ListTile>(find.byKey(const ValueKey('graph-topic-0'))).selected, isTrue);
      expect(focus.value, isNull);
      mastery.dispose();
    });
  });

  group('the learning hub', () {
    Widget hub() => MaterialApp(home: LearningHub(repository: notes, planner: planner, cards: cards, mastery: mastery, clock: () => now));

    testWidgets('shows the weakest parts before the next exam with a way to practise them, and the recall of a note in its deck row', (tester) async {
      phone(tester);
      await data(tester);
      await tester.pumpWidget(hub());
      await settle(tester);
      expect(find.byKey(const ValueKey('hub-weakest')), findsOneWidget);
      expect(find.text('Weakest before Biology exam'), findsOneWidget);
      expect(find.byKey(const ValueKey('hub-weakest-u1')), findsOneWidget);
      expect(find.byKey(const ValueKey('hub-weakest-u2')), findsNothing, reason: 'nothing is known of it: not weak');
      await tester.tap(find.byKey(const ValueKey('hub-tab-cards')));
      await settle(tester);
      final line = tester.widget<app.Text>(find.byKey(ValueKey('deck-line-$noteId'))).data!;
      expect(line, matches(RegExp(r'^2 cards · 2 due · recall \d+ %$')));
      await tester.tap(find.byKey(const ValueKey('hub-tab-today')));
      await settle(tester);

      await tester.tap(find.byKey(const ValueKey('hub-weakest-practise-u1')));
      await settle(tester);
      expect(tester.widget<ReviewScreen>(find.byType(ReviewScreen)).cardIds, {lowCard});
      expect(highCard, isNot(lowCard));
      mastery.dispose();
    });

    testWidgets('has no weakest row when nothing is weak, and no recall in a deck row when nothing was tried', (tester) async {
      phone(tester);
      await data(tester, evidence: false);
      await tester.pumpWidget(hub());
      await settle(tester);
      expect(find.byKey(const ValueKey('hub-weakest')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('hub-tab-cards')));
      await settle(tester);
      expect(tester.widget<app.Text>(find.byKey(ValueKey('deck-line-$noteId'))).data, '2 cards · 2 due');
      mastery.dispose();
    });

    testWidgets('has no "before the plan" row without a plan: the weakest right now stands in', (tester) async {
      phone(tester);
      await data(tester);
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, mastery: mastery, clock: () => now)));
      await settle(tester);
      expect(find.text('Weakest right now'), findsOneWidget);
      expect(find.textContaining('Weakest before'), findsNothing);
      mastery.dispose();
    });
  });

  group('a course', () {
    testWidgets('shows the recall of its notes next to the grade, or that nothing was tested', (tester) async {
      phone(tester, const Size(400, 800));
      await data(tester);
      final courses = CourseRepository(notes.settings);
      Widget header(MasteryService? m, List<String> ids) => MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: CourseHeader(course: const Course(folderId: 'f'), courses: courses, noteIds: ids, cards: cards, mastery: m, clock: () => now))));
      await tester.pumpWidget(header(mastery, [noteId]));
      await settle(tester);
      expect(tester.widget<app.Text>(find.byKey(const ValueKey('course-recall'))).data, matches(RegExp(r'^Recall \d+ %$')));
      await tester.pumpWidget(header(mastery, ['other']));
      await settle(tester);
      expect(tester.widget<app.Text>(find.byKey(const ValueKey('course-recall'))).data, 'Not tested yet');
      await tester.pumpWidget(header(null, [noteId]));
      await settle(tester);
      expect(find.byKey(const ValueKey('course-recall')), findsNothing);
      mastery.dispose();
    });
  });

  group('the learning hub without a plan, and its practice exams', () {
    testWidgets('shows the weakest topics of the default graph with practise, show in graph and (when a model is ready) quiz', (tester) async {
      phone(tester, const Size(400, 900));
      await data(tester);
      final shown = <(int, int)>[];
      Widget hub(GraphService g) => MaterialApp(
          home: LearningHub(repository: notes, cards: cards, mastery: mastery, graphs: g, onShowTopicInGraph: (a, b) => shown.add((a, b)), clock: () => now));
      await tester.pumpWidget(hub(graphs));
      await settle(tester);
      expect(find.text('Weakest right now'), findsOneWidget);
      expect(find.byKey(ValueKey('hub-weakest-topic-$graphId-0')), findsOneWidget);
      expect(find.byKey(ValueKey('hub-weakest-topic-$graphId-1')), findsNothing, reason: 'nothing is known of it: not weak');
      expect(find.byKey(ValueKey('hub-weakest-quiz-topic-$graphId-0')), findsNothing, reason: 'no model');
      await tester.tap(find.byKey(ValueKey('hub-weakest-graph-topic-$graphId-0')));
      expect(shown, [(graphId, 0)]);
      await tester.tap(find.byKey(ValueKey('hub-weakest-practise-topic-$graphId-0')));
      await settle(tester);
      expect(tester.widget<ReviewScreen>(find.byType(ReviewScreen)).cardIds, {lowCard});
      await tester.pageBack();
      await settle(tester);

      await tester.pumpWidget(hub(GraphService(notes, ai: factWriterService())));
      await settle(tester);
      expect(find.byKey(ValueKey('hub-weakest-quiz-topic-$graphId-0')), findsOneWidget);
      mastery.dispose();
    });

    testWidgets('falls back to the weakest notes without a graph, hides the row when nothing is weak', (tester) async {
      phone(tester, const Size(400, 900));
      await data(tester);
      // (no graph: the weakest notes)
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, mastery: mastery, clock: () => now)));
      await settle(tester);
      expect(find.byKey(ValueKey('hub-weakest-note-$noteId')), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('hub-weakest-practise-note-$noteId')));
      await settle(tester);
      expect(tester.widget<ReviewScreen>(find.byType(ReviewScreen)).cardIds!.length, 2);
      await tester.pageBack();
      await settle(tester);

      await data(tester, evidence: false);
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, mastery: mastery, graphs: graphs, clock: () => now)));
      await settle(tester);
      expect(find.byKey(const ValueKey('hub-weakest')), findsNothing);
      mastery.dispose();
    });

    testWidgets('names the weakest topic inside a plan part and shows the part in the graph', (tester) async {
      phone(tester, const Size(400, 900));
      await data(tester);
      final shown = <(String, String, int)>[];
      await tester.pumpWidget(MaterialApp(
          home: LearningHub(repository: notes, planner: planner, cards: cards, mastery: mastery, graphs: graphs, onShowInGraph: (p, u, g) => shown.add((p, u, g)), clock: () => now)));
      await settle(tester);
      expect(find.text('Weakest before Biology exam'), findsOneWidget);
      expect(tester.widget<app.Text>(find.byKey(const ValueKey('hub-weakest-topic-name-u1'))).data, 'Topic: Cell topic');
      await tester.tap(find.byKey(const ValueKey('hub-weakest-graph-u1')));
      expect(shown, [('p1', 'u1', graphId)]);
      mastery.dispose();
    });

    testWidgets('notices a graph that is removed, kept or arrives from another device while it is open', (tester) async {
      phone(tester, const Size(400, 900));
      await data(tester);
      await tester.pumpWidget(MaterialApp(home: LearningHub(repository: notes, cards: cards, mastery: mastery, graphs: graphs, clock: () => now)));
      await settle(tester);
      expect(find.byKey(ValueKey('hub-weakest-topic-$graphId-0')), findsOneWidget);

      // (removed here: the service says so)
      final saved = (await tester.runAsync(() => graphs.load(graphId)))!;
      await tester.runAsync(() => graphs.remove(graphId));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      expect(find.byKey(ValueKey('hub-weakest-topic-$graphId-0')), findsNothing);
      expect(find.byKey(ValueKey('hub-weakest-note-$noteId')), findsOneWidget, reason: 'no graph left: the weakest notes stand in');

      // (arrived from another device: only the announcement is made, the service was not asked)
      final again = (await tester.runAsync(() => notes.knowledge.saveGraph(name: 'Arrived', mode: 'facts', folderId: null, payload: saved.encode())))!;
      RepoChanges.shared.announce(RepoKind.graph, ['x']);
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      expect(find.byKey(ValueKey('hub-weakest-topic-$again-0')), findsOneWidget);
      expect(find.byKey(ValueKey('hub-weakest-note-$noteId')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      mastery.dispose();
    });

    testWidgets('a topic asked for by the hub is chosen with the lens on today', (tester) async {
      phone(tester, const Size(1500, 900));
      await data(tester);
      final focus = ValueNotifier<GraphFocus?>(GraphFocus.topic(graphId, 1));
      await tester.pumpWidget(MaterialApp(home: GraphView(service: graphs, onOpen: (_, _) {}, cards: cards, masteryService: mastery, planner: planner, focus: focus, clock: () => now)));
      await settle(tester);
      expect(focus.value, isNull, reason: 'taken');
      expect(find.byKey(const ValueKey('graph-lens-bar')), findsOneWidget);
      expect(tester.widget<ListTile>(find.byKey(const ValueKey('graph-topic-1'))).selected, isTrue);
      expect(tester.widget<DropdownButton<String?>>(find.byKey(const ValueKey('graph-lens-plan'))).value, isNull, reason: 'today');
      mastery.dispose();
    });

    testWidgets('lists practice exams, starts a new one for a course, and shows Exams without the planner', (tester) async {
      phone(tester, const Size(400, 900));
      await data(tester);
      late CourseRepository courses;
      late MockExamRepository exams;
      await tester.runAsync(() async {
        final folder = await notes.createFolder('Maths');
        await notes.moveNote(noteId, folder);
        courses = CourseRepository(notes.settings);
        await courses.save(Course(folderId: folder));
        exams = MockExamRepository(notes.settings);
        await exams.save(MockExam(id: 'e1', courseId: folder, title: 'Practice exam: Maths', minutes: 10, cardIds: [lowCard, highCard], startedAt: now.subtract(const Duration(days: 3)), finishedAt: now, marks: {lowCard: Mark.right, highCard: Mark.wrong}));
      });
      await tester.pumpWidget(MaterialApp(
          home: LearningHub(repository: notes, cards: cards, courses: courses, mastery: mastery, exams: exams, examTools: ExamTools(mastery: log), clock: () => now)));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('hub-tab-exams')));
      await settle(tester);
      expect(find.text('Practice exams'), findsOneWidget);
      expect(find.text('Maths'), findsWidgets);
      expect(tester.widget<app.Text>(find.byKey(const ValueKey('hub-mock-line-e1'))).data, endsWith('50 %'));
      await tester.tap(find.byKey(const ValueKey('hub-mock-e1')));
      await settle(tester);
      expect(tester.widget<app.Text>(find.byKey(const ValueKey('exam-score'))).data, '50 %');
      await tester.tap(find.byKey(const ValueKey('exam-done')));
      await settle(tester);

      await tester.tap(find.byKey(const ValueKey('new-mock-exam')));
      await settle(tester);
      expect(find.byKey(const ValueKey('exam-start')), findsOneWidget, reason: 'the one course goes straight to the exam setup');
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      mastery.dispose();
    });
  });
}
