import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/ai/passage_index.dart';
import 'package:notes/ai/rank_terms.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/llm/embedding_service.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'note_sorting_test.dart' show FakeEmbedder;
import 'support/temp_dir.dart';

const _words = 'mitochondria energy cell nucleus contract offer acceptance train lisbon sunscreen derivative integral series theorem pasta tomato basil quokka island '
    'membrane protein enzyme reaction market price demand supply revolution king treaty empire matrix vector eigenvalue proof exam deadline paper hand';

/// A library of [notes] notes with [boxes] text boxes each, a text box being one page and so one passage.
Future<List<String>> _library(NoteRepository repo, {int notes = 60, int boxes = 12, int seed = 1}) async {
  final words = _words.split(' ');
  final random = math.Random(seed);
  String sentence() => List.generate(8 + random.nextInt(10), (_) => words[random.nextInt(words.length)]).join(' ');
  final ids = <String>[];
  for (var n = 0; n < notes; n++) {
    final id = await repo.createNote(title: 'Note $n ${words[n % words.length]}');
    final note = (await repo.loadNote(id))!;
    for (var b = 0; b < boxes; b++) {
      note.textBoxes[b] = [TextBoxWidgetModel(id: 'n${n}b$b', position: const Offset(10, 10), initialText: '${sentence()}.')];
    }
    await repo.saveNote(note);
    // (each note has a time of its own: the order among equals is that of the times)
    await repo.database.update('notes', {'updated_at': 1000000 + n}, where: 'id = ?', whereArgs: [id]);
    ids.add(id);
  }
  return ids;
}

NoteKnowledge _knowledge(NoteRepository repo, TextEmbedder embedder, {bool model = true, int? maxPassages, int? maxVectors}) => NoteKnowledge(
      repo,
      embedder,
      NoteSorter(repo, embedder, ready: () => model),
      ready: () => model,
      maxPassages: maxPassages ?? 400000,
      maxVectors: maxVectors ?? 100000,
    );

/// What was given, in its order (the score of a passage that was not read again is only about the same, to the third place).
List<String> _told(Retrieval r) => [for (final p in r.passages) '${p.noteId}|${p.label}|${p.text}'];

const _questions = [
  'Where is the energy of the cell made?',
  'contract offer and acceptance',
  'eigenvalue proof for the exam',
  'When do I have to hand in the paper?',
  'quokka',
  'revolution and the treaty of the empire',
];

Future<List<List<String>>> _asked(NoteKnowledge knowledge) async => [
      for (final q in _questions) ...[_told(await knowledge.retrieve(q, notes: 6, passages: 12)), _told(await knowledge.retrieve(q, relevant: true))],
      [for (final p in (await knowledge.overview('energy cell', budget: 4000)).passages) '${p.noteId}|${p.text}'],
    ];

