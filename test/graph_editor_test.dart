import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/graph/graph_model.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notes/screens/graph_view.dart';
import 'package:notes/screens/learning_hub.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _facts = [
  ('Cells', 'The mitochondria make the energy of the cell.'),
  ('Ribosomes', 'Ribosomes build proteins inside the cell.'),
  ('Newton', 'A body at rest stays at rest until a force acts.'),
  ('Force', 'Force equals mass times acceleration.'),
];

/// Four facts in two topics with hubs, well apart: Cells (-300,-150), Ribosomes (-100,-150), Newton (100,150), Force (300,150);
/// Cells - Ribosomes and Newton - Force are joined.
KnowledgeGraph _graph({List<(String, String)> facts = _facts}) {
  const at = [Offset(-300, -150), Offset(-100, -150), Offset(100, 150), Offset(300, 150)];
  final nodes = <GraphNode>[
    for (var i = 0; i < facts.length; i++) GraphNode(id: 'f${i + 1}', kind: GraphNodeKind.fact, label: facts[i].$1, detail: facts[i].$2, noteId: i < 2 ? 'bio' : 'phys', page: 0, cluster: i < 2 ? 0 : 1, x: at[i].dx, y: at[i].dy),
    GraphNode(id: 'topic:0', kind: GraphNodeKind.topic, label: 'cells', cluster: 0, x: -200, y: -40, size: 2),
    GraphNode(id: 'topic:1', kind: GraphNodeKind.topic, label: 'forces', cluster: 1, x: 200, y: 40, size: 2),
  ];
  const edges = [GraphEdge(0, 1, 0.8, GraphEdgeKind.similar), GraphEdge(2, 3, 0.9, GraphEdgeKind.similar), GraphEdge(4, 0, 0.6, GraphEdgeKind.member), GraphEdge(4, 1, 0.6, GraphEdgeKind.member), GraphEdge(5, 2, 0.6, GraphEdgeKind.member), GraphEdge(5, 3, 0.6, GraphEdgeKind.member)];
  return KnowledgeGraph(mode: 'facts', builtAt: DateTime(2026), nodes: nodes, edges: edges, clusters: const [GraphCluster(0, 'cells', 2), GraphCluster(1, 'forces', 2)]);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late GraphService service;
  late NoteRepository repo;
  late int id;
  var aiOn = true;

  Future<void> settle(WidgetTester tester, [int rounds = 8]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<KnowledgeGraph> shown(WidgetTester tester) async => (await tester.runAsync(() => service.load(id)))!;

  Future<void> open(WidgetTester tester, {Size size = const Size(1500, 900), KnowledgeGraph? graph, bool edit = true}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      await db.delete('saved_graphs'); // (the database is shared between the tests)
      await db.delete('learning_items');
      repo = NoteRepository(db);
      service = GraphService(repo, enabled: () => aiOn);
      id = await repo.knowledge.saveGraph(name: 'g', mode: 'facts', folderId: null, payload: (graph ?? _graph()).encode());
    });
    await tester.pumpWidget(MaterialApp(home: GraphView(service: service, onOpen: (_, _) {})));
    await settle(tester);
    if (edit) {
      await tester.tap(find.byKey(const ValueKey('graph-edit')));
      await settle(tester, 2);
    }
  }

  setUp(() => aiOn = true);

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  final canvas = find.byKey(const ValueKey('graph-canvas'));

  TransformationController transform(WidgetTester tester) => tester.widget<InteractiveViewer>(canvas).transformationController!;

  /// Where the point [p] of the graph [g] is on the screen.
  Offset screen(WidgetTester tester, KnowledgeGraph g, Offset p) {
    final minX = g.nodes.map((n) => n.x).reduce((a, b) => a < b ? a : b) - 80;
    final minY = g.nodes.map((n) => n.y).reduce((a, b) => a < b ? a : b) - 80;
    return tester.getTopLeft(canvas) + MatrixUtils.transformPoint(transform(tester).value, p - Offset(minX, minY));
  }

  GraphNode node(KnowledgeGraph g, String label) => g.nodes.firstWhere((n) => n.label == label);

  Offset at(WidgetTester tester, KnowledgeGraph g, String label) => screen(tester, g, Offset(node(g, label).x, node(g, label).y));

  bool joined(KnowledgeGraph g, String a, String b) => g.edges.any((e) => e.kind != GraphEdgeKind.member && {g.nodes[e.a].label, g.nodes[e.b].label}.containsAll([a, b]));

  Future<void> tap(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey(key));
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await settle(tester);
  }

  Future<void> choose(WidgetTester tester, String label) async {
    await tester.tapAt(at(tester, await shown(tester), label));
    await settle(tester, 3);
    expect(find.byKey(const ValueKey('graph-details')), findsOneWidget);
  }

  Future<void> fill(WidgetTester tester, String title, [String detail = '']) async {
    await tester.enterText(find.byKey(const ValueKey('graph-node-title')), title);
    await tester.enterText(find.byKey(const ValueKey('graph-node-detail')), detail);
    await tap(tester, 'graph-node-save');
  }

  testWidgets('a node is added by the button, edited, and the change taken back and done again', (tester) async {
    await open(tester);
    await tap(tester, 'graph-add-node');
    await fill(tester, 'Golgi', 'Sorts proteins.');
    var g = await shown(tester);
    expect(node(g, 'Golgi').detail, 'Sorts proteins.');
    expect(find.byKey(const ValueKey('graph-details')), findsOneWidget, reason: 'the new node is chosen');

    await tap(tester, 'graph-node-edit');
    await fill(tester, 'Golgi body', 'Packs proteins.');
    g = await shown(tester);
    expect(node(g, 'Golgi body').detail, 'Packs proteins.');

    await tap(tester, 'graph-undo');
    expect((await shown(tester)).nodes.map((n) => n.label), contains('Golgi'));
    await tap(tester, 'graph-undo');
    expect((await shown(tester)).nodes.map((n) => n.label), isNot(contains('Golgi')));
    await tap(tester, 'graph-redo');
    await tap(tester, 'graph-redo');
    expect((await shown(tester)).nodes.map((n) => n.label), contains('Golgi body'));
    await close(tester);
  });

  testWidgets('long press and double-click on empty space add a node there', (tester) async {
    await open(tester);
    var g = await shown(tester);
    final first = screen(tester, g, const Offset(150, -150));
    await tester.longPressAt(first);
    await settle(tester, 3);
    await fill(tester, 'Pressed');
    g = await shown(tester);
    expect((at(tester, g, 'Pressed') - first).distance, lessThan(3), reason: 'where it was pressed, and the picture did not jump');

    final second = screen(tester, g, const Offset(-250, 120));
    await tester.tapAt(second, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(second, kind: PointerDeviceKind.mouse);
    await settle(tester, 3);
    await fill(tester, 'Clicked');
    g = await shown(tester);
    expect((at(tester, g, 'Clicked') - second).distance, lessThan(3));

    // two taps far apart in time are two taps
    final third = screen(tester, g, const Offset(0, 0));
    await tester.tapAt(third);
    await tester.pump(const Duration(seconds: 1));
    await tester.tapAt(third);
    await settle(tester, 3);
    expect(find.byKey(const ValueKey('graph-node-title')), findsNothing);
    await close(tester);
  });

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse, PointerDeviceKind.stylus]) {
    testWidgets('a node is dragged with ${kind.name} without panning; beside the nodes the picture pans', (tester) async {
      await open(tester);
      var g = await shown(tester);
      final before = transform(tester).value.clone();
      final other = at(tester, g, 'Newton');
      final from = at(tester, g, 'Cells');
      final scale = before.getMaxScaleOnAxis();
      final gesture = await tester.startGesture(from, kind: kind);
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(10, 10));
        await tester.pump();
      }
      await gesture.up();
      await settle(tester);
      g = await shown(tester);
      expect(node(g, 'Cells').x, closeTo(-300 + 60 / scale, 0.1));
      expect(node(g, 'Cells').y, closeTo(-150 + 60 / scale, 0.1));
      expect((at(tester, g, 'Cells') - (from + const Offset(60, 60))).distance, lessThan(1));
      expect((at(tester, g, 'Newton') - other).distance, lessThan(1), reason: 'the picture stayed where it was');

      final empty = screen(tester, g, const Offset(150, -150));
      final panned = transform(tester).value.clone();
      final pan = await tester.startGesture(empty, kind: kind);
      for (var i = 0; i < 6; i++) {
        await pan.moveBy(const Offset(10, 10));
        await tester.pump();
      }
      await pan.up();
      await settle(tester, 3);
      expect(transform(tester).value, isNot(panned), reason: 'a drag beside the nodes pans');
      expect(node(await shown(tester), 'Cells').x, node(g, 'Cells').x);
      await close(tester);
    });
  }

  testWidgets('two fingers zoom although one is on a node, and no node moves', (tester) async {
    await open(tester);
    final g = await shown(tester);
    final scale = transform(tester).value.getMaxScaleOnAxis();
    final a = await tester.startGesture(at(tester, g, 'Cells'), pointer: 1);
    final b = await tester.startGesture(screen(tester, g, const Offset(100, -100)), pointer: 2);
    for (var i = 0; i < 6; i++) {
      await a.moveBy(const Offset(-15, 0));
      await b.moveBy(const Offset(15, 0));
      await tester.pump();
    }
    await a.up();
    await b.up();
    await settle(tester);
    expect(transform(tester).value.getMaxScaleOnAxis(), greaterThan(scale));
    expect(node(await shown(tester), 'Cells').x, -300);
    await close(tester);
  });

  testWidgets('a dragged node goes back with Reset position', (tester) async {
    await open(tester);
    final g = await shown(tester);
    await tester.dragFrom(at(tester, g, 'Cells'), const Offset(0, 120));
    await settle(tester);
    expect(node(await shown(tester), 'Cells').y, greaterThan(-150));
    await choose(tester, 'Cells');
    await tap(tester, 'graph-node-reset');
    expect(node(await shown(tester), 'Cells').y, -150);
    await close(tester);
  });

  testWidgets('a dragged node is pinned, the menu unpins it and pins it again', (tester) async {
    await open(tester);
    final g = await shown(tester);
    expect(node(g, 'Cells').pinned, isFalse);
    await tester.dragFrom(at(tester, g, 'Cells'), const Offset(0, 120));
    await settle(tester);
    expect(node(await shown(tester), 'Cells').pinned, isTrue);
    await choose(tester, 'Cells');
    await tap(tester, 'graph-node-unpin');
    expect(node(await shown(tester), 'Cells').pinned, isFalse);
    await choose(tester, 'Cells');
    await tap(tester, 'graph-node-pin');
    expect(node(await shown(tester), 'Cells').pinned, isTrue);
    await close(tester);
  });

  testWidgets('delete, the hidden list and restore; merge into another node', (tester) async {
    await open(tester);
    await choose(tester, 'Cells');
    await tap(tester, 'graph-node-delete');
    expect((await shown(tester)).nodes.map((n) => n.label), isNot(contains('Cells')));
    await tap(tester, 'graph-hidden');
    expect(find.text('Cells'), findsOneWidget);
    await tester.tap(find.text('Restore'));
    await settle(tester);
    expect(find.text('Nothing is hidden.'), findsOneWidget);
    Navigator.pop(tester.element(find.text('Nothing is hidden.')));
    await settle(tester, 3);
    expect((await shown(tester)).nodes.map((n) => n.label), contains('Cells'));

    await choose(tester, 'Cells');
    await tap(tester, 'graph-node-merge');
    await tap(tester, 'graph-pick-f3');
    final g = await shown(tester);
    expect(g.nodes.map((n) => n.label), isNot(contains('Cells')));
    expect(joined(g, 'Newton', 'Ribosomes'), isTrue);
    await close(tester);
  });

  testWidgets('links are added by picking, by dragging and by two taps, and removed', (tester) async {
    await open(tester);
    await choose(tester, 'Cells');
    await tap(tester, 'graph-node-link');
    await tap(tester, 'graph-pick-f3');
    expect(joined(await shown(tester), 'Cells', 'Newton'), isTrue);
    await tap(tester, 'graph-unlink-f3');
    expect(joined(await shown(tester), 'Cells', 'Newton'), isFalse);

    await tap(tester, 'graph-add-link');
    var g = await shown(tester);
    await tester.dragFrom(at(tester, g, 'Cells'), at(tester, g, 'Force') - at(tester, g, 'Cells'));
    await settle(tester);
    g = await shown(tester);
    expect(joined(g, 'Cells', 'Force'), isTrue);
    expect(node(g, 'Cells').x, -300, reason: 'a link is drawn, nothing moves');

    await tester.tapAt(at(tester, g, 'Ribosomes'));
    await settle(tester, 3);
    await tester.tapAt(at(tester, g, 'Newton'));
    await settle(tester);
    expect(joined(await shown(tester), 'Ribosomes', 'Newton'), isTrue);
    await close(tester);
  });

  testWidgets('a node is moved to a topic; topics are added, renamed, merged and deleted', (tester) async {
    await open(tester);
    await tap(tester, 'graph-add-topic');
    await tester.enterText(find.byKey(const ValueKey('graph-topic-name')), 'Mine');
    await tap(tester, 'graph-topic-save');
    var g = await shown(tester);
    expect([for (final c in g.clusters) c.label], ['cells', 'forces', 'Mine']);

    await choose(tester, 'Cells');
    await tap(tester, 'graph-node-topic');
    await tester.tap(find.widgetWithText(ListTile, 'Mine').last);
    await settle(tester);
    g = await shown(tester);
    expect(g.clusters[node(g, 'Cells').cluster].label, 'Mine');

    await tester.tap(find.byTooltip('Close').first);
    await settle(tester, 3);
    await tap(tester, 'graph-topic-menu-1');
    await tap(tester, 'graph-topic-rename');
    await tester.enterText(find.byKey(const ValueKey('graph-topic-name')), 'Mechanics');
    await tap(tester, 'graph-topic-save');
    expect((await shown(tester)).clusters[1].label, 'Mechanics');

    await tap(tester, 'graph-topic-menu-1');
    await tap(tester, 'graph-topic-merge');
    await tester.tap(find.widgetWithText(ListTile, 'cells').last);
    await settle(tester);
    g = await shown(tester);
    expect([for (final c in g.clusters) c.label], ['cells', 'Mine']);
    expect(g.clusters[node(g, 'Newton').cluster].label, 'cells');

    await tap(tester, 'graph-topic-menu-1');
    await tap(tester, 'graph-topic-delete');
    g = await shown(tester);
    expect([for (final c in g.clusters) c.label], ['cells']);
    expect(g.clusters[node(g, 'Cells').cluster].label, 'cells', reason: 'a made node of a deleted own topic is back where it was made');
    await close(tester);
  });

  testWidgets('the hub of a topic has the actions of the topic', (tester) async {
    await open(tester);
    await choose(tester, 'forces');
    await tap(tester, 'graph-hub-add');
    await fill(tester, 'Momentum');
    var g = await shown(tester);
    expect(g.clusters[node(g, 'Momentum').cluster].label, 'forces');
    await tester.tap(find.byTooltip('Close').first);
    await settle(tester, 3);
    await choose(tester, 'forces');
    await tap(tester, 'graph-hub-delete');
    g = await shown(tester);
    expect([for (final c in g.clusters) c.label], ['cells']);
    await close(tester);
  });

  testWidgets('edits that no longer fit are told, and can be attached, kept or discarded', (tester) async {
    await open(tester, edit: false);
    await tester.runAsync(() async {
      final d = (await service.doc(id))!;
      await service.edits.editNode(d, 'f1', title: 'Powerhouse');
      await service.edits.editNode(d, 'f2', title: 'Builders');
      await service.edits.editNode(d, 'f3', title: 'First law');
      // made again with three of the facts gone
      await repo.knowledge.saveGraph(name: 'g', mode: 'facts', folderId: null, replace: id, payload: _graph(facts: const [('A', 'Quite another thing about rivers.'), ('B', 'Something else about mountains.'), ('C', 'A third matter, of the weather.'), ('Force', 'Force equals mass times acceleration.')]).encode());
    });
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(home: GraphView(service: service, onOpen: (_, _) {})));
    await settle(tester);
    expect(find.text('3 edits no longer fit'), findsOneWidget);

    await tap(tester, 'graph-unmatched-review');
    expect(find.text('Powerhouse'), findsOneWidget);
    await tap(tester, 'graph-lost-attach-0');
    await tap(tester, 'graph-pick-f1');
    await tap(tester, 'graph-lost-keep-0');
    await tap(tester, 'graph-lost-discard-0');
    expect(find.text('Everything fits again.'), findsOneWidget);
    final r = (await tester.runAsync(() => service.loadEdited(id)))!;
    expect(r.unmatched, isEmpty);
    expect(r.graph.nodes.where((n) => n.id.startsWith('u:')), hasLength(1));
    expect(find.byKey(const ValueKey('graph-unmatched')), findsNothing);
    await close(tester);
  });

  testWidgets('with the AI off a blank graph is made and filled by hand, and nothing is generated', (tester) async {
    tester.view.physicalSize = const Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    aiOn = false;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      await db.delete('saved_graphs');
      service = GraphService(NoteRepository(db), enabled: () => aiOn);
    });
    await tester.pumpWidget(MaterialApp(home: GraphView(service: service, onOpen: (_, _) {})));
    await settle(tester);
    expect(find.byKey(const ValueKey('graph-generate')), findsNothing);
    await tap(tester, 'graph-blank');
    id = service.selectedId!;
    expect(find.byKey(const ValueKey('graph-new')), findsNothing);
    expect(find.byKey(const ValueKey('graph-new-blank')), findsOneWidget);
    expect(find.byKey(const ValueKey('graph-writer')), findsNothing);
    await tap(tester, 'graph-empty-add');
    await fill(tester, 'Leaf');
    expect(canvas, findsOneWidget);
    expect((await shown(tester)).nodes.single.label, 'Leaf');
    expect(find.byKey(const ValueKey('graph-study-quiz')), findsNothing);

    await tap(tester, 'graph-library');
    await tap(tester, 'graph-library-blank');
    expect(service.graphs, hasLength(2));
    await close(tester);
  });

  testWidgets('the Maps tab of the hub makes a blank graph without AI, at 400 px', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      await db.delete('saved_graphs');
      repo = NoteRepository(db);
      service = GraphService(repo, enabled: () => false);
    });
    final opened = <int>[];
    await tester.pumpWidget(MaterialApp(home: LearningHub(repository: repo, maps: service, onOpenGraph: opened.add)));
    await settle(tester);
    await tap(tester, 'hub-tab-maps');
    expect(find.byKey(const ValueKey('hub-new-map')), findsNothing, reason: 'nothing is generated with the AI off');
    await tap(tester, 'hub-new-blank-map');
    expect(opened, [service.graphs.single.id]);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('at 400 px everything is reachable and nothing overflows', (tester) async {
    await open(tester, size: const Size(400, 800));
    expect(tester.takeException(), isNull);
    var g = await shown(tester);
    final from = at(tester, g, 'Cells');
    await tester.dragFrom(from, const Offset(0, 50));
    await settle(tester);
    expect(node(await shown(tester), 'Cells').y, greaterThan(-150));
    await tap(tester, 'graph-add-node');
    await fill(tester, 'Golgi', 'Sorts proteins.');
    expect(tester.takeException(), isNull);
    for (final key in ['graph-node-edit', 'graph-node-link', 'graph-node-merge', 'graph-node-topic', 'graph-node-reset']) {
      await tester.scrollUntilVisible(find.byKey(ValueKey(key)), 40, scrollable: find.descendant(of: find.byKey(const ValueKey('graph-details')), matching: find.byType(Scrollable)).first);
    }
    await tap(tester, 'graph-node-merge');
    expect(tester.takeException(), isNull);
    await tap(tester, 'graph-pick-f1');
    await tap(tester, 'graph-hidden');
    expect(tester.takeException(), isNull);
    Navigator.pop(tester.element(find.text('Restore')));
    await settle(tester, 3);
    await tap(tester, 'graph-edit-done');
    expect(find.byKey(const ValueKey('graph-edit-bar')), findsNothing);
    await close(tester);
  });
}
