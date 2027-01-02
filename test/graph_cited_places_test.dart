import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/citations.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/graph/graph_model.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notes/review/topic_places.dart';
import 'package:notes/screens/graph_view.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _area = Rect.fromLTRB(150, 300, 450, 320);

InkText _row(String key, int page, String text) => InkText(key: key, page: page, text: text, bounds: _area);

GraphNode _fact(String id, String? noteId, int? page, {String detail = 'A statement.', int cluster = 0, GraphNodeKind kind = GraphNodeKind.fact}) =>
    GraphNode(id: id, kind: kind, label: 'Label $id', detail: detail, noteId: noteId, page: page, cluster: cluster);

KnowledgeGraph _graph(List<GraphNode> nodes, {String mode = 'facts'}) =>
    KnowledgeGraph(mode: mode, builtAt: DateTime(2026), nodes: nodes, edges: [], clusters: [GraphCluster(0, 'Cells', nodes.length)], embedder: manualEmbedder);

void main() {
  setUpAll(AppDatabase.initFfi);

  test('the handwriting a fact was taken from is found by the words they share', () {
    const fact = 'Mitochondria produce the energy of a cell as ATP molecules.';
    final rows = [
      _row('empty', 0, ''),
      _row('other', 0, 'a contract needs offer and acceptance'),
      _row('long', 0, 'lecture three: the mitochondria\nproduce energy (ATP), ribosomes build proteins, the nucleus holds DNA and the membrane closes it all in'),
      _row('later', 1, 'mitochondria produce energy'),
      _row('far', 7, 'mitochondria produce energy'),
    ];
    final found = inkSaying(rows, 0, [fact])!;
    expect(found.key, 'long');
    // (the editor finds the block again by its own words, which is what makes it outline it)
    expect(citedInk(rows, found.page, found.text)?.key, 'long');
    expect(inkSaying(rows, 1, [fact])?.key, 'later');
    expect(inkSaying(rows, 2, [fact])?.key, 'far');
    expect(inkSaying(rows, 2, [fact], through: 6), isNull);
    // (more words in common wins over a nearer page)
    expect(inkSaying([_row('weak', 0, 'energy of the cell'), _row('strong', 1, 'mitochondria produce the energy of a cell')], 0, [fact])?.key, 'strong');
    expect(inkSaying(rows, null, ['Offer and acceptance make a contract.'])?.key, 'other');
    expect(inkSaying(rows, 0, ['Photosynthesis happens in chloroplasts.']), isNull);
  });

  test('a fact was read from its page up to the next one that has facts of the note', () {
    final g = _graph([_fact('a', 'n1', 0), _fact('b', 'n1', 9), _fact('c', 'n1', 4), _fact('d', 'n2', 1)]);
    expect(nextFactPage(g, 'n1', 0), 4);
    expect(nextFactPage(g, 'n1', 9), isNull);
  });

  test('a topic cites each place once, and nothing that was added by hand', () {
    final g = _graph([_fact('a', 'n2', 1), _fact('b', 'n2', 1), _fact('c', 'n2', 0), _fact('d', 'n1', 3), _fact('e', null, null), _fact('f', 'n1', 0, cluster: 1)]);
    final spots = citedSpotsOf(g, 0, {'n1': 'Biology', 'n2': 'Anatomy'});
    expect([for (final s in spots) (s.noteId, s.page, s.nodes.length)], [('n2', 0, 1), ('n2', 1, 2), ('n1', 3, 1)]);
    final notes = _graph([_fact('a', 'n1', null, kind: GraphNodeKind.note)], mode: 'notes');
    expect([for (final s in citedSpotsOf(notes, 0, const {})) (s.noteId, s.page)], [('n1', null)]);
  });

  testWidgets('a chosen topic lists its places, and Show in note hands over the writing, or else the page', (tester) async {
    tester.view.physicalSize = const Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late GraphService service;
    late String id;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      final repo = NoteRepository(db);
      id = await repo.createNote(title: 'Biology');
      await repo.text.saveInkText(id, [_row('k', 0, 'mitochondria produce energy')], {'k'});
      final graph = _graph([_fact('a', id, 0, detail: 'Mitochondria produce the energy of a cell.'), _fact('b', id, 4, detail: 'The nucleus holds the DNA.')]);
      await repo.knowledge.saveGraph(name: 'Cells', mode: 'facts', folderId: null, payload: graph.encode());
      service = GraphService(repo);
    });
    final shown = <(String, int?, String?)>[];
    await tester.pumpWidget(MaterialApp(home: GraphView(service: service, onOpen: (_, _) {}, onOpenCited: (note, page, {quote}) => shown.add((note, page, quote)))));
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 50 && !done(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
    }

    await until(() => find.byKey(const ValueKey('graph-topic-0')).evaluate().isNotEmpty);
    expect(find.text('Show in note'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('graph-topic-0')));
    await until(() => find.text('Biology · Page 1').evaluate().isNotEmpty);
    expect(find.text('Biology · Page 5'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('graph-show-$id-0')));
    await until(() => shown.isNotEmpty);
    expect(shown.single, (id, 0, 'mitochondria produce energy'));
    shown.clear();
    await tester.tap(find.byKey(ValueKey('graph-show-$id-4')));
    await until(() => shown.isNotEmpty);
    expect(shown.single, (id, 4, null));
    await tester.pumpWidget(const SizedBox());
  });
}
