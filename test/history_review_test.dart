import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/collab/replica.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/history/note_history.dart';
import 'package:notes/models/canvas_models.dart';
import 'package:notes/screens/history_panel.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

DrawingStroke line(String id, double y) =>
    DrawingStroke(id: id, color: Colors.black, width: 3, points: [for (var i = 0; i < 6; i++) Offset(100.0 + i * 5, y + i)]);

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('a change of an earlier version is reviewed and cherry-picked into the note', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late Directory dir;
    late Database db;
    late NoteRepository repo;
    late NoteHistory history;
    late String id;
    late NoteVersion withSecond;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('review_');
      Directory('${dir.path}/support').createSync();
      db = await AppDatabase.open(path: '${dir.path}/n.db');
      repo = NoteRepository(db);
      history = NoteHistory(db, repo, supportDirectory: () async => Directory('${dir.path}/support'));
      await repo.settings.set('settings_advanced', 'true');
      id = await repo.createNote(title: 'Plan');
      await repo.saveNote((await repo.loadNote(id))!..strokes = {0: [line('s1', 100)]});
      await history.snapshot(id);
      await repo.saveNote((await repo.loadNote(id))!..strokes[0]!.add(line('s2', 300)));
      withSecond = (await history.snapshot(id))!;
      await repo.saveNote((await repo.loadNote(id))!..strokes = {0: [line('s1', 100)]});
      await history.snapshot(id);
    });
    addTearDown(() => tester.runAsync(() async {
          history.dispose();
          await db.close();
          await deleteTree(dir);
        }));

    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(seconds: 1));
    }

    // (every read of a file or the database that opening takes needs its own turn, and how many that is is not ours to know)
    Future<void> until(Finder finder) async {
      for (var i = 0; i < 80 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(finder, findsOneWidget, reason: 'on screen: ${tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).toList()}');
    }

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HistoryPanel(
          history: history,
          noteId: id,
          current: () async => (await repo.loadNote(id))!,
          restore: (_) async {},
          apply: (_) async {},
          applyChanges: (ops) async {
            final note = (await repo.loadNote(id))!;
            final raw = Replica('test');
            for (final op in ops) {
              raw.apply(note, op,
                  makeBox: (b) => TextBoxWidgetModel(id: b, position: Offset.zero), saveImage: (i, _, _) => i, onNoteField: (f, d) => Replica.applyNoteField(note, f, d));
            }
            await repo.saveNote(note);
          },
          onClose: () {},
        ),
      ),
    ));
    await settle();

    await tester.tap(find.byKey(ValueKey('version-menu-${withSecond.id}')));
    await settle();
    await tester.tap(find.text('Cherry-pick changes...'));
    await settle();
    await until(find.byKey(const ValueKey('review-item-stroke:s2')));

    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byKey(const ValueKey('review-apply')));
    await until(find.text('1 change was put into the note'));
    await tester.runAsync(() async {
      final note = (await repo.loadNote(id))!;
      expect([for (final s in note.strokes[0]!) s.id], containsAll(['s1', 's2']));
      expect((await history.head(id, 'main'))!.reason, VersionReason.picked);
    });
  });
}
