import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/core/setting_policy.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/database_cleanup.dart';
import 'package:notes/util/free_space.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

/// The one-time rewrite of the database file.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Database db;
  late String path;
  const word = 'qzxleftover';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('db_cleanup_');
    path = p.join(dir.path, 'notes.db');
    db = await AppDatabase.open(path: path);
  });

  tearDown(() async {
    DatabaseCleanup.beforeDone = null;
    await db.close();
    await deleteTree(dir);
  });

  /// A file with content that was deleted without being zeroed.
  Future<void> leftovers() async {
    await db.rawQuery('PRAGMA secure_delete = OFF');
    await db.insert('settings', {'key': 'kept', 'value': 'kept'});
    await db.insert('settings', {'key': 'gone', 'value': word * 100});
    await db.delete('settings', where: "key = 'gone'");
    await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    await db.rawQuery('PRAGMA secure_delete = ON');
  }

  bool inFile(String file) => File(file).existsSync() && latin1.decode(File(file).readAsBytesSync(), allowInvalid: true).contains(word);
  bool found() => inFile(path) || inFile('$path-wal');

  Future<CleanupResult> run({bool room = true}) => DatabaseCleanup.run(db, hasRoom: (_, _) async => room);

  Future<Object?> state() async =>
      (await db.query('settings', where: 'key = ?', whereArgs: [DatabaseCleanup.stateKey])).firstOrNull?['value'];

  test('every connection zeroes what it deletes', () async {
    expect((await db.rawQuery('PRAGMA secure_delete')).single.values.single, 1);
  });

  test('a library without a locked note is left as it is', () async {
    expect(await run(), CleanupResult.notDue);
    expect(await state(), isNull);
  });

  test('it runs once, and the copy from before an upgrade with it, which keeps its time', () async {
    await leftovers();
    await File(path).copy('$path.before-upgrade');
    final then = DateTime(2026, 1, 2);
    await File('$path.before-upgrade').setLastModified(then);
    await DatabaseCleanup.markDue(db);
    expect(found(), isTrue);
    expect(inFile('$path.before-upgrade'), isTrue);

    expect(await run(), CleanupResult.done);
    expect(found(), isFalse);
    expect(inFile('$path.before-upgrade'), isFalse);
    expect(File('$path.before-upgrade').lastModifiedSync(), then);
    expect(await state(), 'done');
    expect((await db.query('settings', where: "key = 'kept'")).single['value'], 'kept');

    await DatabaseCleanup.markDue(db); // (a later lock)
    expect(await run(), CleanupResult.notDue);
  });

  test('without room it is not run, and stays due', () async {
    await leftovers();
    await DatabaseCleanup.markDue(db);
    expect(await run(room: false), CleanupResult.noRoom);
    expect(found(), isTrue);
    expect(await state(), 'due');
    expect(await run(), CleanupResult.done);
    expect(found(), isFalse);
  });

  test('a run that stops before its end is done again', () async {
    await leftovers();
    await DatabaseCleanup.markDue(db);
    DatabaseCleanup.beforeDone = () => throw StateError('stopped');
    expect(await run(), CleanupResult.failed);
    expect(await state(), 'due');
    DatabaseCleanup.beforeDone = null;
    expect(await run(), CleanupResult.done);
    expect(await state(), 'done');
  });

  test('the room is looked for by writing, and nothing is left of it', () async {
    expect(await hasRoomBeside(path, 5 << 20), isTrue);
    expect(File('$path.room').existsSync(), isFalse);
  });

  test('where it stands is of this file alone', () {
    expect(SettingPolicy.isSynced(DatabaseCleanup.stateKey), isFalse);
    expect(SettingPolicy.excludedFromBackup(DatabaseCleanup.stateKey), isTrue);
  });
}
