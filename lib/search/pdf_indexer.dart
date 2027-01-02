import '../pdf/open_pdf.dart';
import 'dart:io';

import 'package:pdfrx/pdfrx.dart';

import 'package:notation_content/data/note_pdfs.dart';
import '../data/note_repository.dart';

/// Reads the text of the PDFs that are in the notes, so that the search can look in them. Reads one PDF after the other, each
/// whole or not at all, and stops when [stop] says so.
class PdfIndexer {
  final NoteRepository repository;
  PdfIndexer(this.repository);

  bool _running = false;

  /// How many PDFs are left to read.
  Future<int> pending() async => (await repository.text.pdfsToRead()).length;

  /// Reads what is not read yet; [progress] is told (done, all) after each PDF.
  Future<void> run({bool Function()? stop, void Function(int done, int all)? progress}) async {
    if (_running) return;
    _running = true;
    try {
      final todo = await repository.text.pdfsToRead();
      var done = 0;
      progress?.call(0, todo.length);
      for (final pdf in todo) {
        if (stop?.call() ?? false) return;
        await _read(pdf.id, pdf.path, stop, table: pdf.table);
        progress?.call(++done, todo.length);
      }
    } finally {
      _running = false;
    }
  }

  Future<void> _read(String id, String path, bool Function()? stop, {NotePdfs? table}) async {
    final pages = await readPdfPageTexts(path, table, stop: stop);
    if (pages == null) return;
    try {
      await repository.text.savePdfText(id, pages);
    } catch (_) {
      // the next search tries again
    }
  }
}

/// The text of each page of a note's PDF: its one file at [path], or with [table] the file and page its table says for each page of
/// the note (a blank page has none). Null when a file is not there or cannot be read, or when [stop] says so (what is read of a note
/// is read whole or not at all).
Future<List<String>?> readPdfPageTexts(String path, NotePdfs? table, {bool Function()? stop}) async {
  final docs = <int, PdfDocument>{};
  Future<PdfDocument?> open(int file, String at) async {
    if (!await File(at).exists()) return null;
    return docs[file] ??= await openPdfFile(at);
  }

  try {
    final texts = <String>[];
    if (table == null) {
      final doc = await open(0, path);
      if (doc == null) return null;
      for (final page in doc.pages) {
        if (stop?.call() ?? false) return null;
        texts.add((await page.loadText())?.fullText ?? '');
      }
    } else {
      for (final ref in table.layout) {
        if (stop?.call() ?? false) return null;
        if (ref.isBlank) {
          texts.add('');
          continue;
        }
        final doc = docs[ref.file] ?? await open(ref.file, table.files[ref.file].path);
        if (doc == null) return null;
        texts.add((await doc.pages[ref.page].loadText())?.fullText ?? '');
      }
    }
    return texts;
  } catch (_) {
    // a PDF that cannot be read is left out
    return null;
  } finally {
    for (final d in docs.values) {
      await d.dispose();
    }
  }
}
