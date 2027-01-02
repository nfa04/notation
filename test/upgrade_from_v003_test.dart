import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/database_schema.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/tag_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

/// A database as the last release (v0.0.3, schema version 57) made it, with small synthetic data (see below), is opened by this build
/// the way the app opens it, and must come out as a database of this build: the same schema as a new one, nothing lost, and cards
/// the scheduler of this build can use.
///
/// `test/fixtures/db_v57.sqlite` was made by that release's own `AppDatabase` and repositories: folders University > Maths > Algebra
/// and Home (with a banner path); notes "Shopping list" (a text box, starred), "Calculus" (A5 landscape grid, two strokes, a
/// highlight, a handwriting reading, two `ink_reads`), "Lecture 1" (a PDF note with a stroke, its text and a page mark), one in the
/// trash; tags (nested too); three tasks (one done) and a reminder; five flashcards (new, learned, forgotten often, long interval,
/// two of them answered by that release's own scheduler); two saved graphs and an earlier picture of one; a setting; a tombstone.
const fixtureVersion = 57;
const fixture = 'test/fixtures/db_v57.sqlite';

int? _int(List<Map<String, Object?>> rows) => rows.first.values.first as int?;

String _norm(String? sql) => (sql ?? '').replaceAll(RegExp(r'--[^\n]*'), '').replaceAll(RegExp(r'\s+'), ' ').replaceAll('( ', '(').replaceAll(' )', ')').trim();

