import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/concept_repository.dart';
import 'package:notes/data/locked_graphs.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/graph/concept_graph.dart';
import 'package:notes/graph/concept_merge.dart';
import 'package:notes/graph/concept_model.dart';
import 'package:notes/graph/graph_builder.dart';
import 'package:notes/graph/graph_model.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'fact_writer_fake.dart';

ConceptMention _m(String note, String name, [String definition = '']) =>
    ConceptMention(noteId: note, page: 0, name: name, kind: ConceptKind.concept, definition: definition, quote: 'quote of $name in $note');

ConceptRelationRow _r(String note, String from, ConceptRelation kind, String to) =>
    ConceptRelationRow(noteId: note, page: 0, from: from, kind: kind, to: to, quote: '$from ${kind.name} $to ($note)');

final _mentions = [
  _m('secret', 'Binary search tree (BST)', 'SECRETDEF of the tree'),
  _m('open', 'binary search trees', 'A tree kept in order'),
  _m('secret', 'SECRETTHING', 'hidden'),
  _m('open', 'Heap', 'A tree ordered by priority'),
  _m('open', 'Array'),
  _m('open', 'Lonely'),
  _m('open', 'Node', 'A part of a tree'),
];

final _rows = [
  _r('secret', 'BST', ConceptRelation.requires, 'Node'),
  _r('open', 'Node', ConceptRelation.requires, 'binary search tree'),
  _r('open', 'BST', ConceptRelation.requires, 'Node'),
  _r('open', 'BST', ConceptRelation.contrastsWith, 'Heap'),
  _r('open', 'Heaps', ConceptRelation.usedFor, 'Array'),
  _r('secret', 'SECRETTHING', ConceptRelation.isA, 'BST'),
];

KnowledgeGraph _graph() {
  final data = conceptGraphData(mergeConcepts(_mentions, thresholds: ConceptThresholds.lexical).concepts, _rows);
  return buildGraph('concepts', data.inputs, relations: data.relations, settings: const GraphSettings(similarCap: 2, similarWeight: 0.5, neighbours: 2));
}

GraphNode _node(KnowledgeGraph g, String name) => g.nodes.firstWhere((n) => n.kind == GraphNodeKind.concept && (n.label == name || n.aliases.contains(name)));

GraphEdge _edge(KnowledgeGraph g, String a, String b) {
  final i = g.nodes.indexOf(_node(g, a)), j = g.nodes.indexOf(_node(g, b));
  return g.edges.singleWhere((e) => {e.a, e.b}.containsAll([i, j]));
}

