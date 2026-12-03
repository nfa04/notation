import 'dart:convert';
import 'dart:typed_data';

import 'package:pdf_overlay/pdf_overlay.dart';
import 'package:pdf_overlay/src/objects.dart';
import 'package:pdf_overlay/src/reader.dart';
import 'package:test/test.dart';

/// A PDF made by hand (classic cross-reference table), page one upright with a multi-line text field "t", a radio group "r" (two
/// buttons, "a" and "b") and a checkbox "c" that has no appearances; page two turned a quarter with a text field "u" and a drop-down
/// "list" (a list box with two chosen); every field is a direct child of the AcroForm except the radio buttons.
Uint8List handMade() {
  final objs = <int, String>{
    1: '<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R 6 0 R 9 0 R 10 0 R 11 0 R] /DA (/Helv 0 Tf 0 g) >> >>',
    2: '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
    3: '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Annots [5 0 R 7 0 R 8 0 R 9 0 R] >>',
    4: '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Rotate 90 /Annots [10 0 R 11 0 R] >>',
    5: '<< /Type /Annot /Subtype /Widget /FT /Tx /Ff 4096 /T (t) /Rect [100 600 300 700] /P 3 0 R /DA (/Helv 12 Tf 0 0 1 rg) /MK << /BC [0] >> >>',
    6: '<< /FT /Btn /Ff 32768 /T (r) /Kids [7 0 R 8 0 R] /V /Off >>',
    7: '<< /Type /Annot /Subtype /Widget /Parent 6 0 R /Rect [100 500 120 520] /AS /Off /AP << /N << /a 12 0 R /Off 12 0 R >> >> >>',
    8: '<< /Type /Annot /Subtype /Widget /Parent 6 0 R /Rect [100 450 120 470] /AS /Off /AP << /N << /b 12 0 R /Off 12 0 R >> >> >>',
    9: '<< /Type /Annot /Subtype /Widget /FT /Btn /T (c) /Rect [100 400 120 420] /P 3 0 R >>',
    10: '<< /Type /Annot /Subtype /Widget /FT /Tx /T (u) /Rect [100 100 300 130] /P 4 0 R >>',
    11: '<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 2097152 /T (list) /Opt [(one) [(two) (Second)] (three)] /V [(one)] /Rect [100 200 300 260] /P 4 0 R >>',
  };
  final b = BytesBuilder()..add(latin1.encode('%PDF-1.7\n'));
  final offsets = <int, int>{};
  for (final e in objs.entries) {
    offsets[e.key] = b.length;
    b.add(latin1.encode('${e.key} 0 obj\n${e.value}\nendobj\n'));
  }
  // (object 12: an appearance stream)
  offsets[12] = b.length;
  b.add(latin1.encode('12 0 obj\n<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Length 0 >>\nstream\n\nendstream\nendobj\n'));
  final xref = b.length;
  b.add(latin1.encode('xref\n0 13\n0000000000 65535 f \n'));
  for (var i = 1; i <= 12; i++) {
    b.add(latin1.encode('${offsets[i].toString().padLeft(10, '0')} 00000 n \n'));
  }
  b.add(latin1.encode('trailer\n<< /Size 13 /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n'));
  return b.toBytes();
}

