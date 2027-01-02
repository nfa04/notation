import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'package:notes/pdf/note_pdf_document.dart';
import 'package:notes/pdf/pdf_links.dart';
import 'package:notes/pdf/pdf_page_loader.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdf_overlay/pdf_overlay.dart';
import 'package:pdfrx/pdfrx.dart';

import 'pdf_links_fixture.dart';
import 'support/temp_dir.dart';

Future<List<PdfPageLinks>> readLinks(String path) async {
  final d = await PdfDocument.openFile(path);
  try {
    return [for (final p in d.pages) await loadPdfLinks(p)];
  } finally {
    d.dispose();
  }
}

void main() {
  test('a link is found by the point on it, the one drawn last first', () {
    const under = PdfLinkSpot(rects: [Rect.fromLTWH(0, 0, 100, 100)], page: 3);
    const over = PdfLinkSpot(rects: [Rect.fromLTWH(10, 10, 20, 20), Rect.fromLTWH(10, 40, 20, 20)], page: 1);
    const links = PdfPageLinks(pageWidth: 200, pageHeight: 200, links: [under, over]);
    expect(links.at(const Offset(15, 15)), same(over));
    expect(links.at(const Offset(15, 45)), same(over), reason: 'a link over two lines has two places');
    expect(links.at(const Offset(15, 35)), same(under));
    expect(links.at(const Offset(150, 150)), isNull);
  });

  test('only the web and mail are opened by a tap, not files or apps', () {
    PdfLinkSpot to(String u) => PdfLinkSpot(rects: const [Rect.fromLTWH(0, 0, 1, 1)], url: Uri.parse(u));
    expect(to('https://example.org').opens, isTrue);
    expect(to('HTTP://example.org').opens, isTrue);
    expect(to('mailto:a@b.c').opens, isTrue);
    expect(to('file:///etc/passwd').opens, isFalse);
    expect(to('javascript:alert(1)').opens, isFalse);
    expect(to('smb://host/share').opens, isFalse);
    expect(const PdfLinkSpot(rects: [Rect.fromLTWH(0, 0, 1, 1)], page: 0).opens, isTrue);
  });

  // needs PDFium, which only a built app bundles (see pdf_arrange_test.dart)
  final pdfium = File('build/native_assets/linux/libpdfium.so');
  final skip = !pdfium.existsSync();

  group('with PDFium', () {
    late Directory dir;
    setUp(() async {
      Pdfrx.pdfiumModulePath = pdfium.absolute.path;
      dir = await Directory.systemTemp.createTemp('links_');
    });
    tearDown(() => deleteTree(dir));

    void expectLinks(PdfPageLinks page) {
      expect(page.links, hasLength(2));
      final web = page.links.firstWhere((l) => l.url != null);
      final jump = page.links.firstWhere((l) => l.page != null);
      expect(web.url.toString(), 'https://example.org/a');
      expect(jump.page, 1, reason: 'page two, counted from zero');
      // in points from the top left of the page: the web link is the upper one, both are inside the page
      expect(web.rects.single.top, lessThan(jump.rects.single.top));
      for (final r in [web.rects.single, jump.rects.single]) {
        expect(r.width, greaterThan(20));
        expect(r.top, greaterThanOrEqualTo(0));
        expect(r.bottom, lessThan(page.pageHeight));
        expect(r.right, lessThan(page.pageWidth));
      }
      expect(page.at(web.rects.single.center), same(web));
    }

    test('the links of a page: a web address and a page', skip: skip, () async {
      final f = await linkedPdf(dir);
      final pages = await readLinks(f.path);
      expectLinks(pages[0]);
      expect(pages[1].isEmpty, isTrue);
      expect(pages[0].pageWidth, closeTo(595, 1));
    });

    test('a page of a table of PDFs is found by the file and page a link names', skip: skip, () async {
      final a = await linkedPdf(dir, 'a.pdf');
      final b = await linkedPdf(dir, 'b.pdf');
      final docs = [await PdfDocument.openFile(a.path), await PdfDocument.openFile(b.path)];
      addTearDown(() {
        for (final d in docs) {
          d.dispose();
        }
      });
      // b2, a1, blank, b1, a2
      final shown = NotePdfDocument.table(docs, const [PdfPageRef(1, 1), PdfPageRef(0, 0), PdfPageRef.blank(), PdfPageRef(1, 0), PdfPageRef(0, 1)]);
      expect(shown.shownPageOf(1, 1), 4, reason: 'page two of a is the fifth page shown');
      expect(shown.shownPageOf(3, 1), 0, reason: 'page two of b is the first page shown');
      expect(shown.shownPageOf(2, 0), isNull, reason: 'a blank page leads nowhere');
      expect(shown.shownPageOf(1, 5), isNull);
      final cut = NotePdfDocument.table(docs, const [PdfPageRef(0, 0)]);
      expect(cut.shownPageOf(0, 1), isNull, reason: 'taken out of the note');
      final single = NotePdfDocument.single(docs[0]);
      expect(single.shownPageOf(0, 1), 1);
      expect(single.shownPageOf(0, 2), isNull);
    });

    test('the exported PDF still has the links: the handwriting is merged onto the original', skip: skip, () async {
      final f = await linkedPdf(dir);
      final overlay = pw.Document();
      overlay.addPage(pw.Page(build: (_) => pw.Center(child: pw.Text('ink'))));
      final merged = mergeOverlay(f.readAsBytesSync(), await overlay.save(), targetPages: [0]);
      final out = File('${dir.path}/merged.pdf')..writeAsBytesSync(merged);
      final pages = await readLinks(out.path);
      expectLinks(pages[0]);
    });

    test('links that were lost are written again: to a web address, and to a page', skip: skip, () async {
      final doc = pw.Document();
      for (var i = 0; i < 3; i++) {
        doc.addPage(pw.Page(build: (_) => pw.Text('page $i')));
      }
      final plain = File('${dir.path}/plain.pdf')..writeAsBytesSync(await doc.save());
      final merged = mergeOverlay(plain.readAsBytesSync(), null, links: const [
        PdfLinkAnnotation(page: 0, rects: [[50, 100, 150, 120], [50, 130, 90, 150]], uri: 'https://example.org/x?a=b'),
        PdfLinkAnnotation(page: 1, rects: [[10, 10, 60, 30]], destPage: 2),
      ]);
      expect(merged.sublist(0, plain.lengthSync()), orderedEquals(plain.readAsBytesSync()), reason: 'an incremental update: the file is as it was');
      final out = File('${dir.path}/linked.pdf')..writeAsBytesSync(merged);
      final pages = await readLinks(out.path);
      final web = pages[0].links.single;
      expect(web.url.toString(), 'https://example.org/x?a=b');
      expect(web.rects.first.left, closeTo(50, 0.6));
      expect(web.rects.first.top, closeTo(100, 0.6), reason: 'from the top left, as everything else here');
      expect(pages[1].links.single.page, 2);
      expect(pages[2].isEmpty, isTrue);
      expect(() => mergeOverlay(plain.readAsBytesSync(), null, links: const [PdfLinkAnnotation(page: 9, rects: [[0, 0, 1, 1]], uri: 'https://a.b')]), throwsRangeError);
    });

    test('what a copy of pages from other files lost is found by comparing', () {
      const web = PdfLinkSpot(rects: [Rect.fromLTWH(10, 10, 100, 20)], page: 3);
      final other = PdfLinkSpot(rects: const [Rect.fromLTWH(10.4, 10.4, 100, 20)], page: 3);
      final elsewhere = PdfLinkSpot(rects: const [Rect.fromLTWH(10, 10, 100, 20)], page: 2);
      expect(sameLink(web, other), isTrue);
      expect(sameLink(web, elsewhere), isFalse, reason: 'another page is another link');
      expect(linksMissing([web], [elsewhere]), [web]);
      expect(linksMissing([web], [other, elsewhere]), isEmpty);
    });
  });
}
