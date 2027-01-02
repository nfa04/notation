import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/database_schema.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/export/library_backup.dart';
import 'package:notes/import/markdown_convert.dart';
import 'package:notes/import/notion_import.dart';
import 'package:notes/import/obsidian_import.dart';
import 'package:notes/import/path_index.dart';
import 'package:notation_content/properties/note_property.dart';
import 'package:notes/properties/note_view.dart';
import 'package:notes/properties/view_repository.dart';
import 'package:notes/screens/note_view_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'devicesync/harness.dart';
import 'support/temp_dir.dart';

ConvertEnv _env() => ConvertEnv(pages: PathIndex<PageRef>(), files: PathIndex<String>(), from: 'a.md', pictures: []);

NoteSummary _note(String id, String title, {String? folder, DateTime? at}) => NoteSummary(id: id, title: title, updatedAt: at ?? DateTime(2026, 1, 1), isPdf: false, folderId: folder);

/// Lets what the screen reads from the database come in: every step of it waits for the real event loop, then for a frame.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump();
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Database db;
  late NoteRepository repo;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('props_');
    db = await AppDatabase.open(path: '${root.path}/n.db');
    repo = NoteRepository(db);
  });
  tearDown(() async {
    await db.close();
    await deleteTree(root);
  });

  group('the repository', () {
    test('sets, reads, changes and removes typed properties, and tells the change', () async {
      final id = await repo.createNote(title: 'N');
      var told = 0;
      final sub = repo.properties.changes.listen((_) => told++);
      expect(await repo.properties.set(id, 'Status', PropertyType.select, 'todo'), isTrue);
      expect(await repo.properties.set(id, 'Pages', PropertyType.number, '12,5'), isTrue);
      expect(await repo.properties.set(id, 'Due', PropertyType.date, '2026-12-24'), isTrue);
      expect(await repo.properties.set(id, 'Done', PropertyType.checkbox, 'yes'), isTrue);
      expect(await repo.properties.set(id, 'Tags', PropertyType.multiSelect, 'a, b, a'), isTrue);
      expect(await repo.properties.set(id, 'Seen', PropertyType.text, ' hi '), isTrue);
      final by = {for (final p in await repo.properties.forNote(id)) p.key: p};
      expect(by['Status']!.value, 'todo');
      expect(by['Pages']!.number, 12.5);
      expect(by['Due']!.date, DateTime(2026, 12, 24));
      expect(by['Done']!.checked, isTrue);
      expect(by['Tags']!.items, ['a', 'b']);
      expect(by['Seen']!.value, 'hi');
      // not valid for the type: nothing is written
      expect(await repo.properties.set(id, 'Pages', PropertyType.number, 'many'), isFalse);
      expect(await repo.properties.set(id, 'Due', PropertyType.date, 'tomorrow'), isFalse);
      expect((await repo.properties.forNote(id)).firstWhere((p) => p.key == 'Pages').value, '12,5');
      // the same key in another case is the same property, and the version moves on
      final before = by['Status']!.hlc;
      await repo.properties.set(id, 'status', PropertyType.select, 'done');
      final after = (await repo.properties.forNote(id)).where((p) => p.key.toLowerCase() == 'status').single;
      expect(after.key, 'Status');
      expect(after.value, 'done');
      expect(after.hlc, greaterThan(before));
      // removing keeps a mark for the sync, hidden from readers
      await repo.properties.remove(id, 'Seen');
      expect((await repo.properties.forNote(id)).any((p) => p.key == 'Seen'), isFalse);
      expect((await repo.properties.forNote(id, includeRemoved: true)).singleWhere((p) => p.key == 'Seen').removed, isTrue);
      expect(told, greaterThanOrEqualTo(8));
      // the keys in use and the values of a key, for the autocomplete
      expect((await repo.properties.keys()).keys, containsAll(['Status', 'Pages', 'Due']));
      expect(await repo.properties.valuesOf('Tags'), ['a', 'b']);
      await sub.cancel();
    });

    test('a property changes the time of its note, and goes with the note when it is deleted', () async {
      final id = await repo.createNote(title: 'N');
      final t0 = (await repo.listNotes()).single.updatedAt;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await repo.properties.set(id, 'k', PropertyType.text, 'v');
      expect((await repo.listNotes()).single.updatedAt.isAfter(t0), isTrue);
      await repo.deleteNote(id);
      expect(await db.query('note_properties'), isEmpty);
    });

    test('numbers are kept as text, so a number no integer holds is not changed', () async {
      final id = await repo.createNote(title: 'N');
      await repo.properties.set(id, 'Big', PropertyType.number, '12345678901234567890');
      expect((await db.query('note_properties', where: "key = 'Big'")).single['value'], '12345678901234567890');
    });

    test('type guesses for loose values', () {
      expect(guessPropertyType('true'), PropertyType.checkbox);
      expect(guessPropertyType('2026-03-04'), PropertyType.date);
      expect(guessPropertyType('2026-13-40'), PropertyType.text);
      expect(guessPropertyType('3.5'), PropertyType.number);
      expect(guessPropertyType('x', isList: true), PropertyType.multiSelect);
      expect(guessPropertyType('hello'), PropertyType.text);
    });
  });

  group('the schema', () {
    test('this build has the schema of version 70 or newer (the properties table is part of it)', () => expect(schemaVersion, greaterThanOrEqualTo(70)));

    test('a version 69 database opens and gains the table', () async {
      final path = '${root.path}/old.db';
      final old = await AppDatabase.open(path: path);
      await old.execute('DROP TABLE note_properties');
      await old.execute('PRAGMA user_version = 69');
      await old.close();
      expect(await AppDatabase.fileVersion(path), 69);
      final upgraded = await AppDatabase.open(path: path);
      expect((await upgraded.rawQuery('PRAGMA user_version')).single.values.single, schemaVersion);
      final r = NoteRepository(upgraded);
      final id = await r.createNote(title: 'X');
      expect(await r.properties.set(id, 'a', PropertyType.text, 'b'), isTrue);
      expect((await r.properties.forNote(id)).single.value, 'b');
      await upgraded.close();
    });
  });

  group('the note file', () {
    test('properties (and a removal) go through a .notation and come back', () async {
      final files = NoteFileService(repo, supportDirectory: () async => root);
      final id = await repo.createNote(title: 'N');
      await repo.properties.set(id, 'Status', PropertyType.select, 'todo');
      await repo.properties.set(id, 'Gone', PropertyType.text, 'x');
      await repo.properties.remove(id, 'Gone');
      final bytes = (await files.exportBytes(id))!;
      final parsed = decodeNoteFile(bytes);
      expect(parsed.properties.map((p) => p.key).toSet(), {'Status', 'Gone'});

      final db2 = await AppDatabase.open(path: '${root.path}/two.db');
      final repo2 = NoteRepository(db2);
      final files2 = NoteFileService(repo2, supportDirectory: () async => root);
      final res = await files2.importBytes(bytes);
      final got = await repo2.properties.forNote(res.noteId, includeRemoved: true);
      expect({for (final p in got) p.key: (p.value, p.removed, p.hlc)}, {for (final p in await repo.properties.forNote(id, includeRemoved: true)) p.key: (p.value, p.removed, p.hlc)});
      expect((await repo2.properties.forNote(res.noteId)).single.key, 'Status');
      await db2.close();
    });

    test('the same file taken in twice changes nothing; a newer property here is kept', () async {
      final files = NoteFileService(repo, supportDirectory: () async => root);
      final id = await repo.createNote(title: 'N');
      await repo.properties.set(id, 'k', PropertyType.text, 'old');
      final bytes = (await files.exportBytes(id))!;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await repo.properties.set(id, 'k', PropertyType.text, 'new');
      await files.restoreInto(id, bytes);
      expect((await repo.properties.forNote(id)).single.value, 'new');
    });
  });

  group('the sync', () {
    late Device x, b;
    setUp(() async {
      x = await Device.create('Laptop', root);
      b = await Device.create('Tablet', root);
    });
    tearDown(() async {
      await x.db.close();
      await b.db.close();
    });

    Future<void> give(Device from, Device to, String id) async {
      final info = (await from.library.noteInfo(id))!;
      await to.library.applyNote(from.identity.id, info, await from.library.noteBytes(id), data: true, meta: true);
    }

    Future<Map<String, String>> values(Device d, String id) async => {for (final p in await d.repo.properties.forNote(id)) p.key: p.value};

    test('two libraries merge the properties of a note key by key, the newest version of a key wins', () async {
      final id = await x.note('Shared', 'text');
      await x.repo.properties.set(id, 'Status', PropertyType.select, 'todo');
      await x.repo.properties.set(id, 'Gone', PropertyType.text, 'x');
      await give(x, b, id);
      expect(await values(b, id), {'Status': 'todo', 'Gone': 'x'});
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await b.repo.properties.set(id, 'Status', PropertyType.select, 'done');
      await b.repo.properties.remove(id, 'Gone');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await x.repo.properties.set(id, 'Owner', PropertyType.text, 'Ann');
      await give(b, x, id);
      expect(await values(x, id), {'Status': 'done', 'Owner': 'Ann'});
      await give(x, b, id);
      expect(await values(b, id), {'Status': 'done', 'Owner': 'Ann'});
    });

    test('a change of a property only makes the note a newer version for the other device', () async {
      final id = await x.note('Shared', 'text');
      await give(x, b, id);
      final v0 = (await x.library.noteInfo(id))!.version;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await x.repo.properties.set(id, 'k', PropertyType.text, 'v');
      expect((await x.library.noteInfo(id))!.version, greaterThan(v0));
      await give(x, b, id);
      expect(await values(b, id), {'k': 'v'});
    });

    test('mergeProperties: the newer wins, a tie keeps the first', () {
      final a = [const NoteProperty('k', PropertyType.text, 'a', hlc: 5), const NoteProperty('m', PropertyType.text, 'm', hlc: 1)];
      final c = [const NoteProperty('K', PropertyType.text, 'c', hlc: 9), const NoteProperty('m', PropertyType.text, 'other', hlc: 1)];
      final merged = mergeProperties(a, c);
      expect({for (final p in merged) p.key: p.value}, {'K': 'c', 'm': 'm'});
    });
  });

  group('the backup', () {
    test('properties are back after a whole-library backup is restored', () async {
      final files = NoteFileService(repo, supportDirectory: () async => root);
      final id = await repo.createNote(title: 'N', id: 'n1');
      await repo.properties.set(id, 'Status', PropertyType.select, 'todo');
      final view = ViewRepository.blank('Todo', kind: ViewKind.kanban).copyWith(groupKey: 'Status');
      await ViewRepository(repo.settings).save(view);
      final path = '${root.path}/lib.notationbackup';
      await LibraryBackup(repo, files).write(path);
      final db2 = await AppDatabase.open(path: '${root.path}/restored.db');
      final repo2 = NoteRepository(db2);
      await LibraryBackup(repo2, NoteFileService(repo2, supportDirectory: () async => root)).restore(path);
      expect((await repo2.properties.forNote('n1')).single.value, 'todo');
      expect((await ViewRepository(repo2.settings).all()).single.groupKey, 'Status');
      await db2.close();
    });
  });

  group('the importers', () {
    test('Obsidian frontmatter becomes typed properties (tags stay tags)', () {
      final page = convertObsidianPage('---\ntags: [a, b]\nstatus: todo\nrating: 4\ndue: 2026-05-06\ndone: true\nauthors:\n  - Ann\n  - Bob\naliases: x\n---\nBody\n', _env(), title: 'T');
      final by = {for (final p in page.properties) p.key: p};
      expect(by.keys.toSet(), {'status', 'rating', 'due', 'done', 'authors'});
      expect(by['status']!.type, PropertyType.text);
      expect(by['rating']!.type, PropertyType.number);
      expect(by['due']!.type, PropertyType.date);
      expect(by['done']!.type, PropertyType.checkbox);
      expect(by['authors']!.type, PropertyType.multiSelect);
      expect(by['authors']!.items, ['Ann', 'Bob']);
      expect(page.tags, {'a', 'b'});
    });

    test('the columns of a Notion database row become properties', () {
      final page = convertNotionPage('# Task\n\nStatus: In progress\nPoints: 3\n\nText', _env(), title: 'Task', databaseRow: true);
      final by = {for (final p in page.properties) p.key: p};
      expect(by['Status']!.value, 'In progress');
      expect(by['Points']!.type, PropertyType.number);
      expect(convertNotionPage('# Task\n\nStatus: x', _env(), title: 'Task', databaseRow: false).properties, isEmpty);
    });
  });

  group('views', () {
    final notes = [_note('a', 'Alpha', folder: 'f1'), _note('b', 'Beta', folder: 'f2'), _note('c', 'Gamma', folder: 'f1'), _note('d', 'Delta')];
    Map<String, Map<String, NoteProperty>> props() => {
          'a': {
            'Status': const NoteProperty('Status', PropertyType.select, 'todo'),
            'Pages': const NoteProperty('Pages', PropertyType.number, '10'),
            'Due': const NoteProperty('Due', PropertyType.date, '2026-03-01'),
          },
          'b': {
            'Status': const NoteProperty('Status', PropertyType.select, 'done'),
            'Pages': const NoteProperty('Pages', PropertyType.number, '9'),
            'Due': const NoteProperty('Due', PropertyType.date, '2026-06-01'),
          },
          'c': {'Status': const NoteProperty('Status', PropertyType.select, 'todo'), 'Pages': const NoteProperty('Pages', PropertyType.number, '100')},
        };
    List<String> ids(List<ViewRow> r) => [for (final x in r) x.note.id];
    const base = NoteViewDef(id: 'v', name: 'V');

    test('filters by folder (with subfolders), tag and conditions', () {
      expect(ids(runView(base.copyWith(folderId: 'f1'), notes, props())), ['a', 'c']);
      expect(ids(runView(base.copyWith(folderId: 'p'), notes, props(), folderParents: {'f1': 'p', 'f2': 'q'})), ['a', 'c']);
      expect(ids(runView(base.copyWith(folderId: 'p', subfolders: false), notes, props(), folderParents: {'f1': 'p'})), isEmpty);
      expect(ids(runView(base.copyWith(tags: ['school']), notes, props(), tagsOf: {'b': {'school/maths'}})), ['b']);
      expect(ids(runView(base.copyWith(conditions: [const ViewCondition('Status', ViewOp.equals, 'TODO')]), notes, props())), ['a', 'c']);
      expect(ids(runView(base.copyWith(conditions: [const ViewCondition('Status', ViewOp.contains, 'on')]), notes, props())), ['b']);
      expect(ids(runView(base.copyWith(conditions: [const ViewCondition('Due', ViewOp.before, '2026-04-01')]), notes, props())), ['a']);
      expect(ids(runView(base.copyWith(conditions: [const ViewCondition('Due', ViewOp.after, '2026-04-01')]), notes, props())), ['b']);
      expect(ids(runView(base.copyWith(conditions: [const ViewCondition('Pages', ViewOp.after, '9')]), notes, props())), ['a', 'c']);
      expect(ids(runView(base.copyWith(conditions: [const ViewCondition('Due', ViewOp.isSet)]), notes, props())), ['a', 'b']);
      expect(ids(runView(base.copyWith(conditions: [const ViewCondition('Due', ViewOp.isNotSet)]), notes, props())), ['d', 'c']);
    });

    test('sorts by title, by a number as a number, and by a property; empty values last', () {
      expect(ids(runView(base, notes, props())), ['a', 'b', 'd', 'c']);
      expect(ids(runView(base.copyWith(sortKey: 'Pages'), notes, props())), ['b', 'a', 'c', 'd']);
      expect(ids(runView(base.copyWith(sortKey: 'Pages', sortDescending: true), notes, props())), ['c', 'a', 'b', 'd']);
      expect(ids(runView(base.copyWith(sortKey: 'Status'), notes, props())).last, 'd');
    });

    test('a definition is saved as JSON and read back; the kanban columns are the values in use', () async {
      final v = base.copyWith(kind: ViewKind.kanban, groupKey: 'Status', folderId: 'f1', conditions: [const ViewCondition('Pages', ViewOp.after, '5')], columns: ['Pages'], sortKey: 'Pages', sortDescending: true, tags: ['x']);
      expect(NoteViewDef.decode(v.encode())!.encode(), v.encode());
      expect(NoteViewDef.decode('nonsense'), isNull);
      final repo2 = ViewRepository(repo.settings);
      await repo2.save(v);
      expect((await repo2.all()).single.groupKey, 'Status');
      await repo2.delete(v.id);
      expect(await repo2.all(), isEmpty);
      final rows = runView(base, notes, props());
      expect(kanbanColumns(rows, 'Status', extra: ['later']), ['todo', 'done', 'later', '']);
    });
  });

  testWidgets('a card dragged to another column of the kanban sets the property', (tester) async {
    late String a, b;
    await tester.runAsync(() async {
      a = await repo.createNote(title: 'Alpha');
      b = await repo.createNote(title: 'Beta');
      await repo.properties.set(a, 'Status', PropertyType.select, 'todo');
      await repo.properties.set(b, 'Status', PropertyType.select, 'done');
    });
    final view = const NoteViewDef(id: 'k', name: 'Board', kind: ViewKind.kanban, groupKey: 'Status');
    await tester.pumpWidget(MaterialApp(home: NoteViewScreen(view: view, repository: repo, onOpenNote: (_) {})));
    await settle(tester);
    expect(find.byKey(ValueKey('kanban-card-$a')), findsOneWidget);
    final from = tester.getCenter(find.byKey(ValueKey('kanban-card-$a')));
    final to = tester.getCenter(find.byKey(const ValueKey('kanban-column-done')));
    final g = await tester.startGesture(from);
    await tester.pump(const Duration(milliseconds: 700));
    await g.moveTo(to);
    await tester.pump();
    await g.up();
    await tester.pump();
    await settle(tester);
    final p = await tester.runAsync(() => repo.properties.forNote(a));
    expect(p!.single.value, 'done');
  });

  testWidgets('the table shows the columns and a click on a heading sorts it', (tester) async {
    await tester.runAsync(() async {
      final a = await repo.createNote(title: 'Alpha');
      final b = await repo.createNote(title: 'Beta');
      await repo.properties.set(a, 'Pages', PropertyType.number, '10');
      await repo.properties.set(b, 'Pages', PropertyType.number, '9');
    });
    final view = const NoteViewDef(id: 't', name: 'Table', columns: ['Pages']);
    await tester.pumpWidget(MaterialApp(home: NoteViewScreen(view: view, repository: repo, onOpenNote: (_) {})));
    await settle(tester);
    expect(find.text('Pages'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Alpha')).dy, lessThan(tester.getTopLeft(find.text('Beta')).dy));
    await tester.tap(find.text('Pages'));
    await tester.pump();
    await settle(tester);
    expect(tester.getTopLeft(find.text('Beta')).dy, lessThan(tester.getTopLeft(find.text('Alpha')).dy));
  });
}
