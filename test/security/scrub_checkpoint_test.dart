import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/scrub_checkpoint.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

class _Vault implements PassphraseVault {
  final Map<String, String> kept = {};
  @override
  Future<String?> read(String id) async => kept[id];
  @override
  Future<void> write(String id, String s) async => kept[id] = s;
  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class _Device implements DeviceAuth {
  @override
  Future<bool> available() async => true;
  @override
  Future<bool> authenticate(String reason) async => true;
}

/// A log that cannot be cut off at once, because another connection is reading.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late String path;
  late Database db;
  late NoteRepository repo;
  late NoteLockService locks;

  NoteLockService service() =>
      NoteLockService(repo, NoteFileService(repo, supportDirectory: () async => dir), deviceAuth: _Device(), vault: _Vault(), iterations: 1000);

  Future<void> open() async {
    db = await AppDatabase.open(path: path);
    await db.rawQuery('PRAGMA busy_timeout = 100'); // (no need to wait out a reader that will not let go)
    repo = NoteRepository(db);
    locks = service();
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('scrub_checkpoint_');
    path = p.join(dir.path, 'notes.db');
    await open();
  });

  tearDown(() async {
    ScrubCheckpoint.checking = null;
    await db.close();
    await deleteTree(dir);
  });

  /// A second connection in the middle of a read.
  Future<Database> reader() async {
    final other = await databaseFactoryFfiNoIsolate.openDatabase(path, options: OpenDatabaseOptions(singleInstance: false));
    await other.execute('BEGIN');
    await other.rawQuery('SELECT COUNT(*) FROM notes');
    return other;
  }

  final words = [for (var i = 0; i < 400; i++) 'qzx$i'];

  bool found() {
    for (final f in [File(path), File('$path-wal')]) {
      if (!f.existsSync()) continue;
      final all = latin1.decode(f.readAsBytesSync(), allowInvalid: true);
      if (words.any(all.contains)) return true;
    }
    return false;
  }

  Future<bool> owed() async => (await db.query('settings', where: 'key = ?', whereArgs: [ScrubCheckpoint.pendingKey])).isNotEmpty;

  Future<void> write(String id) async {
    await repo.createNote(title: 'Diary', id: id);
    final n = (await repo.loadNote(id))!;
    n.documentText = words.join(' ');
    await repo.saveNote(n);
  }

  test('a lock made while another connection reads is finished when the reader is gone', () async {
    await write('a');
    final other = await reader();
    await locks.lockEncrypted('a', 'correct horse');
    expect(await owed(), isTrue);
    expect(found(), isTrue); // (the premise: the log could not be cut off)
    await other.execute('COMMIT');
    await other.close();
    expect(await ScrubCheckpoint.finishPending(db), isTrue);
    expect(await owed(), isFalse);
    expect(found(), isFalse);
  });

  test('a checkpoint that is owed is done at the next start', () async {
    await write('b');
    final other = await reader();
    await locks.lockEncrypted('b', 'correct horse');
    await db.close(); // (the app stops; the reader keeps the log from being folded in)
    await open();
    await other.execute('COMMIT');
    await other.close();
    expect(await owed(), isTrue);
    await locks.startup();
    expect(await owed(), isFalse);
    expect(found(), isFalse);
  });

  test('a check that reads is asked to stop, and stops between tables', () async {
    ScrubCheckpoint.checking = db.path;
    expect(await ScrubCheckpoint.cut(db), isTrue);
    expect(File(ScrubCheckpoint.giveWayFile(db.path)).existsSync(), isTrue);
    expect(await AppDatabase.checkTables(db, () => true), 'stopped');
    expect(await AppDatabase.checkTables(db, () => false), 'ok');
  });

  test('the weekly check does not start while a locked note is open', () async {
    await write('c');
    await locks.lockEncrypted('c', 'correct horse');
    expect(await locks.unlock('c', 'correct horse'), isTrue);
    final stamp = File('$path.checked');
    if (stamp.existsSync()) stamp.deleteSync();
    await AppDatabase.checkApart(db, path, (_) {});
    expect(stamp.existsSync(), isFalse);
    await locks.seal('c');
    await AppDatabase.checkApart(db, path, (_) {});
    expect(stamp.existsSync(), isTrue);
  });
}
