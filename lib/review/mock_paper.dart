import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:notation_content/data/note_pdfs.dart';
import '../pdf/note_pdf_document.dart';
import '../pdf/open_pdf.dart';
import '../pdf/pdf_page_loader.dart';
import '../pdf/question_split.dart';
import '../pdf/sheet_read.dart';

/// A note that is a PDF (a past paper, lecture slides), as a practice exam can use it.
class PaperNote {
  final String id, title;
  final int pages;
  const PaperNote(this.id, this.title, this.pages);
}

/// A page of a paper as a picture.
typedef PaperPage = ({Uint8List png, int width, int height});

/// Finds the PDF notes among a course's notes and draws their pages, for a practice exam made of a past paper: each page is a question.
class PaperReader {
  final Database db;

  PaperReader(this.db);

  /// The notes among [noteIds] that have a PDF (not in the trash, not locked), by title.
  Future<List<PaperNote>> pdfNotes(Iterable<String> noteIds) async {
    final ids = noteIds.toList();
    final out = <PaperNote>[];
    // (in chunks: a course may hold more notes than a statement may name)
    for (var i = 0; i < ids.length; i += 200) {
      final chunk = ids.sublist(i, i + 200 > ids.length ? ids.length : i + 200);
      final rows = await db.query('notes',
          columns: ['id', 'title', 'pdf_page_count', 'pdf_files'],
          where: 'id IN (${List.filled(chunk.length, '?').join(',')}) AND pdf_path IS NOT NULL AND deleted_at IS NULL AND lock_mode = 0',
          whereArgs: chunk);
      for (final r in rows) {
        final table = NotePdfs.fromJsonText(r['pdf_files'] as String?);
        final pages = table?.layout.length ?? (r['pdf_page_count'] as int?) ?? 0;
        if (pages > 0) out.add(PaperNote(r['id'] as String, r['title'] as String, pages));
      }
    }
    return out..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
  }

  /// Does [work] with the PDF of the note, opened; null when it has none.
  Future<T?> _open<T>(String noteId, Future<T> Function(NotePdfDocument note) work) async {
    final rows = await db.query('notes', columns: ['pdf_path', 'pdf_files'], where: 'id = ?', whereArgs: [noteId]);
    if (rows.isEmpty || rows.single['pdf_path'] == null) return null;
    final path = rows.single['pdf_path'] as String;
    final table = NotePdfs.fromJsonText(rows.single['pdf_files'] as String?);
    final docs = <PdfDocument>[];
    try {
      for (final p in table == null ? [path] : [for (final f in table.files) f.path]) {
        docs.add(await openPdfFile(p));
      }
      return await work(table == null ? NotePdfDocument.table(docs, [for (var i = 0; i < docs.single.pages.length; i++) PdfPageRef(0, i)]) : NotePdfDocument.table(docs, table.layout));
    } finally {
      for (final d in docs) {
        d.dispose();
      }
    }
  }

  /// The lines of text of each page of the note's PDF.
  Future<List<List<SheetLine>>> lines(String noteId) async => await _open(noteId, (note) async => [for (final page in note.pages) await readSheetLines(page)]) ?? const [];

  /// The questions of the paper: those read from its numbering, or else one for each page.
  static List<SheetCut> questionsOf(List<List<SheetLine>> pages) {
    final split = splitSheet(pages);
    return split.cuts.length >= 2 ? split.cuts : [for (var i = 0; i < pages.length; i++) SheetCut(page: i, y: 0, label: '${i + 1}')];
  }

  /// The questions [wanted] (places in [cuts]) of the note's PDF, each as one picture of its parts of the pages; the page of each is
  /// where it begins. One that cannot be drawn is left out. [pages] is how many pages the questions have (null: all of the note; a
  /// problem sheet's own work pages come after them).
  Future<List<({int index, PaperPage picture})>> questions(String noteId, List<SheetCut> cuts, Iterable<int> wanted, {int? pages, int pixelWidth = 1100}) async =>
      await _open(noteId, (note) async {
        final out = <({int index, PaperPage picture})>[];
        for (final i in wanted) {
          try {
            final picture = await drawAreas(note.pages, problemAreas(cuts, i, math.min(pages ?? note.pages.length, note.pages.length)).take(3).toList(), pixelWidth);
            if (picture != null) out.add((index: i, picture: picture));
          } catch (e) {
            debugPrint('drawing question $i of a paper failed: $e');
          }
        }
        return out;
      }) ??
      const [];

  /// The pages [from] to [to] (zero-based, both included) of the note's PDF as PNG pictures about [pixelWidth] across. A page that
  /// cannot be drawn is left out of the list.
  Future<List<PaperPage>> pages(String noteId, int from, int to, {int pixelWidth = 1100}) async =>
      await _open(noteId, (note) async {
        final out = <PaperPage>[];
        for (var i = from; i <= to && i < note.pages.length; i++) {
          final ui.Image image;
          try {
            image = await renderPageImage(note.pages[i], pixelWidth);
          } catch (e) {
            debugPrint('drawing page $i of a paper failed: $e');
            continue;
          }
          try {
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            if (data != null) out.add((png: data.buffer.asUint8List(), width: image.width, height: image.height));
          } finally {
            image.dispose();
          }
        }
        return out;
      }) ??
      const [];
}

/// The parts [areas] of [pages], [pixelWidth] across a page, one under the other as one picture. A part is cut off after its last
/// words and left out without any (a page without text, a scan, is taken whole). Null: there is nothing to draw.
Future<PaperPage?> drawAreas(List<PdfPage> pages, List<SheetArea> areas, int pixelWidth) async {
  final pieces = <({ui.Image image, ui.Rect from})>[];
  try {
    for (final a in areas) {
      final lines = await readSheetLines(pages[a.page]);
      var bottom = a.top;
      for (final l in lines) {
        if (l.top >= a.top && l.bottom <= a.bottom && l.left >= a.left - 0.02 && l.left < a.right) bottom = math.max(bottom, l.bottom + 0.012);
      }
      if (bottom <= a.top) {
        // (no words here on a page that has some: nothing of the question)
        if (lines.isNotEmpty) continue;
        bottom = a.bottom;
      }
      final image = await renderPageImage(pages[a.page], pixelWidth);
      pieces.add((image: image, from: ui.Rect.fromLTRB(a.left * image.width, a.top * image.height, a.right * image.width, math.min(bottom, a.bottom) * image.height)));
    }
    if (pieces.isEmpty) return null;
    final width = pieces.fold(0.0, (most, x) => math.max(most, x.from.width)).round();
    final height = pieces.fold(0.0, (sum, x) => sum + x.from.height).round();
    if (width <= 0 || height <= 0) return null;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    var y = 0.0;
    for (final x in pieces) {
      canvas.drawImageRect(x.image, x.from, ui.Rect.fromLTWH(0, y, x.from.width, x.from.height), ui.Paint()..filterQuality = ui.FilterQuality.medium);
      y += x.from.height;
    }
    final picture = recorder.endRecording();
    final out = await picture.toImage(width, height);
    picture.dispose();
    try {
      final data = await out.toByteData(format: ui.ImageByteFormat.png);
      return data == null ? null : (png: data.buffer.asUint8List(), width: width, height: height);
    } finally {
      out.dispose();
    }
  } finally {
    for (final x in pieces) {
      x.image.dispose();
    }
  }
}