void main() {
  setUpAll(AppDatabase.initFfi);

  group('the graph of concepts', () {
    test('leaves a relation the person took out, under any of the names, and keeps the concepts', () {
      final concepts = mergeConcepts(_mentions, thresholds: ConceptThresholds.lexical).concepts;
      ConceptWrong wrong(String from, ConceptRelation kind, String to) => (from: from, fromScope: '', kind: kind, to: to, toScope: '');
      final all = conceptGraphData(concepts, _rows);
      final cut = conceptGraphData(concepts, _rows, wrong: [
        wrong('binary search tree', ConceptRelation.requires, 'node'),
        // (a contrast reads either way round, what something requires does not)
        wrong('heap', ConceptRelation.contrastsWith, 'binary search trees'),
        wrong('heap', ConceptRelation.usedFor, 'array'),
      ]);
      String said(GraphLink l) => '${l.relation.kind.name} ${l.relation.evidence.single.quote}';
      expect(all.relations.map(said).toSet().difference(cut.relations.map(said).toSet()), {
        'requires BST requires Node (secret)',
        'requires BST requires Node (open)',
        'contrastsWith BST contrastsWith Heap (open)',
        'usedFor Heaps usedFor Array (open)',
      });
      // (Array is there for its relation alone, and stays)
      expect(cut.inputs.map((i) => i.id), all.inputs.map((i) => i.id));
      // the wrong way round, or another type, takes nothing
      expect(conceptGraphData(concepts, _rows, wrong: [wrong('array', ConceptRelation.usedFor, 'heap'), wrong('heap', ConceptRelation.causes, 'array')]).relations, hasLength(all.relations.length));
    });

    test('has a node for each concept worth one, the same after every build', () {
      final g = _graph();
      final concepts = g.nodes.where((n) => n.kind == GraphNodeKind.concept).toList();
      expect(concepts, hasLength(5), reason: 'the one mentioned once with no definition and no relation is left out');
      expect(concepts.where((n) => n.label == 'Lonely'), isEmpty);
      final tree = _node(g, 'BST');
      expect(tree.id, startsWith('c:'));
      expect(tree.id, _node(_graph(), 'BST').id);
      expect(tree.places.map((p) => p.noteId).toSet(), {'secret', 'open'});
      expect(_node(g, 'Array').detail, isEmpty);
    });

    test('a pair has one line with all its relations, each with its direction and the words of every note', () {
      final g = _graph();
      final edge = _edge(g, 'BST', 'Node');
      expect(edge.kind, GraphEdgeKind.relation);
      final from = g.nodes.indexOf(_node(g, 'BST'));
      expect({for (final r in edge.relations) (r.kind, (r.reversed ? edge.b : edge.a) == from): r.evidence.length},
          {(ConceptRelation.requires, true): 2, (ConceptRelation.requires, false): 1});
      expect(g.relationsOf(from).where((r) => g.nodes[r.other].label == 'Node').map((r) => r.from).toSet(), {true, false});
    });

    test('is written so that it is read back the same, and notes and facts are written as before', () {
      final text = _graph().encode();
      expect(KnowledgeGraph.decode(text)!.encode(), text);
      final facts = KnowledgeGraph(
        mode: 'facts',
        builtAt: DateTime(2026),
        nodes: [GraphNode(id: 'f1', kind: GraphNodeKind.fact, label: 'a')],
        edges: const [GraphEdge(0, 0, 1, GraphEdgeKind.similar)],
        clusters: const [],
      ).encode();
      final json = jsonDecode(facts) as Map;
      expect((json['nodes'] as List).single, hasLength(11));
      expect((json['edges'] as List).single, hasLength(4));
    });

    test('says what can be asked about: definitions and the words of relations, each once', () {
      final sentences = [for (final s in _graph().statements()) s.sentence];
      expect(sentences.toSet(), hasLength(sentences.length));
      expect(sentences, containsAll(['SECRETDEF of the tree', 'A part of a tree', 'BST contrastsWith Heap (open)']));
    });

    test('without a locked note nothing of it stays, and what two notes share keeps what the other says', () {
      final left = graphWithout(_graph().encode(), {'secret'})!;
      expect(left, isNot(contains('SECRET')));
      expect(left, isNot(contains('secret')));
      final g = KnowledgeGraph.decode(left)!;
      final tree = _node(g, 'binary search trees');
      expect((tree.detail, tree.noteId), ('A tree kept in order', 'open'));
      expect(tree.aliases, isNot(contains('BST')));
      expect(_edge(g, 'binary search trees', 'Node').relations.map((r) => r.evidence.length), [1, 1]);
      expect(g.clusters.map((c) => c.label), isNot(contains('Binary search tree')));
      expect(graphWithout(left, {'secret'}), isNull);
    });
  });

  test('generated from notes: concepts are found, joined and kept, and made again without a model', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    for (final t in ['saved_graphs', 'graph_versions', 'concept_mentions', 'concept_relations', 'concept_state', 'concept_same', 'concept_wrong', 'sync_tombstones']) {
      await db.delete(t);
    }
    final repo = NoteRepository(db);
    const line = 'A heap is a binary tree in which every parent is at least as large as its children.';
    final id = await repo.createNote(title: 'Algorithms');
    final note = (await repo.loadNote(id))!;
    note.textBoxes[0] = [TextBoxWidgetModel(id: 'b', position: const Offset(10, 10), initialText: line)];
    await repo.saveNote(note);
    final writer = FactWriter()
      ..answer = (document) => document.startsWith('Words and statements:')
          ? '1 | A'
          : 'C | Heap | concept | A tree with the largest element on top. | A heap is a binary tree\n'
              'C | Binary tree | concept | A tree with at most two children per node. | a binary tree in which every parent\n'
              'R | Heap | is a | Binary tree | A heap is a binary tree';
    final service = GraphService(repo, ai: factWriterService(writer))..nameTopics = false;
    addTearDown(service.dispose);
    final g = (await service.generate('concepts'))!;
    expect(g.mode, 'concepts');
    expect(g.nodes.where((n) => n.kind == GraphNodeKind.concept).map((n) => n.label).toSet(), {'Heap', 'Binary tree'});
    expect(g.edges.where((e) => e.kind == GraphEdgeKind.relation).single.relations.single.kind, ConceptRelation.isA);
    expect(service.graphs.single.mode, 'concepts');
    expect(await ConceptRepository(db).allMentions(), hasLength(2));

    final offline = GraphService(repo)..nameTopics = false;
    addTearDown(offline.dispose);
    final again = (await offline.generate('concepts', replace: service.lastMadeId))!;
    expect(again.nodes.map((n) => n.id).toSet(), g.nodes.map((n) => n.id).toSet());
  });
}
