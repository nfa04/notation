import 'dart:math' as math;
import 'dart:typed_data';

import 'objects.dart';
import 'reader.dart';
import 'serializer.dart';

/// What a form field of a PDF is.
enum PdfFormKind {
  /// A line (or several) of text.
  text,

  /// A box that is on or off.
  checkbox,

  /// One of a group of buttons of which one is on.
  radio,

  /// A drop-down (combo box) or a list to choose from.
  choice,
}

/// One place a form field is shown: a widget of the field on a page.
class PdfFormWidget {
  /// The page it is on, counted from 0.
  final int page;

  /// Left, top, right, bottom in points of the page as it is displayed (after /Rotate and /CropBox), from the top left.
  final List<double> rect;

  /// For a checkbox or a radio button: the name its "on" state has (what the field's value is when this one is on).
  final String? onValue;

  const PdfFormWidget({required this.page, required this.rect, this.onValue});
}

/// A field of the interactive form (AcroForm) of a PDF, as it is in the file.
class PdfFormField {
  /// The field's full name (its own name and those of the fields it is in, joined by dots).
  final String name;
  final PdfFormKind kind;
  final List<PdfFormWidget> widgets;

  /// The value it has in the file: the text of a text field; `on` name or `Off` for a checkbox or radio group; the chosen export
  /// values of a choice. Empty when it has none.
  final List<String> value;

  /// What a choice field offers: the value it takes and the words shown for it.
  final List<({String value, String label})> options;
  final bool readOnly;
  final bool multiline;
  final bool password;
  final bool multiSelect;

  /// A choice that is a drop-down (else a list).
  final bool combo;

  /// A drop-down in which the person may write a value that is not in the list.
  final bool editable;
  final int? maxLength;

  /// The size the text is written in; 0 lets the viewer choose.
  final double fontSize;

  const PdfFormField({
    required this.name,
    required this.kind,
    required this.widgets,
    this.value = const [],
    this.options = const [],
    this.readOnly = false,
    this.multiline = false,
    this.password = false,
    this.multiSelect = false,
    this.combo = true,
    this.editable = false,
    this.maxLength,
    this.fontSize = 0,
  });
}

/// The fields of the interactive form of [pdf], with where they are. Empty for a file with no form; throws [UnsupportedPdfException] as
/// [mergeOverlay] does for one that cannot be read.
List<PdfFormField> readFormFields(Uint8List pdf) {
  try {
    final src = PdfReader(pdf);
    final scan = FormScan(src, src.pages());
    return [for (final f in scan.fields) f.toPublic()];
  } on UnsupportedPdfException {
    rethrow;
  } catch (e) {
    throw UnsupportedPdfException('malformed or unsupported PDF structure ($e)');
  }
}

// ---- what the file says (shared with the merger)

/// A widget annotation as the file has it.
class ScanWidget {
  final PdfRef? ref;
  final PdfDict node;
  final int page;
  final PdfPage pageObject;
  ScanWidget(this.ref, this.node, this.page, this.pageObject);
}

/// A terminal field of the form as the file has it, with the inheritable parts folded in.
class ScanField {
  final String name;
  final PdfRef? ref;
  final PdfDict node;
  final String fieldType; // Tx, Btn, Ch
  final int flags;
  final Object? value;
  final String? da;
  final Object? opt;
  final int? maxLen;
  final List<ScanWidget> widgets;
  final PdfReader src;

  ScanField(this.src, this.name, this.ref, this.node, this.fieldType, this.flags, this.value, this.da, this.opt, this.maxLen, this.widgets);

  bool get isPush => fieldType == 'Btn' && flags & 65536 != 0;
  bool get isRadio => fieldType == 'Btn' && !isPush && flags & 32768 != 0;
  bool get isCheck => fieldType == 'Btn' && !isPush && !isRadio;

