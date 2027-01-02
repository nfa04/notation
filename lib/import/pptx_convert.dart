import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart' show Archive;
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdf/widgets.dart' as pw;
import 'package:xml/xml.dart';

import 'package:notation_content/data/safe_zip.dart';
import 'package:notation_content/util/apart.dart';

/// What a PowerPoint file (.pptx) was turned into: a PDF with one page per slide (the text is real text, so it can be searched and
/// selected), the speaker notes by slide, and what could not be drawn.
class PptxPdf {
  final Uint8List pdf;

  /// The number of slides (pages that are slides; a last page for the notes may follow, see [notesPage]).
  final int slides;

  /// The speaker notes of each slide (empty for a slide without), the slide's title with them.
  final List<String> notes;
  final List<String> titles;

  /// Whether the PDF has a last, blank page for the notes' written document.
  final bool notesPage;

  /// Things that were left out or only roughly drawn, counted by kind (`chart`, `shape`, `picture`, `slides`).
  final Map<String, int> skipped;
  const PptxPdf(this.pdf, this.slides, this.notes, this.titles, this.notesPage, this.skipped);

  bool get hasNotes => notes.any((n) => n.isNotEmpty);
}

/// The fonts the slides are set in, by the keys of `loadStandInFonts`: `sans`, `serif`, `mono` and `symbols`, each with `-bold`,
/// `-italic` and `-bolditalic` for the looks.
typedef PptxFonts = Map<String, Uint8List>;

const _maxSlides = 400;
const _maxXml = 12 << 20;
const _maxPicture = 24 << 20;
const _maxShapes = 1500;

/// Reads the PowerPoint file in [bytes] and draws its slides as a PDF (on another isolate where there is one). Throws a [FormatException]
/// when [bytes] is no presentation or is too big.
Future<PptxPdf> pptxToPdf(Uint8List bytes, PptxFonts fonts) async {
  final result = await runApart(() => _guarded(bytes, fonts));
  if (result.error != null) throw FormatException(result.error!);
  return result.value!;
}

Future<({PptxPdf? value, String? error})> _guarded(Uint8List bytes, PptxFonts fonts) async {
  try {
    return (value: await _convert(bytes, fonts), error: null);
  } on FormatException catch (e) {
    return (value: null, error: e.message);
  } on ArchiveTooBigException {
    return (value: null, error: 'This presentation is too big to read.');
  } catch (_) {
    return (value: null, error: 'This is not a PowerPoint presentation (.pptx).');
  }
}

// ---- the package: parts and their relationships

class _Part {
  final String path;
  final XmlDocument doc;
  final Map<String, String> targets = {};
  final Map<String, String> types = {};
  _Part(this.path, this.doc);
  XmlElement get root => doc.rootElement;

  String? ofType(String suffix) {
    for (final e in types.entries) {
      if (e.value.endsWith('/$suffix')) return targets[e.key];
    }
    return null;
  }
}

class _Package {
  final Archive zip;
  final _cache = <String, _Part?>{};
  _Package(this.zip);

  Uint8List? bytes(String path) {
    final f = zip.findFile(path);
    if (f == null || !f.isFile) return null;
    return Uint8List.fromList(f.content as List<int>);
  }

  _Part? part(String? path) {
    if (path == null) return null;
    return _cache.putIfAbsent(path, () {
      final f = zip.findFile(path);
      if (f == null || f.size > _maxXml) return null;
      try {
        final part = _Part(path, XmlDocument.parse(utf8.decode(f.content as List<int>, allowMalformed: true)));
        final slash = path.lastIndexOf('/');
        final rels = zip.findFile('${path.substring(0, slash + 1)}_rels/${path.substring(slash + 1)}.rels');
        if (rels != null && rels.size <= _maxXml) {
          for (final r in XmlDocument.parse(utf8.decode(rels.content as List<int>, allowMalformed: true)).rootElement.childElements) {
            final id = r.getAttribute('Id'), target = r.getAttribute('Target');
            if (id == null || target == null || r.getAttribute('TargetMode') == 'External') continue;
            part.targets[id] = _resolve(path.substring(0, slash + 1), target);
            part.types[id] = r.getAttribute('Type') ?? '';
          }
        }
        return part;
      } on XmlException {
        return null;
      }
    });
  }
}

String _resolve(String dir, String target) {
  final parts = <String>[...(target.startsWith('/') ? const <String>[] : dir.split('/').where((s) => s.isNotEmpty))];
  for (final s in target.split('/')) {
    if (s.isEmpty || s == '.') continue;
    if (s == '..') {
      if (parts.isNotEmpty) parts.removeLast();
    } else {
      parts.add(s);
    }
  }
  return parts.join('/');
}

// ---- small XML helpers (the names are compared without their prefix)

XmlElement? _child(XmlElement? e, String name) {
  if (e == null) return null;
  for (final c in e.childElements) {
    if (c.name.local == name) return c;
  }
  return null;
}

XmlElement? _path(XmlElement? e, List<String> names) {
  var at = e;
  for (final n in names) {
    at = _child(at, n);
  }
  return at;
}

Iterable<XmlElement> _children(XmlElement? e, String name) => e == null ? const [] : e.childElements.where((c) => c.name.local == name);

double _num(String? s, [double fallback = 0]) {
  final v = double.tryParse(s ?? '');
  return v == null || v.isNaN || v.isInfinite ? fallback : v;
}

// ---- colours

class _Theme {
  final Map<String, int> colors = {};
  final Map<String, String> map = {'bg1': 'lt1', 'tx1': 'dk1', 'bg2': 'lt2', 'tx2': 'dk2'};

