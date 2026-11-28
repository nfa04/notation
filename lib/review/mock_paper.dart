import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../data/note_pdfs.dart';
import '../pdf/note_pdf_document.dart';
import '../pdf/open_pdf.dart';
import '../pdf/pdf_page_loader.dart';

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

  /// The pages [from] to [to] (zero-based, both included) of the note's PDF as PNG pictures about [pixelWidth] across. A page that
  /// cannot be drawn is left out of the list.
  Future<List<PaperPage>> pages(String noteId, int from, int to, {int pixelWidth = 1100}) async {
    final rows = await db.query('notes', columns: ['pdf_path', 'pdf_files'], where: 'id = ?', whereArgs: [noteId]);
    if (rows.isEmpty || rows.single['pdf_path'] == null) return const [];
    final path = rows.single['pdf_path'] as String;
    final table = NotePdfs.fromJsonText(rows.single['pdf_files'] as String?);
    final docs = <PdfDocument>[];
    final out = <PaperPage>[];
    try {
      for (final p in table == null ? [path] : [for (final f in table.files) f.path]) {
        docs.add(await openPdfFile(p));
      }
      final note = table == null ? NotePdfDocument.table(docs, [for (var i = 0; i < docs.single.pages.length; i++) PdfPageRef(0, i)]) : NotePdfDocument.table(docs, table.layout);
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
    } finally {
      for (final d in docs) {
        d.dispose();
      }
    }
  }
}
