import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/export/image_export.dart';
import 'package:notes/export/note_export_service.dart';
import 'package:notes/export/note_pictures.dart';
import 'package:notes/history/note_history.dart';
import 'package:notes/ink/ink_looks.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/previews/note_preview.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/note_pages.dart';
import 'package:notes/screens/history_panel.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'ink_prefetch_test.dart' show word;
import 'support/temp_dir.dart';

/// A note with the word "a" at (100, 100), shown as the text "i" (narrow, at the left of its box) unless [shown] is false.
NoteData noteWith({String id = 'n', bool shown = true}) {
  final strokes = word('a', 100, 100);
  final look = makeInkLook(strokes, 'i', strokes, at: 1000);
  final note = NoteData(id: id, title: 'T', inkLooks: shown ? {look.id: look} : {});
  note.strokes = {0: strokes};
  return note;
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late Directory dir;

  Future<String> saved({bool shown = true}) async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    await db.delete('notes');
    repo = NoteRepository(db);
    dir = Directory.systemTemp.createTempSync('show_as_text_out');
    addTearDown(() => deleteTreeSync(dir));
    final id = await repo.createNote(title: 'T');
    await repo.saveNote(noteWith(id: id, shown: shown));
    return id;
  }

  test('a note with no looks is not worked through, and one with them draws none of their lines', () {
    final plain = noteWith(shown: false);
    final none = ShownInk(plain.strokes, plain.inkLooks);
    expect(identical(none.drawn, plain.strokes), isTrue);
    expect(none.texts, isEmpty);
    final note = noteWith();
    final some = ShownInk(note.strokes, note.inkLooks);
    expect(some.drawn[0], isEmpty);
    expect(some.all[0], hasLength(4));
    expect(some.texts[0]!.single.look.text, 'i');
  });

  /// Waits for [work], which needs frames of the app to be drawn.
  Future<T> drawn<T>(WidgetTester tester, Future<T> work) async {
    T? got;
    Object? failed;
    var done = false;
    unawaited(work.then((v) {
      got = v;
      done = true;
    }, onError: (Object e) {
      failed = e;
      done = true;
    }));
    for (var i = 0; i < 200 && !done; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(failed, isNull);
    expect(done, isTrue);
    return got as T;
  }

  Future<BuildContext> app(WidgetTester tester) async {
    late BuildContext host;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      host = c;
      return const SizedBox();
    })));
    return host;
  }

  /// Whether there is writing where the last letter of the word lies (the text "i" is far to the left of it), in [png] at [scale].
  Future<bool> inkAtTheEnd(WidgetTester tester, Uint8List png, double scale) async => (await tester.runAsync(() async {
        final codec = await ui.instantiateImageCodec(png);
        final image = (await codec.getNextFrame()).image;
        final data = (await image.toByteData())!;
        var dark = false;
        for (var y = (102 * scale).round(); y < 122 * scale; y++) {
          for (var x = (161 * scale).round(); x < 173 * scale; x++) {
            if (data.getUint8((y * image.width + x) * 4) < 140) dark = true;
          }
        }
        image.dispose();
        return dark;
      }))!;

  for (final shown in [true, false]) {
    testWidgets('a picture, an SVG and a preview have ${shown ? 'the text' : 'the ink'} where the look is ${shown ? 'on' : 'absent'}', (tester) async {
      final id = (await tester.runAsync(() => saved(shown: shown)))!;
      final host = await app(tester);
      final service = NoteExportService(repo, host: () => host);
      final scene = await drawn(tester, service.scene(id));
      addTearDown(scene.dispose);
      expect(scene.textsOf(0), hasLength(shown ? 1 : 0));
      expect(scene.strokes[0], hasLength(shown ? 0 : 4));
      expect(scene.picturePages, [0], reason: 'a page with only shown text is still a page of the note');

      final png = await drawn(tester, picturePage(scene, 0, ImagePreset.screen, seeThrough: false, across: scene.paperWidth));
      expect(await inkAtTheEnd(tester, png, 1), !shown);

      final svg = await drawn(tester, svgPage(scene, 0, seeThrough: false));
      expect(svg.contains('<image'), shown, reason: 'the text goes in as a picture of it');
      expect(svg.contains('<path'), !shown);

      final previews = NotePreviews(repo, directory: () async => dir, context: () => host);
      final file = await drawn(tester, previews.of(id, DateTime.fromMillisecondsSinceEpoch(1000)));
      expect(await inkAtTheEnd(tester, file!.readAsBytesSync(), NotePreviews.width / 800), !shown);
    });
  }

  testWidgets('a preview with no app to set the text in keeps the ink', (tester) async {
    await tester.runAsync(() async {
      final id = await saved();
      final file = await NotePreviews(repo, directory: () async => dir).of(id, DateTime.fromMillisecondsSinceEpoch(1000));
      final codec = await ui.instantiateImageCodec(file!.readAsBytesSync());
      final image = (await codec.getNextFrame()).image;
      final data = (await image.toByteData())!;
      var dark = 0;
      for (var y = 0; y < image.height ~/ 4; y++) {
        for (var x = 0; x < image.width; x++) {
          if (data.getUint8((y * image.width + x) * 4) < 140) dark++;
        }
      }
      image.dispose();
      expect(dark, greaterThan(20));
    });
  });

  testWidgets('the pages of history and study show the text, except where the lines are what is looked at', (tester) async {
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final file = ParsedNoteFile(noteWith());
    Finder text() => find.text('i', findRichText: true);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: NotePagesBuilder(file: file, builder: (_, pages) => SingleChildScrollView(child: notePageSlot(pages.page(0)))))));
    await tester.pump();
    expect(text(), findsOneWidget);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: NotePagesView(key: const ValueKey('plain'), file: file))));
    await tester.pump();
    expect(text(), findsOneWidget);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: NotePagesView(key: const ValueKey('authors'), file: file, byAuthor: true))));
    await tester.pump();
    expect(text(), findsNothing);
  });

  testWidgets('on the page of the written document a tap on shown text opens it, a tap beside it is the document\'s', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final id = (await tester.runAsync(() async {
      final id = await saved();
      await repo.settings.set('index_handwriting', '0');
      return id;
    }))!;
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await settleEditor(tester);
    await tester.tap(find.text('Document'));
    await tester.pumpAndSettle();
    final target = find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('ink-look-tap-'));
    expect(target, findsOneWidget);
    final box = tester.getRect(target);

    await tester.tapAt(box.centerRight + const Offset(40, 0), kind: PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('ink-look-bar')), findsNothing);

    await tester.tapAt(box.center, kind: PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('ink-look-bar')), findsOneWidget);
    expect(target, findsNothing, reason: 'the ink is shown');
    await tester.tap(find.byKey(const ValueKey('ink-look-show-ink')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ink-look-bar')), findsNothing);
    expect(target, findsNothing);
    await tester.pump(const Duration(seconds: 3)); // (saved)
    await closeEditor(tester);
  });

  test('restoring a version chooses the looks now, so another device does not bring the newer choice back', () async {
    final folder = Directory.systemTemp.createTempSync('show_as_text_history');
    addTearDown(() => deleteTreeSync(folder));
    final db = await AppDatabase.open(path: '${folder.path}/n.db');
    final notes = NoteRepository(db);
    final history = NoteHistory(db, notes, supportDirectory: () async => Directory('${folder.path}/support')..createSync(recursive: true));
    addTearDown(() async {
      history.dispose();
      await db.close();
    });
    final id = await notes.createNote(title: 'T');
    await notes.saveNote(noteWith(id: id, shown: false));
    final before = (await history.snapshot(id))!;
    await notes.saveNote(noteWith(id: id));
    final now = (await notes.loadNote(id))!;
    final chosen = now.inkLooks.values.single;

    final changes = await history.restoreChanges(before, now);
    final look = changes.singleWhere((op) => op.kind == ElementKind.look);
    expect(look.deleted, isFalse, reason: 'switched off, not taken away');
    final raw = Replica('restore');
    raw.apply(now, look, makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero), saveImage: (_, _, _) => '', onNoteField: (_, _) {});
    final after = now.inkLooks.values.single;
    expect(after.shown, isFalse);
    expect(after.at, greaterThan(chosen.at));
    expect(pageLooks({after.id: after, 'other device': chosen}, now.strokes[0]!).shown, isEmpty);

    // (a version in which it was so already changes nothing about it)
    expect((await history.restoreChanges(before, now)).where((op) => op.kind == ElementKind.look), isEmpty);
  });
}
