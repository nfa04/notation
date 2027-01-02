import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/graph/graph_model.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notation_content/models/canvas_models.dart';

import 'fact_writer_fake.dart';
import 'support/temp_dir.dart';

const _heap = 'A heap is a binary tree in which every parent is at least as large as its children.';
const _stack = 'A stack gives back what was put on it last, which is why it undoes things in order.';
const _concepts = 'C | Heap | concept | A tree with the largest element on top. | A heap is a binary tree\n'
    'C | Stack | concept | Last in, first out. | A stack gives back what was put on it last';

Future<void> _write(NoteRepository repo, String id, String line) async {
  final n = (await repo.loadNote(id))!;
  n.textBoxes[0] = [TextBoxWidgetModel(id: 'b', position: const Offset(10, 10), initialText: line)];
  await repo.saveNote(n);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late NoteRepository repo;
  late FactWriter writer;
  late GraphService service;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('changes_');
    repo = NoteRepository(await AppDatabase.open(path: '${dir.path}/n.db'));
    writer = FactWriter();
    service = GraphService(repo, ai: factWriterService(writer))..nameTopics = false;
  });
  tearDown(() async {
    service.dispose();
    await repo.database.close();
    await deleteTree(dir);
  });

  Future<String> note(String title, String line) async {
    final id = await repo.createNote(title: title);
    await _write(repo, id, line);
    return id;
  }

  for (final mode in ['notes', 'facts', 'concepts']) {
    test('a graph of $mode tells what changed, and an update brings it up to date', () async {
      if (mode == 'concepts') writer.answer = (_) => _concepts;
      final a = await note('Heaps', _heap);
      final b = await note('Stacks', _stack);
      await service.generate(mode);
      final graph = service.lastMadeId!;
      var changes = (await service.changesOf(graph))!;
      expect((changes.upToDate, changes.requests), (true, 0));
      expect(identical(await service.changesOf(graph), changes), isTrue, reason: 'kept until something changes');

      await _write(repo, a, '$_heap It is kept in an array.');
      final c = await note('Queues', 'A queue gives back what was put into it first, so that nobody waits for ever.');
      await repo.trashNote(b);
      changes = (await service.changesOf(graph))!;
      expect((changes.added, changes.changed, changes.removed), (1, 1, 1));
      expect(changes.requests, mode == 'notes' ? 0 : greaterThanOrEqualTo(2));

      final calls = writer.calls;
      await service.update(graph);
      expect(service.problem, isNull);
      expect(service.graphs.single.id, graph);
      expect((await service.changesOf(graph))!.upToDate, isTrue);
      expect(writer.calls - calls, mode == 'notes' ? 0 : greaterThanOrEqualTo(2), reason: 'the two that changed are read');

      await repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [c]);
      expect((await service.changesOf(graph))!.upToDate, isTrue, reason: 'a locked note is not told as gone');
    });
  }

  test('a graph made elsewhere or before is unknown, one made by hand says so', () async {
    await note('Heaps', _heap);
    final kept = await repo.knowledge.saveGraph(
        name: 'old', mode: 'facts', folderId: null, payload: KnowledgeGraph(mode: 'facts', builtAt: DateTime(2026), nodes: [], edges: [], clusters: [], embedder: 'lexical').encode());
    final blank = await service.createBlank();
    expect((await service.changesOf(kept))!.unknown, isTrue);
    expect((await service.changesOf(blank))!.byHand, isTrue);
    expect(await service.changesOf(999), isNull);
  });
}
