import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_overlay/pdf_overlay.dart';
import 'package:pdfrx/pdfrx.dart';

import 'pdf_forms_fixture.dart';
import 'support/temp_dir.dart';

void main() {
  test('the fields of a PDF are read with where they are, and written back with values, filled in or flattened', () async {
    final dir = await Directory.systemTemp.createTemp('forms_overlay_');
    addTearDown(() => deleteTree(dir));
    final bytes = Uint8List.fromList(await (await formPdf(dir)).readAsBytes());

    final fields = readFormFields(bytes);
    expect(fields.map((f) => f.name), ['name', 'agree', 'country', 'city']);
    expect(fields.map((f) => f.kind), [PdfFormKind.text, PdfFormKind.checkbox, PdfFormKind.choice, PdfFormKind.text]);
    expect(fields.map((f) => f.widgets.single.page), [0, 0, 0, 1]);
    final name = fields.first.widgets.single.rect;
    expect(name[2] - name[0], closeTo(200, 0.5));
    expect(name[3] - name[1], closeTo(24, 0.5));
    expect(fields[2].options.map((o) => o.value), ['France', 'Germany', 'Italy']);
    expect(fields[2].combo, isTrue);
    expect(fields[1].widgets.single.onValue, 'Yes');

    final filled = mergeOverlay(bytes, null, formValues: {
      'name': ['Ada Lovelace'],
      'agree': ['Yes'],
      'country': ['Germany'],
      'city': ['Zürich'],
    });
    expect(filled.sublist(0, bytes.length), orderedEquals(bytes));
    final back = readFormFields(filled);
    expect(back.map((f) => f.value), [
      ['Ada Lovelace'],
      ['Yes'],
      ['Germany'],
      ['Zürich'],
    ]);

    final flat = mergeOverlay(bytes, null, formValues: {
      'name': ['Ada Lovelace'],
      'agree': ['Yes'],
      'country': ['Germany'],
    }, flattenForms: true);
    expect(readFormFields(flat), isEmpty);
  });

  test('pdfrx shows what was written', () async {
    final pdfium = File('build/native_assets/linux/libpdfium.so');
    if (!pdfium.existsSync()) return;
    Pdfrx.pdfiumModulePath = pdfium.absolute.path;
    final dir = await Directory.systemTemp.createTemp('forms_overlay_');
    addTearDown(() => deleteTree(dir));
    final bytes = Uint8List.fromList(await (await formPdf(dir)).readAsBytes());
    final flat = mergeOverlay(bytes, null, formValues: {
      'name': ['Ada Lovelace'],
      'country': ['Germany'],
    }, flattenForms: true);
    final doc = await PdfDocument.openData(flat);
    try {
      final text = (await doc.pages[0].loadText())!.fullText;
      expect(text, contains('Ada Lovelace'));
      expect(text, contains('Germany'));
      expect(await doc.pages[0].loadLinks(), isEmpty);
    } finally {
      doc.dispose();
    }
  });
}
