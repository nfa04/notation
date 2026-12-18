import 'dart:typed_data';
import 'dart:ui' show Size;

import '../pdf/pdf_content_editor.dart';

/// The PDF [pdf] with only the pages [pages] (counted from 0, in this order) left in it.
Future<Uint8List> keepPdfPages(Uint8List pdf, List<int> pages) async {
  final editor = await PdfContentEditor.open(pdf);
  try {
    await editor.arrange(pages, const Size(612, 792));
    return await editor.save();
  } finally {
    await editor.close().catchError((Object _) {});
  }
}
