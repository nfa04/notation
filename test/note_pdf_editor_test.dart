import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'package:notes/pdf/note_pdf_editor.dart';

NotePdf _file(String n, int pages) => NotePdf(name: '$n.pdf', path: '/x/$n.pdf', sha256: n, pages: pages);

void main() {
  // A note with several PDFs edits the PDF text of each page in the file the page table says (document mode and translate are not off in
  // it). These checks need no PDFium: the table decides where a page is, and a blank page has nothing to edit and opens nothing.
  final table = NotePdfs([_file('a', 2), _file('b', 3)], [const PdfPageRef(1, 2), const PdfPageRef.blank(), const PdfPageRef(0, 1), const PdfPageRef(1, 0)]);

  test('a page of the note is found in the file and page the table says', () {
    final editor = NotePdfEditor.table(table, (f) async => throw StateError('no file should be opened to look a page up'));
    expect(editor.where(0), (1, 2));
    expect(editor.where(2), (0, 1));
    expect(editor.where(3), (1, 0));
    expect(editor.fileOf(3), 1);
    expect(editor.where(1), isNull, reason: 'a blank page has no file');
    expect(editor.where(4), isNull);
    expect(editor.where(-1), isNull);
  });

  test('a blank page is read as empty and edited as nothing, without opening any file', () async {
    final opened = <int>[];
    final editor = NotePdfEditor.table(table, (f) async {
      opened.add(f);
      throw StateError('opened $f');
    });
    expect(await editor.objects(1), isEmpty);
    expect(await editor.pageSize(1), Size.zero);
    expect(opened, isEmpty);
    expect(editor.touched, isEmpty);
  });

  test('the first page asked for opens only its own file, and a failed open is evicted so it is retried', () async {
    final opened = <int>[];
    final editor = NotePdfEditor.table(table, (f) async {
      opened.add(f);
      throw StateError('stop');
    });
    for (var i = 0; i < 2; i++) {
      await expectLater(editor.objects(2), throwsStateError);
    }
    expect(opened, [0, 0], reason: 'file 0 only, and the failed open is evicted so a later call retries it');
  });
}