void main() {
  setUpAll(AppDatabase.initFfi);

  // (closed after each test: an open database in memory is the same one for the next)
  Future<NoteRepository> fresh() async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(db.close);
    return NoteRepository(db);
  }

  Future<int> dirty(NoteRepository repo, String id) async => (await repo.database.query('note_chunk_state', where: 'note_id = ?', whereArgs: [id])).single['dirty'] as int;

  test('the words of a passage are kept as hashes with their counts, the same everywhere', () {
    // (the published FNV-1a values: a browser has to come to the same)
    expect(termHash(''), 0x811c9dc5);
    expect(termHash('a'), 0xe40c292c);
    expect(termHash('foobar'), 0xbf9cf968);
    final terms = PassageTerms(rankTerms('Energy, energy and more ENERGY in the cell: C++ and ${List.filled(300, 'cell').join(' ')}'));
    final read = PassageTerms.fromBytes(terms.toBytes())!;
    expect(read.hashes, terms.hashes);
    expect(read.count(termHash('energy')), 3);
    expect(read.count(termHash('cell')), 255);
    expect(read.has(termHash('c++')), isTrue);
    expect(read.has(termHash('nucleus')), isFalse);
    expect(PassageTerms.fromBytes(null), isNull);
    expect(PassageTerms.fromBytes(Uint8List.fromList([passageTermsVersion + 1])), isNull);
  });

  test('the eight bits rank close to the exact vectors: what is read again holds the best by them', () {
    final random = math.Random(3);
    Float32List vector() {
      final v = Float32List.fromList([for (var i = 0; i < 384; i++) random.nextDouble() - 0.5]);
      var sum = 0.0;
      for (final x in v) {
        sum += x * x;
      }
      return Float32List.fromList([for (final x in v) x / math.sqrt(sum)]);
    }

    final all = [for (var i = 0; i < 5000; i++) vector()];
    final small = [for (final v in all) SmallVector(v)];
    for (var q = 0; q < 10; q++) {
      final query = vector();
      List<int> best(double Function(int) by, int most) => (List.generate(all.length, (i) => i)..sort((a, b) => by(b).compareTo(by(a)))).take(most).toList();
      final exact = best((i) => cosine(query, all[i]), 20);
      final rough = best((i) => small[i].dot(query), NoteKnowledge.rescoredByVector).toSet();
      expect(exact.where(rough.contains).length, 20);
    }
  });

  for (final model in [true, false]) {
    test('kept passages give the same passages in the same order as cutting the text again (${model ? 'with' : 'without'} a model)', () async {
      final repo = await fresh();
      await _library(repo);
      final embedder = FakeEmbedder();
      final kept = _knowledge(repo, embedder, model: model);
      expect(await kept.indexInBackground(batch: 1000, pdf: false), 0);
      final fromRows = await _asked(kept);
      expect(kept.cachedTextCount, 0, reason: 'no text is held of a kept passage');

      // the same database with every note marked as behind: all is cut from the text, as before there was an index
      await repo.database.update('note_chunk_state', {'dirty': 1});
      final fromText = await _asked(_knowledge(repo, embedder, model: model));
      expect(fromRows, fromText);
      expect(fromRows.first, isNotEmpty);
    });
  }

  test('a change of the text marks the passages as behind; a stroke and the indexing itself do not', () async {
    final repo = await fresh();
    final id = (await _library(repo, notes: 1, boxes: 2)).single;
    final knowledge = _knowledge(repo, FakeEmbedder());
    await knowledge.analyse(id);
    expect(await dirty(repo, id), 0);

    final note = (await repo.loadNote(id))!;
    note.strokes[0] = [DrawingStroke(id: 's', color: const Color(0xff000000), width: 2, points: const [Offset(1, 1), Offset(9, 9)])];
    await repo.saveNote(note);
    expect(await dirty(repo, id), 0, reason: 'a pen stroke is no text');
    await knowledge.analyse(id);
    expect(await dirty(repo, id), 0);

    final changes = <Future<void> Function()>[
      () => repo.database.update('notes', {'title': 'Another name'}, where: 'id = ?', whereArgs: [id]),
      () => repo.database.update('text_boxes', {'text': 'Ribosomes make proteins.'}, where: 'note_id = ? AND page_index = 0', whereArgs: [id]),
      () => repo.text.savePdfText(id, ['Stalactites grow in caverns.']),
      () => repo.database.delete('text_boxes', where: 'note_id = ? AND page_index = 1', whereArgs: [id]),
    ];
    for (final change in changes) {
      await change();
      expect(await dirty(repo, id), 1);
      await knowledge.analyse(id);
      expect(await dirty(repo, id), 0);
    }

    // a change while the passages are being made is not lost
    await repo.knowledge.beginChunks(id);
    await repo.database.update('notes', {'title': 'Changed meanwhile'}, where: 'id = ?', whereArgs: [id]);
    await repo.knowledge.saveChunks(id, '', 1, const [StoredChunk(null, 'Title', 'old', null)]);
    expect(await dirty(repo, id), 1);
  });

  test('passages kept before there were words for them are whole in a question, and are filled a few notes at a time', () async {
    final repo = await fresh();
    final ids = await _library(repo, notes: 8, boxes: 3);
    final embedder = FakeEmbedder();
    final first = _knowledge(repo, embedder);
    await first.indexInBackground(batch: 100, pdf: false);
    final before = await _asked(first);
    // as after the upgrade: no words, and every note marked as behind
    await repo.database.update('note_chunks', {'terms': null});
    await repo.database.update('note_chunk_state', {'dirty': 1});
    final read = embedder.calls;
    final upgraded = _knowledge(repo, embedder);
    expect(await _asked(upgraded), before);

    Future<int> filled() async => (await repo.database.rawQuery('SELECT COUNT(DISTINCT note_id) AS n FROM note_chunks WHERE terms IS NOT NULL')).single['n'] as int;
    var stopAfter = 3;
    await upgraded.indexInBackground(pdf: false, stop: () => stopAfter-- <= 0);
    final some = await filled();
    expect(some, inExclusiveRange(0, ids.length));
    // the app starts again and goes on
    final next = _knowledge(repo, embedder);
    expect(await next.indexInBackground(pdf: false), 0);
    expect(await filled(), ids.length);
    // (only the questions were read by the model: the kept vectors were kept)
    expect(embedder.calls - read, lessThanOrEqualTo(2 * (2 * _questions.length + 1)));
    expect(await _asked(next), before);
  });

  test('a note that is locked leaves memory, the database file and its log; it is in no index after', () async {
    final dir = await Directory.systemTemp.createTemp('passage_index');
    final path = p.join(dir.path, 'notes.db');
    final db = await AppDatabase.open(path: path);
    addTearDown(() async {
      await db.close();
      await deleteTree(dir);
    });
    // (rows are zeroed as they are deleted from the start, so that what is read below is what the lock leaves behind)
    await db.rawQuery('PRAGMA secure_delete = ON');
    final repo = NoteRepository(db);
    final ids = await _library(repo, notes: 3, boxes: 2);
    final knowledge = _knowledge(repo, FakeEmbedder());
    await knowledge.indexInBackground(batch: 100, pdf: false);
    await knowledge.retrieve('energy cell');
    expect(knowledge.cachedNoteIds, contains(ids.first));
    final terms = [for (final r in await db.query('note_chunks', columns: ['terms'], where: 'note_id = ?', whereArgs: [ids.first])) r['terms'] as Uint8List];
    expect(terms, isNotEmpty);

    await db.update('notes', {'lock_mode': 2}, where: 'id = ?', whereArgs: [ids.first]);
    await repo.locks.purgeContent(ids.first);
    expect(knowledge.cachedNoteIds, isNot(contains(ids.first)), reason: 'gone as soon as the lock is told');

    final bytes = [for (final f in [path, '$path-wal']) if (File(f).existsSync()) ...File(f).readAsBytesSync()];
    bool holds(Uint8List needle) {
      for (var i = 0; i + needle.length <= bytes.length; i++) {
        var j = 0;
        while (j < needle.length && bytes[i + j] == needle[j]) {
          j++;
        }
        if (j == needle.length) return true;
      }
      return false;
    }

    for (final t in terms) {
      expect(holds(t), isFalse);
    }
    await knowledge.indexInBackground(batch: 100, pdf: false);
    await knowledge.retrieve('energy cell');
    expect(knowledge.cachedNoteIds, isNot(contains(ids.first)));
    expect(await db.query('note_chunks', where: 'note_id = ?', whereArgs: [ids.first]), isEmpty);
    // (passages made while the lock came are not written either)
    await repo.knowledge.saveChunks(ids.first, '', 1, const [StoredChunk(null, 'Title', 'late', null)]);
    expect(await db.query('note_chunks', where: 'note_id = ?', whereArgs: [ids.first]), isEmpty);
  });

  test('past the bounds older notes are compared by their words, then left out; nothing fails', () async {
    final repo = await fresh();
    final ids = await _library(repo, notes: 10, boxes: 3);
    final embedder = FakeEmbedder();
    await _knowledge(repo, embedder).indexInBackground(batch: 100, pdf: false);

    final words = _knowledge(repo, embedder, maxVectors: 8);
    final found = await words.retrieve('energy of the cell', notes: 10, passages: 40);
    expect(found.notes, isNotEmpty);
    expect(found.byWords, greaterThan(0));

    final few = _knowledge(repo, embedder, maxPassages: 8);
    final left = await few.retrieve('energy cell contract train exam', notes: 10, passages: 40);
    expect([for (final n in left.notes) n.id], isNot(contains(ids.first)));
    expect(left.notes, isNotEmpty);
    expect(few.cachedNoteCount, lessThan(ids.length));
  });
}