  _Theme(XmlElement? theme, XmlElement? clrMap) {
    final scheme = _path(theme, ['themeElements', 'clrScheme']);
    for (final c in scheme?.childElements ?? const <XmlElement>[]) {
      final v = _child(c, 'srgbClr')?.getAttribute('val') ?? _child(c, 'sysClr')?.getAttribute('lastClr');
      final n = int.tryParse(v ?? '', radix: 16);
      if (n != null) colors[c.name.local] = n & 0xFFFFFF;
    }
    if (clrMap != null) {
      for (final a in clrMap.attributes) {
        map[a.name.local] = a.value;
      }
    }
  }

  /// The colour [e] holds (it has a colour element inside), as 0xRRGGBB; [phClr] is what a "placeholder colour" stands for.
  int? colorOf(XmlElement? e, {int? phClr}) {
    if (e == null) return null;
    XmlElement? c;
    for (final x in e.childElements) {
      if (const {'srgbClr', 'schemeClr', 'sysClr', 'prstClr'}.contains(x.name.local)) {
        c = x;
        break;
      }
    }
    if (c == null) return null;
    int? base;
    final val = c.getAttribute('val') ?? '';
    switch (c.name.local) {
      case 'srgbClr':
        base = int.tryParse(val, radix: 16);
      case 'sysClr':
        base = int.tryParse(c.getAttribute('lastClr') ?? '', radix: 16) ?? (val == 'window' ? 0xFFFFFF : 0);
      case 'schemeClr':
        base = val == 'phClr' ? phClr : colors[map[val] ?? val];
      case 'prstClr':
        base = switch (val) { 'white' => 0xFFFFFF, 'black' => 0, 'red' => 0xFF0000, 'green' => 0x008000, 'blue' => 0x0000FF, 'yellow' => 0xFFFF00, 'gray' => 0x808080, _ => 0 };
    }
    if (base == null) return null;
    var r = (base >> 16 & 255) / 255, g = (base >> 8 & 255) / 255, b = (base & 255) / 255;
    for (final m in c.childElements) {
      final v = _num(m.getAttribute('val'), 100000) / 100000;
      switch (m.name.local) {
        case 'lumMod' || 'lumOff':
          final hsl = _toHsl(r, g, b);
          if (m.name.local == 'lumMod') {
            hsl[2] *= v;
          } else {
            hsl[2] += v;
          }
          hsl[2] = hsl[2].clamp(0.0, 1.0);
          (r, g, b) = _fromHsl(hsl[0], hsl[1], hsl[2]);
        case 'tint':
          r = 1 - (1 - r) * v;
          g = 1 - (1 - g) * v;
          b = 1 - (1 - b) * v;
        case 'shade':
          r *= v;
          g *= v;
          b *= v;
      }
    }
    int byte(double x) => (x.clamp(0.0, 1.0) * 255).round();
    return byte(r) << 16 | byte(g) << 8 | byte(b);
  }
}

List<double> _toHsl(double r, double g, double b) {
  final mx = math.max(r, math.max(g, b)), mn = math.min(r, math.min(g, b));
  final l = (mx + mn) / 2;
  if (mx == mn) return [0, 0, l];
  final d = mx - mn;
  final s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn);
  final h = mx == r ? (g - b) / d + (g < b ? 6 : 0) : (mx == g ? (b - r) / d + 2 : (r - g) / d + 4);
  return [h / 6, s, l];
}

(double, double, double) _fromHsl(double h, double s, double l) {
  if (s == 0) return (l, l, l);
  double hue(double p, double q, double t) {
    if (t < 0) t += 1;
    if (t > 1) t -= 1;
    if (t < 1 / 6) return p + (q - p) * 6 * t;
    if (t < 1 / 2) return q;
    if (t < 2 / 3) return p + (q - p) * (2 / 3 - t) * 6;
    return p;
  }

  final q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q;
  return (hue(p, q, h + 1 / 3), hue(p, q, h), hue(p, q, h - 1 / 3));
}

// ---- geometry

/// Where something lies, in points on the page.
class _Box {
  final double x, y, w, h;
  final bool flipH, flipV;
  const _Box(this.x, this.y, this.w, this.h, {this.flipH = false, this.flipV = false});
}

/// The change from the coordinates inside a group to the page (EMU to points).
class _Xf {
  final double sx, sy, ox, oy;
  const _Xf(this.sx, this.sy, this.ox, this.oy);
  static const emu = _Xf(1 / 12700, 1 / 12700, 0, 0);

  _Box box(XmlElement xfrm) {
    final off = _child(xfrm, 'off'), ext = _child(xfrm, 'ext');
    return _Box(ox + _num(off?.getAttribute('x')) * sx, oy + _num(off?.getAttribute('y')) * sy, _num(ext?.getAttribute('cx')) * sx.abs(), _num(ext?.getAttribute('cy')) * sy.abs(),
        flipH: xfrm.getAttribute('flipH') == '1' || xfrm.getAttribute('flipH') == 'true', flipV: xfrm.getAttribute('flipV') == '1' || xfrm.getAttribute('flipV') == 'true');
  }

  /// The change for what lies inside the group with [xfrm] (its `chOff`/`chExt` are the inner coordinates).
  _Xf inside(XmlElement xfrm) {
    final off = _child(xfrm, 'off'), ext = _child(xfrm, 'ext'), chOff = _child(xfrm, 'chOff'), chExt = _child(xfrm, 'chExt');
    final cx = _num(ext?.getAttribute('cx')), cy = _num(ext?.getAttribute('cy'));
    final chx = _num(chExt?.getAttribute('cx'), cx), chy = _num(chExt?.getAttribute('cy'), cy);
    final kx = chx == 0 ? 1.0 : cx / chx, ky = chy == 0 ? 1.0 : cy / chy;
    return _Xf(sx * kx, sy * ky, ox + (_num(off?.getAttribute('x')) - _num(chOff?.getAttribute('x')) * kx) * sx, oy + (_num(off?.getAttribute('y')) - _num(chOff?.getAttribute('y')) * ky) * sy);
  }
}

