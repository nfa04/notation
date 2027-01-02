import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:path/path.dart' as p;

import 'package:notation_content/data/file_digest.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'package:notation_content/pdf/page_arrangement.dart';
import 'pdf_content_editor.dart';

export 'package:notation_content/pdf/page_arrangement.dart';

/// One PDF with the pages of a note that has several PDFs, in the order the note shows them (a blank page of the note is a new blank page
/// as big as the first). The files of [table] are not changed. A file that cannot be read stops it, and the error names the file.
Future<Uint8List> combinePdfFiles(NotePdfs table) async {
  final editor = await PdfContentEditor.open(await File(table.files.first.path).readAsBytes());
  try {
    final offsets = <int>[0];
    var next = table.files.first.pages;
    for (final file in table.files.skip(1)) {
      offsets.add(next);
      try {
        next += await editor.insertPdf(await File(file.path).readAsBytes(), next);
      } on PdfEditException catch (e) {
        throw PdfEditException('${file.name}: ${e.message}');
      }
    }
    final order = <int?>[for (final r in table.layout) r.isBlank ? null : offsets[r.file] + r.page];
    final first = order.firstWhere((i) => i != null, orElse: () => 0)!;
    await editor.arrange(order, await editor.pageSize(first));
    return await editor.save();
  } finally {
    await editor.close().catchError((Object _) {});
  }
}

/// Writes a copy of the PDF at [path] with its pages as [order] says (see [PageArrangement]), next to it as [fileName]; the new blank
/// pages are as big as [blank], or as page [blankLike] when that is null. Gives the file, what it holds, and the size the new pages got.
Future<({String path, String sha256, int pages, Size blank})> arrangePdfFile(
  String path,
  List<int?> order, {
  required String fileName,
  int blankLike = 0,
  Size? blank,
}) async {
  final editor = await PdfContentEditor.open(await File(path).readAsBytes());
  try {
    final size = blank ?? await editor.pageSize(blankLike);
    await editor.arrange(order, size);
    final bytes = await editor.save();
    final out = p.join(p.dirname(path), fileName);
    await File(out).writeAsBytes(bytes, flush: true);
    return (path: out, sha256: await sha256OfFile(out), pages: order.length, blank: size);
  } finally {
    await editor.close().catchError((Object _) {});
  }
}
