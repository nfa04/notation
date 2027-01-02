import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/note_knowledge.dart';
import 'package:notes/automations/note_sorter.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/database_schema.dart';
import 'package:notes/data/link_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/ink_link.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

const _expectedV91Indexes = [
  'idx_strokes_note_uid',
  'idx_sync_marks_kind_id',
  'idx_tasks_active_due',
  'idx_reminders_at',
  'idx_native_share_items_item',
  'idx_notes_pdf_path',
  'idx_notes_theme_image',
  'idx_notes_fav_updated',
  'idx_notes_folder_fav_updated',
];

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Database db;
  late NoteRepository notes;
  late LinkRepository links;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('schema_idx_fts_test_');
    db = await AppDatabase.open(path: '${root.path}/notes.db');
    notes = NoteRepository(db);
    links = LinkRepository(db);
  });

  tearDown(() async {
    if (db.isOpen) await db.close();
    await deleteTree(root);
  });

  test('fresh schema and v90->v91 upgrade create all 9 indexes', () async {
    final freshIndexes = {
      for (final r in await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'index'"))
        r['name'] as String,
    };
    expect(freshIndexes, containsAll(_expectedV91Indexes));

    final v90Path = '${root.path}/v90.db';
    final v90 = await databaseFactory.openDatabase(
      v90Path,
      options: OpenDatabaseOptions(
        version: 90,
        onCreate: (d, _) async {
          for (final sql in createStatements) {
            if (_expectedV91Indexes.any(sql.contains)) continue;
            await d.execute(sql);
          }
        },
      ),
    );
    await v90.close();

    final upgraded = await AppDatabase.open(path: v90Path);
    addTearDown(upgraded.close);

    expect((await upgraded.rawQuery('PRAGMA user_version')).single.values.single, schemaVersion);
    final upIndexes = {
      for (final r in await upgraded.rawQuery("SELECT name FROM sqlite_master WHERE type = 'index'"))
        r['name'] as String,
    };
    expect(upIndexes, containsAll(_expectedV91Indexes));
  });

  test('pen-only saveNote skips re-tokenizing pdf_text in note_fts and preserves note_links rowids; title edit reindexes only title', () async {
    final target = await notes.createNote(title: 'Target');
    final id = await notes.createNote(title: 'Slides');
    final n = (await notes.loadNote(id))!;
    n.pdfName = 'deck.pdf';
    n.pdfPath = '/tmp/deck.pdf';
    n.pdfSha256 = 'abc123';
    n.documentText = 'References [Target](note:$target)';
    n.textBoxes[0] = [TextBoxWidgetModel(id: 'b1', position: Offset.zero, initialText: 'Box text')];
    await notes.saveNote(n);
    await notes.text.savePdfText(id, ['Page zero quantum', 'Page one entanglement']);

    Future<Map<String, int>> ftsRowIds() async => {
          for (final r in await db.rawQuery(
            'SELECT rowid, place, page FROM note_fts WHERE note_id = ?',
            [id],
          ))
            '${r['place']}:${r['page']}': r['rowid'] as int,
        };

    Future<List<int>> linkRowIds() async => [
          for (final r in await db.rawQuery(
            'SELECT rowid FROM note_links WHERE source_id = ? ORDER BY rowid',
            [id],
          ))
            r['rowid'] as int,
        ];

    final beforeFts = await ftsRowIds();
    final beforeLinks = await linkRowIds();
    expect(beforeFts.keys, containsAll(['title:-1', 'pdfName:-1', 'document:0', 'textBox:0', 'pdfText:0', 'pdfText:1']));
    expect(beforeLinks, hasLength(1));

    // Pen-only save: add a regular stroke without inkLink.
    final pen = (await notes.loadNote(id))!;
    pen.strokes[0] = [
      DrawingStroke(
        id: 's1',
        color: const Color(0xFF000000),
        width: 2,
        points: const [Offset(0, 0), Offset(20, 20)],
      ),
    ];
    await notes.saveNote(pen);

    expect(notes.lastSavedUpdatedAt(id), (await notes.noteTimes(id))!.edited.millisecondsSinceEpoch);
    expect(await ftsRowIds(), beforeFts);
    expect(await linkRowIds(), beforeLinks);

    // Title-only edit: updates title rowid while keeping pdfText/document/textBox rowids and note_links untouched.
    final renamed = (await notes.loadNote(id))!;
    renamed.title = 'Quantum Slides';
    await notes.saveNote(renamed);

    final afterTitleFts = await ftsRowIds();
    expect(afterTitleFts['title:-1'], isNot(beforeFts['title:-1']));
    expect(afterTitleFts['pdfText:0'], beforeFts['pdfText:0']);
    expect(afterTitleFts['pdfText:1'], beforeFts['pdfText:1']);
    expect(afterTitleFts['document:0'], beforeFts['document:0']);
    expect(afterTitleFts['textBox:0'], beforeFts['textBox:0']);
    expect(await linkRowIds(), beforeLinks);

    // Adding a link-bearing stroke updates note_links without touching pdf_text FTS rows.
    final linked = (await notes.loadNote(id))!;
    linked.strokes[0]!.add(
      DrawingStroke(
        id: 's2',
        color: const Color(0xFF000000),
        width: 2,
        points: const [Offset(30, 0), Offset(50, 20)],
        inkLink: InkLink.note(target),
      ),
    );
    await notes.saveNote(linked);

    final afterInkFts = await ftsRowIds();
    expect(afterInkFts['pdfText:0'], afterTitleFts['pdfText:0']);
    expect(afterInkFts['pdfText:1'], afterTitleFts['pdfText:1']);
    expect(await linkRowIds(), hasLength(2));
  });

  test('deleteNote cleans up cited_places, sync_marks, sync_digest, incoming note_links, and note settings while preserving native_share_items', () async {
    final victim = await notes.createNote(title: 'Victim');
    final other = await notes.createNote(title: 'Other');

    final o = (await notes.loadNote(other))!;
    o.documentText = 'Points to [Victim](note:$victim)';
    await notes.saveNote(o);
    expect(await db.query('note_links', where: 'target_id = ?', whereArgs: [victim]), isNotEmpty);

    await db.insert('cited_places', {
      'made_kind': 'card',
      'made_id': 'c-1',
      'note_id': victim,
      'page': 0,
      'anchor': '',
    });
    await db.insert('sync_marks', {
      'peer': 'peer-a',
      'kind': 'note',
      'id': victim,
      'version': 100,
      'meta': '',
    });
    await db.insert('sync_marks', {
      'peer': 'peer-a',
      'kind': 'note',
      'id': other,
      'version': 100,
      'meta': '',
    });
    await db.insert('sync_digest', {
      'id': victim,
      'version': 100,
      'digest': 'deadbeef',
    });
    await db.insert('sync_digest', {
      'id': other,
      'version': 100,
      'digest': 'cafebabe',
    });
    await db.insert('native_share_items', {
      'share_id': 'sh-1',
      'kind': 'note',
      'id': victim,
    });
    await db.insert('native_share_items', {
      'share_id': 'sh-1',
      'kind': 'note',
      'id': other,
    });
    await db.insert('settings', {'key': 'note_page_$victim', 'value': '3'});
    await db.insert('settings', {'key': 'note_mode_$victim', 'value': 'pen'});
    await db.insert('settings', {'key': 'note_page_$other', 'value': '1'});

    await notes.deleteNote(victim);

    expect(await db.query('cited_places', where: 'note_id = ?', whereArgs: [victim]), isEmpty);
    expect(await db.query('sync_marks', where: "kind = 'note' AND id = ?", whereArgs: [victim]), isEmpty);
    expect(await db.query('sync_digest', where: 'id = ?', whereArgs: [victim]), isEmpty);
    expect(await db.query('note_links', where: 'target_id = ?', whereArgs: [victim]), isEmpty);
    expect(await db.query('settings', where: 'key IN (?, ?)', whereArgs: ['note_page_$victim', 'note_mode_$victim']), isEmpty);

    // native_share_items stays intact so SharedFolderSync can propagate the deletion.
    expect(await db.query('native_share_items', where: "kind = 'note' AND id = ?", whereArgs: [victim]), hasLength(1));

    // Unrelated note rows remain intact.
    expect(await db.query('sync_marks', where: "kind = 'note' AND id = ?", whereArgs: [other]), hasLength(1));
    expect(await db.query('sync_digest', where: 'id = ?', whereArgs: [other]), hasLength(1));
    expect(await db.query('native_share_items', where: "kind = 'note' AND id = ?", whereArgs: [other]), hasLength(1));
    expect(await db.query('settings', where: 'key = ?', whereArgs: ['note_page_$other']), hasLength(1));
  });

  test('deleteFolder preserves native_share_items for deleted folder subtree so SharedFolderSync can react', () async {
    final parent = await notes.createFolder('Parent');
    final child = await notes.createFolder('Child', parentId: parent);
    final keep = await notes.createFolder('Keep');

    for (final fid in [parent, child, keep]) {
      await db.insert('native_share_items', {'share_id': 'sh-f', 'kind': 'folder', 'id': fid});
    }

    await notes.deleteFolder(parent);

    final remaining = await db.query('native_share_items', where: "kind = 'folder'");
    expect(remaining.map((r) => r['id']).toSet(), {parent, child, keep});
  });

  test('deleteNote removes matching mc:/mn:/xs: learning_items via range predicate without touching adjacent prefixes', () async {
    final id = await notes.createNote(title: 'Course Note');
    Future<void> addItem(String itemId, String grp, String data) => db.insert('learning_items', {
          'id': itemId,
          'grp': grp,
          'kind': 'entry',
          'data': data,
          'hlc': 1000,
          'updated_at': 1000,
          'removed': 0,
        });

    await addItem('i-mc', 'mc:course1', '{"cites":[{"n":"$id","p":0}]}');
    await addItem('i-mn', 'mn:$id', '{}');
    await addItem('i-xs', 'xs:sheet1', '{"noteId":"$id"}');
    await addItem('i-keep-adj', 'mc;other', '{"noteId":"$id"}');
    await addItem('i-keep-other', 'mb:$id', '{}');

    await notes.deleteNote(id);

    final states = {
      for (final r in await db.query('learning_items', columns: ['id', 'removed']))
        r['id'] as String: r['removed'] as int,
    };
    expect(states['i-mc'], 1);
    expect(states['i-mn'], 1);
    expect(states['i-xs'], 1);
    expect(states['i-keep-adj'], 0);
    expect(states['i-keep-other'], 0);
  });

  test('ensureFtsPopulated handles mixed indexed and unindexed notes in one pass', () async {
    final already = await notes.createNote(title: 'Already Alpha');
    final missing1 = await notes.createNote(title: 'Missing Beta');
    final missing2 = await notes.createNote(title: 'Missing Gamma');

    await db.insert('settings', {'key': 'fts_indexed', 'value': '0'}, conflictAlgorithm: ConflictAlgorithm.replace);
    await db.delete('note_fts', where: 'note_id IN (?, ?)', whereArgs: [missing1, missing2]);

    // Verify starting state: only `already` is present in note_fts.
    expect(
      {for (final r in await db.rawQuery('SELECT DISTINCT note_id FROM note_fts')) r['note_id'] as String},
      {already},
    );

    await notes.text.ensureFtsPopulated();

    expect(
      {for (final r in await db.rawQuery('SELECT DISTINCT note_id FROM note_fts')) r['note_id'] as String},
      {already, missing1, missing2},
    );
    expect((await notes.text.searchFts('Beta'))!.map((s) => s.noteId), contains(missing1));
    expect((await notes.text.searchFts('Gamma'))!.map((s) => s.noteId), contains(missing2));
    expect((await db.query('settings', where: "key = 'fts_indexed'")).single['value'], '1');
  });

  test('mentionsOf pre-filters via note_fts and preserves unlinked mention semantics', () async {
    final target = await notes.createNote(title: 'Linear Algebra');
    final mentionDoc = await notes.createNote(title: 'Study Plan');
    final mentionBox = await notes.createNote(title: 'Quick Box');
    final linked = await notes.createNote(title: 'Already Linked');
    final plain = await notes.createNote(title: 'Unrelated');

    final d1 = (await notes.loadNote(mentionDoc))!;
    d1.documentText = 'Review Linear Algebra before Friday.';
    await notes.saveNote(d1);

    final d2 = (await notes.loadNote(mentionBox))!;
    d2.textBoxes[1] = [TextBoxWidgetModel(id: 'b1', position: Offset.zero, initialText: 'Ask about linear algebra proofs')];
    await notes.saveNote(d2);

    final d3 = (await notes.loadNote(linked))!;
    d3.documentText = 'See [Linear Algebra](note:$target) for Linear Algebra notes.';
    await notes.saveNote(d3);

    final d4 = (await notes.loadNote(plain))!;
    d4.documentText = 'Groceries and coffee';
    await notes.saveNote(d4);

    final found = await links.mentionsOf(target, 'Linear Algebra');
    expect(found.map((b) => (b.noteId, b.page)).toSet(), {(mentionDoc, null), (mentionBox, 1)});
    expect(found.every((b) => !b.linked), isTrue);
  });

  test('NoteKnowledge._index respects LRU eviction cap', () async {
    final ids = <String>[];
    for (var i = 0; i < 5; i++) {
      final id = await notes.createNote(title: 'LRU Note $i');
      final n = (await notes.loadNote(id))!;
      n.documentText = 'Unique token$i content here';
      await notes.saveNote(n);
      ids.add(id);
    }

    final knowledge = NoteKnowledge(
      notes,
      const NoEmbedder(),
      NoteSorter(notes, const NoEmbedder(), ready: () => false),
      ready: () => false,
      maxCachedNotes: 3,
    );

    // Load 0, 1, 2 -> cache holds [0, 1, 2] (oldest first).
    for (var i = 0; i < 3; i++) {
      await knowledge.retrieve('token$i', only: {ids[i]});
    }
    expect(knowledge.cachedNoteCount, 3);
    expect(knowledge.cachedNoteIds, [ids[0], ids[1], ids[2]]);

    // Touch 0 -> order becomes [1, 2, 0].
    await knowledge.retrieve('token0', only: {ids[0]});
    expect(knowledge.cachedNoteIds, [ids[1], ids[2], ids[0]]);

    // Load 3 -> evicts 1 (LRU), cache holds [2, 0, 3].
    await knowledge.retrieve('token3', only: {ids[3]});
    expect(knowledge.cachedNoteCount, 3);
    expect(knowledge.cachedNoteIds, [ids[2], ids[0], ids[3]]);

    // Retrieving across all 5 notes still finds note 1 from SQLite while staying capped at 3.
    final foundAll = await knowledge.retrieve('token1');
    expect(foundAll.notes.map((n) => n.id), contains(ids[1]));
    expect(knowledge.cachedNoteCount, 3);
  });

  test('searchSources returns typed ink look texts without per-note notes queries', () async {
    final id = await notes.createNote(title: 'Ink Note');
    final n = (await notes.loadNote(id))!;
    n.strokes[0] = [
      DrawingStroke(
        id: 'st-1',
        color: const Color(0xFF000000),
        width: 2,
        points: const [Offset(0, 0), Offset(30, 30)],
      ),
    ];
    final look = InkLook(
      ids: const ['st-1'],
      print: 'print-1',
      text: 'Typed handwriting override',
      shown: true,
      edited: true,
      at: 1000,
    );
    n.inkLooks[look.id] = look;
    await notes.saveNote(n);

    final all = await notes.text.searchSources();
    expect(
      all.any((s) => s.noteId == id && s.place == SearchPlace.handwriting && s.text == 'Typed handwriting override'),
      isTrue,
    );
  });
}