  PdfFormKind? get kind {
    if (fieldType == 'Tx') return PdfFormKind.text;
    if (fieldType == 'Ch') return PdfFormKind.choice;
    if (isCheck) return PdfFormKind.checkbox;
    if (isRadio) return PdfFormKind.radio;
    return null; // a push button or a signature: nothing to fill in
  }

  List<({String value, String label})> get options {
    final o = src.resolve(opt);
    if (o is! List) return const [];
    final out = <({String value, String label})>[];
    for (final e in o) {
      final x = src.resolve(e);
      if (x is PdfString) {
        final s = decodeText(x);
        out.add((value: s, label: s));
      } else if (x is List && x.length >= 2) {
        final a = src.resolve(x[0]), b = src.resolve(x[1]);
        if (a is PdfString && b is PdfString) out.add((value: decodeText(a), label: decodeText(b)));
      }
    }
    return out;
  }

  /// The font size and colour of the default appearance string: `/Helv 12 Tf 0 g`.
  ({double size, List<double> color}) get appearanceStyle {
    var size = 0.0;
    var color = <double>[0];
    final tokens = (da ?? '').split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    for (var i = 0; i < tokens.length; i++) {
      final t = tokens[i];
      if (t == 'Tf' && i >= 1) size = double.tryParse(tokens[i - 1]) ?? 0;
      if (t == 'g' && i >= 1) color = [double.tryParse(tokens[i - 1]) ?? 0];
      if (t == 'rg' && i >= 3) color = [for (var k = 3; k >= 1; k--) double.tryParse(tokens[i - k]) ?? 0];
      if (t == 'k' && i >= 4) color = [for (var k = 4; k >= 1; k--) double.tryParse(tokens[i - k]) ?? 0];
    }
    return (size: size, color: color);
  }

  /// The value in the file as a list of texts.
  List<String> get valueTexts {
    final v = src.resolve(value);
    if (v is PdfString) return [decodeText(v)];
    if (v is PdfName) return [v.value];
    if (v is List) {
      return [
        for (final e in v)
          if (src.resolve(e) case final PdfString s) decodeText(s) else if (src.resolve(e) case final PdfName n) n.value,
      ];
    }
    return const [];
  }

  PdfFormField toPublic() {
    final k = kind!;
    final display = <PdfFormWidget>[];
    for (final w in widgets) {
      final rect = scanDisplayRect(src, w);
      if (rect == null) continue;
      display.add(PdfFormWidget(page: w.page, rect: rect, onValue: k == PdfFormKind.checkbox || k == PdfFormKind.radio ? onStateOf(src, w.node) : null));
    }
    return PdfFormField(
      name: name,
      kind: k,
      widgets: display,
      value: valueTexts,
      options: k == PdfFormKind.choice ? options : const [],
      readOnly: flags & 1 != 0,
      multiline: k == PdfFormKind.text && flags & 4096 != 0,
      password: k == PdfFormKind.text && flags & 8192 != 0,
      multiSelect: k == PdfFormKind.choice && flags & 2097152 != 0,
      combo: k != PdfFormKind.choice || flags & 131072 != 0,
      editable: k == PdfFormKind.choice && flags & 262144 != 0,
      maxLength: maxLen,
      fontSize: appearanceStyle.size,
    );
  }
}

/// The name of the "on" appearance of a checkbox or radio widget (the one in its normal appearances that is not `Off`).
String onStateOf(PdfReader src, PdfDict widget) {
  final ap = src.resolve(widget['AP']);
  if (ap is Map) {
    final n = src.resolve(ap['N']);
    if (n is Map) {
      for (final k in n.keys) {
        if (k != 'Off') return k as String;
      }
    }
  }
  return 'Yes';
}

