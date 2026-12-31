import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/database_schema.dart';
import 'package:path/path.dart' as p;

import '../support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('db_quick_check_');
  });

  tearDown(() => deleteTree(dir));

  test('open throws StateError when PRAGMA quick_check(1) detects corruption and reports pre-upgrade copy', () async {
    final dbPath = p.join(dir.path, 'notes.db');
    final db = await AppDatabase.open(path: dbPath);
    for (var i = 0; i < 40; i++) {
      await db.insert('notes', {
        'id': 'n$i',
        'title': 'Note $i ${'x' * 200}',
        'created_at': i,
        'updated_at': i,
      });
    }
    await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    await db.close();

    // Corrupt a data page near the end of the file (leaving header and sqlite_master intact so open succeeds).
    final file = File(dbPath);
    final bytes = await file.readAsBytes();
    const pageSize = 4096;
    expect(bytes.length, greaterThanOrEqualTo(pageSize * 3));
    for (var i = bytes.length - pageSize; i < bytes.length; i++) {
      bytes[i] = 0xAA;
    }
    await file.writeAsBytes(bytes, flush: true);

    await expectLater(
      AppDatabase.open(path: dbPath),
      throwsA(isA<StateError>().having(
        (e) => e.message,
        'message',
        allOf(contains('quick_check'), contains('No pre-upgrade copy')),
      )),
    );

    final backup = File('$dbPath.before-upgrade')..writeAsStringSync('backup');
    expect(backup.existsSync(), isTrue);

    await expectLater(
      AppDatabase.open(path: dbPath),
      throwsA(isA<StateError>().having(
        (e) => e.message,
        'message',
        allOf(contains('quick_check'), contains('A pre-upgrade copy exists')),
      )),
    );
  });

  /// A database with some rows, closed with its log folded in; with [damage] its last page is overwritten.
  Future<String> library({bool damage = true, int? version}) async {
    final dbPath = p.join(dir.path, 'notes.db');
    final db = await AppDatabase.open(path: dbPath);
    for (var i = 0; i < 40; i++) {
      await db.insert('notes', {'id': 'n$i', 'title': 'Note $i ${'x' * 200}', 'created_at': i, 'updated_at': i});
    }
    if (version != null) await db.execute('PRAGMA user_version = $version');
    await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    await db.close();
    if (damage) {
      final file = File(dbPath);
      final bytes = await file.readAsBytes();
      for (var i = bytes.length - 4096; i < bytes.length; i++) {
        bytes[i] = 0xAA;
      }
      await file.writeAsBytes(bytes, flush: true);
    }
    return dbPath;
  }

  File stamp(String dbPath) => File('$dbPath.checked');
  String ago(Duration d) => '${DateTime.now().subtract(d).millisecondsSinceEpoch}';
  final damaged = throwsA(isA<StateError>().having((e) => e.message, 'message', contains('quick_check')));

  /// Opens after a clean exit, lets a check that is due run, and gives what it reported.
  Future<List<String>> openCleanly(String dbPath) async {
    AppDatabase.backgroundCheck = null;
    final reported = <String>[];
    final db = await AppDatabase.open(path: dbPath, uncleanExit: false, onDamaged: reported.add, checkDelay: Duration.zero);
    await AppDatabase.backgroundCheck;
    await db.close();
    return reported;
  }

  test('after a clean exit a database checked this week is not read again at the start or after it', () async {
    final dbPath = await library();
    stamp(dbPath).writeAsStringSync(ago(const Duration(days: 6)));
    expect(await openCleanly(dbPath), isEmpty);
    expect(AppDatabase.backgroundCheck, isNull);
  });

  test('after an unclean exit the database is checked before it opens, and again at every start until it passes', () async {
    final dbPath = await library();
    stamp(dbPath).writeAsStringSync(ago(Duration.zero));
    await expectLater(AppDatabase.open(path: dbPath, uncleanExit: true), damaged);
    await expectLater(AppDatabase.open(path: dbPath, uncleanExit: false), damaged);
  });

  test('an upgrade is followed by the check before the database opens', () async {
    final dbPath = await library(version: schemaVersion - 1);
    stamp(dbPath).writeAsStringSync(ago(Duration.zero));
    await expectLater(AppDatabase.open(path: dbPath, uncleanExit: false), damaged);
  });

  test('a weekly check that is due runs after the database opened and reports damage', () async {
    final dbPath = await library();
    stamp(dbPath).writeAsStringSync(ago(const Duration(days: 8)));
    final reported = await openCleanly(dbPath);
    expect(reported.single, contains('quick_check'));
    expect(stamp(dbPath).readAsStringSync(), 'failed');
    await expectLater(AppDatabase.open(path: dbPath, uncleanExit: false), damaged);
  });

  test('a weekly check that passes is noted and reports nothing', () async {
    final dbPath = await library(damage: false);
    stamp(dbPath).deleteSync();
    expect(await openCleanly(dbPath), isEmpty);
    expect(int.parse(stamp(dbPath).readAsStringSync()), greaterThan(0));
    expect(await openCleanly(dbPath), isEmpty);
    expect(AppDatabase.backgroundCheck, isNull);
  });
}
