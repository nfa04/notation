// An install of any released version (and of the main line before this change) upgrades by itself: the database as that version made
// it, with a note and its history in it, opens with the current code, loses nothing and works on. The schemas in support/schemas are
// the `createStatements` of each tag, as they were (schema_<version>.json).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/database_schema.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/history/note_history.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

Future<Map<String, Set<String>>> _columns(Database db) async => {
      for (final t in await db.rawQuery("SELECT name FROM sqlite_master WHERE type IN ('table', 'trigger', 'index') AND name NOT LIKE 'sqlite_%'"))
        t['name'] as String: {for (final c in await db.rawQuery('PRAGMA table_info(${t['name']})')) c['name'] as String},
    };

void main() {
  setUpAll(AppDatabase.initFfi);

  final schemas = {
    for (final f in Directory('test/support/schemas').listSync().whereType<File>())
      int.parse(RegExp(r'schema_(\d+)\.json$').firstMatch(f.path)!.group(1)!): f,
  };

  test('there is a schema for every release', () => expect(schemas.keys, containsAll([53, 57, 63, 72, 75, 78, 88, 89])));

  for (final version in schemas.keys.toList()..sort()) {
    test('a database of schema $version upgrades with everything in it', () async {
      final dir = await Directory.systemTemp.createTemp('upgrade_$version');
      addTearDown(() => deleteTree(dir));
      final path = '${dir.path}/n.db';
      final old = await databaseFactory.openDatabase(path, options: OpenDatabaseOptions(version: version, onCreate: (d, _) async {
        for (final sql in (jsonDecode(schemas[version]!.readAsStringSync()) as List).cast<String>()) {
          await d.execute(sql);
        }
      }));
      await old.insert('notes', {'id': 'n1', 'title': 'Kept', 'created_at': 1, 'updated_at': 2});
      final hadHistory = (await _columns(old)).containsKey('note_versions');
      if (hadHistory) {
        await old.insert('note_versions', {'id': 'v1', 'note_id': 'n1', 'created_at': 3, 'manual': 1, 'label': 'mine', 'reason': 'edit', 'fingerprint': 'f', 'file': '${dir.path}/v1.zip'});
      }
      final hadPeers = (await _columns(old))['sync_peers']?.contains('got_hlc') ?? false;
      if (hadPeers) await old.insert('sync_peers', {'peer': 'p', 'seen_at': 5, 'full_at': 6, 'acked_hlc': 7, 'got_hlc': 8});
      await old.close();

      final db = await AppDatabase.open(path: path);
      addTearDown(db.close);
      expect((await db.rawQuery('PRAGMA user_version')).single.values.single, schemaVersion);
      expect((await db.query('notes')).single['title'], 'Kept');
      // (moves of pages are kept since schema 90: an earlier version has made none)
      expect(await db.query('page_moves'), isEmpty);
      // (and where the text of a note stands in the full-text index since schema 95: filled as notes are indexed, not by the upgrade)
      expect(await db.query('note_search_rows'), isEmpty);
      if (hadHistory) expect((await db.query('note_versions')).single['label'], 'mine');

      // the other devices are asked once for all they have: a version before schema 89 may have left out what it could not read
      if (hadPeers) {
        final peer = (await db.query('sync_peers')).single;
        expect((peer['seen_at'], peer['acked_hlc'], peer['got_hlc']), (5, 7, version < 89 ? 0 : 8));
      }
      // and the clock of the notes is the one of now, not the trigger the earlier version made
      final clock = await db.rawQuery("SELECT sql FROM sqlite_master WHERE name = 'notes_hlc_tick'");
      expect(clock.single['sql'], contains('random()'));

      // nothing a new install has is missing
      final fresh = await AppDatabase.open(path: '${dir.path}/fresh.db');
      addTearDown(fresh.close);
      final now = await _columns(db);
      for (final e in (await _columns(fresh)).entries) {
        expect(now.keys, contains(e.key), reason: 'from $version');
        expect(now[e.key], containsAll(e.value), reason: '${e.key} from $version');
      }

      // and it works on
      final notes = NoteRepository(db);
      final history = NoteHistory(db, notes, supportDirectory: () async => dir);
      addTearDown(history.dispose);
      await notes.saveNote((await notes.loadNote('n1'))!..title = 'Changed');
      expect((await db.query('note_search_rows', where: "note_id = 'n1' AND place = 'title'")).single['ids'], isNotEmpty);
      final made = (await history.snapshot('n1'))!;
      expect((await history.read(made)).note.title, 'Changed');
    });
  }
}