// ---- the conversion

Future<PptxPdf> _convert(Uint8List bytes, PptxFonts fontFiles) async {
  final Archive zip;
  try {
    zip = decodeZipLimited(bytes, maxEntries: 6000, maxEntryBytes: 160 << 20, maxTotalBytes: 600 << 20);
  } on ArchiveTooBigException {
    rethrow;
  } catch (_) {
    throw const FormatException('This is not a PowerPoint presentation (.pptx).');
  }
  final pkg = _Package(zip);
  final presentation = pkg.part('ppt/presentation.xml');
  if (presentation == null || presentation.root.name.local != 'presentation') throw const FormatException('This is not a PowerPoint presentation (.pptx).');
  final size = _child(presentation.root, 'sldSz');
  final pageW = (_num(size?.getAttribute('cx'), 9144000) / 12700).clamp(72.0, 3000.0).toDouble();
  final pageH = (_num(size?.getAttribute('cy'), 6858000) / 12700).clamp(72.0, 3000.0).toDouble();

  final slidePaths = <String>[];
  for (final id in _children(_child(presentation.root, 'sldIdLst'), 'sldId')) {
    final target = presentation.targets[id.attributes.where((a) => a.name.local == 'id' && a.name.prefix != null).map((a) => a.value).firstOrNull ?? ''];
    if (target != null && pkg.zip.findFile(target) != null) slidePaths.add(target);
  }
  if (slidePaths.isEmpty) throw const FormatException('There are no slides in this presentation.');
  final skipped = <String, int>{};
  if (slidePaths.length > _maxSlides) {
    skipped['slides'] = slidePaths.length - _maxSlides;
    slidePaths.removeRange(_maxSlides, slidePaths.length);
  }

  final fonts = _FontSet(fontFiles);
  final doc = pw.Document();
  final notes = <String>[], titles = <String>[];
  for (final path in slidePaths) {
    final slide = pkg.part(path);
    if (slide == null) {
      // (a slide that cannot be read stays as an empty page, so the others keep their numbers)
      doc.addPage(pw.Page(pageFormat: pdf.PdfPageFormat(pageW, pageH), margin: pw.EdgeInsets.zero, build: (_) => pw.SizedBox()));
      notes.add('');
      titles.add('');
      skipped['slides'] = (skipped['slides'] ?? 0) + 1;
      continue;
    }
    final render = _SlideRender(pkg, presentation, slide, pageW, pageH, fonts, skipped);
    List<pw.Widget> layers;
    try {
      layers = render.layers();
    } catch (_) {
      layers = [];
      skipped['slides'] = (skipped['slides'] ?? 0) + 1;
    }
    doc.addPage(pw.Page(
      pageFormat: pdf.PdfPageFormat(pageW, pageH),
      margin: pw.EdgeInsets.zero,
      build: (_) => pw.Stack(children: <pw.Widget>[pw.Positioned(left: 0, top: 0, child: pw.Container(width: pageW, height: pageH, color: pdf.PdfColor.fromInt(0xFF000000 | render.background))), ...layers]),
    ));
    notes.add(_notesOf(pkg, slide));
    titles.add(render.title);
  }
  final withNotes = notes.any((n) => n.isNotEmpty);
  if (withNotes) {
    // the written document of the note goes on a page of its own after the slides
    doc.addPage(pw.Page(pageFormat: pdf.PdfPageFormat.a4, margin: pw.EdgeInsets.zero, build: (_) => pw.SizedBox()));
  }
  return PptxPdf(await doc.save(), slidePaths.length, notes, titles, withNotes, skipped);
}

String _notesOf(_Package pkg, _Part slide) {
  final notes = pkg.part(slide.ofType('notesSlide'));
  if (notes == null) return '';
  final tree = _path(notes.root, ['cSld', 'spTree']);
  final out = <String>[];
  for (final sp in _children(tree, 'sp')) {
    final ph = _path(sp, ['nvSpPr', 'nvPr', 'ph']);
    if (ph?.getAttribute('type') != 'body') continue;
    for (final p in _children(_child(sp, 'txBody'), 'p')) {
      final line = _paragraphText(p).trim();
      if (line.isNotEmpty) out.add(line);
    }
  }
  return out.join('\n\n');
}

String _paragraphText(XmlElement p) {
  final b = StringBuffer();
  for (final r in p.childElements) {
    switch (r.name.local) {
      case 'r' || 'fld':
        b.write(_child(r, 't')?.innerText ?? '');
      case 'br':
        b.write(' ');
    }
  }
  return b.toString();
}

class _FontSet {
  final PptxFonts files;
  final _made = <String, pw.Font?>{};
  _FontSet(this.files);

  pw.Font? of(String kind, bool bold, bool italic) {
    final key = '$kind${bold ? (italic ? '-bolditalic' : '-bold') : (italic ? '-italic' : '')}';
    return _made.putIfAbsent(key, () {
      final f = files[key] ?? files[kind] ?? files['sans'];
      return f == null ? null : pw.Font.ttf(ByteData.sublistView(f));
    });
  }
}

// ---- one slide

