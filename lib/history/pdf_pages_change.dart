import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:notation_content/history/pdf_page_merge.dart';
import 'package:pdfrx/pdfrx.dart';

import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_pdfs.dart';

/// One PDF a note is given by a change from history.
typedef PdfBytes = ({String name, String sha256, int pages, Uint8List bytes});

/// The PDFs a change from history gives the note, and which of their pages it then has.
class PdfPagesChange {
  final List<PdfBytes> files;
  final List<PdfPageRef> layout;

  const PdfPagesChange(this.files, this.layout);

  /// Whether this is one file with all its pages in their order, which a note keeps without a table of pages.
  bool get isSingle =>
      files.length == 1 && layout.length == files.single.pages && [for (var i = 0; i < layout.length; i++) layout[i] == PdfPageRef(0, i)].every((same) => same);
}

/// Whether a note has PDF pages.
bool hasPdf(NoteData note) => note.pdfName != null;

/// The checksums of the PDFs of [note], in their order.
List<String> pdfSums(NoteData note) => note.pdfs != null ? [for (final f in note.pdfs!.files) f.sha256] : [?note.pdfSha256];

/// The names of those files.
List<String> pdfNames(NoteData note) => note.pdfs != null ? [for (final f in note.pdfs!.files) f.name] : [note.pdfName ?? 'document.pdf'];

/// The pages of [note] as [mergePages] wants them; [prints] has what is on the pages of each file, by its checksum. Null where that
/// is not all there.
PageState? pageStateOf(NoteData note, Map<String, List<PagePrint>> prints, Map<int, Map<String, String>> things) {
  final files = pdfSums(note);
  if (files.isEmpty || files.any((sum) => !prints.containsKey(sum))) return null;
  final layout = note.pdfs?.layout ?? [for (var i = 0; i < prints[files.first]!.length; i++) PdfPageRef(0, i)];
  final pages = <PagePrint>[];
  for (final ref in layout) {
    if (ref.isBlank) {
      pages.add(PagePrint.blank);
      continue;
    }
    if (ref.file >= files.length || ref.page >= prints[files[ref.file]]!.length) return null;
    pages.add(prints[files[ref.file]]![ref.page]);
  }
  return PageState(files: files, layout: layout, prints: pages, things: things);
}

/// What is on every page of the PDF in [bytes] (whose checksum is [sum]): the same for a page wherever it is moved or copied to.
Future<List<PagePrint>> pdfPagePrints(Uint8List bytes, String sum) async {
  // (the name tells the engine's own cache of documents apart)
  final doc = await PdfDocument.openData(bytes, sourceName: 'history-$sum.pdf');
  try {
    final out = <PagePrint>[];
    for (var i = 0; i < doc.pages.length; i++) {
      final page = await doc.pages[i].ensureLoaded();
      final size = '${page.width.round()}x${page.height.round()}';
      final text = (await page.loadText())?.fullText ?? '';
      // (the look too: a scanned page, or a changed drawing, has no words to tell by)
      const width = 240.0;
      final image = await page.render(fullWidth: width, fullHeight: width * page.height / page.width, backgroundColor: 0xFFFFFFFF);
      if (image == null) throw StateError('a page of a PDF could not be read');
      final Digest hash;
      try {
        hash = sha256.convert([...utf8.encode('$size\n$text\n'), ...image.pixels]);
      } finally {
        image.dispose();
      }
      out.add(PagePrint('$hash', size: size, words: {for (final w in text.split(RegExp(r'\s+'))) if (w.isNotEmpty) w}));
    }
    return out;
  } finally {
    await doc.dispose();
  }
}
