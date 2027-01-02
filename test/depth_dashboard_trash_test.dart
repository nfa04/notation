import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/folder_view.dart';
import 'package:notes/screens/trash_view.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  Future<(NoteRepository, Database)> open(WidgetTester tester) async {
    late NoteRepository repo;
    late Database db;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('depth_dash_');
      addTearDown(() => deleteTree(dir));
      db = await AppDatabase.open(path: '${dir.path}/n.db');
      repo = NoteRepository(db);
    });
    return (repo, db);
  }

  /// Lets the database answer; with [until], for as long as it takes to be there (a busy machine needs more than a moment).
  Future<void> settle(WidgetTester tester, {Finder? until}) async {
    for (var i = 0; i < (until == null ? 1 : 50); i++) {
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pumpAndSettle();
      if (until != null && until.evaluate().isNotEmpty) return;
    }
  }

  Future<void> trashedAgo(Database db, NoteRepository repo, String id, Duration ago, [DateTime? now]) async {
    await repo.trashNote(id);
    await db.update('notes', {'deleted_at': (now ?? DateTime.now()).subtract(ago).millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [id]);
  }

  testWidgets('trash: search narrows the list, each note shows when it was deleted and the days left, and the empty trash says so in a sentence', (tester) async {
    tester.view.physicalSize = const Size(400, 800); // a phone
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (repo, db) = await open(tester);
    await tester.runAsync(() async {
      final a = await repo.createNote(title: 'Physics lab');
      final b = await repo.createNote(title: 'Shopping');
      await trashedAgo(db, repo, a, const Duration(days: 3));
      await trashedAgo(db, repo, b, const Duration(days: 10));
    });
    await tester.pumpWidget(MaterialApp(home: TrashView(repository: repo)));
    await settle(tester);
    expect(find.text('Physics lab'), findsOneWidget);
    expect(find.text('Shopping'), findsOneWidget);
    expect(find.textContaining('27 days left'), findsOneWidget);
    expect(find.textContaining('20 days left'), findsOneWidget);
    expect(find.textContaining('Deleted '), findsNWidgets(2));

    await tester.enterText(find.byKey(const ValueKey('trash-search')), 'phys');
    await tester.pump();
    expect(find.text('Physics lab'), findsOneWidget);
    expect(find.text('Shopping'), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('trash-search')), 'zzz');
    await tester.pump();
    expect(find.textContaining('No note in the trash matches'), findsOneWidget);

    // restore all asks first, then brings everything back
    await tester.enterText(find.byKey(const ValueKey('trash-search')), '');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('trash-restore-all')));
    await tester.pumpAndSettle();
    expect(find.text('Restore all?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect((await tester.runAsync(repo.listTrash))!.length, 2);
    await tester.tap(find.byKey(const ValueKey('trash-restore-all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('trash-confirm')));
    await settle(tester);
    expect(await tester.runAsync(repo.listTrash), isEmpty);
    expect(find.textContaining('The trash is empty. Deleted notes stay here for 30 days.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('trash: empty the trash asks first and deletes for good', (tester) async {
    final (repo, db) = await open(tester);
    await tester.runAsync(() async {
      final a = await repo.createNote(title: 'Old thing');
      await trashedAgo(db, repo, a, const Duration(days: 1));
    });
    await tester.pumpWidget(MaterialApp(home: TrashView(repository: repo)));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('trash-empty')));
    await tester.pumpAndSettle();
    expect(find.text('Empty the trash?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect((await tester.runAsync(repo.listTrash))!.length, 1);
    await tester.tap(find.byKey(const ValueKey('trash-empty')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('trash-confirm')));
    await settle(tester);
    expect(await tester.runAsync(repo.listTrash), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  test('auto-empty: deletes what is older than the setting through deleteNote (tombstone kept), at most once a day, 0 means never', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    final repo = NoteRepository(db);
    final now = DateTime(2026, 12, 18, 9);
    final old = await repo.createNote(title: 'Old');
    final fresh = await repo.createNote(title: 'Fresh');
    await trashedAgo(db, repo, old, const Duration(days: 40), now);
    await trashedAgo(db, repo, fresh, const Duration(days: 5), now);
    expect(await repo.trashKeepDays(), 30);

    await repo.settings.set(trashKeepDaysKey, '0');
    expect(await repo.autoEmptyTrash(now: now), 0); // never
    expect((await repo.listTrash()).length, 2);

    await repo.settings.set(trashKeepDaysKey, '30');
    expect(await repo.autoEmptyTrash(now: now), 1);
    expect((await repo.listTrash()).map((n) => n.id), [fresh]);
    final tomb = await db.query('sync_tombstones', where: "kind = 'note' AND id = ?", whereArgs: [old]);
    expect(tomb, hasLength(1));

    // a second start the same day does nothing, even when something is old enough by then
    await db.update('notes', {'deleted_at': now.subtract(const Duration(days: 60)).millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [fresh]);
    expect(await repo.autoEmptyTrash(now: now.add(const Duration(hours: 3))), 0);
    expect(await repo.autoEmptyTrash(now: now.add(const Duration(hours: 25))), 1);
    expect(await repo.listTrash(), isEmpty);

    // a shorter keep time
    final x = await repo.createNote(title: 'X');
    await trashedAgo(db, repo, x, const Duration(days: 8), now.add(const Duration(days: 3)));
    await repo.settings.set(trashKeepDaysKey, '7');
    expect(await repo.autoEmptyTrash(now: now.add(const Duration(days: 3))), 1);
  });

  testWidgets('sort and kind filter are kept: a new screen starts with what was chosen', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (repo, _) = await open(tester);
    await tester.runAsync(() async {
      await repo.createNote(title: 'Aa one');
      await repo.createNote(title: 'Bb two');
    });
    await tester.pumpWidget(MaterialApp(home: FolderView(repository: repo, onOpenNote: (_) {})));
    await settle(tester, until: find.text('Aa one'));
    await tester.tap(find.byKey(const ValueKey('folder-sort')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('folder-sort-created')));
    await settle(tester);
    expect(await tester.runAsync(() => repo.settings.get('notes_sort')), 'created');

    await tester.tap(find.byKey(const ValueKey('folder-kind')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('folder-kind-pdfs')));
    await settle(tester, until: find.textContaining('No notes of this kind here'));
    expect(find.text('Aa one'), findsNothing);
    expect(find.textContaining('No notes of this kind here'), findsOneWidget);
    expect(await tester.runAsync(() => repo.settings.get('notes_kind')), 'pdfs');

    await tester.pumpWidget(MaterialApp(home: FolderView(key: UniqueKey(), repository: repo, onOpenNote: (_) {})));
    await settle(tester, until: find.textContaining('No notes of this kind here'));
    expect(find.textContaining('No notes of this kind here'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('folder-kind')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('folder-kind-all')));
    await settle(tester, until: find.text('Aa one'));
    expect(find.text('Aa one'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('bulk actions say what they did with an Undo, and the bar buttons are at least 44 px', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (repo, _) = await open(tester);
    late String folder;
    await tester.runAsync(() async {
      await repo.createNote(title: 'Aa one');
      await repo.createNote(title: 'Bb two');
      folder = await repo.createFolder('Archive');
    });
    await tester.pumpWidget(MaterialApp(home: FolderView(repository: repo, onOpenNote: (_) {})));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('folders-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-select-notes')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Aa one'));
    await tester.tap(find.text('Bb two'));
    await tester.pumpAndSettle();
    expect(find.text('2 notes selected'), findsOneWidget);
    for (final k in ['selection-close', 'selection-all', 'selection-star', 'selection-move', 'selection-delete']) {
      final size = tester.getSize(find.byKey(ValueKey(k)));
      expect(size.width, greaterThanOrEqualTo(44), reason: k);
      expect(size.height, greaterThanOrEqualTo(44), reason: k);
    }

    // star: told, and undone
    await tester.tap(find.byKey(const ValueKey('selection-star')));
    await settle(tester);
    expect(find.text('2 notes added to the favourites'), findsOneWidget);
    expect((await tester.runAsync(repo.listNotes))!.where((n) => n.favorite), hasLength(2));
    await tester.tap(find.byKey(const ValueKey('undo-favorite-notes')));
    await settle(tester);
    expect((await tester.runAsync(repo.listNotes))!.where((n) => n.favorite), isEmpty);

    // move: told, and undone
    await tester.tap(find.byKey(const ValueKey('selection-move')));
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('pick-folder-$folder'))); // (the phone's strip of folders, still there while selecting, names it too)
    await settle(tester);
    expect(find.text('2 notes moved to Archive'), findsOneWidget);
    expect((await tester.runAsync(repo.listNotes))!.where((n) => n.folderId == folder), hasLength(2));
    await tester.tap(find.byKey(const ValueKey('undo-move-notes')));
    await settle(tester);
    expect((await tester.runAsync(repo.listNotes))!.where((n) => n.folderId == null), hasLength(2));
    await tester.pumpWidget(const SizedBox());
  });
}
