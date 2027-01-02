import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/concept_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/learning_sync.dart';
import 'package:notes/graph/concept_model.dart';
import 'package:notes/graph/graph_edit_store.dart';
import 'package:notes/graph/graph_edits.dart';
import 'package:notes/graph/graph_export.dart';
import 'package:notes/graph/graph_model.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notes/review/kept_graphs.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

const _sentences = [
  ('Cells', 'The mitochondria make the energy of the cell by breaking down sugar.', 'bio', 0),
  ('Ribosomes', 'Ribosomes build proteins from amino acids inside the cell.', 'bio', 0),
  ('Membrane', 'The cell membrane lets water pass but holds back large molecules.', 'bio', 1),
  ('Newton', 'A body at rest stays at rest until a force acts on it.', 'phys', 0),
  ('Force', 'Force equals mass times acceleration for a body of constant mass.', 'phys', 1),
  ('Energy', 'Kinetic energy grows with the square of the speed of a body.', 'phys', 2),
];

/// A graph of facts: topic 0 the first three, topic 1 the others, each with a hub. [from] numbers the facts (as a rebuild does).
KnowledgeGraph _graph({int from = 1, List<(String, String, String, int)> facts = _sentences, List<String> topics = const ['cells', 'forces']}) {
  final nodes = <GraphNode>[
    for (var i = 0; i < facts.length; i++)
      GraphNode(id: 'f${from + i}', kind: GraphNodeKind.fact, label: facts[i].$1, detail: facts[i].$2, noteId: facts[i].$3, page: facts[i].$4, cluster: facts[i].$3 == 'bio' ? 0 : 1, x: i * 100.0, y: i * 10.0),
  ];
  final edges = <GraphEdge>[const GraphEdge(0, 1, 0.8, GraphEdgeKind.similar), const GraphEdge(1, 2, 0.7, GraphEdgeKind.similar), const GraphEdge(3, 4, 0.9, GraphEdgeKind.similar), const GraphEdge(2, 5, 0.5, GraphEdgeKind.similar)];
  for (var c = 0; c < topics.length; c++) {
    final members = [for (var i = 0; i < facts.length; i++) if (nodes[i].cluster == c) i];
    final hub = nodes.length;
    nodes.add(GraphNode(id: 'topic:$c', kind: GraphNodeKind.topic, label: topics[c], cluster: c, size: 2));
    for (final m in members) {
      edges.add(GraphEdge(hub, m, 0.6, GraphEdgeKind.member));
    }
  }
  return KnowledgeGraph(mode: 'facts', builtAt: DateTime(2026), nodes: nodes, edges: edges, clusters: [for (var c = 0; c < topics.length; c++) GraphCluster(c, topics[c], 3)]);
}

GraphNode _node(KnowledgeGraph g, String label) => g.nodes.firstWhere((n) => n.label == label);

bool _joined(KnowledgeGraph g, String a, String b) => g.edges.any((e) => {g.nodes[e.a].label, g.nodes[e.b].label}.containsAll([a, b]) && e.kind != GraphEdgeKind.member);

