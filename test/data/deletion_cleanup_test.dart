import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/content_store.dart';
import 'package:notes/data/database_schema.dart';
import 'package:notes/data/event_repository.dart';
import 'package:notes/data/file_gc.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notation_content/models/rich_text.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

Uint8List _bytes(int len, int seed) => Uint8List.fromList(List.generate(len, (i) => (i * 41 + seed) % 256));

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Database db;
  late NoteRepository notes;
  late CardRepository cards;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('deletion_cleanup_');
    db = await AppDatabase.open(path: '${root.path}/n.db');
    ContentStore.shared = ContentStore(Directory('${root.path}/blobs'));
    notes = NoteRepository(db);
    cards = CardRepository(db);
  });

  tearDown(() async {
    FileGc.activePaths = null;
    ContentStore.shared = null;
    if (db.isOpen) await db.close();
    await deleteTree(root);
  });

  test('deleteNote atomically cleans reminders, locked_study, settings, sync_stubs, study items, and releases blobs/theme_image', () async {
    final store = ContentStore.shared!;
    final n1 = await notes.createNote(title: 'Secret', id: 'n1');
    final n2 = await notes.createNote(title: 'Other', id: 'n2');

    final themeFile = File('${root.path}/note_images/n1.png')..createSync(recursive: true);
    themeFile.writeAsBytesSync([1, 2, 3]);
    await notes.setNoteThemeImage(n1, themeFile.path);

    final lockBlob = _bytes(200, 3);
    final lockSha = await store.put(lockBlob);
    await db.insert('note_locks', {
      'note_id': n1,
      'mode': 2,
      'salt': _bytes(16, 1),
      'iterations': 1000,
      'data_sha': lockSha,
      'open': 0,
    });
    await db.insert('locked_study', {'note_id': n1, 'kind': 'card', 'id': 'c1', 'hash': 'h1'});
    await db.insert('reminders', {'id': 'r1', 'kind': 'note', 'ref_id': n1, 'title': 'R1', 'at': 1000, 'created_at': 1000});
    await db.insert('reminders', {'id': 'r2', 'kind': 'note', 'ref_id': n2, 'title': 'R2', 'at': 1000, 'created_at': 1000});
    await db.insert('settings', {'key': 'assistant_chat:$n1', 'value': '[]'});
    await db.insert('settings', {'key': 'assistant_chat:$n2', 'value': '[]'});
    await db.insert('sync_stubs', {'id': n1});
    await db.insert('sync_stubs', {'id': n2});
    await db.insert('mastery_log', {'id': 'm1', 'note_id': n1, 'at': 1000, 'score': 1.0, 'kind': 'quiz'});

    final picBytes = _bytes(150, 9);
    final picId = await cards.putPicture(picBytes, width: 10, height: 10);
    final picSha = ContentStore.hashOf(picBytes);
    await cards.addAll(n1, [Flashcard('Q1', 'A1', kind: CardKind.region, media: {'picture': picId})]);
    final cardId = (await cards.all(source: n1)).single.id;
    await cards.learning.setSuspended([cardId], true);

    // Single-note quiz (must be marked removed) vs shared quiz (must stay active).
    await db.insert('learning_items', {
      'id': 'q1_item',
      'grp': 'q:solo',
      'kind': 'question',
      'data': '{"noteId":"$n1"}',
      'hlc': 100,
      'updated_at': 1,
      'removed': 0,
    });
    await db.insert('learning_items', {
      'id': 'q2_item1',
      'grp': 'q:shared',
      'kind': 'question',
      'data': '{"noteId":"$n1"}',
      'hlc': 100,
      'updated_at': 1,
      'removed': 0,
    });
    await db.insert('learning_items', {
      'id': 'q2_item2',
      'grp': 'q:shared',
      'kind': 'question',
      'data': '{"noteId":"$n2"}',
      'hlc': 100,
      'updated_at': 1,
      'removed': 0,
    });

    await notes.deleteNote(n1);

    expect(await db.query('notes', where: 'id = ?', whereArgs: [n1]), isEmpty);
    expect(await db.query('note_locks', where: 'note_id = ?', whereArgs: [n1]), isEmpty);
    expect(await db.query('locked_study', where: 'note_id = ?', whereArgs: [n1]), isEmpty);
    expect(await db.query('reminders', where: 'ref_id = ?', whereArgs: [n1]), isEmpty);
    expect(await db.query('reminders', where: 'ref_id = ?', whereArgs: [n2]), hasLength(1));
    expect(await db.query('settings', where: 'key = ?', whereArgs: ['assistant_chat:$n1']), isEmpty);
    expect(await db.query('settings', where: 'key = ?', whereArgs: ['assistant_chat:$n2']), hasLength(1));
    expect(await db.query('sync_stubs', where: 'id = ?', whereArgs: [n1]), isEmpty);
    expect(await db.query('sync_stubs', where: 'id = ?', whereArgs: [n2]), hasLength(1));
    expect(await db.query('mastery_log', where: 'note_id = ?', whereArgs: [n1]), isEmpty);
    expect(await db.query('review_cards', where: 'source = ?', whereArgs: [n1]), isEmpty);
    expect(await db.query('card_meta', where: 'card_id = ?', whereArgs: [cardId]), isEmpty);
    expect(await db.query('card_pictures', where: 'id = ?', whereArgs: [picId]), isEmpty);

    expect((await db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['note', n1])), hasLength(1));
    expect((await db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['card', cardId])), hasLength(1));

    expect((await db.query('learning_items', where: 'id = ?', whereArgs: ['q1_item'])).single['removed'], 1);
    expect((await db.query('learning_items', where: 'id = ?', whereArgs: ['q2_item2'])).single['removed'], 0);

    expect(themeFile.existsSync(), isFalse);
    expect(await store.get(lockSha), isNull);
    expect(await store.get(picSha), isNull);
  });

  test('deleteFolder clears saved_graphs.folder_id, deletes descendant theme_images, and writes tombstones', () async {
    final parent = await notes.createFolder('Parent');
    final child = await notes.createFolder('Child', parentId: parent);
    final sibling = await notes.createFolder('Sibling');

    final imgParent = File('${root.path}/folder_images/p.png')..createSync(recursive: true);
    imgParent.writeAsBytesSync([1]);
    final imgChild = File('${root.path}/folder_images/c.png')..createSync(recursive: true);
    imgChild.writeAsBytesSync([2]);
    final imgSibling = File('${root.path}/folder_images/s.png')..createSync(recursive: true);
    imgSibling.writeAsBytesSync([3]);

    await notes.setFolderThemeImage(parent, imgParent.path);
    await notes.setFolderThemeImage(child, imgChild.path);
    await notes.setFolderThemeImage(sibling, imgSibling.path);

    await db.insert('saved_graphs', {'uid': 'g1', 'name': 'G1', 'mode': 'notes', 'folder_id': parent, 'built_at': 1, 'updated_at': 1, 'payload': '{}'});
    await db.insert('saved_graphs', {'uid': 'g2', 'name': 'G2', 'mode': 'notes', 'folder_id': child, 'built_at': 1, 'updated_at': 1, 'payload': '{}'});
    await db.insert('saved_graphs', {'uid': 'g3', 'name': 'G3', 'mode': 'notes', 'folder_id': sibling, 'built_at': 1, 'updated_at': 1, 'payload': '{}'});

    await notes.deleteFolder(parent);

    expect(await db.query('folders', where: 'id IN (?, ?)', whereArgs: [parent, child]), isEmpty);
    expect(await db.query('folders', where: 'id = ?', whereArgs: [sibling]), hasLength(1));
    expect((await db.query('sync_tombstones', where: "kind = 'folder'")).map((r) => r['id']).toSet(), {parent, child});

    final g1 = (await db.query('saved_graphs', where: 'uid = ?', whereArgs: ['g1'])).single;
    final g2 = (await db.query('saved_graphs', where: 'uid = ?', whereArgs: ['g2'])).single;
    final g3 = (await db.query('saved_graphs', where: 'uid = ?', whereArgs: ['g3'])).single;
    expect(g1['folder_id'], isNull);
    expect(g2['folder_id'], isNull);
    expect(g3['folder_id'], sibling);

    expect(imgParent.existsSync(), isFalse);
    expect(imgChild.existsSync(), isFalse);
    expect(imgSibling.existsSync(), isTrue);
  });

  test('CardRepository remove and removeSource write tombstones and prune unused pictures transactionally', () async {
    final pic = _bytes(120, 5);
    final picId = await cards.putPicture(pic, width: 5, height: 5);
    await cards.addAll('s1', [
      Flashcard('Q1', 'A1', kind: CardKind.region, media: {'picture': picId}),
      Flashcard('Q2', 'A2'),
    ]);
    final allS1 = await cards.all(source: 's1');
    final c1 = allS1.firstWhere((c) => c.card.front == 'Q1');
    final c2 = allS1.firstWhere((c) => c.card.front == 'Q2');
    await cards.review(c1, Recall.good);

    await cards.remove(c1.id);
    expect(await cards.log(c1.id), isEmpty);
    expect(await db.query('card_pictures', where: 'id = ?', whereArgs: [picId]), isEmpty);
    expect(await db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['card', c1.id]), hasLength(1));

    await cards.removeSource('s1');
    expect(await cards.count(source: 's1'), 0);
    expect(await db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['card', c2.id]), hasLength(1));
  });

  test('defensive parsing skips malformed spans and malformed synced event JSON without crashing', () async {
    final id = await notes.createNote(title: 'Corrupt spans');
    await db.update(
      'notes',
      {'document_spans': '[{"s":"bad","e":1,"t":"bold"},{"s":0,"e":2,"t":"bold","v":123}]'},
      where: 'id = ?',
      whereArgs: [id],
    );
    await db.insert('text_boxes', {
      'id': 'b1',
      'note_id': id,
      'page_index': 0,
      'x': 0,
      'y': 0,
      'width': 100,
      'height': 40,
      'text': 'hi',
      'spans': '{not json',
    });

    final loaded = (await notes.loadNote(id))!;
    expect(loaded.documentSpans, hasLength(1));
    expect(loaded.documentSpans.single.type, AttributeType.bold);
    expect(loaded.documentSpans.single.value, isNull);
    expect(loaded.textBoxes[0]!.single.attributes, isEmpty);

    final events = EventRepository(db);
    await events.createCalendar('Cal', id: 'cal1');
    await db.insert('local_events', {
      'id': 'ev1',
      'calendar_id': 'cal1',
      'title': 'Synced',
      'start_at': 1000,
      'end_at': 2000,
      'exdates': '[1000, "bad"]',
      'overrides': '{"bad": {"title": "x"}, "1000": "notmap", "2000": {"title": "ok"}}',
      'alarms': '{"not": "list"}',
      'attendees': '[123, "a@example.com"]',
      'updated_at': 10,
    });

    final ev = (await events.event('ev1'))!;
    expect(ev.exdates.map((d) => d.millisecondsSinceEpoch).toList(), [1000]);
    expect(ev.overrides, {2000: {'title': 'ok'}});
    expect(ev.alarms, isEmpty);
    expect(ev.attendees, ['a@example.com']);
  });

  test('FileGc cleans note_images and folder_images, respects activePaths, and uses explicit column allowlist', () async {
    File put(String folder, String name) {
      final f = File('${root.path}/$folder/$name')..createSync(recursive: true);
      f.writeAsBytesSync(List.filled(64, 1));
      return f;
    }

    final orphanNoteImg = put('note_images', 'orphan_note.png');
    final orphanFolderImg = put('folder_images', 'orphan_folder.png');
    final activeImg = put('note_images', 'active_undo.png');
    final boxImg = put('images', 'in_textbox.png');
    final versionFile = put('pdfs', 'v1.notation');
    final audioFile = put('images', 'rec.m4a');
    // Mentioned only in a non-allowlisted column (notes.title): should NOT protect it.
    final titleOnly = put('images', 'only_in_title.png');

    final noteId = await notes.createNote(title: titleOnly.path);
    await db.insert('text_boxes', {
      'id': 'tb1',
      'note_id': noteId,
      'page_index': 0,
      'x': 0,
      'y': 0,
      'width': 100,
      'height': 50,
      'text': 'see ![img](image:${boxImg.path})',
    });
    await db.insert('note_versions', {
      'id': 'v1',
      'note_id': noteId,
      'created_at': 1,
      'fingerprint': 'fp',
      'file': versionFile.path,
    });
    await db.insert('note_audio', {
      'id': 'a1',
      'note_id': noteId,
      'kind': 'recording',
      'file': audioFile.path,
      'created_at': 1,
    });

    FileGc.activePaths = () => {activeImg.path};
    final res = await FileGc.run(db, root, now: DateTime.now().add(const Duration(hours: 2)), web: false);
    expect(res.skipped, isNull);
    expect(res.deleted, 3);
    expect(orphanNoteImg.existsSync(), isFalse);
    expect(orphanFolderImg.existsSync(), isFalse);
    expect(titleOnly.existsSync(), isFalse);
    expect(activeImg.existsSync(), isTrue);
    expect(boxImg.existsSync(), isTrue);
    expect(versionFile.existsSync(), isTrue);
    expect(audioFile.existsSync(), isTrue);
  });

  test('schema v79 creates all expected indexes and fileVersion reads uncheckpointed WAL version', () async {
    final idxRows = await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'index'");
    final names = {for (final r in idxRows) r['name'] as String};
    expect(names, containsAll([
      'idx_strokes_ink_link',
      'idx_review_cards_source',
      'idx_local_events_calendar',
      'idx_images_path',
      'idx_notes_deleted',
      'idx_notes_title_lower',
      'idx_note_versions_manual',
      'idx_learning_items_kind',
    ]));

    // Simulate a WAL-mode database whose user_version bump is still in the WAL.
    final walDbPath = '${root.path}/wal_ver.db';
    final walDb = await databaseFactory.openDatabase(walDbPath, options: OpenDatabaseOptions(singleInstance: false));
    await walDb.rawQuery('PRAGMA journal_mode = WAL');
    await walDb.rawQuery('PRAGMA user_version = ${schemaVersion - 1}');
    await walDb.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    await walDb.rawQuery('PRAGMA user_version = $schemaVersion');
    expect(File('$walDbPath-wal').existsSync(), isTrue);
    expect(await AppDatabase.fileVersion(walDbPath), schemaVersion);
    await walDb.close();

    // Upgrading a DB without note_locks must keep .before-upgrade rather than deleting it.
    final noLocksPath = '${root.path}/nolocks.db';
    final old = await databaseFactory.openDatabase(
      noLocksPath,
      options: OpenDatabaseOptions(
        version: schemaVersion - 1,
        onCreate: (d, _) async {
          for (final sql in createStatements) {
            await d.execute(sql);
          }
          await d.execute('DROP TABLE note_locks');
        },
      ),
    );
    await old.close();
    final upgraded = await AppDatabase.open(path: noLocksPath);
    expect(File('$noLocksPath.before-upgrade').existsSync(), isTrue);
    await upgraded.close();
  });
}