class _SlideRender {
  final _Package pkg;
  final _Part presentation, slide;
  final double pageW, pageH;
  final _FontSet fonts;
  final Map<String, int> skipped;
  late final _Part? layout = pkg.part(slide.ofType('slideLayout'));
  late final _Part? master = pkg.part(layout?.ofType('slideMaster'));
  late final _Theme theme = _Theme(pkg.part(master?.ofType('theme'))?.root, _child(master?.root, 'clrMap'));
  int background = 0xFFFFFF;
  String title = '';
  var _shapes = 0;

  _SlideRender(this.pkg, this.presentation, this.slide, this.pageW, this.pageH, this.fonts, this.skipped) {
    background = _backgroundOf() ?? 0xFFFFFF;
  }

  int? _backgroundOf() {
    for (final part in [slide, layout, master]) {
      final bg = _path(part?.root, ['cSld', 'bg']);
      if (bg == null) continue;
      final pr = _child(bg, 'bgPr');
      if (pr != null) {
        final fill = _child(pr, 'solidFill') ?? _child(pr, 'gradFill')?.let((g) => _path(g, ['gsLst', 'gs']));
        final c = theme.colorOf(fill);
        if (c != null) return c;
      }
      final ref = _child(bg, 'bgRef');
      final c = theme.colorOf(ref);
      if (c != null) return c;
    }
    return null;
  }

  List<pw.Widget> layers() {
    final out = <pw.Widget>[];
    final hideMaster = slide.root.getAttribute('showMasterSp') == '0';
    final hideLayoutShapes = layout?.root.getAttribute('showMasterSp') == '0';
    if (!hideMaster && !hideLayoutShapes && master != null) _tree(master!, out, decor: true);
    if (!hideMaster && layout != null) _tree(layout!, out, decor: true);
    _tree(slide, out);
    return out;
  }

  void _tree(_Part part, List<pw.Widget> out, {bool decor = false}) {
    final tree = _path(part.root, ['cSld', 'spTree']);
    if (tree != null) _shapesOf(part, tree, _Xf.emu, out, decor, 0);
  }

  void _shapesOf(_Part part, XmlElement tree, _Xf xf, List<pw.Widget> out, bool decor, int depth) {
    for (final e in tree.childElements) {
      if (++_shapes > _maxShapes) return;
      try {
        switch (e.name.local) {
          case 'grpSp':
            if (depth < 8) {
              final x = _path(e, ['grpSpPr', 'xfrm']);
              _shapesOf(part, e, x == null ? xf : xf.inside(x), out, decor, depth + 1);
            }
          case 'sp' || 'cxnSp':
            _shape(part, e, xf, out, decor);
          case 'pic':
            if (!decor || _path(e, ['nvPicPr', 'nvPr', 'ph']) == null) _picture(part, e, xf, out);
          case 'graphicFrame':
            if (!decor) _frame(part, e, xf, out);
        }
      } catch (_) {
        skipped['shape'] = (skipped['shape'] ?? 0) + 1;
      }
    }
  }

  // ---- placeholders: what a shape takes from its layout and master

  XmlElement? _findPlaceholder(_Part? in_, XmlElement ph) {
    if (in_ == null) return null;
    String norm(String? t) => switch (t) { null || 'obj' || 'body' || 'subTitle' => 'body', 'ctrTitle' => 'title', _ => t };
    final idx = ph.getAttribute('idx'), type = norm(ph.getAttribute('type'));
    XmlElement? byType;
    for (final sp in _children(_path(in_.root, ['cSld', 'spTree']), 'sp')) {
      final p = _path(sp, ['nvSpPr', 'nvPr', 'ph']);
      if (p == null) continue;
      if (idx != null && p.getAttribute('idx') == idx && (ph.getAttribute('type') == null || norm(p.getAttribute('type')) == type || p.getAttribute('type') == null)) return sp;
      if (norm(p.getAttribute('type')) == type) byType ??= sp;
    }
    return byType;
  }

  /// The shape and its ancestors in layout and master, nearest first.
  List<XmlElement> _lineage(XmlElement sp) {
    final out = [sp];
    final ph = _path(sp, ['nvSpPr', 'nvPr', 'ph']);
    if (ph != null && sp.document != layout?.doc && sp.document != master?.doc) {
      final l = _findPlaceholder(layout, ph);
      if (l != null) {
        out.add(l);
        final lph = _path(l, ['nvSpPr', 'nvPr', 'ph']) ?? ph;
        final m = _findPlaceholder(master, lph);
        if (m != null) out.add(m);
      } else {
        final m = _findPlaceholder(master, ph);
        if (m != null) out.add(m);
      }
    } else if (ph != null && sp.document == layout?.doc) {
      final m = _findPlaceholder(master, ph);
      if (m != null) out.add(m);
    }
    return out;
  }

  // ---- shapes