void main() {
  setUpAll(AppDatabase.initFfi);

  late Database db;
  late GraphEditStore store;
  final raw = _graph();
  final GraphDoc doc = (uid: 'abc', raw: raw);

  setUp(() async {
    db = await AppDatabase.open(path: inMemoryDatabasePath);
    store = GraphEditStore(LearningRepository(db));
  });
  tearDown(() => db.close());

  /// Every kind of edit.
  Future<void> editAll([GraphDoc? on]) async {
    final d = on ?? doc;
    await store.editNode(d, 'f1', title: 'Powerhouse', detail: 'Mine.');
    await store.deleteNode(d, 'f2');
    await store.merge(d, 'f4', 'f5');
    await store.link(d, 'f1', 'f6');
    await store.unlink(d, 'f3', 'f6');
    await store.moveNode(d, 'f3', 12.345, -7);
    await store.moveToTopic(d, 'f6', 'r0');
    await store.renameTopic(d, 'r1', 'Mechanics');
    final own = await store.addTopic(d, 'Mine');
    final added = await store.addNode(d, title: 'Golgi', detail: 'Sorts proteins.', topic: own.key);
    await store.link(d, added.id, 'f1');
  }

  void expectAll(GraphEditResult r) {
    final g = r.graph;
    final labels = {for (final n in g.nodes) if (n.kind != GraphNodeKind.topic) n.label};
    expect(labels, {'Powerhouse', 'Membrane', 'Force', 'Energy', 'Golgi'});
    expect(_node(g, 'Powerhouse').detail, 'Mine.');
    expect(_joined(g, 'Powerhouse', 'Energy'), isTrue);
    expect(_joined(g, 'Golgi', 'Powerhouse'), isTrue);
    expect((_node(g, 'Membrane').x, _node(g, 'Membrane').y), (12.35, -7));
    expect([for (final c in g.clusters) c.label], ['cells', 'Mechanics', 'Mine']);
    expect([for (var i = 0; i < g.clusters.length; i++) g.clusters[i].id], [0, 1, 2]);
    expect(_node(g, 'Energy').cluster, 0);
    expect(_node(g, 'Golgi').cluster, 2);
    expect(g.nodes.where((n) => n.kind == GraphNodeKind.topic).length, 3);
  }

  test('edits show, and the made graph stays as it was', () async {
    final before = raw.encode();
    await editAll();
    expectAll(await store.load(doc));
    expect(raw.encode(), before);
    final r = await store.load(doc);
    expect(r.unmatched, isEmpty);
    expect(r.hidden.map((h) => h.what).toSet(), {GraphEditWhat.deleted, GraphEditWhat.merged, GraphEditWhat.unlinked});
    expect(() => r.graph.encode(), throwsA(isA<AssertionError>()));
    expect(graphToJson(r.graph, name: 'g'), contains('"user"'));
    expect(graphToSvg(r.graph, name: 'g'), contains('Powerhouse'));
  });

  test('the same graph and rows give the same picture, in any order', () async {
    await editAll();
    final rows = await store.rows('abc');
    String shape(GraphEditResult r) => graphToJson(r.graph, name: 'g');
    expect(shape(applyGraphEdits(raw, rows.reversed)), shape(applyGraphEdits(raw, rows)));
    expect(identical(applyGraphEdits(raw, const []).graph, raw), isTrue);
  });

  test('a graph made again with new ids and slightly other words keeps the edits', () async {
    // (four facts in a topic: one reworded still leaves them alike enough)
    final facts = [
      ..._sentences,
      ('Nucleus', 'The nucleus holds the genetic material of the cell.', 'bio', 2),
      ('Momentum', 'Momentum is conserved when no outside force acts.', 'phys', 3),
    ];
    await editAll((uid: 'abc', raw: _graph(facts: facts)));
    facts[0] = ('Cells', 'The mitochondria make the energy of a cell by breaking down sugar.', 'bio', 0);
    final GraphDoc again = (uid: 'abc', raw: _graph(from: 100, facts: facts, topics: ['cell biology', 'motion']));
    final r = await store.load(again);
    expect(r.unmatched, isEmpty);
    expect(_node(r.graph, 'Powerhouse').id, 'f100');
    expect([for (final c in r.graph.clusters) c.label], ['cell biology', 'Mechanics', 'Mine']);

    // reading wrote nothing; the next edit brings the anchors up to date
    final old = await store.rows('abc');
    // (the id as a whole: the random ids of the rows can have these letters in them)
    expect(old.any((x) => '${x.data}'.contains('id: f100,')), isFalse);
    await store.editNode(again, 'f102', title: 'Skin');
    expect((await store.rows('abc')).any((x) => '${x.data}'.contains('id: f100,')), isTrue);
    expect((await store.load(again)).unmatched, isEmpty);
  });

  group('edits that no longer fit', () {
    /// The first fact is gone, another one came.
    GraphDoc without() {
      final facts = [..._sentences];
      facts[0] = ('Nucleus', 'The nucleus holds the genetic material.', 'bio', 0);
      return (uid: 'abc', raw: _graph(from: 50, facts: facts));
    }

    setUp(() async {
      await store.editNode(doc, 'f1', title: 'Powerhouse');
      await store.link(doc, 'f1', 'f6');
    });

    test('are told with what they were about', () async {
      final r = await store.load(without());
      final lost = r.unmatched.single;
      expect((lost.title, lost.newTitle, lost.noteId, lost.page), ('Cells', 'Powerhouse', 'bio', 0));
      expect(lost.detail, _sentences[0].$2);
      expect(lost.what, {GraphEditWhat.renamed, GraphEditWhat.linked});
      expect(r.unmatchedCount, 2);
      // editing something else keeps them
      await store.deleteNode(without(), 'f52');
      expect((await store.load(without())).unmatchedCount, 2);
    });

    test('can be attached to another node, and taken back', () async {
      final d = without();
      final lost = (await store.load(d)).unmatched.single;
      final change = await store.attach(d, lost, 'f50');
      final r = await store.load(d);
      expect(r.unmatched, isEmpty);
      expect(_node(r.graph, 'Powerhouse').id, 'f50');
      expect(_joined(r.graph, 'Powerhouse', 'Energy'), isTrue);
      await store.undo(d, change);
      expect((await store.load(d)).unmatchedCount, 2);
    });

    test('can become a node of the person own', () async {
      final d = without();
      final made = await store.keepAsOwn(d, (await store.load(d)).unmatched.single);
      final r = await store.load(d);
      expect(r.unmatched, isEmpty);
      final n = r.graph.nodes.firstWhere((n) => n.id == made.id);
      expect((n.label, n.detail, n.noteId), ('Powerhouse', _sentences[0].$2, 'bio'));
      expect(_joined(r.graph, 'Powerhouse', 'Energy'), isTrue);
    });

    test('can be discarded', () async {
      final d = without();
      await store.discard(d, (await store.load(d)).unmatched.single);
      expect((await store.load(d)).unmatched, isEmpty);
      expect(await store.rows('abc'), isEmpty);
    });

    test('a topic that is gone is told too, and can be kept', () async {
      await store.removeAll('abc');
      await store.renameTopic(doc, 'r0', 'Biology');
      final GraphDoc other = (
        uid: 'abc',
        raw: _graph(facts: [for (var i = 0; i < _sentences.length; i++) i < 3 ? ('X$i', 'Another sentence number $i about other things.', 'bio', 0) : _sentences[i]]),
      );
      final lost = (await store.load(other)).unmatched.single;
      expect((lost.isTopic, lost.title, lost.newTitle), (true, 'cells', 'Biology'));
      await store.keepAsOwn(other, lost);
      final r = await store.load(other);
      expect(r.unmatched, isEmpty);
      expect([for (final c in r.graph.clusters) c.label], contains('Biology'));
    });
  });

  test('a small topic with the same name is still found when one of its facts is reworded; under another name it is not', () async {
    await store.renameTopic(doc, 'r0', 'Biology');
    final facts = [..._sentences];
    facts[0] = ('Cells', 'Something quite different about the powerhouse of living things.', 'bio', 0);
    // (two of three members stay: half of all, less than the share needed under another name)
    final same = await store.load((uid: 'abc', raw: _graph(facts: facts)));
    expect(same.unmatched, isEmpty);
    expect(same.graph.clusters.first.label, 'Biology');
    final other = await store.load((uid: 'abc', raw: _graph(facts: facts, topics: ['cell biology', 'forces'])));
    expect(other.unmatched.single.isTopic, isTrue);
  });

  test('a node is pinned by being moved or from the menu, stays pinned over a reload, and unpinning keeps its place', () async {
    expect((await store.load(doc)).graph.nodes.any((n) => n.pinned), isFalse);
    await store.moveNode(doc, 'f3', 12.5, -7);
    var g = (await store.load(doc)).graph;
    expect(_node(g, 'Membrane').pinned, isTrue);
    expect(_node(g, 'Membrane').x, 12.5);
    // a move that does not pin (what an older version wrote) is placed but not pinned
    await store.moveNode(doc, 'f4', 1, 2, pin: false);
    expect(_node(g = (await store.load(doc)).graph, 'Newton').pinned, isFalse);
    await store.pinNode(doc, 'f4', 1, 2);
    expect(_node((await store.load(doc)).graph, 'Newton').pinned, isTrue);
    await store.unpinNode(doc, 'f3');
    g = (await store.load(doc)).graph;
    expect(_node(g, 'Membrane').pinned, isFalse);
    expect(_node(g, 'Membrane').x, 12.5);
    // the hub of a topic pins too, and a reset lets both go
    final hub = g.nodes.firstWhere((n) => n.kind == GraphNodeKind.topic);
    await store.moveNode(doc, hub.id, 5, 6);
    expect((await store.load(doc)).graph.nodes.firstWhere((n) => n.kind == GraphNodeKind.topic && n.x == 5).pinned, isTrue);
    await store.resetPosition(doc, 'f4');
    expect(_node((await store.load(doc)).graph, 'Newton').pinned, isFalse);
    // taking the pin back is one step
    final change = await store.pinNode(doc, 'f5', 3, 3);
    await store.undo(doc, change);
    expect(_node((await store.load(doc)).graph, 'Force').pinned, isFalse);
  });

  test('the pin is in the synced row, and rows without it still read as before', () async {
    await store.moveNode(doc, 'f3', 1, 2);
    final row = (await store.rows('abc')).single;
    expect(row.data['pin'], isTrue);
    final old = LearningItem(id: row.id, grp: row.grp, kind: row.kind, data: {...row.data}..remove('pin'), hlc: row.hlc, updatedAt: row.updatedAt);
    final r = applyGraphEdits(raw, [old]);
    expect(_node(r.graph, 'Membrane').x, 1);
    expect(_node(r.graph, 'Membrane').pinned, isFalse);
    expect(applyGraphEdits(raw, [row]).graph.nodes.where((n) => n.pinned), hasLength(1));
  });

  test('every edit can be taken back', () async {
    final made = graphToJson((await store.load(doc)).graph, name: 'g');
    final changes = [
      await store.editNode(doc, 'f1', title: 'Powerhouse'),
      await store.deleteNode(doc, 'f2'),
      await store.merge(doc, 'f4', 'f5'),
      await store.link(doc, 'f1', 'f6'),
      await store.unlink(doc, 'f4', 'f5'),
      await store.moveNode(doc, 'f3', 1, 2),
      await store.moveToTopic(doc, 'f6', null),
      await store.mergeTopics(doc, 'r1', 'r0'),
      await store.deleteTopic(doc, 'r0'),
    ];
    for (final c in changes.reversed) {
      await store.undo(doc, c);
    }
    expect(graphToJson((await store.load(doc)).graph, name: 'g'), made);
    // and what is hidden can be brought back one by one
    await store.deleteNode(doc, 'f2');
    await store.restore(doc, (await store.load(doc)).hidden.single.rowId);
    expect(await store.rows('abc'), isEmpty);
  });

  test('two devices come to the same edits', () async {
    final dir = await Directory.systemTemp.createTemp('graph-edits-');
    final b = await AppDatabase.open(path: '${dir.path}/b.db');
    addTearDown(() => deleteTree(dir));
    addTearDown(b.close);
    final there = GraphEditStore(LearningRepository(b));
    await store.editNode(doc, 'f1', title: 'Powerhouse');
    await there.addNode(doc, title: 'Golgi');
    final one = LearningSync(db), two = LearningSync(b);
    const group = 'g:abc';
    await two.applyRows(group, await one.rows(group));
    await one.applyRows(group, await two.rows(group));
    expect(await one.digests(), await two.digests());
    expect(graphToJson((await store.load(doc)).graph, name: 'g'), graphToJson((await there.load(doc)).graph, name: 'g'));
    expect((await there.load(doc)).graph.nodes.map((n) => n.label), containsAll(['Powerhouse', 'Golgi']));
  });

  group('concepts', () {
    GraphNode concept(String id, String label, {List<String> names = const [], int cluster = -1}) => GraphNode(
          id: id,
          kind: GraphNodeKind.concept,
          label: label,
          detail: 'What $label is.',
          noteId: 'bio',
          cluster: cluster,
          places: [for (final name in [label, ...names]) GraphPlace(noteId: 'bio', quote: name, name: name)],
        );
    const says = GraphRelation(ConceptRelation.requires, evidence: [GraphEvidence(noteId: 'bio', quote: 'needs it')]);
    KnowledgeGraph made(List<GraphNode> nodes, [List<GraphEdge> edges = const []]) =>
        KnowledgeGraph(mode: 'concepts', builtAt: DateTime(2026), nodes: nodes, edges: edges, clusters: const []);
    final first = made(
      [concept('c:a', 'Heap'), concept('c:b', 'Priority queue', names: ['PQ']), concept('c:c', 'Array')],
      const [GraphEdge(0, 2, 0.7, GraphEdgeKind.relation, [says]), GraphEdge(1, 2, 0.7, GraphEdgeKind.relation, [GraphRelation(ConceptRelation.isA)])],
    );
    final GraphDoc doc = (uid: 'con', raw: first);
    late GraphEditStore store;
    late ConceptRepository concepts;
    setUp(() {
      concepts = ConceptRepository(db);
      store = GraphEditStore(LearningRepository(db), concepts);
    });

    test('edits find a concept made again by its key, and else by any of its names', () async {
      await store.editNode(doc, 'c:a', title: 'My heap');
      await store.editNode(doc, 'c:b', detail: 'Mine.');
      final again = made([concept('c:a', 'Heap'), concept('c:new', 'PQ', names: ['priority queue'])]);
      final r = await store.load((uid: 'con', raw: again));
      expect(r.unmatched, isEmpty);
      expect(_node(r.graph, 'My heap').id, 'c:a');
      expect(_node(r.graph, 'PQ').detail, 'Mine.');
    });

    test('a line taken out after a merge is recorded under every name of both ends, and restoring takes that back', () async {
      final note = await NoteRepository(db).createNote(title: 'Bio');
      await concepts.replaceNote(note, 1, 'lexical', 'c1', [for (final name in ['Heap', 'Priority queue', 'PQ', 'Array']) ConceptMention(noteId: note, name: name, quote: name)], const []);
      await store.merge(doc, 'c:b', 'c:a');
      await store.unlink(doc, 'c:a', 'c:c');
      expect((await concepts.wrong()).map((w) => (w.from, w.kind, w.to)).toSet(), {
        ('heap', ConceptRelation.requires, 'array'),
        ('priority queue', ConceptRelation.isA, 'array'),
        ('pq', ConceptRelation.isA, 'array'),
      });
      final off = (await store.load(doc)).hidden.firstWhere((h) => h.what == GraphEditWhat.unlinked);
      await store.restore(doc, off.rowId);
      expect(await concepts.wrong(), isEmpty);
    });

    test('a merge unites names and places, keeps what the lines state, is told to the concept layer, and is taken back', () async {
      // (an answer is kept only for names that a note mentions)
      final note = await NoteRepository(db).createNote(title: 'Bio');
      await concepts.replaceNote(note, 1, 'lexical', 'c1', [for (final name in ['Heap', 'Priority queue']) ConceptMention(noteId: note, name: name, kind: ConceptKind.concept, definition: '', quote: name)], const []);
      final change = await store.merge(doc, 'c:b', 'c:a');
      final g = (await store.load(doc)).graph;
      final heap = _node(g, 'Heap');
      expect(heap.aliases, containsAll(['PQ', 'Priority queue']));
      expect(heap.places, hasLength(3));
      final line = g.edges.single;
      expect(line.kind, GraphEdgeKind.relation);
      expect(line.relations.map((r) => r.kind).toSet(), {ConceptRelation.requires, ConceptRelation.isA});
      expect((await concepts.answers()).map((a) => (a.nameA, a.nameB, a.same)), [('heap', 'priority queue', true)]);

      // made again, the two being one concept now: the merge is not told as one that no longer fits
      final one = made([concept('c:a', 'Heap', names: ['Priority queue'])]);
      expect((await store.load((uid: 'con', raw: one))).unmatched, isEmpty);

      await store.undo(doc, change);
      expect(await concepts.answers(), isEmpty);
      expect((await store.load(doc)).graph.nodes, hasLength(3));
    });
  });

  group('the service', () {
    late GraphService service;
    setUp(() => service = GraphService(NoteRepository(db)));
    tearDown(() => service.dispose());

    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

    test('shows the edits, keeps the made graph, and forgets them with the graph', () async {
      final id = await NoteRepository(db).knowledge.saveGraph(name: 'g', mode: 'facts', folderId: null, payload: raw.encode());
      await service.refresh(force: true);
      final d = (await service.doc(id))!;
      var told = 0;
      service.addListener(() => told++);
      await service.edits.editNode(d, 'f1', title: 'Powerhouse');
      await settle();
      expect(told, greaterThan(0));
      expect(service.editRevision(d.uid), greaterThan(0));
      expect(_node((await service.load(id))!, 'Powerhouse').id, 'f1');
      expect(_node((await service.loadRaw(id))!, 'Cells').id, 'f1');
      expect(await NoteRepository(db).knowledge.loadGraph(id), raw.encode());
      await service.remove(id);
      expect(await service.edits.rows(d.uid), isEmpty);
    });

    test('a blank graph is filled by hand and seen by the topic views', () async {
      final id = await service.createBlank();
      expect(service.graphs.single.name, 'New graph');
      final d = (await service.doc(id))!;
      expect(d.raw.embedder, manualEmbedder);
      final kept = KeptGraphs.of(service);
      void listen() {}
      kept.addListener(listen);
      addTearDown(() => kept.removeListener(listen));
      await kept.reload();
      expect(kept.graphs.single.graph.nodes, isEmpty);
      final topic = await service.edits.addTopic(d, 'Plants');
      await service.edits.addNode(d, title: 'Leaf', topic: topic.key);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(kept.graphs.single.graph.clusters.single.label, 'Plants');
      expect(kept.graphs.single.graph.nodes.length, 2);
      await expectLater(service.generate('facts', replace: id), completion(isNull));
    });
  });
}
