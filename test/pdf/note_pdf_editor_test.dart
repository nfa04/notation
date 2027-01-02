import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'package:notes/pdf/note_pdf_editor.dart';
import 'package:notes/pdf/pdf_content_editor.dart';

class _FakePdfContentEditor implements PdfContentEditor {
  bool failEdit = false;

  @override
  Future<Size> pageSize(int pageIndex) async => const Size(100, 100);

  @override
  Future<List<PdfEditObject>> objects(int pageIndex) async => const [];

  @override
  Future<PdfFontInfo> fontInfo(int pageIndex, PdfEditObject line) async => const PdfFontInfo(name: 'Helvetica');

  @override
  Future<void> setText(int pageIndex, PdfEditObject line, String text, {String? family, double sizeFactor = 1, bool uniform = false}) async {
    if (failEdit) throw StateError('edit failed');
  }

  @override
  Future<void> removeObject(int pageIndex, PdfEditObject object) async {
    if (failEdit) throw StateError('remove failed');
  }

  @override
  Future<void> moveObject(int pageIndex, PdfEditObject object, Offset delta) async {
    if (failEdit) throw StateError('move failed');
  }

  @override
  Future<void> resizeObject(int pageIndex, PdfEditObject object, Rect to) async {
    if (failEdit) throw StateError('resize failed');
  }

  @override
  Future<void> rotateObject(int pageIndex, PdfEditObject object, double degrees) async {
    if (failEdit) throw StateError('rotate failed');
  }

  @override
  Future<void> formatText(int pageIndex, PdfEditObject line, {int? color, bool? bold, bool? italic, bool? underline, bool? strikethrough}) async {
    if (failEdit) throw StateError('format failed');
  }

  @override
  Future<void> arrange(List<int?> order, Size blank) async {}

  @override
  Future<int> insertPdf(Uint8List bytes, int at) async => 0;

  @override
  Future<Uint8List> save() async => Uint8List(0);

  @override
  Future<void> close() async {}
}

void main() {
  final table = NotePdfs(
    [NotePdf(name: 'a.pdf', path: '/x/a.pdf', sha256: 'a', pages: 2)],
    [const PdfPageRef(0, 0), const PdfPageRef(0, 1)],
  );

  test('failed _open evicts the file so a later call retries opening it', () async {
    var attempts = 0;
    final fake = _FakePdfContentEditor();
    final editor = NotePdfEditor.table(table, (f) async {
      attempts++;
      if (attempts == 1) throw StateError('transient open error');
      return fake;
    });

    await expectLater(editor.objects(0), throwsStateError);
    expect(attempts, 1);

    expect(await editor.objects(0), isEmpty);
    expect(attempts, 2);
  });

  test('failed edit does not mark file as touched; successful edit does', () async {
    final fake = _FakePdfContentEditor()..failEdit = true;
    final editor = NotePdfEditor.table(table, (f) async => fake);
    final obj = PdfEditObject(index: 0, kind: PdfObjectKind.text, rect: const Rect.fromLTWH(0, 0, 10, 10), text: 'hi');

    await expectLater(editor.setText(0, obj, 'bye'), throwsStateError);
    expect(editor.touched, isEmpty);

    fake.failEdit = false;
    await editor.setText(0, obj, 'bye');
    expect(editor.touched, {0});
  });
}