Future<List<String>> _tables(Database db) async => [
      for (final r in await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")) r['name'] as String,
    ];

/// The columns of [table] by name. They are compared as a set by name: `ALTER TABLE ADD COLUMN` puts a column last, where a new
/// database may have it in the middle (nothing reads a column by its position, so the order is no drift).
Future<Map<String, String>> _columns(Database db, String table) async => {
      for (final r in await db.rawQuery('PRAGMA table_info("$table")'))
        r['name'] as String: 'type=${r['type']} notnull=${r['notnull']} default=${r['dflt_value']} pk=${r['pk']}',
    };

Future<Set<String>> _foreignKeys(Database db, String table) async => {
      for (final r in await db.rawQuery('PRAGMA foreign_key_list("$table")'))
        '${r['from']} -> ${r['table']}(${r['to']}) update=${r['on_update']} delete=${r['on_delete']}',
    };

/// Indexes and triggers: name, table and the statement with the white space made the same.
Future<Map<String, String>> _objects(Database db, String type) async => {
      for (final r in await db.rawQuery("SELECT name, tbl_name, sql FROM sqlite_master WHERE type = ? ORDER BY name", [type]))
        r['name'] as String: '${r['tbl_name']}: ${_norm(r['sql'] as String?)}',
    };

void _diff(List<String> out, String what, Map<String, String> fresh, Map<String, String> upgraded) {
  for (final k in {...fresh.keys, ...upgraded.keys}) {
    if (!upgraded.containsKey(k)) {
      out.add('$what $k is missing after the upgrade (new database: ${fresh[k]})');
    } else if (!fresh.containsKey(k)) {
      out.add('$what $k is only in the upgraded database (${upgraded[k]})');
    } else if (fresh[k] != upgraded[k]) {
      out.add('$what $k differs\n    new database: ${fresh[k]}\n    upgraded:     ${upgraded[k]}');
    }
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late String path;
  late Database db;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('upgrade_v003_');
    path = '${dir.path}/notes.db';
    await File(fixture).copy(path);
    expect(await AppDatabase.fileVersion(path), fixtureVersion, reason: 'the fixture must be a version $fixtureVersion database');
    db = await AppDatabase.open(path: path); // (the way the app opens it: the backup, then the upgrade)
  });
  tearDownAll(() async {
    await db.close();
    await deleteTree(dir);
  });

  test('the fixture itself is what the last release made (it has the tables the later steps change)', () async {
    final old = await databaseFactory.openDatabase(File(fixture).absolute.path, options: OpenDatabaseOptions(readOnly: true, singleInstance: false));
    addTearDown(old.close);
    final names = await _tables(old);
    expect(names, containsAll(['notes', 'ink_reads', 'review_cards', 'graph_versions', 'saved_graphs']));
    expect(names, isNot(contains('review_log')));
    expect(names, isNot(contains('local_events')));
    for (final t in ['notes', 'ink_reads', 'review_cards', 'strokes', 'folders', 'tasks', 'note_tags', 'saved_graphs', 'graph_versions']) {
      expect(_int(await old.rawQuery('SELECT COUNT(*) FROM "$t"')), greaterThan(0), reason: 'the fixture has rows in $t');
    }
  });

  test('a. the version is the one of this build', () async {
    expect(_int(await db.rawQuery('PRAGMA user_version')), schemaVersion);
    // (the file's own header says it only once the write-ahead log is folded in: see f)
  });

  test('b. the schema is that of a new database', () async {
    final fresh = await AppDatabase.open(path: inMemoryDatabasePath);
    addTearDown(fresh.close);
    final problems = <String>[];

    final freshTables = await _tables(fresh), upgradedTables = await _tables(db);
    for (final t in freshTables.where((t) => !upgradedTables.contains(t))) {
      problems.add('table $t is missing after the upgrade');
    }
    for (final t in upgradedTables.where((t) => !freshTables.contains(t))) {
      problems.add('table $t is only in the upgraded database');
    }
    for (final t in freshTables.where(upgradedTables.contains)) {
      _diff(problems, 'column $t.', await _columns(fresh, t), await _columns(db, t));
      final a = await _foreignKeys(fresh, t), b = await _foreignKeys(db, t);
      if (a.length != b.length || !a.containsAll(b)) problems.add('foreign keys of $t differ\n    new database: $a\n    upgraded:     $b');
    }
    _diff(problems, 'index', await _objects(fresh, 'index'), await _objects(db, 'index'));
    _diff(problems, 'trigger', await _objects(fresh, 'trigger'), await _objects(db, 'trigger'));
    expect(problems, isEmpty, reason: '\n${problems.join('\n')}');
    expect(_int(await db.rawQuery('PRAGMA foreign_keys')), 1);
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    expect((await db.rawQuery('PRAGMA integrity_check')).single.values.single, 'ok');
  });

  test('c. what was in the database is read back by this build', () async {
    final notes = NoteRepository(db);

    final folders = {for (final f in await notes.listFolders()) f.id: f};
    expect(folders.keys, {'f-uni', 'f-maths', 'f-algebra', 'f-home'});
    expect(folders['f-uni']!.parentId, isNull);
    expect(folders['f-maths']!.parentId, 'f-uni');
    expect(folders['f-algebra']!.parentId, 'f-maths');
    expect(folders['f-home']!.parentId, isNull);
    expect(folders['f-home']!.themeImage, '/nonexistent/banner.png');
    expect(folders['f-maths']!.name, 'Maths');
    expect(folders['f-algebra']!.noteCount, 1);

    final list = {for (final n in await notes.listNotes()) n.id: n};
    expect(list.keys.toSet(), {'n-plain', 'n-ink', 'n-pdf'}, reason: 'the note in the trash is not listed');
    expect(list['n-plain']!.title, 'Shopping list');
    expect(list['n-plain']!.folderId, 'f-home');
    expect(list['n-plain']!.favorite, isTrue);
    expect(list['n-ink']!.title, 'Calculus');
    expect(list['n-ink']!.folderId, 'f-algebra');
    expect(list['n-ink']!.isPdf, isFalse);
    expect(list['n-pdf']!.title, 'Lecture 1');
    expect(list['n-pdf']!.isPdf, isTrue);
    expect(list['n-pdf']!.folderId, 'f-maths');
    expect((await notes.listTrash()).map((t) => (t.id, t.title)), [('n-trash', 'Old draft')]);

    final plain = (await notes.loadNote('n-plain'))!;
    expect(plain.textBoxes[0]!.single.text, 'milk, eggs, bread');
    expect(plain.pdfs, isNull, reason: 'a note made before several PDFs has none of the new kind');

    final ink = (await notes.loadNote('n-ink'))!;
    expect(ink.documentText, 'Derivatives');
    expect(ink.landscape, isTrue);
    expect(ink.strokes[0]!.map((s) => s.id), ['s-1']);
    expect(ink.strokes[0]!.single.points.length, 3);
    expect(ink.strokes[1]!.single.width, 5.5);
    expect(ink.highlights[0]!.single.id, 'h-1');

    final pdf = (await notes.loadNote('n-pdf'))!;
    expect(pdf.pdfName, 'lecture1.pdf');
    expect(pdf.pdfPageCount, 3);
    expect(pdf.nativePages, {2});
    expect(pdf.strokes[1]!.single.id, 's-3');
    final pdfRow = (await db.query('notes', where: 'id = ?', whereArgs: ['n-pdf'])).single;
    expect(pdfRow['pdf_files'], isNull);
    expect(pdfRow['pdf_path'], 'pdfs/lecture1.pdf');

    // what the handwriting reader kept: the new columns are there and empty (no place was known), the old ones are kept
    final reads = {for (final r in await notes.text.inkReads('n-ink')) r.key: r};
    expect(reads.keys, {'r1', 'r2'});
    expect(reads['r1']!.latex, 'x^{2}');
    expect(reads['r1']!.ids, 's-1,s-2');
    expect(reads['r1']!.place, isNull);
    expect(reads['r2']!.text, 'plain conversion');
    final inkText = (await db.query('ink_text', where: 'note_id = ?', whereArgs: ['n-ink'])).single;
    expect(inkText['text'], 'x squared');
    expect(inkText['unsure'], 'squared');
    expect((await db.query('pdf_text', where: 'note_id = ?', whereArgs: ['n-pdf'])).single['text'], 'Introduction to groups');
    expect((await db.query('page_bookmarks')).single['label'], 'Exam topic');

    final tags = TagRepository(db);
    expect((await tags.tagsOf('n-ink')).toSet(), {'school/maths', 'exam'});
    expect(await tags.tagsOf('n-pdf'), ['school/maths']);
    expect(await tags.tagsOf('n-plain'), ['home']);
    expect(await tags.notesWith('school/maths'), {'n-ink', 'n-pdf'});

    final tasks = {for (final t in await TaskRepository(db).listTasks()) t.title: t};
    expect(tasks.keys, {'Hand in sheet 3', 'Buy milk', 'Read chapter 2'});
    expect(tasks['Hand in sheet 3']!.dueDate, DateTime(2026, 2, 1));
    expect(tasks['Hand in sheet 3']!.done, isFalse);
    expect(tasks['Read chapter 2']!.done, isTrue);
    expect(tasks['Buy milk']!.dueDate, isNull);
    expect((await db.query('reminders')).single['title'], 'Hand in sheet 3');

    final graphs = await notes.knowledge.listGraphs();
    expect(graphs.map((g) => (g.uid, g.name, g.mode, g.folderId)), [('g-uid-1', 'Maths facts', 'facts', 'f-maths'), ('g-uid-2', 'All notes', 'notes', null)]);
    expect(await notes.knowledge.loadGraphByUid('g-uid-1'), contains('"a"'));
    final versions = await notes.knowledge.listGraphVersions(uid: 'g-uid-1');
    expect(versions.single.nodes, 1);
    expect(await notes.knowledge.loadGraphVersion(versions.single.id), contains('"a"'));

    expect((await db.query('settings', where: "key = 'pen_colors'")).single['value'], '[4278190080]');
    expect((await db.query('sync_tombstones')).single['id'], 'n-gone');

    // the tables the steps added are there, empty and usable
    for (final t in ['review_log', 'local_calendars', 'local_events']) {
      expect(await db.query(t), isEmpty, reason: t);
    }
    // the cascade still works on a migrated note
    await notes.deleteNote('n-trash');
    expect(await notes.noteExists('n-trash'), isFalse);
  });

  group('d. flashcards', () {
    test('the texts, the old schedule and the new columns', () async {
      final cards = CardRepository(db);
      final all = {for (final c in await cards.all()) c.card.front: c};
      expect(all.keys, {'What is d/dx x^2?', 'What is d/dx sin x?', 'Define a group', 'Order of S3?', 'Is Z abelian?'});
      expect(all['What is d/dx x^2?']!.card.back, '2x');
      expect(all['What is d/dx x^2?']!.card.page, 0);
      expect(all['What is d/dx x^2?']!.source, 'n-ink');
      expect(all['Define a group']!.card.back, 'A set with an associative operation, identity and inverses');
      expect(all['Define a group']!.source, 'n-pdf');
      expect(all['Define a group']!.card.page, 1);
      expect(all['Is Z abelian?']!.card.back, 'Yes');
      expect(all['Is Z abelian?']!.schedule.reps, 7);
      expect(all['Is Z abelian?']!.schedule.lapses, 1);
      expect(all['Is Z abelian?']!.schedule.interval, 30);
      expect(all['Is Z abelian?']!.schedule.ease, 2.6);
      expect(all['Order of S3?']!.schedule.lapses, 3);

      final rows = await db.query('review_cards');
      for (final r in rows) {
        expect(r['kind'], 'basic', reason: 'a card made before kinds is a basic card');
        expect(r['media'], isNull);
        expect(r['base'], isNull);
        // (what the new scheduler reads as non-null)
        for (final k in ['due', 'interval', 'ease', 'reps', 'lapses', 'created_at']) {
          expect(r[k], isNotNull, reason: '${r['front']}: $k');
        }
        expect(r['due'], isA<int>());
        expect((r['ease'] as num).toDouble(), inInclusiveRange(CardSchedule.minimumEase, 5.0));
        // cards of the old scheduler have no FSRS state; one that has it has all of it
        expect(r['stability'] == null, r['difficulty'] == null);
        if (r['stability'] != null) expect((r['stability'] as num).toDouble(), greaterThan(0));
      }
      expect(await db.query('review_log'), isEmpty);
      // the queries the study screens run
      final now = DateTime(2026, 1, 12, 12);
      expect((await cards.stats(now: now)).unseen + (await cards.stats(now: now)).seen, 5);
      expect(await cards.count(), 5);
      expect((await cards.sourceCounts()), {'n-pdf': 3, 'n-ink': 2});
      expect(await cards.due(now: now), isNotEmpty);
    });

    test('every card, learned by the old scheduler or not, can be answered with this build', () async {
      final cards = CardRepository(db);
      final now = DateTime(2026, 2, 1, 9);
      for (final recall in Recall.values) {
        for (final card in await cards.all()) {
          // (the schedule is read as it is kept now; answering must not throw and must leave a state that can be read and answered again)
          final next = await cards.review(card, recall, now: now);
          expect(next.due, isNotNull, reason: '${card.card.front} / $recall');
          expect(next.due!.isAfter(now.subtract(const Duration(seconds: 1))), isTrue);
          expect(next.stability, isNotNull);
          expect(next.stability!, greaterThan(0));
          expect(next.difficulty!, inInclusiveRange(1, 10));
          expect(next.ease, inInclusiveRange(CardSchedule.minimumEase, 5.0));
          expect(next.lastReview, now);
        }
      }
      expect(await cards.count(), 5);
      expect(await db.query('review_log'), isNotEmpty);
      final read = {for (final c in await cards.all()) c.card.front: c};
      expect((await cards.log(read['Is Z abelian?']!.id)), isNotEmpty);
    });

    test('the first answer to an old card keeps where it stood (its history starts there)', () async {
      // a card of the old scheduler, put back to how that release left it, answered once
      final cards = CardRepository(db);
      await db.insert('review_cards', {
        'id': 'legacy', 'source': 'n-ink', 'front': 'Legacy?', 'back': 'Yes', 'due': 1000, 'interval': 12.0, 'ease': 2.3, 'reps': 4, 'lapses': 0, 'created_at': 1,
      });
      final legacy = (await cards.all()).singleWhere((c) => c.id == 'legacy');
      expect(legacy.schedule.stability, isNull);
      final next = await cards.review(legacy, Recall.good, now: DateTime(2026, 3, 1));
      expect(next.stability!, greaterThan(0));
      final row = (await db.query('review_cards', where: 'id = ?', whereArgs: ['legacy'])).single;
      expect(row['base'], contains('"i":12'));
      expect((await cards.log('legacy')).single.$2, Recall.good);
    });
  });

  test('e. the copy made before the upgrade is there and is still the old version', () async {
    final copy = '$path.before-upgrade';
    expect(File(copy).existsSync(), isTrue);
    expect(await AppDatabase.fileVersion(copy), fixtureVersion);
    expect(File(copy).lengthSync(), File(fixture).lengthSync());
    // (and it is a database that opens as it was: the old data without the new tables)
    final old = await databaseFactory.openDatabase(copy, options: OpenDatabaseOptions(readOnly: true, singleInstance: false));
    addTearDown(old.close);
    expect(_int(await old.rawQuery('SELECT COUNT(*) FROM review_cards')), 5);
    expect(await _tables(old), isNot(contains('review_log')));
  });

  test('f. opening it again changes nothing and runs no step again', () async {
    final copy = '$path.before-upgrade';
    final copyStat = File(copy).statSync();
    final before = {for (final t in await _tables(db)) t: _int(await db.rawQuery('SELECT COUNT(*) FROM "$t"'))};
    final schemaBefore = [await _objects(db, 'index'), for (final t in await _tables(db)) await _columns(db, t)];
    await db.close();
    expect(await AppDatabase.fileVersion(path), schemaVersion, reason: 'the file itself carries the new version once it is closed');

    db = await AppDatabase.open(path: path);
    expect(_int(await db.rawQuery('PRAGMA user_version')), schemaVersion);
    final after = {for (final t in await _tables(db)) t: _int(await db.rawQuery('SELECT COUNT(*) FROM "$t"'))};
    expect(after, before);
    expect([await _objects(db, 'index'), for (final t in await _tables(db)) await _columns(db, t)], schemaBefore);
    // (nothing to upgrade: the copy of the old database is left as it was)
    expect(File(copy).statSync().modified, copyStat.modified);
    expect(await AppDatabase.fileVersion(copy), fixtureVersion);
    expect(await CardRepository(db).count(), 6); // (the five and the one the test above made)
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });
}
