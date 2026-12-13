import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/zoom_box_controller.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'pdf_links_fixture.dart';

void main() {
  group('the controller', () {
    ZoomBoxController make({int pages = 2}) {
      final c = ZoomBoxController()
        ..pageCount = (() => pages)
        ..pageHeight = ((_) => 1000)
        ..pageWidth = 800
        ..marginLeft = 50;
      c.configure(const Size(400, 100), 1); // (zoom 3: the target is 133 x 33 units)
      return c;
    }

    test('points of the strip are points of the target, scaled', () {
      final c = make();
      c.setOn(true);
      c.moveTo(const Offset(100, 200));
      expect(c.unitsPerPixel, closeTo(1 / 3, 1e-9));
      expect(c.targetSize.width, closeTo(400 / 3, 1e-9));
      expect(c.toPage(const Offset(30, 60)), const Offset(110, 220));
      expect(c.toStrip(const Offset(110, 220)), const Offset(30, 60));
      c.setZoom(4);
      expect(c.toPage(const Offset(40, 40)), const Offset(110, 210));
    });

    test('the target moves on near the right end, wraps to the next line, and to the next page', () {
      final c = make();
      c.setOn(true);
      c.moveTo(const Offset(100, 200));
      expect(c.advanceAfter(100), isFalse, reason: 'not near the right end');
      expect(c.target.left, 100);
      expect(c.advanceAfter(390), isTrue);
      expect(c.target.left, closeTo(100 + 400 / 3 / 2, 1e-9));
      // at the right end of the page: the start of the next line, at the margin
      c.moveTo(const Offset(800 - 400 / 3, 200));
      c.advanceAfter(390);
      expect(c.target.left, 50);
      expect(c.target.top, closeTo(200 + 100 / 3, 1e-9));
      // a ruled page: a line of the ruling down
      c.ruling = 28;
      c.newLine();
      expect(c.target.top, closeTo(200 + 100 / 3 + 28, 1e-9));
      // the bottom of the page: the top of the next one
      c.moveTo(const Offset(300, 1000 - 100 / 3));
      c.newLine();
      expect(c.page, 1);
      expect(c.target.left, 50);
      expect(c.target.top, 16);
      // the last page stays
      c.moveTo(const Offset(300, 1000 - 100 / 3));
      c.newLine();
      expect(c.page, 1);
    });
  });

  group('in the editor', () {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    late NoteRepository repo;
    late String id;

    Future<void> open(WidgetTester tester) async {
      await tester.runAsync(() async {
        repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
        id = await repo.createNote();
        await repo.settings.set('draw_bar_more', '1');
      });
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Draw'));
      await tester.tap(find.text('Draw'));
      await tester.pumpAndSettle();
    }

    // (the editor saves a moment after a change: let it, then close it)
    Future<void> finish(WidgetTester tester) async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1500)));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump(const Duration(seconds: 11));
    }

    Future<void> showStrip(WidgetTester tester) async {
      final toggle = find.byKey(const ValueKey('zoom-box-toggle'));
      // (on a phone the rarely used tools are in the sheet of the drawing row)
      if (toggle.evaluate().isEmpty) {
        await tester.tap(find.byKey(const ValueKey('draw-more-sheet')));
        await tester.pumpAndSettle();
      }
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }

    Future<List<DrawingStroke>> saved(WidgetTester tester, int page) async {
      late NoteData note;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1500)));
      await tester.pump(const Duration(milliseconds: 1000));
      await tester.runAsync(() async => note = (await repo.loadNote(id))!);
      return note.strokes[page] ?? const [];
    }

    Future<void> write(WidgetTester tester, Offset from, List<Offset> by) async {
      final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse, buttons: kPrimaryMouseButton);
      for (final d in by) {
        await g.moveTo(from + d);
        await tester.pump();
      }
      await g.up();
      await tester.pumpAndSettle();
    }

    testWidgets('the toggle shows and hides the strip; writing in it lands in the target, which advances; undo removes the line', (tester) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      expect(find.byKey(const ValueKey('zoom-strip')), findsNothing);
      await showStrip(tester);
      expect(find.byKey(const ValueKey('zoom-strip')), findsOneWidget);
      expect(find.byKey(const ValueKey('zoom-target')), findsOneWidget);

      final strip = tester.getRect(find.byKey(const ValueKey('zoom-strip')));
      final page = tester.getRect(find.byKey(const ValueKey('page-0')));
      final scale = page.width / 800;
      final target = tester.getRect(find.byKey(const ValueKey('zoom-target')));
      expect(target.width, closeTo(strip.width / 3, 0.5), reason: 'the strip magnifies three times');
      expect(target.height, closeTo(strip.height / 3, 0.5));
      expect(target.bottom, lessThanOrEqualTo(strip.top), reason: 'the target is in sight above the strip');
      final targetUnits = Rect.fromLTWH((target.left - page.left) / scale, (target.top - page.top) / scale, target.width / scale, target.height / scale);

      await write(tester, strip.topLeft + const Offset(100, 50), [for (var i = 1; i <= 8; i++) Offset(i * 15.0, i.isEven ? 25.0 : -25.0)]);
      var strokes = await saved(tester, 0);
      expect(strokes, hasLength(1));
      final upp = 1 / (3 * scale);
      final first = strokes.single.points.first;
      expect(first.dx, closeTo(targetUnits.left + 100 * upp, 0.6));
      expect(first.dy, closeTo(targetUnits.top + 50 * upp, 0.6));
      final last = strokes.single.points.last;
      expect(last.dx, closeTo(targetUnits.left + 220 * upp, 0.6));
      expect(targetUnits.inflate(1).contains(last), isTrue);
      expect(find.byKey(const ValueKey('zoom-target')), findsOneWidget);
      final stayed = tester.getRect(find.byKey(const ValueKey('zoom-target')));
      expect(stayed.left, closeTo(target.left, 0.5), reason: 'the line ended before the last fifth: the target stays');

      // a line that ends near the right end: the target moves on by half its width
      await write(tester, strip.topLeft + const Offset(1000, 50), [for (var i = 1; i <= 8; i++) Offset(i * 30.0, i.isEven ? 25.0 : -25.0)]);
      final moved = tester.getRect(find.byKey(const ValueKey('zoom-target')));
      expect(moved.left, closeTo(target.left + math.min(target.width / 2, page.right - target.right), 1.0), reason: 'half its width, or what is left of the line');
      strokes = await saved(tester, 0);
      expect(strokes, hasLength(2));

      // undo takes the last one back
      await tester.tap(find.byKey(const ValueKey('undo-any')));
      await tester.pumpAndSettle();
      strokes = await saved(tester, 0);
      expect(strokes, hasLength(1));

      await tester.tap(find.byKey(const ValueKey('zoom-box-close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('zoom-strip')), findsNothing);
      expect(find.byKey(const ValueKey('zoom-target')), findsNothing);
      await finish(tester);
    });

    testWidgets('on a phone the strip fits and the target stays in sight above it', (tester) async {
      tester.view.physicalSize = const Size(1080, 2160);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await open(tester);
      await showStrip(tester);
      final strip = tester.getRect(find.byKey(const ValueKey('zoom-strip')));
      final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
      expect(strip.left, greaterThanOrEqualTo(0));
      expect(strip.right, lessThanOrEqualTo(screen.width));
      expect(strip.bottom, lessThanOrEqualTo(screen.height));
      expect(strip.height, greaterThan(100));
      expect(strip.height, lessThan(screen.height / 3));
      expect(tester.takeException(), isNull);
      var target = tester.getRect(find.byKey(const ValueKey('zoom-target')));
      expect(target.top, greaterThanOrEqualTo(0));
      expect(target.bottom, lessThanOrEqualTo(strip.top));

      // write to the end of the page's lines: new lines go down and the page scrolls to keep the target in sight
      for (var i = 0; i < 12; i++) {
        await tester.tap(find.byKey(const ValueKey('zoom-box-newline')));
        await tester.pumpAndSettle();
        target = tester.getRect(find.byKey(const ValueKey('zoom-target')));
        expect(target.top, greaterThanOrEqualTo(-1), reason: 'line $i');
        expect(target.bottom, lessThanOrEqualTo(strip.top + 1), reason: 'line $i');
      }

      // and a line written there lands in the target
      final page = tester.getRect(find.byKey(const ValueKey('page-0')));
      expect(page.width, greaterThan(0));
      await write(tester, strip.topLeft + const Offset(40, 40), [for (var i = 1; i <= 5; i++) Offset(i * 10.0, i.isEven ? 25.0 : -25.0)]);
      expect(tester.takeException(), isNull);
      await finish(tester);
    });
  });

  group('over a PDF', () {
    // needs PDFium, which only a built app bundles (see pdf_page_loader_test.dart)
    final pdfium = File('build/linux/x64/debug/bundle/lib/libpdfium.so');

    testWidgets('the strip paints the picture of the PDF page, a sharper one once the target is there, and keeps the zoom level', skip: !pdfium.existsSync(), (tester) async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      Pdfrx.pdfiumModulePath = pdfium.absolute.path;
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late NoteRepository repo;
      late String id;
      late Directory dir;
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('zb_');
        final file = await linkedPdf(dir);
        repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
        id = await repo.createNote();
        final note = (await repo.loadNote(id))!;
        note.pdfName = 'l.pdf';
        note.pdfPath = file.path;
        note.pdfPageCount = 2;
        await repo.saveNote(note);
        await repo.settings.set('draw_bar_more', '1');
        await repo.settings.set('note_mode_$id', 'draw');
      });
      addTearDown(() => dir.delete(recursive: true));
      await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo)));
      for (var i = 0; i < 40 && find.byKey(const ValueKey('zoom-box-toggle')).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.ensureVisible(find.byKey(const ValueKey('zoom-box-toggle')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('zoom-box-toggle')));
      await tester.pump(const Duration(milliseconds: 100));
      ZoomStripPainter? under() {
        for (final e in find.byWidgetPredicate((w) => w is CustomPaint && w.painter is ZoomStripPainter).evaluate()) {
          final p = (e.widget as CustomPaint).painter! as ZoomStripPainter;
          if (!p.ink) return p;
        }
        return null;
      }

      // the page's own picture arrives, and then the sharper one of the target's region
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 100));
        if ((under()?.box.backdropImage) != null) break;
      }
      await tester.pump();
      final painter = under()!;
      expect(painter.box.backdropImage, isNotNull, reason: 'a sharp picture of the target was asked for and made');
      expect(painter.box.backdropPage, 0);
      expect(painter.box.backdropPixels, closeTo(3 * (tester.getSize(find.byKey(const ValueKey('page-0'))).width / 800), 0.01));
      // (painted: the page's picture and the sharp one over it)
      await tester.pump(const Duration(milliseconds: 50));
      expect(under()!.picturesDrawn, greaterThanOrEqualTo(1));

      // the zoom level is kept
      await tester.tap(find.byKey(const ValueKey('zoom-box-more')));
      await tester.pump();
      expect(await tester.runAsync(() => repo.settings.get('zoom_box_level')), '4.0');
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump(const Duration(seconds: 11));
    });
  });
}
