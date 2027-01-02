import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/automations/automation_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/models/pdf_models.dart';
import 'package:notes/painters/canvas_painters.dart';
import 'package:notes/pdf/pdf_links.dart';
import 'package:notes/pdf/pdf_page_loader.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/pdf_link_layer.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'pdf_links_fixture.dart';
import 'support/temp_dir.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  // needs PDFium, which only a built app bundles (see pdf_page_loader_test.dart)
  final pdfium = File('build/linux/x64/debug/bundle/lib/libpdfium.so');
  final skip = !pdfium.existsSync();

  late NoteRepository repo;
  late String id;
  late Directory dir;
  late List<Uri> opened;
  late PdfLinkSpot web;
  late PdfLinkSpot jump;

  Future<void> open(WidgetTester tester, {bool draw = false, Future<void> Function(NoteRepository repo, String id)? also}) async {
    Pdfrx.pdfiumModulePath = pdfium.absolute.path;
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    opened = [];
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('lk_');
      final file = await linkedPdf(dir);
      final d = await PdfDocument.openFile(file.path);
      final links = (await loadPdfLinks(d.pages.first)).links;
      d.dispose();
      web = links.firstWhere((l) => l.url != null);
      jump = links.firstWhere((l) => l.page != null);
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
      final note = (await repo.loadNote(id))!;
      note.pdfName = 'l.pdf';
      note.pdfPath = file.path;
      note.pdfPageCount = 2;
      await repo.saveNote(note);
      if (draw) await repo.settings.set('note_mode_$id', 'draw');
      await also?.call(repo, id);
    });
    addTearDown(() => deleteTree(dir));
    await tester.pumpWidget(MaterialApp(
      home: FixedPageNoteEditor(
        key: ValueKey(id),
        noteId: id,
        repository: repo,
        openUrl: (u) async {
          opened.add(u);
          return true;
        },
      ),
    ));
  }

  /// Waits until the page is drawn and (in Select) its links are read: the layer takes the mouse only when it has links.
  Future<void> linksRead(WidgetTester tester) async {
    final layer = find.descendant(of: find.byType(PdfLinkLayer), matching: find.byType(MouseRegion));
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byKey(const ValueKey('page-0')).evaluate().isNotEmpty && (layer.evaluate().isNotEmpty || (draw(tester) && i > 15))) return;
    }
  }

  Offset onPage(WidgetTester tester, PdfLinkSpot link) {
    final page = tester.getRect(find.byKey(const ValueKey('page-0')));
    final scale = page.width / 595.28;
    return page.topLeft + link.rects.first.center * scale;
  }

  List<DrawingStroke> strokes(WidgetTester tester) {
    final paint = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is InkLayerPainter);
    return [for (final p in paint.evaluate()) ...((p.widget as CustomPaint).painter as InkLayerPainter).strokes];
  }

  testWidgets('a tap on a link opens its address, a tap on a link to a page goes to that page', skip: skip, (tester) async {
    await open(tester);
    await linksRead(tester);
    expect(find.byKey(const ValueKey('page-1')), findsNothing, reason: 'the second page is below the first, not shown yet');

    await tester.tapAt(onPage(tester, web));
    await tester.pump(const Duration(milliseconds: 100));
    expect(opened.map((u) => u.toString()), ['https://example.org/a']);

    await tester.tapAt(onPage(tester, jump));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 500));
    expect(opened, hasLength(1), reason: 'the link to a page opens no address');
    expect(find.byKey(const ValueKey('page-1')), findsOneWidget);
    expect(tester.getTopLeft(find.byKey(const ValueKey('page-1'))).dy, lessThan(150), reason: 'the page it leads to is at the top now');

    // a tap beside the link, and a drag over it (which selects text), do nothing
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('beside a link, and in a drag over it, nothing opens', skip: skip, (tester) async {
    await open(tester);
    await linksRead(tester);
    final at = onPage(tester, web);
    await tester.tapAt(at + const Offset(0, 300));
    final drag = await tester.startGesture(at - const Offset(20, 0), kind: PointerDeviceKind.mouse, buttons: kPrimaryMouseButton);
    await drag.moveTo(at + const Offset(40, 0));
    await drag.up();
    await tester.pump(const Duration(milliseconds: 100));
    expect(opened, isEmpty);
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('the mouse over a link shows its box and the pointer of a link', skip: skip, (tester) async {
    await open(tester);
    await linksRead(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: onPage(tester, web) + const Offset(0, 300));
    await tester.pump();
    expect(find.byKey(const ValueKey('pdf-link-hover')), findsNothing);
    await mouse.moveTo(onPage(tester, web));
    await tester.pump();
    expect(find.byKey(const ValueKey('pdf-link-hover')), findsOneWidget);
    expect(RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1), SystemMouseCursors.click);
    await mouse.moveTo(onPage(tester, web) + const Offset(0, 300));
    await tester.pump();
    expect(find.byKey(const ValueKey('pdf-link-hover')), findsNothing);
    expect(opened, isEmpty, reason: 'hovering opens nothing');
  });

  testWidgets('with the pen, writing over a link writes: it opens nothing, a tap with it neither', skip: skip, (tester) async {
    await open(tester, draw: true);
    await linksRead(tester);
    final at = onPage(tester, web);
    // a line across the link
    final pen = await tester.createGesture(kind: PointerDeviceKind.stylus);
    await pen.down(at - const Offset(40, 0));
    for (var i = 1; i <= 8; i++) {
      await pen.moveTo(at - const Offset(40, 0) + Offset(10.0 * i, 2.0 * i));
    }
    await pen.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(strokes(tester), hasLength(1), reason: 'the pen wrote');
    expect(opened, isEmpty);
    // a quick touch of the pen on the link
    final tap = await tester.createGesture(kind: PointerDeviceKind.stylus);
    await tap.down(at);
    await tap.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(opened, isEmpty);
    // and no link layer at all in this mode
    expect(find.byType(PdfLinkLayer), findsNothing);
  });

  testWidgets('exported, the links of the PDF are still in it (the handwriting is merged onto the file)', skip: skip, timeout: const Timeout(Duration(minutes: 3)), (tester) async {
    await open(tester, also: (repo, id) async {
      final note = (await repo.loadNote(id))!;
      note.highlights[0] = [PdfHighlight(rect: const Rect.fromLTRB(60, 60, 260, 90), color: Colors.blueAccent.withValues(alpha: 0.3), commentBox: 'c1')];
      note.textBoxes[0] = [TextBoxWidgetModel(id: 'c1', position: const Offset(300, 60), initialText: 'Comment: look')];
      await repo.saveNote(note);
    });
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
    await tester.pump();
    final out = '${dir.path}/out.pdf';
    final links = await exportAndRead(tester, out);
    expect(links[0].links.map((l) => (l.url?.toString(), l.page)).toSet(), {('https://example.org/a', null), (null, 1)});
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('exported from a note with several PDFs, the links are there too, going to the pages the note shows', skip: skip, timeout: const Timeout(Duration(minutes: 3)), (tester) async {
    await open(tester, also: (repo, id) async {
      final b = await linkedPdf(dir, 'b.pdf');
      NotePdf entry(String name, String path) => NotePdf(name: name, path: path, sha256: sha256.convert(File(path).readAsBytesSync()).toString(), pages: 2);
      final a = entry('l.pdf', '${dir.path}/l.pdf');
      final table = NotePdfs([a, entry('b.pdf', b.path)], const [PdfPageRef(1, 0), PdfPageRef(0, 0), PdfPageRef(0, 1), PdfPageRef(1, 1)]);
      final note = (await repo.loadNote(id))!;
      note.pdfSha256 = a.sha256;
      note.pdfPageCount = 4;
      note.pdfs = table;
      await repo.saveNote(note);
    });
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 800)));
    await tester.pump();
    final pages = await exportAndRead(tester, '${dir.path}/out.pdf');
    expect(pages, hasLength(4));
    // (b's first page: its address once, and its link to its second page, which is the fourth page now)
    expect(pages[0].links.where((l) => l.url != null), hasLength(1));
    expect(pages[0].links.map((l) => l.page), contains(3));
    // (a's first page: its second page is the third now)
    expect(pages[1].links.where((l) => l.url != null), hasLength(1));
    expect(pages[1].links.map((l) => l.page), contains(2));
    await tester.pump(const Duration(milliseconds: 300));
  });
}

bool draw(WidgetTester tester) => find.byKey(const ValueKey('brush-picker')).evaluate().isNotEmpty;

/// Exports the open note to [out] and reads the links of each page of the file.
Future<List<PdfPageLinks>> exportAndRead(WidgetTester tester, String out) async {
  final handle = tester.state(find.byType(FixedPageNoteEditor)) as NoteEditorHandle;
  String? problem = 'pending';
  var done = false;
  handle.exportPdfTo(out).then((r) {
    problem = r;
    done = true;
  });
  for (var i = 0; i < 150 && !done; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(problem, isNull);
  return (await tester.runAsync(() async {
    final d = await PdfDocument.openFile(out);
    try {
      return [for (final p in d.pages) await loadPdfLinks(p)];
    } finally {
      d.dispose();
    }
  }))!;
}
