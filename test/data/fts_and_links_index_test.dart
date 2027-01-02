import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/database_schema.dart';
import 'package:notes/data/link_repository.dart';
import 'package:notes/data/lock_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/markdown/mention.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/ink_link.dart';
import 'package:notes/models/pdf_models.dart';
import 'package:notation_content/search/search_query.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Database db;
  late NoteRepository notes;
  late LinkRepository links;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('fts_links_test_');
    db = await AppDatabase.open(path: '${root.path}/notes.db');
    notes = NoteRepository(db);
    links = LinkRepository(db);
  });

  tearDown(() async {
    if (db.isOpen) await db.close();
    await deleteTree(root);
  });

  test('migrates v79 to v80 and lazily backfills note_fts and note_links', () async {
    final legacyPath = '${root.path}/v79.db';
    final legacy = await databaseFactory.openDatabase(
      legacyPath,
      options: OpenDatabaseOptions(
        version: 79,
        onCreate: (d, _) async {
          for (final sql in createStatements) {
            if (sql.contains('note_fts') || sql.contains('note_links')) continue;
            await d.execute(sql);
          }
          await d.insert('notes', {
            'id': 'n-target',
            'title': 'Target Topic',
            'document_text': 'Target content about café',
            'created_at': 1000,
            'updated_at': 1000,
          });
          await d.insert('notes', {
            'id': 'n-src',
            'title': 'Source Note',
            'document_text': 'See [[Target Topic#Section|Alias]] and [link](note:n-target)',
            'created_at': 2000,
            'updated_at': 2000,
          });
          await d.insert('text_boxes', {
            'id': 'tb1',
            'note_id': 'n-src',
            'page_index': 2,
            'x': 0,
            'y': 0,
            'width': 100,
            'height': 40,
            'text': 'Box pointing to ${noteLink('n-target', 'Target')}',
          });
        },
      ),
    );
    await legacy.close();

    final upgraded = await AppDatabase.open(path: legacyPath);
    addTearDown(upgraded.close);

    expect((await upgraded.rawQuery('PRAGMA user_version')).single.values.single, schemaVersion);
    final tables = {
      for (final r in await upgraded.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'")) r['name'] as String,
    };
    expect(tables, containsAll(['note_fts', 'note_links']));

    final indexes = {
      for (final r in await upgraded.rawQuery("SELECT name FROM sqlite_master WHERE type = 'index'")) r['name'] as String,
    };
    expect(indexes, containsAll([
      'idx_note_links_target_id',
      'idx_note_links_target_title',
      'idx_note_links_source',
    ]));

    final upNotes = NoteRepository(upgraded);
    final upLinks = LinkRepository(upgraded);

    final ftsHits = await upNotes.text.searchFts('cafe');
    expect(ftsHits, isNotNull);
    expect(ftsHits!.map((s) => (s.noteId, s.place)), contains(('n-target', SearchPlace.document)));
    expect(
      (await upgraded.query('settings', where: "key = 'fts_indexed'")).single['value'],
      '1',
    );

    final backlinks = await upLinks.linksTo('n-target');
    expect(backlinks.map((b) => (b.noteId, b.page)).toSet(), {('n-src', null), ('n-src', 2)});
    expect(
      (await upgraded.query('settings', where: "key = 'links_indexed'")).single['value'],
      '1',
    );
  });

  test('FTS5 indexes all text places and handles hostile queries without syntax errors', () async {
    final id = await notes.createNote(title: 'Quantum Café');
    final n = (await notes.loadNote(id))!;
    n.pdfName = 'Lecture_Slides.pdf';
    n.pdfPath = '/tmp/lecture.pdf';
    n.documentText = 'Notes on OR and NOT gates with prefix*colon:quote"mark';
    n.textBoxes[1] = [
      TextBoxWidgetModel(id: 'b1', position: const Offset(10, 10), initialText: 'Hamiltonian operator'),
    ];
    await notes.saveNote(n);
    await notes.text.savePdfText(id, ['First PDF page', 'Eigenvalue decomposition']);
    await notes.text.saveInkText(
      id,
      const [InkText(key: 'ink1', page: 3, text: 'Schrodinger equation', bounds: Rect.fromLTWH(0, 0, 100, 30))],
      const {'ink1'},
    );

    expect((await notes.text.searchFts('cafe'))!.map((s) => s.place), contains(SearchPlace.title));
    expect((await notes.text.searchFts('Lecture'))!.map((s) => s.place), contains(SearchPlace.pdfName));
    expect((await notes.text.searchFts('Hamilton'))!.single.page, 1);
    expect((await notes.text.searchFts('Eigenvalue'))!.single.page, 1);
    expect((await notes.text.searchFts('Schrodinger'))!.single.page, 3);

    // Hostile FTS5 operators/punctuation never throw.
    for (final q in ['OR', 'NOT', 'prefix*colon:quote"mark', '"unclosed', 'a:b -c *d']) {
      final res = await notes.text.searchFts(q);
      expect(res, isNotNull, reason: 'Query "$q" should tokenize safely');
    }
    expect(await notes.text.searchFts('OR'), isNotEmpty);
    expect(await notes.text.searchFts('NOT'), isNotEmpty);

    // Punctuation-only query returns null so caller falls back to full scan.
    expect(await notes.text.searchFts('*** ::: "" ---'), isNull);
  });

  test('trashed and locked notes are excluded from note_fts and note_links and restored when unsealed', () async {
    final target = await notes.createNote(title: 'Target');
    final source = await notes.createNote(title: 'Secret Source');
    final s = (await notes.loadNote(source))!;
    s.documentText = 'Classified orbital mechanics ${noteLink(target, 'Target')}';
    s.textBoxes[0] = [
      TextBoxWidgetModel(id: 'b1', position: Offset.zero, initialText: 'Box ${noteLink(target, 'Target')}'),
    ];
    await notes.saveNote(s);

    expect(await notes.text.searchFts('orbital'), isNotEmpty);
    expect(await links.linksTo(target), hasLength(2));

    // Trash excludes and restore re-indexes.
    await notes.trashNote(source);
    expect(await notes.text.searchFts('orbital'), isEmpty);
    expect(await db.query('note_fts', where: 'note_id = ?', whereArgs: [source]), isEmpty);
    expect(await db.query('note_links', where: 'source_id = ?', whereArgs: [source]), isEmpty);
    expect(await links.linksTo(target), isEmpty);

    await notes.restoreNote(source);
    expect(await notes.text.searchFts('orbital'), isNotEmpty);
    expect(await links.linksTo(target), hasLength(2));

    // Locking removes from indexes; removing lock restores indexes.
    await notes.locks.putLock(source, LockRow(mode: 1, salt: Uint8List(16), iterations: 1000, open: true));
    expect(await db.query('note_fts', where: 'note_id = ?', whereArgs: [source]), isEmpty);
    expect(await db.query('note_links', where: 'source_id = ?', whereArgs: [source]), isEmpty);
    expect(await notes.text.searchFts('orbital'), isEmpty);
    expect(await links.linksTo(target), isEmpty);

    await notes.locks.removeLock(source);
    expect(await notes.text.searchFts('orbital'), isNotEmpty);
    expect(await links.linksTo(target), hasLength(2));

    // Permanent deletion cleans note_fts and note_links.
    await notes.deleteNote(source);
    expect(await db.query('note_fts', where: 'note_id = ?', whereArgs: [source]), isEmpty);
    expect(await db.query('note_links', where: 'source_id = ?', whereArgs: [source]), isEmpty);
  });

  test('note_links indexes markdown, wiki/embed, and ink links with expected backlink semantics', () async {
    final target = await notes.createNote(title: 'Linear Algebra');
    final mdDoc = await notes.createNote(title: 'MD Doc');
    final wikiDoc = await notes.createNote(title: 'Wiki Doc');
    final wikiById = await notes.createNote(title: 'Wiki By Id');
    final inkNote = await notes.createNote(title: 'Ink Note');

    final d1 = (await notes.loadNote(mdDoc))!;
    d1.documentText = 'Proof in [Linear Algebra](note:$target#^p1) and [[Linear Algebra]]';
    await notes.saveNote(d1);

    final d2 = (await notes.loadNote(wikiDoc))!;
    d2.documentText = 'Embedded:\n\n![[linear algebra#Eigenvalues|My Alias]]\n';
    await notes.saveNote(d2);

    final d3 = (await notes.loadNote(wikiById))!;
    d3.documentText = 'Direct [[note:$target#Section]]';
    await notes.saveNote(d3);

    final d4 = (await notes.loadNote(inkNote))!;
    d4.strokes[2] = [
      DrawingStroke(
        id: 'st1',
        color: const Color(0xFF000000),
        width: 2,
        points: const [Offset(0, 0), Offset(20, 20)],
        inkLink: InkLink.note(target),
      ),
      DrawingStroke(
        id: 'st2',
        color: const Color(0xFF000000),
        width: 2,
        points: const [Offset(40, 0), Offset(60, 20)],
        inkLink: InkLink.note(target, page: 1),
      ),
    ];
    await notes.saveNote(d4);

    // Self-link is never returned as a backlink.
    final self = (await notes.loadNote(target))!;
    self.documentText = 'Self [[Linear Algebra]] and [self](note:$target)';
    await notes.saveNote(self);

    final found = await links.linksTo(target);
    expect(
      found.map((b) => (b.noteId, b.page)).toSet(),
      {(mdDoc, null), (wikiDoc, null), (wikiById, null), (inkNote, 2)},
    );
    expect(found.where((b) => b.noteId == mdDoc), hasLength(1));
    expect(found.firstWhere((b) => b.noteId == wikiDoc).snippet, contains('![[linear algebra#Eigenvalues|My Alias]]'));
    expect(found.firstWhere((b) => b.noteId == inkNote).snippet, 'Handwriting that links here');
  });

  test('saveNote and saveNoteIn optimistic concurrency skips child overwrites on conflict', () async {
    await notes.createNote(title: 'Target');
    final id = await notes.createNote(title: 'Initial');
    final n1 = (await notes.loadNote(id))!;
    n1.documentText = 'First body [[Target]]';
    n1.textBoxes[0] = [TextBoxWidgetModel(id: 'b1', position: const Offset(5, 5), initialText: 'Original box')];
    n1.highlights[0] = [PdfHighlight(rect: const Rect.fromLTRB(1, 2, 3, 4), color: const Color(0x66FFFF00))];
    n1.strokes[0] = [
      DrawingStroke(id: 's1', color: const Color(0xFF000000), width: 2, points: const [Offset(0, 0), Offset(10, 10)]),
    ];
    await notes.saveNote(n1);

    final t1 = (await notes.noteTimes(id))!.edited.millisecondsSinceEpoch;

    // Concurrent edit bumps updated_at in the database.
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final n2 = (await notes.loadNote(id))!;
    n2.title = 'Concurrent Winner';
    n2.documentText = 'Winner body';
    await notes.saveNote(n2, expectedUpdatedAt: t1);

    final t2 = (await notes.noteTimes(id))!.edited.millisecondsSinceEpoch;
    expect(t2, greaterThan(t1));

    // Stale writer attempts saveNote with expectedUpdatedAt = t1.
    final stale = (await notes.loadNote(id))!;
    stale.title = 'Stale Overwrite';
    stale.documentText = 'Stale body';
    stale.textBoxes[0] = [TextBoxWidgetModel(id: 'b2', position: Offset.zero, initialText: 'Stale box')];
    stale.highlights.clear();
    stale.strokes.clear();

    var conflicts = 0;
    await notes.saveNote(stale, expectedUpdatedAt: t1, onConflict: () => conflicts++);
    expect(conflicts, 1);

    final after = (await notes.loadNote(id))!;
    expect(after.title, 'Concurrent Winner');
    expect(after.documentText, 'Winner body');
    expect(after.textBoxes[0]!.map((b) => b.id), ['b1']);
    expect(after.highlights[0], hasLength(1));
    expect(after.strokes[0], hasLength(1));
    expect((await notes.text.searchFts('Stale')), isEmpty);
    expect((await notes.text.searchFts('Winner')), isNotEmpty);

    // saveNoteIn also respects expectedUpdatedAt and returns a no-op callback on conflict.
    var savedEvents = 0;
    final sub = notes.saved.listen((savedId) {
      if (savedId == id) savedEvents++;
    });
    addTearDown(sub.cancel);

    var inConflicts = 0;
    final afterCommit = await notes.inTransaction((txn, _) => notes.saveNoteIn(
          txn,
          stale,
          expectedUpdatedAt: t1,
          onConflict: () => inConflicts++,
        ));
    afterCommit();
    await Future<void>.delayed(Duration.zero);

    expect(inConflicts, 1);
    expect(savedEvents, 0);
    expect((await notes.loadNote(id))!.title, 'Concurrent Winner');
  });

  test('searchFts pushes folder, tag, and note filters before LIMIT 500', () async {
    final targetFolder = await notes.createFolder('Target');
    final otherFolder = await notes.createFolder('Other');
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final oldMs = DateTime.now().subtract(const Duration(days: 60)).millisecondsSinceEpoch;

    // Seed 520 distracting notes outside the target folder/tag with high BM25 relevance for "protocol".
    await db.transaction((txn) async {
      for (var i = 0; i < 520; i++) {
        final id = 'noise-$i';
        await txn.insert('notes', {
          'id': id,
          'title': 'Protocol Protocol $i',
          'folder_id': otherFolder,
          'favorite': 0,
          'lock_mode': 0,
          'document_text': 'protocol protocol protocol noise $i',
          'created_at': oldMs,
          'updated_at': oldMs,
        });
        await txn.insert('note_fts', {
          'note_id': id,
          'place': SearchPlace.document.name,
          'page': 0,
          'text': 'protocol protocol protocol noise $i',
        });
      }
      await txn.insert('settings', {'key': 'fts_indexed', 'value': '1'}, conflictAlgorithm: ConflictAlgorithm.replace);
    });

    final hitId = await notes.createNote(title: 'Matching Note', folderId: targetFolder);
    final hitNote = (await notes.loadNote(hitId))!;
    hitNote.documentText = 'Single mention of protocol in target folder';
    hitNote.pdfPath = '/tmp/match.pdf';
    hitNote.pdfName = 'match.pdf';
    await notes.saveNote(hitNote);
    await notes.setFavorite(hitId, true);
    await db.insert('note_tags', {'note_id': hitId, 'tag': 'project/alpha'});

    // Trashed and locked notes inside the target folder/tag must stay excluded.
    final trashedId = await notes.createNote(title: 'Trashed Match', folderId: targetFolder);
    final trashedNote = (await notes.loadNote(trashedId))!;
    trashedNote.documentText = 'protocol in trash';
    await notes.saveNote(trashedNote);
    await db.insert('note_tags', {'note_id': trashedId, 'tag': 'project/alpha'});
    await notes.trashNote(trashedId);

    final lockedId = await notes.createNote(title: 'Locked Match', folderId: targetFolder);
    final lockedNote = (await notes.loadNote(lockedId))!;
    lockedNote.documentText = 'protocol in locked note';
    await notes.saveNote(lockedNote);
    await db.insert('note_tags', {'note_id': lockedId, 'tag': 'project/alpha'});
    await notes.locks.putLock(lockedId, LockRow(mode: 1, salt: Uint8List(16), iterations: 1000, open: true));

    // Unfiltered search saturates LIMIT 500 with noise notes.
    final unfiltered = await notes.text.searchFts('protocol', limit: 500);
    expect(unfiltered, hasLength(500));
    expect(unfiltered!.any((s) => s.noteId == hitId), isFalse);

    // Filtered queries evaluate predicates before LIMIT 500 and find hitId.
    final byFolder = await notes.text.searchFts('protocol', limit: 500, folderIds: {targetFolder});
    expect(byFolder!.map((s) => s.noteId).toSet(), {hitId});

    final byTag = await notes.text.searchFts('protocol', limit: 500, tags: const {'project'});
    expect(byTag!.map((s) => s.noteId).toSet(), {hitId});

    final byFav = await notes.text.searchFts('protocol', limit: 500, favoritesOnly: true);
    expect(byFav!.map((s) => s.noteId).toSet(), {hitId});

    final byPdf = await notes.text.searchFts('protocol', limit: 500, isPdf: true);
    expect(byPdf!.map((s) => s.noteId).toSet(), {hitId});

    final byNotPdf = await notes.text.searchFts('protocol', limit: 500, folderIds: {targetFolder}, isPdf: false);
    expect(byNotPdf, isEmpty);

    final byRecent = await notes.text.searchFts('protocol', limit: 500, sinceMs: nowMs - const Duration(days: 7).inMilliseconds);
    expect(byRecent!.map((s) => s.noteId).toSet(), {hitId});

    final byPlace = await notes.text.searchFts('protocol', limit: 500, folderIds: {targetFolder}, places: const {SearchPlace.title});
    expect(byPlace, isEmpty);

    expect(await notes.text.searchFts('protocol', folderIds: const {}), isEmpty);
    expect(await notes.text.searchFts('protocol', places: const {}), isEmpty);
  });

  test('chunkStatesOfAll batches >400 ids and noteLinks reads indexed note_links', () async {
    final ids = <String>[];
    await db.transaction((txn) async {
      for (var i = 0; i < 450; i++) {
        final id = 'cs-$i';
        ids.add(id);
        await txn.insert('notes', {
          'id': id,
          'title': 'Note $i',
          'created_at': 1000,
          'updated_at': 1000,
        });
        await txn.insert('note_chunk_state', {
          'note_id': id,
          'model': i.isEven ? 'm1#2' : 'm2#2',
          'text_hash': 1000 + i,
        });
      }
    });
    expect(await notes.knowledge.chunkStatesOfAll(const [], 'm1#2'), isEmpty);
    final states = await notes.knowledge.chunkStatesOfAll(ids, 'm1#2');
    expect(states, hasLength(225));
    expect(states['cs-0'], (textHash: 1000, model: 'm1#2'));
    expect(states.containsKey('cs-1'), isFalse);

    final a = await notes.createNote(title: 'Alpha');
    final b = await notes.createNote(title: 'Beta');
    final locked = await notes.createNote(title: 'Secret');
    final na = (await notes.loadNote(a))!;
    na.documentText = 'Link to [Beta](note:$b) and [self](note:$a) and [secret](note:$locked)';
    await notes.saveNote(na);
    final nl = (await notes.loadNote(locked))!;
    nl.documentText = 'Locked link to [Beta](note:$b)';
    await notes.saveNote(nl);
    await notes.locks.putLock(locked, LockRow(mode: 1, salt: Uint8List(16), iterations: 1000, open: true));

    final linksFound = await notes.knowledge.noteLinks();
    expect(linksFound, [(a, b)]);
  });
}
