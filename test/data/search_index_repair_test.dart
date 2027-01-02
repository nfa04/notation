// A damaged search index is made again; damage anywhere else refuses to open, as it did.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/lock_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late String path;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('search_index_repair_');
    path = p.join(dir.path, 'notes.db');
  });
  tearDown(() => deleteTree(dir));

  Future<Object?> check(Database db) async => (await db.rawQuery('PRAGMA quick_check(1)')).first.values.first;

  /// Notes with text, indexed, and then [harm] done to the file.
  Future<void> library(List<String> harm) async {
    final db = await AppDatabase.open(path: path);
    final notes = NoteRepository(db);
    for (var i = 0; i < 20; i++) {
      final id = await notes.createNote(title: 'Note $i');
      await notes.saveNote((await notes.loadNote(id))!..documentText = 'words of note$i');
    }
    await notes.text.ensureFtsPopulated();
    for (final sql in harm) {
      await db.execute(sql);
    }
    await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    await db.close();
  }

  const harms = {
    'a lost block of the index': 'DELETE FROM note_fts_data WHERE id = (SELECT max(id) FROM note_fts_data)',
    'a block of zeros': 'UPDATE note_fts_data SET block = zeroblob(20) WHERE id = (SELECT max(id) FROM note_fts_data)',
    'a wrong checksum': 'UPDATE note_fts_data SET block = zeroblob(3) WHERE id = 10',
    'a lost row of its text': 'DELETE FROM note_fts_content WHERE id = 1',
  };

  for (final MapEntry(key: name, value: harm) in harms.entries) {
    test('$name: the database opens and the index is filled again', () async {
      await library([harm]);
      final db = await AppDatabase.open(path: path, uncleanExit: true);
      addTearDown(db.close);
      expect(await check(db), 'ok');
      expect(await File('$path.damaged').exists(), isTrue);
      final text = NoteRepository(db).text;
      expect(await text.searchFts('words'), hasLength(20));
      expect(await check(db), 'ok');
    });
  }

  test('locking a note for the first time removes the copy', () async {
    await library([harms.values.first]);
    final db = await AppDatabase.open(path: path, uncleanExit: true);
    addTearDown(db.close);
    expect(await File('$path.damaged').exists(), isTrue);
    final notes = NoteRepository(db);
    final id = (await db.query('notes', columns: ['id'], limit: 1)).single['id'] as String;
    await notes.locks.putLock(id, LockRow(mode: 1, salt: Uint8List(16), iterations: 1000, open: true));
    for (final f in ['$path.damaged', '$path.damaged-wal', '$path.damaged-shm']) {
      expect(await File(f).exists(), isFalse, reason: f);
    }
    // (sealing it again is no first lock: a copy made since is of a database that already has it locked)
    await File('$path.damaged').writeAsString('later');
    await notes.locks.putLock(id, LockRow(mode: 1, salt: Uint8List(16), iterations: 1000, open: false));
    expect(await File('$path.damaged').exists(), isTrue);
  });

  test('with anything else wrong besides, nothing is changed and the database is refused', () async {
    // (a row that breaks a CHECK of its table)
    await library([harms.values.first, 'PRAGMA ignore_check_constraints = ON', "UPDATE notes SET background = 'nothing' WHERE title = 'Note 3'"]);
    final before = await File(path).readAsBytes();
    await expectLater(AppDatabase.open(path: path, uncleanExit: true), throwsStateError);
    expect(await File('$path.damaged').exists(), isFalse);
    expect(await File(path).readAsBytes(), before);
  });
}
