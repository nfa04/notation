import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/models/canvas_view.dart';
import 'package:notation_content/models/page_format.dart';
import 'package:notes/models/pdf_models.dart';
import 'package:notes/painters/canvas_painters.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';
import 'support/native_libs.dart';
import 'support/temp_dir.dart';

/// The insert-space tool on the infinite canvas (zoomed, moved, turned), on a PDF page, and with text boxes whose height is their text's.
void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late String id;

  DrawingStroke line(double x, double y) => DrawingStroke(color: Colors.black, width: 3, points: [Offset(x, y), Offset(x + 60, y + 20)]);

  /// What the canvas holds (canvas units from the middle of the surface): lines starting at y 100 (above the line the tool is pressed on,
  /// 300), 250 (it ends at 350: it crosses the line), 400 and 700 (below), and a box above (100) and one below (450).
  Future<void> openCanvas(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote(title: 'Canvas');
      final note = (await repo.loadNote(id))!;
      note.pageFormat = PageFormat.infinite;
      Offset at(double x, double y) => canvasOrigin + Offset(x, y);
      DrawingStroke s(double x, double y) => DrawingStroke(color: Colors.black, width: 3, points: [at(x, y), at(x + 60, y + 20)]);
      note.strokes[0] = [s(100, 100), DrawingStroke(color: Colors.black, width: 3, points: [at(200, 250), at(260, 350)]), s(300, 400), s(400, 700)];
      note.textBoxes[0] = [
        TextBoxWidgetModel(id: 'up', position: at(500, 100), initialText: 'upper box'),
        TextBoxWidgetModel(id: 'low', position: at(500, 450), initialText: 'lower box'),
      ];
      await repo.saveNote(note);
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Draw'));
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
    await tester.pumpAndSettle();
  }

  List<DrawingStroke> strokes() {
    final paint = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is InkLayerPainter);
    final all = {for (final p in paint.evaluate()) ...((p.widget as CustomPaint).painter as InkLayerPainter).strokes}.toList();
    return all..sort((a, b) => a.points.first.dx.compareTo(b.points.first.dx));
  }

  double topOf(DrawingStroke s) => s.points.map((p) => p.dy).reduce((a, b) => a < b ? a : b) - canvasOrigin.dy;

  List<int> tops() => [for (final s in strokes()) topOf(s).round()];

  /// Where the canvas point [p] (from the middle of the surface) is on the screen, found from where the two boxes are: the view may be zoomed,
  /// moved and turned, so only the turn is given, and the zoom and the place come from the boxes.
  ({Offset Function(Offset) at, double scale}) view(WidgetTester tester, {double turn = 0}) {
    final up = tester.getTopLeft(find.text('upper box'));
    final low = tester.getTopLeft(find.text('lower box'));
    final scale = turnedBy(low - up, -turn).dy / 350;
    return (at: (Offset p) => up + turnedBy((p - const Offset(509, 109)) * scale, turn), scale: scale);
  }

  Future<void> drag(WidgetTester tester, Offset from, Offset by) async {
    final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    for (var i = 1; i <= 12; i++) {
      await g.moveTo(from + by * (i / 12));
      await tester.pump();
    }
    await g.up();
    await tester.pumpAndSettle();
  }

  Future<NoteData> saved(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 2)); // (the note is saved a moment after a change)
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
      await tester.pump();
    }
    return (await tester.runAsync(() => repo.loadNote(id)))!;
  }

  Future<void> undo(WidgetTester tester, {bool redo = false}) async {
    await tester.tap(find.byKey(ValueKey(redo ? 'redo-any' : 'undo-any')));
    await tester.pumpAndSettle();
  }

  group('the infinite canvas', () {
    testWidgets('a drag down moves what is below the line, live, saved, and one undo (and redo) is all it takes', (tester) async {
      await openCanvas(tester);
      final v = view(tester);
      expect(v.scale, closeTo(1, 0.01));
      final lowBefore = tester.getTopLeft(find.text('lower box'));
      final g = await tester.startGesture(v.at(const Offset(700, 300)), kind: PointerDeviceKind.mouse);
      for (var i = 1; i <= 10; i++) {
        await g.moveBy(const Offset(0, 10));
        await tester.pump();
      }
      expect(find.byKey(const ValueKey('gap-guide')), findsOneWidget);
      expect(tops(), [100, 250, 500, 800], reason: 'live: the crossing line stays, the two below went down by 100');
      expect(tester.getTopLeft(find.text('lower box')) - lowBefore, const Offset(0, 100));
      await g.up();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('gap-guide')), findsNothing);
      final note = await saved(tester);
      expect([for (final s in note.strokes[0]!) (s.points.first.dy - canvasOrigin.dy).round()]..sort(), [100, 250, 500, 800]);
      expect({for (final b in note.textBoxes[0]!) b.id: (b.position.dy - canvasOrigin.dy).round()}, {'up': 100, 'low': 550});
      await undo(tester);
      expect(tops(), [100, 250, 400, 700]);
      expect(tester.getTopLeft(find.text('lower box')), lowBefore);
      await undo(tester, redo: true);
      expect(tops(), [100, 250, 500, 800]);
      await closeEditor(tester);
    });

    testWidgets('a drag up takes space out and stops at the line', (tester) async {
      await openCanvas(tester);
      final v = view(tester);
      await drag(tester, v.at(const Offset(700, 380)), const Offset(0, -200));
      expect(tops(), [100, 250, 380, 680], reason: 'the nearest line below stops at the line (20 above where it was)');
      await closeEditor(tester);
    });

    testWidgets('zoomed in and moved, the drag is in canvas units, not pixels', (tester) async {
      await openCanvas(tester);
      await tester.tap(find.byKey(const ValueKey('zoom-in')));
      await tester.tap(find.byKey(const ValueKey('zoom-in')));
      await tester.pump();
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(const Offset(700, 400)));
      await tester.sendEventToBinding(mouse.scroll(const Offset(40, 60)));
      await tester.pump();
      final v = view(tester);
      expect(v.scale, closeTo(1.5625, 0.01));
      await drag(tester, v.at(const Offset(700, 300)), const Offset(0, 125)); // (80 canvas units)
      expect(tops(), [100, 250, 480, 780]);
      await closeEditor(tester);
    });

    testWidgets('on a turned canvas the line is the canvas horizontal and the drag is measured along the canvas vertical', (tester) async {
      await openCanvas(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      for (var i = 0; i < 6; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.bracketRight); // (6 steps of 15 degrees: a quarter turn clockwise)
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.text('90°'), findsOneWidget);
      final v = view(tester, turn: 1.5707963267948966);
      expect(v.scale, closeTo(1, 0.01));
      // (canvas down is to the left on the screen; a slanting drag counts only its part along that)
      await drag(tester, v.at(const Offset(700, 300)), const Offset(-60, 40));
      expect(tops(), [100, 250, 460, 760], reason: 'only the 60 to the left counted');
      expect(find.byKey(const ValueKey('gap-guide')), findsNothing);
      await undo(tester);
      expect(tops(), [100, 250, 400, 700]);
      await closeEditor(tester);
    });

    testWidgets('a drag that is cancelled puts everything back', (tester) async {
      await openCanvas(tester);
      final v = view(tester);
      final g = await tester.startGesture(v.at(const Offset(700, 300)), kind: PointerDeviceKind.mouse);
      await g.moveBy(const Offset(0, 40));
      await tester.pump();
      expect(tops()[2], 440);
      await g.cancel();
      await tester.pumpAndSettle();
      expect(tops(), [100, 250, 400, 700]);
      await closeEditor(tester);
    });
  });

  group('a text box on a page', () {
    Future<void> openPage(WidgetTester tester, String text, double y) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
        id = await repo.createNote();
        final note = (await repo.loadNote(id))!;
        note.textBoxes[0] = [TextBoxWidgetModel(id: 'long', position: Offset(60, y), initialText: text)];
        await repo.saveNote(note);
      });
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Draw'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await tester.pumpAndSettle();
    }

    final words = List.generate(30, (i) => 'word$i').join(' ');
    Finder boxFinder() => find.byWidgetPredicate((w) => w is Container && w.key is GlobalKey && w.padding == const EdgeInsets.all(8));

    testWidgets('the height measured without a layout is the height it is laid out at', (tester) async {
      await openPage(tester, words, 100);
      final context = tester.element(find.byType(FixedPageNoteEditor));
      final shown = tester.getSize(boxFinder()).height; // (the size a box is laid out at, in page units)
      expect(shown, greaterThan(150), reason: 'a long text: far more than the least height of a box');
      final box = TextBoxWidgetModel(id: 'x', position: Offset.zero, initialText: words);
      expect(measuredBoxHeight(context, box), closeTo(shown, 3));
      // (a box pulled taller than its text keeps that height)
      expect(measuredBoxHeight(context, TextBoxWidgetModel(id: 'y', position: Offset.zero, initialText: 'hi', size: const Size(260, 90))), 90);
      await closeEditor(tester);
    });

    testWidgets('a tall box near the bottom of the page stops the drag where its whole height reaches the bottom', (tester) async {
      await openPage(tester, words, 100);
      final height = tester.getSize(boxFinder()).height;
      await closeEditor(tester);
      final pageH = PageFormat.a4.widthUnits(landscape: false) * PageFormat.a4.aspect(landscape: false);
      await openPage(tester, words, pageH - height * 1.4); // (40 % of its height is room under it; most of it is below the bottom of the window)
      final page = find.byKey(const ValueKey('page-0'));
      final scale = tester.getSize(page).width / PageFormat.a4.widthUnits(landscape: false);
      final press = tester.getTopLeft(page) + Offset(400 * scale, 20 * scale);
      final g = await tester.startGesture(press);
      for (var i = 1; i <= 10; i++) {
        await g.moveBy(const Offset(0, 40));
        await tester.pump();
      }
      await g.up();
      await tester.pumpAndSettle();
      final gap = (tester.getTopLeft(page).dy + pageH * scale - tester.getBottomLeft(boxFinder()).dy) / scale; // (the tile has some room under the paper)
      expect(gap.abs(), lessThan(3), reason: 'the box ends at the page bottom, none of it pushed off');
      await closeEditor(tester);
    });
  });

  group('a page with a PDF', () {
    final pdfium = pdfiumLibrary();

    testWidgets('the writing and boxes move, the PDF, its highlights and their comments stay', skip: !pdfium.existsSync(), (tester) async {
      Pdfrx.pdfiumModulePath = pdfium.absolute.path;
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late Directory dir;
      late String pdfPath;
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('gap_');
        final doc = pw.Document()..addPage(pw.Page(build: (_) => pw.Text('one')));
        final file = File('${dir.path}/a.pdf')..writeAsBytesSync(await doc.save());
        pdfPath = file.path;
        repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
        id = await repo.createNote();
        final note = (await repo.loadNote(id))!;
        note.pdfName = 'a.pdf';
        note.pdfPath = file.path;
        note.pdfPageCount = 1;
        note.strokes[0] = [line(100, 100), line(200, 300), line(300, 400)];
        note.textBoxes[0] = [
          TextBoxWidgetModel(id: 'mine', position: const Offset(300, 350), initialText: 'my note'),
          TextBoxWidgetModel(id: 'comment', position: const Offset(300, 450), initialText: 'a comment'),
        ];
        note.highlights[0] = [PdfHighlight(id: 'h', rect: const Rect.fromLTWH(60, 420, 100, 14), color: const Color(0x66FFFF00), commentBox: 'comment')];
        await repo.saveNote(note);
      });
      addTearDown(() => deleteTree(dir));
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.tap(find.text('Draw'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await tester.pumpAndSettle();
      final page = find.byKey(const ValueKey('page-0'));
      final scale = tester.getSize(page).width / basePageWidth;
      final press = tester.getTopLeft(page) + Offset(500 * scale, 200 * scale);
      final g = await tester.startGesture(press);
      for (var i = 1; i <= 10; i++) {
        await g.moveBy(Offset(0, 10 * scale));
        await tester.pump();
      }
      await g.up();
      await tester.pumpAndSettle();
      final note = await saved(tester);
      expect([for (final s in note.strokes[0]!) s.points.first.dy.round()], [100, 400, 500]);
      final at = {for (final b in note.textBoxes[0]!) b.id: b.position.dy};
      expect(at['mine'], closeTo(450, 0.5));
      expect(at['comment'], 450, reason: 'a comment hangs on its highlight, which is in the PDF text');
      expect(note.highlights[0]!.single.rect, const Rect.fromLTWH(60, 420, 100, 14));
      expect(note.pdfPath, pdfPath);
      await undo(tester);
      final back = await saved(tester);
      expect([for (final s in back.strokes[0]!) s.points.first.dy.round()], [100, 300, 400]);
      await closeEditor(tester);
    });
  });
}