  void _shape(_Part part, XmlElement sp, _Xf xf, List<pw.Widget> out, bool decor) {
    final isLine = sp.name.local == 'cxnSp';
    final ph = isLine ? null : _path(sp, ['nvSpPr', 'nvPr', 'ph']);
    if (decor && ph != null) return;
    final lineage = isLine ? [sp] : _lineage(sp);
    XmlElement? xfrm;
    for (final s in lineage) {
      xfrm = _path(s, ['spPr', 'xfrm']);
      if (xfrm != null) break;
    }
    if (xfrm == null) return;
    final spPr = _child(sp, 'spPr');
    final box = (xfrm == _path(sp, ['spPr', 'xfrm']) ? xf : _Xf.emu).box(xfrm);
    if (box.w <= 0 && box.h <= 0) return;
    final geom = _path(spPr, ['prstGeom'])?.getAttribute('prst') ?? (_child(spPr, 'custGeom') != null ? 'custom' : 'rect');
    final style = _child(sp, 'style');
    final fillColor = _fillOf(spPr, style, 'fillRef');
    final lineColor = _lineOf(spPr, style);
    final lineWidth = (_num(_child(spPr, 'ln')?.getAttribute('w'), _child(style, 'lnRef') == null ? 0 : 12700) / 12700).clamp(0.0, 40.0).toDouble();
    final pdfBox = _clampBox(box);
    final children = <pw.Widget>[];
    if (isLine || geom == 'line' || geom == 'straightConnector1' || geom.startsWith('bentConnector') || geom.startsWith('curvedConnector')) {
      final c = lineColor ?? 0x000000;
      children.add(pw.Positioned(
          left: pdfBox.x,
          top: pdfBox.y,
          child: pw.CustomPaint(
            size: pdf.PdfPoint(pdfBox.w, pdfBox.h),
            painter: (canvas, size) {
              canvas
                ..setStrokeColor(pdf.PdfColor.fromInt(0xFF000000 | c))
                ..setLineWidth(lineWidth == 0 ? 1 : lineWidth);
              final y1 = box.flipV ? 0.0 : size.y, y2 = box.flipV ? size.y : 0.0;
              final x1 = box.flipH ? size.x : 0.0, x2 = box.flipH ? 0.0 : size.x;
              canvas
                ..moveTo(x1, y1)
                ..lineTo(x2, y2)
                ..strokePath();
            },
          )));
      out.addAll(children);
      return;
    }
    final text = _textOf(sp, lineage, pdfBox, ph, decor);
    final rounded = const {'roundRect', 'round1Rect', 'round2SameRect', 'snipRoundRect', 'flowChartAlternateProcess', 'flowChartTerminator'}.contains(geom);
    final plain = rounded || const {'rect', 'flowChartProcess', 'textBox', 'snip1Rect', 'snip2SameRect', 'homePlate', 'chevron'}.contains(geom);
    final ellipse = geom == 'ellipse' || geom == 'flowChartConnector';
    final drawn = plain || ellipse;
    if (!drawn && geom != 'custom' && (fillColor != null || lineWidth > 0) && text == null) skipped['shape'] = (skipped['shape'] ?? 0) + 1;
    final boxed = drawn && (fillColor != null || (lineColor != null && lineWidth > 0));
    if (!boxed && text == null) return;
    out.add(pw.Positioned(
      left: pdfBox.x,
      top: pdfBox.y,
      child: pw.Container(
        width: pdfBox.w,
        height: pdfBox.h,
        decoration: boxed
            ? pw.BoxDecoration(
                color: fillColor == null ? null : pdf.PdfColor.fromInt(0xFF000000 | fillColor),
                border: lineColor != null && lineWidth > 0 ? pw.Border.all(color: pdf.PdfColor.fromInt(0xFF000000 | lineColor), width: lineWidth) : null,
                shape: ellipse ? pw.BoxShape.circle : pw.BoxShape.rectangle,
                borderRadius: rounded ? pw.BorderRadius.circular(math.min(pdfBox.w, pdfBox.h) * 0.16) : null,
              )
            : null,
        child: text,
      ),
    ));
  }

  _Box _clampBox(_Box b) {
    double fin(double v, double lo, double hi) => v.isNaN ? lo : v.clamp(lo, hi).toDouble();
    return _Box(fin(b.x, -pageW, pageW * 2), fin(b.y, -pageH, pageH * 2), fin(b.w, 1, pageW * 3), fin(b.h, 1, pageH * 3), flipH: b.flipH, flipV: b.flipV);
  }

  int? _fillOf(XmlElement? spPr, XmlElement? style, String ref) {
    if (spPr != null) {
      if (_child(spPr, 'noFill') != null) return null;
      final solid = _child(spPr, 'solidFill');
      if (solid != null) return theme.colorOf(solid);
      final grad = _child(spPr, 'gradFill');
      if (grad != null) return theme.colorOf(_path(grad, ['gsLst', 'gs']));
      if (_child(spPr, 'blipFill') != null || _child(spPr, 'pattFill') != null) return null;
    }
    final r = _child(style, ref);
    if (r != null && r.getAttribute('idx') != '0') return theme.colorOf(r);
    return null;
  }

  int? _lineOf(XmlElement? spPr, XmlElement? style) {
    final ln = _child(spPr, 'ln');
    if (ln != null) {
      if (_child(ln, 'noFill') != null) return null;
      final solid = _child(ln, 'solidFill');
      if (solid != null) return theme.colorOf(solid);
    }
    final r = _child(style, 'lnRef');
    if (r != null && r.getAttribute('idx') != '0') return theme.colorOf(r);
    return null;
  }

  // ---- pictures

  void _picture(_Part part, XmlElement pic, _Xf xf, List<pw.Widget> out) {
    final xfrm = _path(pic, ['spPr', 'xfrm']);
    if (xfrm == null) return;
    final box = _clampBox(xf.box(xfrm));
    final embed = _path(pic, ['blipFill', 'blip'])?.attributes.where((a) => a.name.local == 'embed').map((a) => a.value).firstOrNull;
    final target = embed == null ? null : part.targets[embed];
    final data = target == null ? null : pkg.bytes(target);
    final kind = data == null || data.length > _maxPicture ? null : _pictureKind(data);
    if (kind == null) {
      skipped['picture'] = (skipped['picture'] ?? 0) + 1;
      out.add(_placeholder(box, _path(pic, ['nvPicPr', 'cNvPr'])?.getAttribute('descr') ?? ''));
      return;
    }
    // (the part of the picture that is cropped away stays out: the source rectangle is cut from the picture)
    out.add(pw.Positioned(
        left: box.x,
        top: box.y,
        child: pw.SizedBox(width: box.w, height: box.h, child: _cropped(data!, _child(_child(pic, 'blipFill'), 'srcRect'), box))));
  }

