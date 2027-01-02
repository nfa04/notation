import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/repo_changes.dart';
import 'package:notes/data/repo_write.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Writes that tell what they changed once it is committed.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Database db;
  late RepoChanges hub;
  late List<String> told;

  setUp(() async {
    db = await databaseFactory.openDatabase(inMemoryDatabasePath, options: OpenDatabaseOptions(singleInstance: false));
    await db.execute('CREATE TABLE t (id TEXT PRIMARY KEY)');
    hub = RepoChanges();
    told = [];
    hub.stream.listen((c) => told.add('${c.kind.name} ${c.ids.join(',')}'));
  });

  tearDown(() => db.close());

  Future<int> rows() async => (await db.query('t')).length;

  test('told after the commit, once for each kind, in the order first said', () async {
    await db.write((txn, changes) async {
      await txn.insert('t', {'id': 'a'});
      changes.add(RepoKind.note, ['a']);
      changes.after(() => told.add('after'));
      changes.add(RepoKind.tag);
      changes.add(RepoKind.note, ['b']);
      expect(told, isEmpty);
    }, hub: hub);
    expect(told, ['note a,b', 'after', 'tag ']);
  });

  test('a kind of which not every id is known has none', () async {
    await db.write((txn, changes) async {
      changes.add(RepoKind.note, ['a']);
      changes.add(RepoKind.note);
    }, hub: hub);
    expect(told, ['note ']);
  });

  test('nothing is told when it is rolled back', () async {
    await expectLater(
        db.write((txn, changes) async {
          await txn.insert('t', {'id': 'a'});
          changes.add(RepoKind.note, ['a']);
          changes.after(() => told.add('after'));
          throw StateError('no');
        }, hub: hub),
        throwsStateError);
    expect(told, isEmpty);
    expect(await rows(), 0);
  });

  test('a write inside a write joins it: one transaction, told after its commit', () async {
    Future<void> inner() => db.write((txn, changes) async {
          await txn.insert('t', {'id': 'b'});
          changes.add(RepoKind.task, ['b']);
        }, hub: hub);
    Future<void> single() => db.writeRow((on, changes) async {
          await on.insert('t', {'id': 'c'});
          changes.add(RepoKind.event, ['c']);
        }, hub: hub);
    await db.write((txn, changes) async {
      await inner();
      await single();
      db.tellWritten((c) => c.add(RepoKind.card), hub: hub);
      expect(told, isEmpty);
    }, hub: hub);
    expect(told, ['task b', 'event c', 'card ']);

    told.clear();
    await expectLater(
        db.write((txn, changes) async {
          await txn.delete('t');
          await inner();
          throw StateError('no');
        }, hub: hub),
        throwsStateError);
    expect(told, isEmpty);
    expect(await rows(), 2);
  });

  test('outside a write, a single statement is told when it is done', () async {
    await db.writeRow((on, changes) async {
      await on.insert('t', {'id': 'a'});
      changes.add(RepoKind.folder, ['a']);
    }, hub: hub);
    db.tellWritten((c) => c.add(RepoKind.card), hub: hub);
    expect(told, ['folder a', 'card ']);
  });
}
