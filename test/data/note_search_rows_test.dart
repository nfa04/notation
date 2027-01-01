// `note_search_rows` is a shortcut by which an ordinary save finds its old rows of the full-text index. Whatever it says, or does not say,
// no old text stays and no other note's row goes; and what removes text for good does not ask it.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/lock_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Database db;
  late NoteRepository notes;
  late String id, other;

  Future<void> write(String note, String text) async {
    final n = (await notes.loadNote(note))!..documentText = text;
    await notes.saveNote(n);
  }

  /// What the index says for a note's written document.
  Future<List<String>> indexed(String note) async =>
      [for (final r in await db.query('note_fts', columns: ['text'], where: "note_id = ? AND place = 'document'", whereArgs: [note])) r['text'] as String];

  Future<int> rowOf(String note) async => (await db.rawQuery("SELECT rowid AS r FROM note_fts WHERE note_id = ? AND place = 'document'", [note])).single['r'] as int;

  Future<String?> entry(String note) async =>
      (await db.query('note_search_rows', where: "note_id = ? AND place = 'document'", whereArgs: [note])).firstOrNull?['ids'] as String?;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('search_rows_test_');
    db = await AppDatabase.open(path: '${root.path}/notes.db');
    notes = NoteRepository(db);
    id = await notes.createNote(title: 'Mine');
    other = await notes.createNote(title: 'Other');
    await write(id, 'first words');
    await write(other, 'their words');
  });

  tearDown(() async {
    await db.close();
    await deleteTree(root);
  });

  test('a save keeps the entry naming the rows it wrote', () async {
    expect(await entry(id), '${await rowOf(id)}');
    await write(id, 'second words');
    expect(await indexed(id), ['second words']);
    expect(await entry(id), '${await rowOf(id)}');
    await write(id, '');
    expect(await indexed(id), isEmpty);
    expect(await entry(id), '');
    await write(id, 'third words');
    expect(await indexed(id), ['third words']);
  });

  test('an entry that names another note\'s row does not delete that row, and the old text still goes', () async {
    await db.update('note_search_rows', {'ids': '${await rowOf(other)}'}, where: "note_id = ? AND place = 'document'", whereArgs: [id]);
    await write(id, 'second words');
    expect(await indexed(id), ['second words']);
    expect(await indexed(other), ['their words']);
    expect(await entry(id), '${await rowOf(id)}');
  });

  test('an entry that names a row of another place, or no row, is not trusted', () async {
    final title = (await db.rawQuery("SELECT rowid AS r FROM note_fts WHERE note_id = ? AND place = 'title'", [id])).single['r'];
    for (final stale in ['$title', '999999', 'nonsense']) {
      await db.update('note_search_rows', {'ids': stale}, where: "note_id = ? AND place = 'document'", whereArgs: [id]);
      await write(id, 'words after $stale.');
      expect(await indexed(id), ['words after $stale.'], reason: stale);
      expect(await db.query('note_fts', where: "note_id = ? AND place = 'title'", whereArgs: [id]), hasLength(1), reason: stale);
    }
  });

  test('without an entry the old rows are found by the note', () async {
    await db.delete('note_search_rows');
    await write(id, 'second words');
    expect(await indexed(id), ['second words']);
    expect(await indexed(other), ['their words']);
    expect(await entry(id), '${await rowOf(id)}');
  });

  for (final (name, spoil) in [('a missing', 'DELETE FROM note_search_rows'), ('a stale', "UPDATE note_search_rows SET ids = '999999'"), ('an empty', "UPDATE note_search_rows SET ids = ''")]) {
    test('locking a note with $name entry leaves nothing of it in the index', () async {
      await db.execute(spoil);
      await notes.locks.putLock(id, LockRow(mode: 1, salt: Uint8List(16), iterations: 1000, open: true));
      expect(await db.query('note_fts', where: 'note_id = ?', whereArgs: [id]), isEmpty);
      expect(await db.query('note_search_rows', where: 'note_id = ?', whereArgs: [id]), isEmpty);
      expect(await indexed(other), ['their words']);
    });

    test('deleting a note with $name entry leaves nothing of it in the index', () async {
      await db.execute(spoil);
      await notes.deleteNote(id);
      expect(await db.query('note_fts', where: 'note_id = ?', whereArgs: [id]), isEmpty);
      expect(await db.query('note_search_rows', where: 'note_id = ?', whereArgs: [id]), isEmpty);
    });
  }
}