/// Where the widget is, in display points from the top left.
List<double>? scanDisplayRect(PdfReader src, ScanWidget w) {
  final r = src.resolve(w.node['Rect']);
  if (r is! List || r.length != 4) return null;
  final n = <double>[];
  for (final e in r) {
    final x = src.resolve(e);
    if (x is! num) return null;
    n.add(x.toDouble());
  }
  final x0 = math.min(n[0], n[2]), x1 = math.max(n[0], n[2]), y0 = math.min(n[1], n[3]), y1 = math.max(n[1], n[3]);
  final page = w.pageObject;
  final box = src.visibleBox(page);
  final bw = box[2] - box[0], bh = box[3] - box[1];
  (double, double) at(double x, double y) {
    switch (src.rotation(page)) {
      case 90:
        return (y - box[1], x - box[0]);
      case 180:
        return (box[0] + bw - x, y - box[1]);
      case 270:
        return (box[1] + bh - y, box[0] + bw - x);
      default:
        return (x - box[0], box[3] - y);
    }
  }

  final a = at(x0, y0), b = at(x1, y1);
  return [math.min(a.$1, b.$1), math.min(a.$2, b.$2), math.max(a.$1, b.$1), math.max(a.$2, b.$2)];
}

/// A text of a PDF as a string: UTF-16 with a byte order mark, else Latin-1 (PDFDocEncoding for the part that matters).
String decodeText(PdfString s) {
  final b = s.bytes;
  if (b.length >= 2 && b[0] == 0xFE && b[1] == 0xFF) {
    return String.fromCharCodes([for (var i = 2; i + 1 < b.length; i += 2) (b[i] << 8) | b[i + 1]]);
  }
  if (b.length >= 2 && b[0] == 0xFF && b[1] == 0xFE) {
    return String.fromCharCodes([for (var i = 2; i + 1 < b.length; i += 2) (b[i + 1] << 8) | b[i]]);
  }
  if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
    return String.fromCharCodes(Uint8List.fromList(b.sublist(3))); // (rare; the part in ASCII reads right)
  }
  return String.fromCharCodes(b);
}

/// The fields of a file.
class FormScan {
  final PdfReader src;
  final List<ScanField> fields = [];
  final Set<int> widgetNums = {};
  final List<PdfPage> pages;

  FormScan(this.src, this.pages) {
    final root = src.resolve(src.trailer['Root']);
    if (root is! Map) return;
    final acro = src.resolve(root['AcroForm']);
    if (acro is! Map) return;
    final list = src.resolve(acro['Fields']);
    if (list is! List) return;

    // where each widget is: the page whose annotations have it
    final pageOf = <int, int>{};
    for (var i = 0; i < pages.length; i++) {
      final a = src.resolve(pages[i].node['Annots']);
      if (a is! List) continue;
      for (final e in a) {
        if (e is PdfRef) pageOf.putIfAbsent(e.num, () => i);
      }
    }
    final seen = <int>{};
    for (final ref in list) {
      _walk(ref, '', const {}, pageOf, seen, 0);
    }
  }

  static String _nameOf(PdfReader src, PdfDict node) {
    final t = src.resolve(node['T']);
    return t is PdfString ? decodeText(t) : '';
  }