  pw.Widget _cropped(Uint8List data, XmlElement? src, _Box box) {
    final image = pw.MemoryImage(data);
    final l = _num(src?.getAttribute('l')) / 100000, t = _num(src?.getAttribute('t')) / 100000, r = _num(src?.getAttribute('r')) / 100000, b = _num(src?.getAttribute('b')) / 100000;
    if (src == null || (l == 0 && t == 0 && r == 0 && b == 0) || l + r >= 0.98 || t + b >= 0.98 || l < -1 || t < -1 || r < -1 || b < -1) {
      return pw.Image(image, fit: pw.BoxFit.fill);
    }
    final fullW = box.w / (1 - l - r), fullH = box.h / (1 - t - b);
    return pw.ClipRect(
      child: pw.OverflowBox(
        alignment: pw.Alignment.topLeft,
        minWidth: fullW,
        maxWidth: fullW,
        minHeight: fullH,
        maxHeight: fullH,
        child: pw.Transform.translate(offset: pdf.PdfPoint(-l * fullW, t * fullH), child: pw.SizedBox(width: fullW, height: fullH, child: pw.Image(image, fit: pw.BoxFit.fill))),
      ),
    );
  }

  String? _pictureKind(Uint8List d) {
    if (d.length > 8 && d[0] == 0x89 && d[1] == 0x50 && d[2] == 0x4E && d[3] == 0x47) return 'png';
    if (d.length > 3 && d[0] == 0xFF && d[1] == 0xD8) return 'jpg';
    return null;
  }

  pw.Widget _placeholder(_Box box, String label) => pw.Positioned(
        left: box.x,
        top: box.y,
        child: pw.Container(
          width: box.w,
          height: box.h,
          alignment: pw.Alignment.center,
          padding: const pw.EdgeInsets.all(4),
          decoration: pw.BoxDecoration(color: const pdf.PdfColor(0.94, 0.94, 0.94), border: pw.Border.all(color: const pdf.PdfColor(0.7, 0.7, 0.7), width: 0.75)),
          child: label.isEmpty ? null : pw.Text(label.length > 300 ? label.substring(0, 300) : label, style: _plainStyle(12), textAlign: pw.TextAlign.center),
        ),
      );

  pw.TextStyle _plainStyle(double size, {pdf.PdfColor? color, bool bold = false}) =>
      pw.TextStyle(font: fonts.of('sans', bold, false), fontFallback: [?fonts.of('symbols', bold, false)], fontSize: size, color: color ?? const pdf.PdfColor(0.3, 0.3, 0.3));

  // ---- tables and what cannot be drawn

  void _frame(_Part part, XmlElement frame, _Xf xf, List<pw.Widget> out) {
    final xfrm = _child(frame, 'xfrm');
    if (xfrm == null) return;
    final box = _clampBox(xf.box(xfrm));
    final tbl = _path(frame, ['graphic', 'graphicData', 'tbl']);
    if (tbl == null) {
      final props = _path(frame, ['nvGraphicFramePr', 'cNvPr']);
      final uri = _path(frame, ['graphic', 'graphicData'])?.getAttribute('uri') ?? '';
      var label = props?.getAttribute('descr') ?? '';
      if (label.isEmpty) label = props?.getAttribute('name') ?? '';
      if (uri.endsWith('/chart')) {
        skipped['chart'] = (skipped['chart'] ?? 0) + 1;
      } else {
        skipped['shape'] = (skipped['shape'] ?? 0) + 1;
      }
      out.add(_placeholder(box, label));
      return;
    }
    final cols = [for (final c in _children(_child(tbl, 'tblGrid'), 'gridCol')) _num(c.getAttribute('w'))];
    final rows = _children(tbl, 'tr').take(200).toList();
    if (cols.isEmpty || rows.isEmpty || cols.length > 60) return;
    final total = cols.fold(0.0, (a, b) => a + b);
    if (total <= 0) return;
    final widths = [for (final c in cols) c / total * box.w];
    final rowsH = [for (final r in rows) _num(r.getAttribute('h')) / 12700];
    final scaleH = rowsH.fold(0.0, (a, b) => a + b) <= 0 ? 1.0 : box.h / rowsH.fold(0.0, (a, b) => a + b);
    final tableRows = <pw.TableRow>[];
    for (var r = 0; r < rows.length; r++) {
      final cells = _children(rows[r], 'tc').toList();
      tableRows.add(pw.TableRow(children: [
        for (var c = 0; c < cols.length; c++)
          if (c < cells.length) _cell(cells[c], widths[c], math.max(rowsH[r] * (scaleH.isFinite ? math.min(scaleH, 1.0) : 1.0), 8)) else pw.SizedBox(width: widths[c]),
      ]));
    }
    out.add(pw.Positioned(
      left: box.x,
      top: box.y,
      child: pw.SizedBox(
        width: box.w,
        child: pw.Table(
          border: pw.TableBorder.all(color: const pdf.PdfColor(0.6, 0.6, 0.6), width: 0.6),
          columnWidths: {for (var c = 0; c < widths.length; c++) c: pw.FixedColumnWidth(widths[c])},
          children: tableRows,
        ),
      ),
    ));
  }

