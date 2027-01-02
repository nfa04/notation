import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/markdown/live_markdown.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/page_format.dart';
import 'package:notes/models/editor_handles.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/shortcuts/shortcut_service.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/native_libs.dart';
import 'support/temp_dir.dart';

/// Text boxes that run on from page to page, in the editor: made from the box's tools or by pulling the box past the page's end, one
/// text that is edited through any frame, undone as one step, and a frame that is deleted lets the text flow on.
void main() {
  setUpAll(AppDatabase.initFfi);

  final words = [for (var i = 1; i <= 40; i++) 'line $i'].join('\n');
  final eight = [for (var i = 1; i <= 8; i++) 'line $i'].join('\n');

  late NoteRepository repo;
  late String id;

  Future<void> open(WidgetTester tester, void Function(NoteData note) fill, {ShortcutService? shortcuts}) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      fill(note);
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, shortcuts: shortcuts)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
    await tester.pumpAndSettle();
  }

  Future<NoteData> saved(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1500)));
    return (await tester.runAsync(() => repo.loadNote(id)))!;
  }

  TextBoxWidgetModel frame(String chain, String boxId, int order, double x, {String text = ''}) =>
      TextBoxWidgetModel(id: boxId, position: Offset(x, 100), size: const Size(150, 100), initialText: text, chainId: chain, chainOrder: order);

  /// Three frames side by side on the one page (the same as three pages in what the editor does with them).
  void threeSideBySide(NoteData note) {
    note.textBoxes[0] = [frame('c', 'a', 0, 20, text: words), frame('c', 'b', 1, 190), frame('c', 'z', 2, 360)];
  }

  List<String> parts(WidgetTester tester) => [
        for (final f in tester.widgetList<LiveMarkdownView>(find.byType(LiveMarkdownView))) f.controller.text,
      ];

  testWidgets('the text of a chain is laid out over its frames when the note opens, each frame showing its part', (tester) async {
    await open(tester, threeSideBySide);
    final shown = parts(tester);
    expect(shown.length, 3);
    expect(shown[0], startsWith('line 1\n'));
    expect(shown[1], isNot(startsWith('line 1')));
    expect(shown[1], isNotEmpty);
    expect(shown[2], endsWith('line 40')); // (the last frame holds all that is left)
    // all of the text is there once, in order (the lines cut at are the only characters not in a part)
    expect(shown.join('\n'), words);
  });

  testWidgets('"Continue on next page" splits a box into a pair; one undo step takes it back; a frame has the next page', (tester) async {
    final service = ShortcutService.inMemory(mac: false);
    await open(tester, (note) => note.textBoxes[0] = [TextBoxWidgetModel(id: 'a', position: const Offset(100, 200), size: const Size(260, 120), initialText: eight)], shortcuts: service);
    final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(origin + const Offset(130, 230));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('continue-on-next-page')));
    await tester.pumpAndSettle();
    var note = await saved(tester);
    expect(note.textBoxes[0]!.single.chainId, isNotNull);
    expect(note.textBoxes[0]!.single.chainOrder, 0);
    expect(note.textBoxes[0]!.single.text, eight);
    final next = note.textBoxes[1]!.single;
    expect(next.chainId, note.textBoxes[0]!.single.chainId);
    expect(next.chainOrder, 1);
    expect(next.text, ''); // (what it shows is the part of the first frame's text)
    // undo: both the new frame and the chain are gone, in the one step
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    note = await saved(tester);
    expect(note.textBoxes[0]!.single.chainId, isNull);
    expect(note.textBoxes[0]!.single.text, eight);
    expect(note.textBoxes[1] ?? const [], isEmpty);
  });

  testWidgets('a box pulled past the end of its page splits into a pair there', (tester) async {
    await open(tester, (note) => note.textBoxes[0] = [TextBoxWidgetModel(id: 'a', position: const Offset(100, 800), initialText: 'a few words')]);
    final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(origin + const Offset(130, 815));
    await tester.pumpAndSettle();
    final handle = tester.getCenter(find.byKey(const ValueKey('resize-box-a')));
    final g = await tester.createGesture();
    await g.down(handle);
    for (var i = 1; i <= 20; i++) {
      await g.moveTo(handle + Offset(0, i * 30.0));
    }
    await g.up();
    await tester.pumpAndSettle();
    final note = await saved(tester);
    final first = note.textBoxes[0]!.single;
    expect(first.chainId, isNotNull);
    expect(first.position.dy + first.size.height, closeTo(1131.4, 1)); // (held to the page: A4 is 1.414 times as tall as wide)
    expect(first.text, 'a few words');
    expect(note.textBoxes[1]!.single.chainOrder, 1);
  });

  testWidgets('typing in a later frame changes the one text; the text flows on, and back when it shrinks', (tester) async {
    await open(tester, threeSideBySide);
    final before = parts(tester);
    final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(origin + const Offset(230, 130)); // the middle frame
    await tester.pumpAndSettle();
    final field = find.byWidgetPredicate((w) => w is EditableText && w.controller is LiveMarkdownController);
    expect(field, findsOneWidget);
    final controller = tester.widget<EditableText>(field).controller;
    expect(controller.text, before[1]);
    // a word added to the middle of the part
    final lines = before[1].split('\n');
    lines.insert(1, 'a new line');
    await tester.enterText(field, lines.join('\n'));
    await tester.pumpAndSettle();
    final note = await saved(tester);
    final text = note.textBoxes[0]!.firstWhere((b) => b.id == 'a').text;
    expect(text, contains('a new line'));
    expect(text.indexOf('a new line'), greaterThan(text.indexOf(lines.first)));
    expect(text.split('\n').length, 41); // (one line more, nothing doubled)
    expect(note.textBoxes[0]!.firstWhere((b) => b.id == 'b').text, '');
    // the lines that no longer fit moved on: the last frame has the end of the text
    // (the caret was at the end of what was entered, which no longer fits the middle frame: it is in the last one now)
    final last = tester.widget<EditableText>(find.byWidgetPredicate((w) => w is EditableText && w.controller is LiveMarkdownController)).controller.text;
    expect(last, endsWith('line 40'));
    expect(last.length, greaterThan(before[2].length));
    expect(parts(tester)[1], contains('a new line'));
  });

  testWidgets('deleting a frame in the middle lets its text flow into the next one, as one step', (tester) async {
    final service = ShortcutService.inMemory(mac: false);
    await open(tester, threeSideBySide, shortcuts: service);
    final before = parts(tester);
    final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(origin + const Offset(230, 130));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delete-text-box')));
    await tester.pumpAndSettle();
    var note = await saved(tester);
    final boxes = note.textBoxes[0]!;
    expect(boxes.map((b) => b.id), ['a', 'z']);
    expect(boxes.map((b) => b.chainOrder), [0, 1]); // (counted again)
    expect(boxes.first.text, words); // (the text itself is untouched)
    final after = parts(tester);
    expect(after.length, 2);
    expect(after.join('\n'), words);
    expect(after[0], before[0]);
    // one undo brings it back
    await tester.tap(find.byKey(const ValueKey('undo-any')));
    await tester.pumpAndSettle();
    note = await saved(tester);
    expect(note.textBoxes[0]!.map((b) => b.id), ['a', 'b', 'z']);
    expect(note.textBoxes[0]!.map((b) => b.chainOrder), [0, 1, 2]);
    expect(parts(tester), before);
  });

  testWidgets('deleting the first frame makes the next one the first: the whole text moves into it', (tester) async {
    await open(tester, threeSideBySide);
    final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(origin + const Offset(90, 130));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delete-text-box')));
    await tester.pumpAndSettle();
    final note = await saved(tester);
    final boxes = note.textBoxes[0]!;
    expect(boxes.map((b) => b.id), ['b', 'z']);
    expect(boxes.map((b) => b.chainOrder), [0, 1]);
    expect(boxes.first.text, words);
    expect(boxes.last.text, '');
    // down to one frame, it is a box like any other
    await tester.tapAt(origin + const Offset(230, 130));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('delete-text-box')));
    await tester.pumpAndSettle();
    final alone = (await saved(tester)).textBoxes[0]!.single;
    expect(alone.id, 'z');
    expect(alone.chainId, isNull);
    expect(alone.text, words);
  });

  testWidgets('a canvas has no pages to continue on', (tester) async {
    await open(tester, (note) {
      note.pageFormat = PageFormat.infinite;
      note.textBoxes[0] = [TextBoxWidgetModel(id: 'a', position: const Offset(100, 200), initialText: 'a box')];
    });
    await tester.tapAt(tester.getTopLeft(find.byType(FixedPageNoteEditor)) + const Offset(400, 450));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('continue-on-next-page')), findsNothing);
  });

  testWidgets('a table, or a note card, never runs on', (tester) async {
    await open(tester, (note) => note.textBoxes[0] = [TextBoxWidgetModel(id: 'a', position: const Offset(100, 200), initialText: '| a | b |\n| - | - |\n| 1 | 2 |')]);
    final origin = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
    await tester.tapAt(origin + const Offset(130, 230));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('delete-text-box')), findsOneWidget); // (the tools are there)
    expect(find.byKey(const ValueKey('continue-on-next-page')), findsNothing);
  });

  final pdfium = pdfiumLibrary();

  testWidgets('exported as a PDF, the text is written once, in order, each frame on its own page', skip: !pdfium.existsSync(), (tester) async {
    Pdfrx.pdfiumModulePath = pdfium.absolute.path;
    late Directory dir;
    await tester.runAsync(() async => dir = await Directory.systemTemp.createTemp('chain_'));
    addTearDown(() => deleteTree(dir));
    await open(tester, (note) {
      note.textBoxes[0] = [TextBoxWidgetModel(id: 'a', position: const Offset(60, 100), size: const Size(300, 100), initialText: 'ALPHA one\nBRAVO two\nCHARLIE three\nDELTA four\nECHO five\nFOXTROT six', chainId: 'c')];
      note.textBoxes[1] = [TextBoxWidgetModel(id: 'b', position: const Offset(60, 100), size: const Size(300, 100), chainId: 'c', chainOrder: 1)];
      note.textBoxes[2] = [TextBoxWidgetModel(id: 'z', position: const Offset(60, 100), size: const Size(300, 100), chainId: 'c', chainOrder: 2)];
    });
    final handle = tester.state(find.byType(FixedPageNoteEditor)) as NoteEditorHandle;
    final out = '${dir.path}/out.pdf';
    String? problem = 'pending';
    var done = false;
    handle.exportPdfTo(out).then((r) {
      problem = r;
      done = true;
    });
    for (var i = 0; i < 100 && !done; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(problem, isNull);
    final pages = <String>[];
    await tester.runAsync(() async {
      final doc = await PdfDocument.openFile(out);
      for (final p in doc.pages) {
        pages.add((await p.loadText())?.fullText ?? '');
      }
      await doc.dispose();
    });
    final all = pages.join('\n');
    for (final w in ['ALPHA', 'BRAVO', 'CHARLIE', 'DELTA', 'ECHO', 'FOXTROT']) {
      expect(RegExp(w).allMatches(all).length, 1, reason: '$w once');
    }
    // in order across the pages, the first part on the first page
    expect(pages.first, contains('ALPHA'));
    expect(pages.first, isNot(contains('FOXTROT')));
    expect(all.indexOf('ALPHA'), lessThan(all.indexOf('CHARLIE')));
    expect(all.indexOf('CHARLIE'), lessThan(all.indexOf('FOXTROT')));
    expect(pages.indexWhere((p) => p.contains('FOXTROT')), greaterThan(0)); // (the end is on a later page)
    await tester.pumpAndSettle();
  });
}
