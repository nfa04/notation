import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/graph/graph_service.dart';
import 'package:notes/llm/embedding_service.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'fact_writer_fake.dart';

/// A sentence model that keeps what it was given.
class _Embedder implements TextEmbedder {
  final embedded = <String>[];

  @override
  String get modelId => 'recording';

  @override
  Future<Float32List> embed(String text) async {
    embedded.add(text);
    final v = Float32List(8);
    for (final c in text.codeUnits) {
      v[c % 8] += 1;
    }
    return v;
  }
}

const _energy = 'Mitochondria produce the energy of the cell and make ATP molecules for the cell.';
const _nucleus = 'The cell nucleus holds the DNA and controls the cell activity of the organism.';

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late String note;
  late FactWriter writer;
  late _Embedder embedder;

  Future<void> write(List<String> boxes) async {
    final n = (await repo.loadNote(note))!;
    n.textBoxes[0] = [for (var i = 0; i < boxes.length; i++) TextBoxWidgetModel(id: 'b$i', position: Offset(10, 10.0 + i * 60), initialText: boxes[i])];
    await repo.saveNote(n);
  }

  GraphService service({bool provider = true}) => GraphService(repo, ai: provider ? factWriterService(writer) : AiService(providers: []), embedder: embedder, embedderReady: () => true)..nameTopics = false;

  Future<List<Map<String, Object?>>> rows() => repo.database.query('facts', orderBy: 'id');

  /// Leaves the facts as an install from before has them: marked with the bare model id, with other vectors.
  Future<void> makeOld() async {
    await repo.database.update('fact_state', {'model': 'recording'});
    await repo.database.update('facts', {'vector': Uint8List(32)});
  }

  setUp(() async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath); // (shared between the tests of this file)
    for (final t in ['saved_graphs', 'graph_versions', 'sync_tombstones', 'facts', 'fact_state', 'notes']) {
      await db.delete(t);
    }
    repo = NoteRepository(db);
    note = await repo.createNote(title: 'Biology');
    await write([_energy, _nucleus]);
    writer = FactWriter();
    embedder = _Embedder();
    await service().generate('facts');
  });

  test('a fact is embedded by its title and its sentence, and marked so', () async {
    final facts = await repo.knowledge.factsOf(note);
    expect(facts, hasLength(2));
    expect(embedder.embedded, [for (final f in facts) '${f.title}. ${f.sentence}']);
    expect(embedder.embedded.first, contains(_energy));
    expect((await repo.knowledge.factState(note))!.model, 'recording#2');
  });

  for (final provider in [true, false]) {
    test('old vectors are made again without asking the AI, and the facts keep their ids (${provider ? 'a model is ready' : 'no model'})', () async {
      final before = await rows();
      final asked = writer.calls;
      await makeOld();
      embedder.embedded.clear();
      final graph = (await service(provider: provider).generate('facts'))!;
      expect(writer.calls, asked);
      expect(embedder.embedded, hasLength(2));
      expect(embedder.embedded.first, contains(_energy));
      final after = await rows();
      expect(after.map((r) => r['id']), before.map((r) => r['id']));
      expect(after.map((r) => r['sentence']), before.map((r) => r['sentence']));
      expect(after.map((r) => r['vector']), before.map((r) => r['vector']));
      expect((await repo.knowledge.factState(note))!.model, 'recording#2');
      expect(graph.embedder, 'recording');
      expect(graph.nodes.map((n) => n.id), containsAll([for (final r in before) 'f${r['id']}']));
    });
  }

  test('a changed text does ask the AI', () async {
    final asked = writer.calls;
    await write([_energy, 'Ribosomes in the cell build proteins from the instructions of the DNA in the nucleus.']);
    await service().generate('facts');
    expect(writer.calls, greaterThan(asked));
  });

  test('a second run embeds nothing', () async {
    final asked = writer.calls;
    embedder.embedded.clear();
    await service().generate('facts');
    expect(embedder.embedded, isEmpty);
    expect(writer.calls, asked);
  });

  test('a note that was locked while it was read keeps no facts', () async {
    await repo.database.delete('facts');
    await repo.database.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [note]);
    await repo.knowledge.replaceFacts(note, 1, 'recording#2', 'llm2', [StoredFact(noteId: note, title: 'Energy', tag: 'Fact', sentence: _energy)]);
    expect(await rows(), isEmpty);
  });
}