  pw.Widget _cell(XmlElement tc, double width, double minHeight) {
    final tcPr = _child(tc, 'tcPr');
    final fill = tcPr == null ? null : theme.colorOf(_child(tcPr, 'solidFill'));
    final body = _child(tc, 'txBody');
    final text = body == null ? null : _paragraphs(body, const [], null, 18, width - 8);
    return pw.Container(
      width: width,
      constraints: pw.BoxConstraints(minHeight: minHeight),
      padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      color: fill == null ? null : pdf.PdfColor.fromInt(0xFF000000 | fill),
      child: text,
    );
  }

  // ---- text

  /// The text of the shape as a widget (null when it has none).
  pw.Widget? _textOf(XmlElement sp, List<XmlElement> lineage, _Box box, XmlElement? ph, bool decor) {
    final body = _child(sp, 'txBody');
    if (body == null) return null;
    final ps = _children(body, 'p').toList();
    if (!ps.any((p) => _paragraphText(p).trim().isNotEmpty)) return null;
    String? bodyPr(String name) {
      for (final s in lineage) {
        final v = _path(s, ['txBody', 'bodyPr'])?.getAttribute(name);
        if (v != null) return v;
      }
      return null;
    }

    final left = _num(bodyPr('lIns'), 91440) / 12700, right = _num(bodyPr('rIns'), 91440) / 12700, top = _num(bodyPr('tIns'), 45720) / 12700, bottom = _num(bodyPr('bIns'), 45720) / 12700;
    final anchor = bodyPr('anchor');
    final fit = _path(_path(lineage.first, ['txBody', 'bodyPr']), ['normAutofit'])?.getAttribute('fontScale');
    final scale = fit == null ? 1.0 : (_num(fit, 100000) / 100000).clamp(0.2, 1.0).toDouble();
    final styleKind = switch (ph?.getAttribute('type')) { 'title' || 'ctrTitle' => 'titleStyle', 'dt' || 'ftr' || 'sldNum' => 'otherStyle', null => ph == null ? 'otherStyle' : 'bodyStyle', _ => 'bodyStyle' };
    final textW = math.max(box.w - left - right, 10.0);
    final content = _paragraphs(body, lineage, styleKind, 18, textW, scale: scale);
    if (title.isEmpty && (ph?.getAttribute('type') == 'title' || ph?.getAttribute('type') == 'ctrTitle')) title = ps.map(_paragraphText).join(' ').trim();
    return pw.Padding(
      padding: pw.EdgeInsets.fromLTRB(left, top, right, bottom),
      child: pw.Align(alignment: switch (anchor) { 'ctr' => pw.Alignment.centerLeft, 'b' => pw.Alignment.bottomLeft, _ => pw.Alignment.topLeft }, child: content),
    );
  }