  void _walk(Object? ref, String parent, Map<String, Object?> inherited, Map<int, int> pageOf, Set<int> seen, int depth) {
    if (depth > 24) return;
    if (ref is PdfRef && !seen.add(ref.num)) return;
    final node = src.resolve(ref);
    if (node is! Map<String, Object?>) return;
    final own = _nameOf(src, node);
    final name = own.isEmpty ? parent : (parent.isEmpty ? own : '$parent.$own');
    final next = <String, Object?>{...inherited};
    for (final k in const ['FT', 'Ff', 'V', 'DA', 'Opt', 'MaxLen']) {
      if (node.containsKey(k)) next[k] = node[k];
    }
    final kids = src.resolve(node['Kids']);
    final widgets = <ScanWidget>[];
    var hasFieldKids = false;
    if (kids is List) {
      for (final k in kids) {
        final kn = src.resolve(k);
        if (kn is! Map<String, Object?>) continue;
        if (kn.containsKey('T')) {
          hasFieldKids = true;
          _walk(k, name, next, pageOf, seen, depth + 1);
        } else if (k is PdfRef) {
          final page = pageOf[k.num];
          if (page != null) widgets.add(ScanWidget(k, kn, page, pages[page]));
        }
      }
    } else if (ref is PdfRef) {
      final page = pageOf[ref.num];
      if (page != null) widgets.add(ScanWidget(ref, node, page, pages[page]));
    }
    if (hasFieldKids && widgets.isEmpty) return;
    final ft = src.resolve(next['FT']);
    if (ft is! PdfName || name.isEmpty) return;
    final ff = src.resolve(next['Ff']);
    final da = src.resolve(next['DA']);
    final acroDa = da is PdfString ? decodeText(da) : _acroDefault();
    final max = src.resolve(next['MaxLen']);
    final f = ScanField(src, name, ref is PdfRef ? ref : null, node, ft.value, ff is int ? ff : 0, next['V'], acroDa, next['Opt'], max is int && max > 0 ? max : null, widgets);
    if (f.kind == null || widgets.isEmpty) return;
    fields.add(f);
    for (final w in widgets) {
      if (w.ref != null) widgetNums.add(w.ref!.num);
    }
  }

  String? _acroDefault() {
    final root = src.resolve(src.trailer['Root']);
    final acro = root is Map ? src.resolve(root['AcroForm']) : null;
    final da = acro is Map ? src.resolve(acro['DA']) : null;
    return da is PdfString ? decodeText(da) : null;
  }
}

// ---- appearances

const _helveticaWidths = <int>[
  278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278, //
  556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556,
  1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778,
  667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469, 556,
  333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833, 556, 556,
  556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584,
];

/// How wide [s] is in Helvetica at [size].
double helveticaWidth(String s, double size) {
  var w = 0;
  for (final u in s.codeUnits) {
    w += u >= 32 && u <= 126 ? _helveticaWidths[u - 32] : 556;
  }
  return w * size / 1000;
}

/// The text as a hex string of WinAnsi bytes (what is not in it becomes `?`).
String _hex(String s) {
  final b = StringBuffer('<');
  for (final u in s.codeUnits) {
    b.write((u < 256 && u != 0 ? u : 0x3F).toRadixString(16).padLeft(2, '0'));
  }
  b.write('>');
  return b.toString();
}

/// Whether Helvetica can write every character of [s].
bool helveticaCan(String s) => s.codeUnits.every((u) => u >= 32 && u < 256 && !(u >= 127 && u < 160));

String _color(List<double> c, {required bool stroke}) {
  final v = c.map(formatReal).join(' ');
  switch (c.length) {
    case 1:
      return '$v ${stroke ? 'G' : 'g'}';
    case 3:
      return '$v ${stroke ? 'RG' : 'rg'}';
    case 4:
      return '$v ${stroke ? 'K' : 'k'}';
  }
  return stroke ? '0 G' : '0 g';
}

/// The lines [text] makes in a box [width] wide (a line is broken at spaces; a word wider than the box is broken where it must).
List<String> wrapHelvetica(String text, double width, double size) {
  final out = <String>[];
  for (final para in text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n')) {
    var line = '';
    for (final word in para.split(' ')) {
      final candidate = line.isEmpty ? word : '$line $word';
      if (helveticaWidth(candidate, size) <= width || line.isEmpty && helveticaWidth(word, size) <= width) {
        line = candidate;
        continue;
      }
      if (line.isNotEmpty) out.add(line);
      line = word;
      while (helveticaWidth(line, size) > width && line.length > 1) {
        var cut = line.length - 1;
        while (cut > 1 && helveticaWidth(line.substring(0, cut), size) > width) {
          cut--;
        }
        out.add(line.substring(0, cut));
        line = line.substring(cut);
      }
    }
    out.add(line);
  }
  return out;
}

