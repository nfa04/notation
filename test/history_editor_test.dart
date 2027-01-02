// The history through the real editor: what is merged or switched to is what is on screen and in the database, and where the note cannot
// be saved, nothing is recorded as done.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/history/note_history.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/history_fixture.dart' show line;
import 'support/temp_dir.dart';

/// A repository whose saves fail while [failing].
class _FailingRepository extends NoteRepository {
  _FailingRepository(super.db);

  bool failing = false;

  /// Saves fail once this says so.
  Future<bool> Function()? failAfterBranch;

  @override
  Future<void> saveNote(NoteData n, {int? expectedUpdatedAt, void Function()? onConflict}) async {
    if (failing || (failAfterBranch != null && await failAfterBranch!())) throw StateError('no room left on the device');
    return super.saveNote(n, expectedUpdatedAt: expectedUpdatedAt, onConflict: onConflict);
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Database db;
  late _FailingRepository repo;
  late NoteHistory history;
  late String id;

  /// A note with a branch "idea" that has one drawing more than the main line, and the editor open on the main line.
  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('history_editor_');
      Directory('${dir.path}/support').createSync();
      db = await AppDatabase.open(path: '${dir.path}/n.db');
      repo = _FailingRepository(db);
      history = NoteHistory(db, repo, supportDirectory: () async => Directory('${dir.path}/support'));
      await repo.settings.set('settings_advanced', 'true');
      id = await repo.createNote(title: 'Plan');
      await repo.saveNote((await repo.loadNote(id))!..strokes = {0: [line('s1', 100)]});
      await history.snapshot(id);
      await history.createBranch(id, 'idea');
      await repo.saveNote((await repo.loadNote(id))!..strokes = {0: [line('s1', 100), line('s2', 300)]});
      await history.snapshot(id);
      await history.switchTo(id, 'main');
      await repo.saveNote((await repo.loadNote(id))!..strokes = {0: [line('s1', 100)]});
    });
    addTearDown(() => tester.runAsync(() => deleteTree(dir)));
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(noteId: id, repository: repo, history: history)));
  }

  Future<void> turn(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    await tester.pump(const Duration(milliseconds: 120));
  }

  Future<void> until(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 80 && finder.evaluate().isEmpty; i++) {
      await turn(tester);
    }
    expect(finder, findsWidgets, reason: 'on screen: ${tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).toList()}');
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> chooseFromBranchMenu(WidgetTester tester, String entry) async {
    await until(tester, find.byKey(const ValueKey('history-button')));
    await tester.ensureVisible(find.byKey(const ValueKey('history-button')));
    await tester.tap(find.byKey(const ValueKey('history-button')));
    await until(tester, find.byKey(const ValueKey('branch-select')));
    for (var i = 0; i < 80 && tester.widget<DropdownButton<String>>(find.byKey(const ValueKey('branch-select'))).items!.length < 2; i++) {
      await turn(tester);
    }
    await tester.tap(find.byKey(const ValueKey('branch-select')));
    await until(tester, find.text('idea'));
    await tester.tap(find.text('idea').last);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byKey(const ValueKey('branch-menu')));
    await until(tester, find.text(entry));
    await tester.tap(find.text(entry));
  }

  Future<List<String>> stored(WidgetTester tester) async =>
      (await tester.runAsync(() async => [for (final s in (await repo.loadNote(id))!.strokes[0] ?? const []) s.id as String]))!;

  Future<void> close(WidgetTester tester) async {
    repo.failing = false;
    repo.failAfterBranch = null;
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 31));
      await turn(tester);
    }
  }

  testWidgets('a merge through the editor is in the note, and recorded', (tester) async {
    await open(tester);
    await chooseFromBranchMenu(tester, 'Merge "idea" into "main"');
    await until(tester, find.byKey(const ValueKey('review-item-stroke:s2')));
    await tester.tap(find.byKey(const ValueKey('review-apply')));
    await until(tester, find.text('1 change was put into the note'));
    expect(await stored(tester), ['s1', 's2']);
    await tester.runAsync(() async => expect((await history.mergeChanges(id, 'idea', (await repo.loadNote(id))!)).changes, isEmpty));
    await close(tester);
  });

  testWidgets('a merge that cannot be saved is not recorded as made', (tester) async {
    await open(tester);
    await chooseFromBranchMenu(tester, 'Merge "idea" into "main"');
    await until(tester, find.byKey(const ValueKey('review-item-stroke:s2')));
    repo.failing = true;
    await tester.tap(find.byKey(const ValueKey('review-apply')));
    for (var i = 0; i < 40; i++) {
      await turn(tester);
    }
    expect(await stored(tester), ['s1']);
    await tester.runAsync(() async {
      expect((await history.mergeChanges(id, 'idea', (await repo.loadNote(id))!)).changes, isNotEmpty, reason: 'it is offered again');
      expect((await history.list(id)).where((v) => v.reason == VersionReason.merged), isEmpty);
    });
    await close(tester);
  });

  testWidgets('switching the note to a branch puts that branch on the page', (tester) async {
    await open(tester);
    await chooseFromBranchMenu(tester, 'Switch the note to "idea"');
    await until(tester, find.text('The note is on the branch "idea" now'));
    expect(await stored(tester), ['s1', 's2']);
    await tester.runAsync(() async => expect(await history.activeBranch(id), 'idea'));
    await close(tester);
  });

  testWidgets('switching where the note cannot be saved afterwards loses neither branch', (tester) async {
    await open(tester);
    // (the note is saved and kept first; from the change of branch on, nothing can be written)
    repo.failAfterBranch = () async => await history.activeBranch(id) == 'idea';
    await chooseFromBranchMenu(tester, 'Switch the note to "idea"');
    for (var i = 0; i < 60; i++) {
      await turn(tester);
    }
    await tester.runAsync(() async => expect(await history.activeBranch(id), 'idea'));
    await tester.pumpWidget(const SizedBox());
    await turn(tester);
    expect(await stored(tester), ['s1']);
    await tester.runAsync(() async {
      List<String> strokes(NoteData n) => [for (final s in n.strokes[0] ?? const []) s.id as String];
      final again = NoteHistory(db, repo, supportDirectory: () async => Directory('${dir.path}/support'));
      expect(strokes((await again.read((await again.head(id, 'main'))!)).note), ['s1']);
      expect(strokes((await again.read((await again.head(id, 'idea'))!)).note), ['s1', 's2']);
      again.dispose();
    });
    await close(tester);
  });

  testWidgets('switching where the branch cannot be read changes nothing', (tester) async {
    await open(tester);
    await tester.runAsync(() async {
      final head = (await history.head(id, 'idea'))!;
      final row = (await db.query('note_versions', where: 'id = ?', whereArgs: [head.id])).single;
      File(row['file'] as String).writeAsBytesSync([1, 2, 3]);
    });
    await chooseFromBranchMenu(tester, 'Switch the note to "idea"');
    for (var i = 0; i < 40; i++) {
      await turn(tester);
    }
    expect(await stored(tester), ['s1']);
    await tester.runAsync(() async => expect(await history.activeBranch(id), 'main'));
    await close(tester);
  });
}
