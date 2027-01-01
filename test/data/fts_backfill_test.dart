// The index of the notes from before is filled a few notes to a transaction: saves come in between, an interrupted run goes on later, and
// a note locked meanwhile is not indexed.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/lock_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/note_text_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Database db;
  late NoteRepository notes;
  late List<String> ids;
  final length = NoteTextRepository.batchLength;

  Future<Set<String>> indexed() async => {for (final r in await db.rawQuery("SELECT note_id FROM note_fts WHERE place = 'document'")) r['note_id'] as String};
  Future<String?> flag() async => (await db.query('settings', where: "key = 'fts_indexed'")).firstOrNull?['value'] as String?;

  /// The notes as they are before anything is indexed, and a repository that has not looked yet.
  setUp(() async {
    root = await Directory.systemTemp.createTemp('fts_backfill_test_');
    db = await AppDatabase.open(path: '${root.path}/notes.db');
    notes = NoteRepository(db);
    ids = [];
    for (var i = 0; i < 4; i++) {
      final id = await notes.createNote(title: 'Note $i');
      await notes.saveNote((await notes.loadNote(id))!..documentText = 'body$i');
      ids.add(id);
    }
    await db.delete('note_fts');
    await db.delete('note_search_rows');
    // (one note to a transaction)
    NoteTextRepository.batchLength = Duration.zero;
  });

  tearDown(() async {
    NoteTextRepository.batchLength = length;
    NoteTextRepository.betweenBatches = null;
    await db.close();
    await deleteTree(root);
  });

  test('an interrupted run goes on with what is left', () async {
    var batches = 0;
    NoteTextRepository.betweenBatches = () async {
      if (++batches == 2) throw StateError('interrupted');
    };
    await expectLater(notes.text.ensureFtsPopulated(), throwsStateError);
    expect(await indexed(), hasLength(2));
    expect(await flag(), isNot('1'));
    expect(notes.text.indexing, isNull);

    final done = (await db.rawQuery("SELECT note_id, rowid AS r FROM note_fts WHERE place = 'document'")).map((r) => '${r['note_id']} ${r['r']}').toSet();
    NoteTextRepository.betweenBatches = null;
    await notes.text.ensureFtsPopulated();
    expect(await indexed(), ids.toSet());
    expect(await flag(), '1');
    // (what was indexed already was not written again)
    expect((await db.rawQuery("SELECT note_id, rowid AS r FROM note_fts WHERE place = 'document'")).map((r) => '${r['note_id']} ${r['r']}').toSet(), containsAll(done));
  });

  test('a note of which a save indexed one place is completed', () async {
    await notes.saveNote((await notes.loadNote(ids.last))!..title = 'Renamed');
    expect(await indexed(), isEmpty);
    await notes.text.ensureFtsPopulated();
    expect(await indexed(), ids.toSet());
    expect(await db.query('note_fts', where: "note_id = ? AND place = 'title'", whereArgs: [ids.last]), hasLength(1));
  });

  test('a search does not wait for the run, and saves and locks come in between', () async {
    final paused = Completer<void>(), resume = Completer<void>();
    NoteTextRepository.betweenBatches = () async {
      if (paused.isCompleted) return;
      paused.complete();
      await resume.future;
    };
    final found = await notes.text.searchFts('body0 ', wait: false);
    expect(found, isNotNull);
    await paused.future;
    expect(notes.text.indexing, (done: 1, all: 4));

    // (two notes the run has not reached: one is locked, one is written)
    final left = [for (final id in ids) if (!(await indexed()).contains(id)) id];
    await notes.locks.putLock(left[0], LockRow(mode: 1, salt: Uint8List(16), iterations: 1000, open: true));
    await notes.saveNote((await notes.loadNote(left[1]))!..documentText = 'rewritten');
    resume.complete();
    await notes.text.ensureFtsPopulated();

    expect(await indexed(), ids.toSet()..remove(left[0]));
    expect(await db.query('note_fts', where: 'note_id = ?', whereArgs: [left[0]]), isEmpty);
    expect((await notes.text.searchFts('rewritten'))!.map((s) => s.noteId), [left[1]]);
    expect(await db.query('note_fts', where: "note_id = ? AND place = 'document'", whereArgs: [left[1]]), hasLength(1));
    expect(notes.text.indexing, isNull);
  });
}