void main() {
  final pdf = handMade();

  test('fields are read with their kind, value, flags, options and where they are on the page as displayed', () {
    final fields = {for (final f in readFormFields(pdf)) f.name: f};
    expect(fields.keys, {'t', 'r', 'c', 'u', 'list'});
    final t = fields['t']!;
    expect((t.kind, t.multiline, t.fontSize), (PdfFormKind.text, true, 12));
    // (an upright page: 800 high, the box is 600..700 from the bottom, so 100..200 from the top)
    expect(t.widgets.single.rect, [100, 100, 300, 200]);
    final r = fields['r']!;
    expect(r.kind, PdfFormKind.radio);
    expect(r.widgets.map((w) => w.onValue), ['a', 'b']);
    expect(r.value, ['Off']);
    expect(fields['c']!.widgets.single.onValue, 'Yes', reason: 'a checkbox with no appearances is on as Yes');
    // (a page turned a quarter: the box [100 100 300 130] of a 600 x 800 page shows 130..., read as the viewer shows it)
    final u = fields['u']!.widgets.single;
    expect(u.page, 1);
    expect(u.rect[2] - u.rect[0], closeTo(30, 0.01));
    expect(u.rect[3] - u.rect[1], closeTo(200, 0.01));
    final list = fields['list']!;
    expect((list.kind, list.multiSelect, list.combo), (PdfFormKind.choice, true, false));
    expect(list.options.map((o) => (o.value, o.label)), [('one', 'one'), ('two', 'Second'), ('three', 'three')]);
    expect(list.value, ['one']);
  });

  test('values are written as an incremental update that reads back, radio buttons switch as a group, a checkbox with no appearances gets them', () {
    final out = mergeOverlay(pdf, null, formValues: {
      't': ['first line\nsecond ünï line that is long enough to wrap in the box of two hundred points'],
      'r': ['b'],
      'c': ['Yes'],
      'u': ['turned'],
      'list': ['two', 'three'],
    });
    expect(out.sublist(0, pdf.length), orderedEquals(pdf));
    final back = {for (final f in readFormFields(out)) f.name: f};
    expect(back['t']!.value.single, startsWith('first line\nsecond ünï'));
    expect(back['r']!.value, ['b']);
    expect(back['c']!.value, ['Yes']);
    expect(back['u']!.value, ['turned']);
    expect(back['list']!.value, ['two', 'three']);

    final src = PdfReader(out);
    Map<Object?, Object?> obj(int n) => src.resolve(PdfRef(n, 0)) as Map<Object?, Object?>;
    expect(obj(7)['AS'], const PdfName('Off'));
    expect(obj(8)['AS'], const PdfName('b'));
    expect(obj(9)['AS'], const PdfName('Yes'));
    final states = src.resolve((src.resolve(obj(9)['AP']) as Map)['N']) as Map;
    expect(states.keys, {'Yes', 'Off'}, reason: 'the appearances it lacked were made');
    // an unticked group, again
    final off = mergeOverlay(out, null, formValues: {'r': ['Off'], 'c': ['Off']});
    final after = {for (final f in readFormFields(off)) f.name: f};
    expect(after['r']!.value, ['Off']);
    expect(after['c']!.value, ['Off']);
  });

  test('flattened, every widget is drawn into its page and gone, and the form is gone', () {
    final out = mergeOverlay(pdf, null, formValues: {'t': ['hello'], 'u': ['turned'], 'r': ['a']}, flattenForms: true);
    expect(readFormFields(out), isEmpty);
    final src = PdfReader(out);
    for (final page in src.pages()) {
      final annots = src.resolve(page.node['Annots']);
      expect(annots is List ? annots.where((a) => (src.resolve(a) as Map)['Subtype'] == const PdfName('Widget')) : const [], isEmpty);
    }
    final root = src.resolve(src.trailer['Root']) as Map;
    expect(root.containsKey('AcroForm'), isFalse);
    // what is drawn: the text field's appearance among the forms the page draws
    final page = src.pages().first;
    final res = src.resolve(page.node['Resources']) as Map;
    final forms = src.resolve(res['XObject']) as Map;
    expect(forms.length, greaterThanOrEqualTo(2), reason: 'the text field and the radio button that is on');
  });

  test('marks write values into pages that have no fields: text, a check, a dot', () {
    final out = mergeOverlay(pdf, null, formMarks: const [
      PdfFormMark(page: 0, rect: [10, 10, 210, 40], kind: PdfFormKind.text, text: 'written in'),
      PdfFormMark(page: 0, rect: [10, 50, 30, 70], kind: PdfFormKind.checkbox, checked: true),
      PdfFormMark(page: 1, rect: [10, 10, 30, 30], kind: PdfFormKind.radio, checked: true),
      PdfFormMark(page: 1, rect: [10, 50, 30, 70], kind: PdfFormKind.checkbox),
    ]);
    final src = PdfReader(out);
    final pages = src.pages();
    expect((src.resolve((src.resolve(pages[0].node['Resources']) as Map)['XObject']) as Map).length, 2);
    expect((src.resolve((src.resolve(pages[1].node['Resources']) as Map)['XObject']) as Map).length, 2);
    expect(() => mergeOverlay(pdf, null, formMarks: const [PdfFormMark(page: 5, rect: [0, 0, 1, 1], kind: PdfFormKind.text)]), throwsRangeError);
  });

  test('a file without a form, or a value for a field that is not there, is left as it is', () {
    expect(readFormFields(pdf).length, 5);
    final out = mergeOverlay(pdf, null, formValues: {'nothing': ['x']});
    expect(readFormFields(out).map((f) => f.value), readFormFields(pdf).map((f) => f.value));
    expect(() => readFormFields(Uint8List.fromList(utf8.encode('not a pdf'))), throwsA(isA<UnsupportedPdfException>()));
  });
}
