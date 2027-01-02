import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/history/note_history.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notes/history/version_diff.dart';
import 'package:notes/l10n/language.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/history_panel.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:notation_content/data/note_data.dart';

import 'support/temp_dir.dart';

DrawingStroke line(String id, double y) =>
    DrawingStroke(id: id, color: Colors.black, width: 3, points: [for (var i = 0; i < 6; i++) Offset(100.0 + i * 5, y + i)]);

void main() {
  setUpAll(AppDatabase.initFfi);

  for (final way in ['menu', 'strip', 'head']) {
    testWidgets('a change of an earlier version is reviewed and cherry-picked into the note ($way)', (tester) async {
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
      withSecond = (await history.snapshot(id, manual: true, label: 'Second'))!; // (saved, so that the graph does not fold it away)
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

    if (way == 'menu') {
      await tester.tap(find.byKey(const ValueKey('history-manual')));
      await settle();
      await tester.tap(find.byKey(ValueKey('version-menu-${withSecond.id}')));
      await settle();
      await tester.tap(find.text('Cherry-pick changes...'));
    } else {
      await tester.tap(find.byKey(const ValueKey('history-graph')));
      await until(find.byKey(ValueKey('graph-${withSecond.id}')));
      await until(find.byKey(const ValueKey('graph-drop-head')));
      await settle(); // (found already while the tab is still sliding in: a press there would hit nothing)
      expect(find.byKey(const ValueKey('graph-drop-strip')), findsNothing);
      final gesture = await tester.startGesture(tester.getCenter(find.byKey(ValueKey('graph-${withSecond.id}'))));
      await tester.pump(const Duration(seconds: 1)); // (held, as by touch)
      await gesture.moveBy(const Offset(0, 30));
      await tester.pump();
      expect(find.byKey(const ValueKey('graph-drop-strip')), findsOneWidget, reason: 'the drag has begun');
      await gesture.moveTo(tester.getCenter(find.byKey(ValueKey(way == 'strip' ? 'graph-drop-strip' : 'graph-drop-head'))));
      await tester.pump();
      await gesture.up();
    }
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

  test('the preview of a note keeps its pictures, text boxes and PDF', () async {
    final dir = await Directory.systemTemp.createTemp('preview_');
    addTearDown(() => deleteTree(dir));
    final picture = File('${dir.path}/p.png')..writeAsBytesSync([1, 2, 3]);
    final pdf = File('${dir.path}/a.pdf')..writeAsBytesSync([4, 5, 6]);
    final note = NoteData(id: 'n', title: 'Plan', pdfName: 'a.pdf', pdfPath: pdf.path, pdfSha256: 'x', pdfPageCount: 1)
      ..strokes = {0: [line('s1', 100)]}
      ..images = {0: [ImageItem(id: 'i1', path: picture.path, position: const Offset(10, 20), size: const Size(30, 40))]}
      ..textBoxes = {0: [TextBoxWidgetModel(id: 't1', position: const Offset(5, 6))..text = 'hello']};

    final preview = await previewOf(note, const []);

    expect(VersionDiff.between(note, preview.note).isEmpty, isTrue);
    expect(preview.note.images[0]!.single.id, 'i1');
    expect(preview.images['i1']!.bytes, [1, 2, 3]);
    expect(preview.pdf, [4, 5, 6]);
  });

  // (the panel on its own, over a note in a real database; the changes it asks for are written back to it)
  testWidgets('a merge waits for a conflict to be settled, and what was left out is offered again; the graph fits a phone', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late Directory dir;
    late Database db;
    late NoteRepository repo;
    late NoteHistory history;
    late String id;
    const branch = 'a second way of going about the whole thing';
    Future<void> put(List<DrawingStroke> strokes) async => repo.saveNote((await repo.loadNote(id))!..strokes = {0: strokes});
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('review_merge_');
      Directory('${dir.path}/support').createSync();
      db = await AppDatabase.open(path: '${dir.path}/n.db');
      repo = NoteRepository(db);
      history = NoteHistory(db, repo, supportDirectory: () async => Directory('${dir.path}/support'));
      await repo.settings.set('settings_advanced', 'true');
      id = await repo.createNote(title: 'Plan');
      await put([line('s1', 100)]);
      await history.snapshot(id);
      await history.createBranch(id, branch);
      await put([line('s1', 200), line('s2', 500)]);
      await history.snapshot(id);
      await history.switchTo(id, 'main');
      await put([line('s1', 300)]);
      await history.snapshot(id);
      await expectLater(history.stash(id, 'x'), throwsStateError); // (nothing saved yet)
      await history.keep((await history.head(id, 'main'))!, 'saved');
      for (final name in ['first try', 'second try', 'third try']) {
        await put([line('s1', 300), line(name, 700)]);
        await history.stash(id, name);
      }
      await put([line('s1', 300)]);
      final kept = (await history.list(id)).length;
      await expectLater(history.stash(id, 'first try'), throwsStateError);
      expect((await history.list(id)).length, kept, reason: 'a name that is taken keeps nothing');
      expect((await history.head(id, 'main'))!.reason, isNot(VersionReason.stash));
    });
    addTearDown(() => tester.runAsync(() async {
          history.dispose();
          await db.close();
          await deleteTree(dir);
        }));

    Future<void> until(Finder finder) async {
      for (var i = 0; i < 80 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(finder, findsWidgets, reason: 'on screen: ${tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).toList()}');
      await tester.pump(const Duration(seconds: 1));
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
    Future<void> openMerge() async {
      await until(find.byKey(const ValueKey('branch-select')));
      // (the branches are read after the panel is up: until then the list has only the main one)
      for (var i = 0; i < 80 && tester.widget<DropdownButton<String>>(find.byKey(const ValueKey('branch-select'))).items!.length < 2; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.tap(find.byKey(const ValueKey('branch-select')));
      await until(find.textContaining(branch));
      await tester.tap(find.textContaining(branch).last);
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.byKey(const ValueKey('branch-menu')));
      await until(find.text('Merge "$branch" into "main"'));
      await tester.tap(find.text('Merge "$branch" into "main"'));
      await until(find.byKey(const ValueKey('review-conflict-stroke:s1')));
    }

    FilledButton apply() => tester.widget<FilledButton>(find.byKey(const ValueKey('review-apply')));

    await openMerge();
    expect(apply().onPressed, isNull, reason: 'the conflict is not settled');
    await tester.tap(find.text('Take theirs'));
    await until(find.byKey(const ValueKey('review-item-stroke:s2')));
    expect(apply().onPressed, isNotNull);
    await tester.tap(find.byKey(const ValueKey('review-item-stroke:s2'))); // (left out)
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byKey(const ValueKey('review-apply')));
    await until(find.text('1 change was put into the note'));
    await tester.runAsync(() async {
      final again = await history.mergeChanges(id, branch, (await repo.loadNote(id))!);
      expect([for (final op in again.changes) op.id], contains('s2'), reason: 'a part taken is not a merge');
    });

    // any two versions, next to each other
    late NoteVersion first, last;
    await tester.runAsync(() async {
      // (the panel is still listing the side branch)
      first = (await history.list(id)).last;
      last = (await history.list(id, branch: branch)).first;
    });
    await tester.tap(find.byKey(ValueKey('version-menu-${last.id}')));
    await until(find.text('Preview'));
    await tester.tap(find.text('Preview'));
    await until(find.byKey(const ValueKey('preview-compare')));
    await tester.tap(find.byKey(const ValueKey('preview-compare')));
    await until(find.text('Another version...'));
    await tester.tap(find.text('Another version...').last);
    await until(find.byKey(ValueKey('compare-pick-${first.id}')));
    await tester.ensureVisible(find.byKey(ValueKey('compare-pick-${first.id}')));
    await tester.tap(find.byKey(ValueKey('compare-pick-${first.id}')));
    await until(find.byKey(const ValueKey('compare-side')));
    await tester.tap(find.byKey(const ValueKey('compare-side')));
    await until(find.byKey(const ValueKey('side-true')));
    expect(find.byKey(const ValueKey('side-false')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('history-back')));
    await tester.pump(const Duration(seconds: 1));

    tester.view.physicalSize = const Size(360, 700);
    await tester.pump(const Duration(seconds: 5));
    await until(find.byKey(const ValueKey('history-graph')));
    await tester.tap(find.byKey(const ValueKey('history-graph')));
    await until(find.byKey(const ValueKey('stash-first try')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a version and its comparison fit a small phone, in German and with large text', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final before = AppLanguage.instance;
    addTearDown(() => AppLanguage.instance = before);
    AppLanguage.instance = AppLanguage.inMemory('de');
    late Directory dir;
    late Database db;
    late NoteRepository repo;
    late NoteHistory history;
    late NoteVersion first;
    late String id;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('narrow_');
      Directory('${dir.path}/support').createSync();
      db = await AppDatabase.open(path: '${dir.path}/n.db');
      repo = NoteRepository(db);
      history = NoteHistory(db, repo, supportDirectory: () async => Directory('${dir.path}/support'));
      id = await repo.createNote(title: 'Plan');
      await repo.saveNote((await repo.loadNote(id))!..strokes = {0: [line('s1', 100)]});
      first = (await history.snapshot(id))!;
      await repo.saveNote((await repo.loadNote(id))!..strokes[0]!.add(line('s2', 300)));
    });
    addTearDown(() => tester.runAsync(() async {
          history.dispose();
          await db.close();
          await deleteTree(dir);
        }));
    Future<void> until(Finder finder) async {
      for (var i = 0; i < 80 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(finder, findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    }

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: HistoryPanel(history: history, noteId: id, current: () async => (await repo.loadNote(id))!, restore: (_) async {}, onClose: () {})),
    ));
    await until(find.byKey(ValueKey('version-${first.id}')));
    expect(tester.takeException(), isNull, reason: 'the list');
    await tester.tap(find.byKey(ValueKey('version-${first.id}')));
    await until(find.byKey(const ValueKey('preview-compare')));
    expect(tester.takeException(), isNull, reason: 'the version');
    expect(find.byTooltip('Wiederherstellen'), findsOneWidget, reason: 'the button says what it does without its label');
    await tester.tap(find.byKey(const ValueKey('preview-compare')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text(tr('The note now')).last);
    await until(find.byKey(const ValueKey('compare-side')));
    expect(tester.takeException(), isNull, reason: 'the comparison');
  });
}
