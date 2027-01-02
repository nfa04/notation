import 'dart:io';

import 'package:flutter/foundation.dart' show Uint8List;
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/history/note_history.dart';
import 'package:notes/previews/note_preview.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

/// Every table of the database is either emptied of a note when the note is locked, or listed here with the reason it need not be.
/// A new table fails this test until it is put in one of the two lists (and, if it holds something of a note, purged: see
/// `LockRepository.purgeContent`, `LockedStudy` and the `onSealed` callback).
void main() {
  setUpAll(AppDatabase.initFfi);

  const id = 'guarded';

  /// Table -> the values of a row that is of the note (columns not named are filled in by their type).
  const purged = <String, Map<String, Object?>>{
    'strokes': {'note_id': id},
    'text_boxes': {'note_id': id},
    'highlights': {'note_id': id},
    'images': {'note_id': id},
    'pdf_text': {'note_id': id},
    'ink_text': {'note_id': id},
    'ink_reads': {'note_id': id},
    'note_embeddings': {'note_id': id},
    'note_chunks': {'note_id': id},
    'note_chunk_state': {'note_id': id},
    'note_ai': {'note_id': id},
    'facts': {'note_id': id},
    'fact_state': {'note_id': id},
    'concept_mentions': {'note_id': id},
    'concept_relations': {'note_id': id},
    'concept_state': {'note_id': id},
    'note_properties': {'note_id': id},
    'note_audio': {'note_id': id, 'kind': 'recording'},
    'audio_marks': {'note_id': id},
    'note_versions': {'note_id': id, 'blobs': '', 'parents': null, 'file': 'no-such-version-file'},
    'note_branches': {'note_id': id},
    'note_refs': {'note_id': id},
    'note_links': {'source_id': id},
    'note_fts': {'note_id': id, 'place': 'document', 'page': 0, 'text': 'words'},
    'note_search_rows': {'note_id': id, 'place': 'document', 'ids': '1'},
    'cited_places': {'note_id': id},
    'note_tags': {'note_id': id},
    'page_bookmarks': {'note_id': id},
    'reminders': {'kind': 'note', 'ref_id': id},
    'review_cards': {'id': 'card', 'source': id, 'kind': 'basic', 'media': null},
    'review_log': {'card_id': 'card'},
    'learning_items': {'grp': 'q:quiz', 'kind': 'question', 'data': '{"noteId":"$id"}', 'removed': 0},
  };

  /// Tables a locked note may leave rows in (or that never hold anything of a note), and why.
  const exempt = <String, String>{
    'notes': 'the note stays; purgeContent blanks its content columns',
    'folders': 'holds nothing of a note',
    'note_locks': 'the lock itself, with the encrypted block',
    'locked_study': 'ids and digests of what the block holds, no content',
    'mastery_log': 'scores at places; the ref of quiz rows, which holds words, is cleared',
    'page_moves': 'page numbers only',
    'card_meta': 'the deck and suspended flag of a card id',
    'card_pictures': 'no note column; LockedStudy removes the pictures nothing else names',
    'sync_marks': 'versions per device; the base of the note is cleared',
    'sync_digest': 'digests; the base of the note is cleared',
    'sync_bases': 'purgeContent deletes the ones no mark points to',
    'sync_lineage': 'versions only',
    'sync_stubs': 'note ids only',
    'sync_tombstones': 'ids of deleted things',
    'sync_peers': 'holds nothing of a note',
    'sync_told': 'signatures only',
    'native_shares': 'the name the person gave a share, which the sharing service has too',
    'native_share_items': 'ids only',
    'saved_graphs': 'scrubGraphs takes the note out of the payload',
    'graph_versions': 'scrubGraphs takes the note out of the payload',
    'concept_same': 'names; forgetUnusedNames drops those no unlocked note uses',
    'concept_wrong': 'names; forgetUnusedNames drops those no unlocked note uses',
    'settings': 'the chat of the note is removed; what else quotes it is put away by LockedStudy and HiddenText',
    'styles': 'looks of calendars, events, tasks and days',
    'templates': 'copies the person saved as templates, not tied to a note',
    'tasks': 'the person\'s to-dos, not tied to a note',
    'task_events': 'where a to-do was put on a calendar',
    'ics_calendars': 'imported calendars',
    'local_calendars': 'calendars',
    'local_events': 'events of the person\'s calendar, not tied to a note',
    'event_cache': 'events of calendar servers',
  };

  late Directory dir;
  late Database db;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('purge_guard');
    db = await AppDatabase.open(path: p.join(dir.path, 'notes.db'));
  });

  tearDown(() async {
    await db.close();
    await deleteTree(dir);
  });

  /// The tables of the schema, without the ones SQLite and FTS5 keep for themselves.
  Future<List<String>> tables() async => [
        for (final r in await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'note\\_fts\\_%' ESCAPE '\\' ORDER BY name"))
          r['name'] as String,
      ];

  /// A row of [table] with [values]; a column that must have a value and is not named gets one of its type.
  Future<void> seed(String table, Map<String, Object?> values) async {
    final row = <String, Object?>{...values};
    for (final c in await db.rawQuery('PRAGMA table_info($table)')) {
      final name = c['name'] as String, type = (c['type'] as String).toUpperCase();
      final needed = (c['notnull'] as int) == 1 && c['dflt_value'] == null || (c['pk'] as int) > 0 && type != 'INTEGER';
      if (row.containsKey(name) || !needed) continue;
      row[name] = switch (type) { 'INTEGER' => 1, 'REAL' => 1.0, 'BLOB' => Uint8List(8), _ => 'x' };
    }
    await db.insert(table, row);
  }

  Future<int> count(String table) async => (await db.rawQuery('SELECT COUNT(*) AS n FROM $table')).single['n'] as int;

  test('every table is purged when a note is locked, or exempt for a stated reason', () async {
    final all = await tables();
    expect(all.toSet().difference({...purged.keys, ...exempt.keys}), isEmpty, reason: 'a new table: purge it when its note is locked, or say above why not');
    expect({...purged.keys, ...exempt.keys}.difference(all.toSet()), isEmpty, reason: 'listed above but not in the schema');
    expect(purged.keys.toSet().intersection(exempt.keys.toSet()), isEmpty);
    // (a table with a column that names a note is not exempt without being looked at: these are the ones that were)
    const looked = {'mastery_log', 'page_moves', 'note_locks', 'locked_study'};
    for (final table in exempt.keys) {
      final columns = [for (final c in await db.rawQuery('PRAGMA table_info($table)')) c['name'] as String];
      final foreign = [for (final f in await db.rawQuery('PRAGMA foreign_key_list($table)')) f['table'] as String];
      if (columns.contains('note_id') || foreign.contains('notes')) expect(looked, contains(table), reason: '$table refers to notes');
    }
  });

  test('sealing leaves no row of the note in any table that is to be purged', () async {
    final repo = NoteRepository(db);
    final history = NoteHistory(db, repo, supportDirectory: () async => dir);
    addTearDown(history.dispose);
    final audio = AudioRepository(db, root: () async => Directory(p.join(dir.path, 'audio')));
    await repo.createNote(title: 'Guarded', id: id);
    await db.update('notes', {'lock_mode': 2}, where: 'id = ?', whereArgs: [id]);
    for (final MapEntry(:key, :value) in purged.entries) {
      await db.delete(key); // (the rows the note was made with)
      await seed(key, value);
      expect(await count(key), 1, reason: key);
    }

    // what putting a note away runs (see NoteLockService): the study content is written down, then everything is taken out
    await repo.locks.study.record(id, await repo.locks.study.collect(id));
    await repo.locks.purgeContent(id, extraPurge: () async {
      await history.forgetNote(id, wipe: true);
      await audio.removeAllFor(id, wipe: true);
      await NotePreviews.forget(id, supportDirectory: () async => dir);
    });

    final left = [for (final table in purged.keys) if (await count(table) > 0) table];
    expect(left, isEmpty);
  });
}