/// What a widget's frame is: the background and border of its /MK.
String _frame(PdfReader src, PdfDict widget, double w, double h) {
  final mk = src.resolve(widget['MK']);
  final out = StringBuffer();
  if (mk is Map) {
    final bg = _numbers(src, mk['BG']);
    final bc = _numbers(src, mk['BC']);
    if (bg != null && bg.isNotEmpty) out.write('q ${_color(bg, stroke: false)} 0 0 ${formatReal(w)} ${formatReal(h)} re f Q\n');
    if (bc != null && bc.isNotEmpty) {
      final bs = src.resolve(widget['BS']);
      final bw = bs is Map && src.resolve(bs['W']) is num ? (src.resolve(bs['W']) as num).toDouble() : 1.0;
      if (bw > 0) {
        out.write('q ${_color(bc, stroke: true)} ${formatReal(bw)} w ${formatReal(bw / 2)} ${formatReal(bw / 2)} ${formatReal(w - bw)} ${formatReal(h - bw)} re S Q\n');
      }
    }
  }
  return out.toString();
}

List<double>? _numbers(PdfReader src, Object? v) {
  final l = src.resolve(v);
  if (l is! List) return null;
  final out = <double>[];
  for (final e in l) {
    final x = src.resolve(e);
    if (x is num) out.add(x.toDouble());
  }
  return out;
}

PdfStream _form(double w, double h, String content, {bool font = true}) => PdfStream(<String, Object?>{
      'Type': const PdfName('XObject'),
      'Subtype': const PdfName('Form'),
      'BBox': <Object?>[0, 0, w, h],
      'Resources': <String, Object?>{
        if (font)
          'Font': <String, Object?>{
            'Helv': <String, Object?>{'Type': const PdfName('Font'), 'Subtype': const PdfName('Type1'), 'BaseFont': const PdfName('Helvetica'), 'Encoding': const PdfName('WinAnsiEncoding')},
          },
      },
    }, Uint8List.fromList(content.codeUnits));

/// The appearance of a text field showing [text] in a box of [w] by [h].
PdfStream textAppearance(PdfReader src, ScanField f, PdfDict widget, String text, double w, double h) {
  final style = f.appearanceStyle;
  final multiline = f.flags & 4096 != 0;
  final shown = f.flags & 8192 != 0 ? '*' * text.length : text;
  final out = StringBuffer(_frame(src, widget, w, h));
  if (shown.isNotEmpty) {
    final inner = math.max(1.0, w - 4);
    var size = style.size;
    if (size <= 0) size = multiline ? 12 : math.max(4.0, math.min(12.0, h - 4));
    // (a size left to the viewer that does not fit one line is made smaller, down to 6)
    if (style.size <= 0 && !multiline) {
      while (size > 6 && helveticaWidth(shown, size) > inner) {
        size -= 0.5;
      }
    }
    out.write('/Tx BMC q 1 1 ${formatReal(w - 2)} ${formatReal(h - 2)} re W n BT /Helv ${formatReal(size)} Tf ${_color(style.color, stroke: false)}\n');
    if (multiline) {
      final lines = wrapHelvetica(shown, inner, size);
      var first = true;
      for (final line in lines) {
        out.write('2 ${formatReal(first ? h - 2 - size * 0.9 : -size * 1.15)} Td ${_hex(line)} Tj\n');
        first = false;
      }
    } else {
      final comb = f.flags & (1 << 24) != 0 && f.maxLen != null;
      final q = src.resolve(f.node['Q']);
      var x = 2.0;
      if (!comb && q is int && q != 0) {
        final tw = helveticaWidth(shown, size);
        x = q == 1 ? (w - tw) / 2 : w - 2 - tw;
      }
      final y = (h - size) / 2 + size * 0.22;
      out.write('${formatReal(x)} ${formatReal(y)} Td ${_hex(shown)} Tj\n');
    }
    out.write('ET Q EMC\n');
  }
  return _form(w, h, out.toString());
}