  pw.Widget _paragraphs(XmlElement body, List<XmlElement> lineage, String? styleKind, double defaultSize, double width, {double scale = 1}) {
    final styleRoot = styleKind == null ? null : _path(master?.root, ['txStyles', styleKind]);
    final defaults = _child(presentation.root, 'defaultTextStyle');
    final widgets = <pw.Widget>[];
    final counters = List<int>.filled(10, 0);
    var chars = 0;
    var first = true;
    for (final p in _children(body, 'p')) {
      if (widgets.length >= 300 || chars > 60000) break;
      final pPr = _child(p, 'pPr');
      final lvl = (int.tryParse(pPr?.getAttribute('lvl') ?? '') ?? 0).clamp(0, 8);
      final name = 'lvl${lvl + 1}pPr';
      final chain = <XmlElement>[
        ?pPr,
        for (final s in lineage) ?_child(_path(s, ['txBody', 'lstStyle']), name),
        ?_child(styleRoot, name),
        ?_child(defaults, name),
      ];
      String? attr(String n) {
        for (final c in chain) {
          final v = c.getAttribute(n);
          if (v != null) return v;
        }
        return null;
      }

      XmlElement? childOf(List<String> names) {
        for (final c in chain) {
          for (final n in names) {
            final e = _child(c, n);
            if (e != null) return e;
          }
        }
        return null;
      }

      // the properties of a run: its own, then the paragraph's defaults down the chain
      final defRPrs = [for (final c in chain) ?_child(c, 'defRPr')];
      String? rAttr(XmlElement? rPr, String n) {
        final v = rPr?.getAttribute(n);
        if (v != null) return v;
        for (final d in defRPrs) {
          final v = d.getAttribute(n);
          if (v != null) return v;
        }
        return null;
      }

      XmlElement? rChild(XmlElement? rPr, String n) {
        final v = _child(rPr, n);
        if (v != null) return v;
        for (final d in defRPrs) {
          final v = _child(d, n);
          if (v != null) return v;
        }
        return null;
      }

      final spans = <pw.InlineSpan>[];
      double paraSize = 0;
      for (final r in p.childElements) {
        if (r.name.local == 'br') {
          spans.add(pw.TextSpan(text: '\n'));
          continue;
        }
        if (r.name.local != 'r' && r.name.local != 'fld') continue;
        final t = _child(r, 't')?.innerText ?? '';
        if (t.isEmpty) continue;
        chars += t.length;
        final rPr = _child(r, 'rPr');
        final size = (_num(rAttr(rPr, 'sz'), defaultSize * 100) / 100 * scale).clamp(2.0, 400.0).toDouble();
        paraSize = math.max(paraSize, size);
        final bold = rAttr(rPr, 'b') == '1' || rAttr(rPr, 'b') == 'true', italic = rAttr(rPr, 'i') == '1' || rAttr(rPr, 'i') == 'true';
        final face = (rChild(rPr, 'latin')?.getAttribute('typeface') ?? '').toLowerCase();
        final kind = RegExp(r'mono|courier|consolas|code|menlo').hasMatch(face) ? 'mono' : (RegExp(r'times|georgia|cambria|garamond|serif|book|palatino|minion').hasMatch(face) && !face.contains('sans') ? 'serif' : 'sans');
        final color = theme.colorOf(rChild(rPr, 'solidFill')) ?? theme.colorOf(_syntheticTx1()) ?? 0;
        final base = rAttr(rPr, 'baseline');
        final shift = base == null ? 0.0 : _num(base) / 100000;
        final u = rAttr(rPr, 'u'), strike = rAttr(rPr, 'strike');
        spans.add(pw.TextSpan(
          text: t,
          baseline: size * shift * 0.9,
          style: pw.TextStyle(
            font: fonts.of(kind, bold, italic),
            fontFallback: [?fonts.of('symbols', bold, italic)],
            fontSize: shift == 0 ? size : size * 0.7,
            color: pdf.PdfColor.fromInt(0xFF000000 | color),
            decoration: pw.TextDecoration.combine([
              if (u != null && u != 'none') pw.TextDecoration.underline,
              if (strike != null && strike != 'noStrike') pw.TextDecoration.lineThrough,
            ]),
          ),
        ));
      }
      if (paraSize == 0) {
        final endSize = _num(rAttr(_child(p, 'endParaRPr'), 'sz'), defaultSize * 100) / 100 * scale;
        paraSize = endSize.clamp(2.0, 400.0).toDouble();
      }
      final marL = _num(attr('marL')) / 12700, indent = _num(attr('indent')) / 12700;
      final algn = attr('algn');
      final align = switch (algn) { 'ctr' => pw.TextAlign.center, 'r' => pw.TextAlign.right, 'just' => pw.TextAlign.justify, _ => pw.TextAlign.left };
      // bullets: a character, a number or none
      String? bullet;
      final bu = childOf(['buNone', 'buChar', 'buAutoNum', 'buBlip']);
      if (spans.isEmpty) {
        counters.fillRange(lvl, 10, 0);
      } else if (bu?.name.local == 'buChar') {
        final font = (childOf(['buFont'])?.getAttribute('typeface') ?? '').toLowerCase();
        final ch = bu!.getAttribute('char') ?? '•';
        bullet = font.contains('wingdings') || font.contains('symbol') || ch.isEmpty ? '•' : ch;
        counters.fillRange(lvl + 1, 10, 0);
      } else if (bu?.name.local == 'buAutoNum') {
        counters.fillRange(lvl + 1, 10, 0);
        counters[lvl] = counters[lvl] == 0 ? (int.tryParse(bu!.getAttribute('startAt') ?? '') ?? 1) : counters[lvl] + 1;
        final n = counters[lvl];
        final type = bu!.getAttribute('type') ?? 'arabicPeriod';
        String letters(int n, bool upper) => String.fromCharCode((upper ? 65 : 97) + (n - 1) % 26);
        bullet = type.startsWith('alphaUc') ? letters(n, true) : (type.startsWith('alphaLc') ? letters(n, false) : '$n');
        bullet += type.endsWith('ParenBoth') ? ')' : (type.endsWith('ParenR') ? ')' : '.');
      } else {
        counters.fillRange(lvl, 10, 0);
      }
      double spacing(XmlElement? e, double size) {
        if (e == null) return 0;
        final pts = _child(e, 'spcPts'), pct = _child(e, 'spcPct');
        if (pts != null) return _num(pts.getAttribute('val')) / 100;
        if (pct != null) return _num(pct.getAttribute('val')) / 100000 * size * 1.2;
        return 0;
      }

      final lnPct = _num(_child(childOf(['lnSpc']), 'spcPct')?.getAttribute('val'), 100000) / 100000;
      final lineSpacing = ((lnPct - 1) * paraSize * 1.15).clamp(-paraSize * 0.4, paraSize * 2).toDouble();
      final before = first ? 0.0 : spacing(childOf(['spcBef']), paraSize), after = spacing(childOf(['spcAft']), paraSize);
      first = false;
      pw.Widget line = spans.isEmpty
          ? pw.SizedBox(height: paraSize * 1.2)
          : pw.RichText(textAlign: align, text: pw.TextSpan(style: pw.TextStyle(lineSpacing: lineSpacing, fontSize: paraSize), children: spans));
      final lead = math.max(marL + indent, 0.0), hang = math.max(-indent, 0.0);
      if (bullet != null) {
        final first0 = spans.first;
        final bulletStyle = first0 is pw.TextSpan ? first0.style : null;
        line = pw.Padding(
          padding: pw.EdgeInsets.only(left: lead),
          child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.SizedBox(width: hang > 0 ? hang : paraSize * 0.9, child: pw.Text(bullet, style: bulletStyle?.copyWith(decoration: pw.TextDecoration.none))),
            pw.Expanded(child: line),
          ]),
        );
      } else if (marL > 0) {
        line = pw.Padding(padding: pw.EdgeInsets.only(left: marL), child: line);
      }
      if (before > 0 || after > 0) line = pw.Padding(padding: pw.EdgeInsets.only(top: before, bottom: after), child: line);
      widgets.add(line);
    }
    return pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, mainAxisSize: pw.MainAxisSize.min, children: widgets);
  }

  XmlElement? _tx1;
  XmlElement _syntheticTx1() => _tx1 ??= XmlDocument.parse('<a:solidFill xmlns:a="x"><a:schemeClr val="tx1"/></a:solidFill>').rootElement;
}

extension on XmlElement? {
  R? let<R>(R? Function(XmlElement) f) => this == null ? null : f(this!);
}