/// The appearance of a choice field with [selected] chosen: a drop-down shows the one chosen, a list shows them all with the chosen ones
/// marked.
PdfStream choiceAppearance(PdfReader src, ScanField f, PdfDict widget, List<String> selected, double w, double h) {
  final style = f.appearanceStyle;
  final combo = f.flags & 131072 != 0;
  final options = f.options;
  String labelOf(String v) => options.where((o) => o.value == v).map((o) => o.label).firstOrNull ?? v;
  final out = StringBuffer(_frame(src, widget, w, h));
  final double size = style.size > 0 ? style.size : math.max(4.0, math.min(12.0, combo ? h - 4 : 12.0));
  if (combo) {
    final text = selected.isEmpty ? '' : labelOf(selected.first);
    if (text.isNotEmpty) {
      final y = (h - size) / 2 + size * 0.22;
      out.write('/Tx BMC q 1 1 ${formatReal(w - 2)} ${formatReal(h - 2)} re W n BT /Helv ${formatReal(size)} Tf ${_color(style.color, stroke: false)} 2 ${formatReal(y)} Td ${_hex(text)} Tj ET Q EMC\n');
    }
  } else {
    final lineH = size * 1.15;
    out.write('/Tx BMC q 1 1 ${formatReal(w - 2)} ${formatReal(h - 2)} re W n\n');
    for (var i = 0; i < options.length; i++) {
      final top = h - 2 - i * lineH;
      if (top < 0) break;
      final on = selected.contains(options[i].value);
      if (on) out.write('q 0.6 0.75 0.95 rg 1 ${formatReal(top - lineH)} ${formatReal(w - 2)} ${formatReal(lineH)} re f Q\n');
      out.write('BT /Helv ${formatReal(size)} Tf ${_color(style.color, stroke: false)} 2 ${formatReal(top - size)} Td ${_hex(options[i].label)} Tj ET\n');
    }
    out.write('Q EMC\n');
  }
  return _form(w, h, out.toString());
}

/// The appearances of a checkbox or radio button in a box of [w] by [h], off and on.
({PdfStream off, PdfStream on}) buttonAppearances(PdfReader src, PdfDict widget, bool radio, double w, double h) {
  final frame = _frame(src, widget, w, h);
  final style = radioOrCheckColor(src, widget);
  final c = _color(style, stroke: false);
  final on = StringBuffer(frame);
  if (radio) {
    final cx = w / 2, cy = h / 2, r = math.min(w, h) / 4, k = r * 0.5523;
    String p(double x, double y) => '${formatReal(x)} ${formatReal(y)}';
    on.write('q $c ${p(cx + r, cy)} m ${p(cx + r, cy + k)} ${p(cx + k, cy + r)} ${p(cx, cy + r)} c ${p(cx - k, cy + r)} ${p(cx - r, cy + k)} ${p(cx - r, cy)} c '
        '${p(cx - r, cy - k)} ${p(cx - k, cy - r)} ${p(cx, cy - r)} c ${p(cx + k, cy - r)} ${p(cx + r, cy - k)} ${p(cx + r, cy)} c f Q\n');
  } else {
    final lw = math.max(1.0, math.min(w, h) / 9);
    String p(double x, double y) => '${formatReal(x)} ${formatReal(y)}';
    on.write('q ${_color(style, stroke: true)} ${formatReal(lw)} w 1 J 1 j ${p(w * 0.22, h * 0.52)} m ${p(w * 0.42, h * 0.27)} l ${p(w * 0.78, h * 0.75)} l S Q\n');
  }
  return (off: _form(w, h, frame, font: false), on: _form(w, h, on.toString(), font: false));
}

List<double> radioOrCheckColor(PdfReader src, PdfDict widget) => const [0];

/// A text for a PDF: UTF-16 with its byte order mark when it needs it, else plain bytes.
PdfString pdfText(String s) {
  if (s.codeUnits.every((u) => u > 0 && u < 128)) return PdfString(Uint8List.fromList(s.codeUnits));
  final bytes = <int>[0xFE, 0xFF];
  for (final unit in s.codeUnits) {
    bytes
      ..add(unit >> 8)
      ..add(unit & 0xFF);
  }
  return PdfString(Uint8List.fromList(bytes));
}

/// A value of a form field written into a page as plain content (for a field the PDF has no widget for here: the pages of a note made
/// of several PDFs lost theirs when they were put together). Not a field: it cannot be filled in again.
class PdfFormMark {
  /// The page, counted from 0, and the box in points of the page as it is displayed, from the top left (left, top, right, bottom).
  final int page;
  final List<double> rect;
  final PdfFormKind kind;

  /// The words to write (a text field's text, a choice's chosen labels).
  final String text;

  /// For a checkbox or radio button: whether it is on (a check or a dot is drawn).
  final bool checked;
  final bool multiline;

  /// The size of the writing; 0 fits it to the box.
  final double fontSize;

  const PdfFormMark({required this.page, required this.rect, required this.kind, this.text = '', this.checked = false, this.multiline = false, this.fontSize = 0});
}

/// What a [PdfFormMark] draws, in a box of [w] by [h].
PdfStream markAppearance(PdfFormMark m, double w, double h) {
  final out = StringBuffer();
  if (m.kind == PdfFormKind.checkbox || m.kind == PdfFormKind.radio) {
    if (!m.checked) return _form(w, h, '', font: false);
    final radio = m.kind == PdfFormKind.radio;
    String p(double x, double y) => '${formatReal(x)} ${formatReal(y)}';
    if (radio) {
      final cx = w / 2, cy = h / 2, r = math.min(w, h) / 4, k = r * 0.5523;
      out.write('q 0 g ${p(cx + r, cy)} m ${p(cx + r, cy + k)} ${p(cx + k, cy + r)} ${p(cx, cy + r)} c ${p(cx - k, cy + r)} ${p(cx - r, cy + k)} ${p(cx - r, cy)} c '
          '${p(cx - r, cy - k)} ${p(cx - k, cy - r)} ${p(cx, cy - r)} c ${p(cx + k, cy - r)} ${p(cx + r, cy - k)} ${p(cx + r, cy)} c f Q\n');
    } else {
      final lw = math.max(1.0, math.min(w, h) / 9);
      out.write('q 0 G ${formatReal(lw)} w 1 J 1 j ${p(w * 0.22, h * 0.52)} m ${p(w * 0.42, h * 0.27)} l ${p(w * 0.78, h * 0.75)} l S Q\n');
    }
    return _form(w, h, out.toString(), font: false);
  }
  if (m.text.isEmpty) return _form(w, h, '', font: false);
  final inner = math.max(1.0, w - 4);
  var size = m.fontSize > 0 ? m.fontSize : (m.multiline ? 12.0 : math.max(4.0, math.min(12.0, h - 4)));
  if (m.fontSize <= 0 && !m.multiline) {
    while (size > 6 && helveticaWidth(m.text, size) > inner) {
      size -= 0.5;
    }
  }
  out.write('q 1 1 ${formatReal(w - 2)} ${formatReal(h - 2)} re W n BT /Helv ${formatReal(size)} Tf 0 g\n');
  if (m.multiline) {
    var first = true;
    for (final line in wrapHelvetica(m.text, inner, size)) {
      out.write('2 ${formatReal(first ? h - 2 - size * 0.9 : -size * 1.15)} Td ${_hex(line)} Tj\n');
      first = false;
    }
  } else {
    out.write('2 ${formatReal((h - size) / 2 + size * 0.22)} Td ${_hex(m.text)} Tj\n');
  }
  out.write('ET Q\n');
  return _form(w, h, out.toString());
}
