// (the place to draw formulas in is the app's, asked for once; it does not go away while the pages are laid out)
// ignore_for_file: use_build_context_synchronously
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:pdf/pdf.dart' as pw;
import 'package:pdf/widgets.dart' as pw_widgets;
import 'package:pdf_overlay/pdf_overlay.dart';
import 'package:pdfrx/pdfrx.dart' show PdfDocument;

import '../ai/origin.dart';
import '../data/note_repository.dart';
import '../editor/text_box_editing.dart';
import '../l10n/dates.dart';
import '../l10n/language.dart';
import '../markdown/markdown_pdf.dart';
import '../markdown/math_images.dart';
import '../markdown/pdf_text_fonts.dart';
import 'package:notation_content/models/authorship.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/models/ink_link.dart';
import 'package:notation_content/models/layers.dart';
import 'package:notation_content/models/page_background.dart';
import '../models/pdf_models.dart';
import '../painters/canvas_painters.dart';
import '../pdf/pdf_content_editor.dart';
import '../pdf/pdf_forms.dart';
import '../pdf/pdf_links.dart';
import '../pdf/pdf_page_loader.dart' show loadPdfLinks;
import '../pdf/pdf_pages.dart';
import '../widgets/document_sheet.dart';
import '../ink/ink_looks.dart';
import 'export_scene.dart';
import 'pdf_brush.dart';
import 'pdf_ink_text.dart';
import 'pdf_label.dart';

/// A colour for the PDF; [opacity] replaces the colour's own alpha when given.
pw.PdfColor pdfColor(Color c, [double? opacity]) => pw.PdfColor(c.r, c.g, c.b, opacity ?? c.a);

/// The PDF's blend mode for a layer's [LayerBlend].
pw.PdfBlendMode pdfBlendOf(LayerBlend b) => switch (b) {
      LayerBlend.normal => pw.PdfBlendMode.normal,
      LayerBlend.multiply => pw.PdfBlendMode.multiply,
      LayerBlend.screen => pw.PdfBlendMode.screen,
      LayerBlend.overlay => pw.PdfBlendMode.overlay,
      LayerBlend.softLight => pw.PdfBlendMode.softLight,
      LayerBlend.darken => pw.PdfBlendMode.darken,
      LayerBlend.lighten => pw.PdfBlendMode.lighten,
      LayerBlend.colorDodge => pw.PdfBlendMode.colorDodge,
      LayerBlend.colorBurn => pw.PdfBlendMode.colorBurn,
      LayerBlend.difference => pw.PdfBlendMode.difference,
    };

/// The least height of a text box in the PDF: the height it has in the editor
/// when that is known, else what it was pulled to (0: as tall as its text).
double exportBoxHeight(double pulledTo, double? shown) => math.max(pulledTo, shown ?? 0);

/// One PDF export: the text under the handwriting, and what is told when. The pages are laid out first; what the handwriting says is
/// read after that ([readInk]) and only put into the pages when the PDF is written, so the slow part, the reading, does not need the
/// editor: an automation lets the note be left (or closed) once [prepared] is called.
class PdfExportRun {
  /// What the handwriting says (null: no text under it).
  final PdfInkText? ink;

  /// Called once the editor is no longer needed (the pages are laid out).
  final void Function()? prepared;

  /// Called when the pages are laid out, before the handwriting is read (the editor's spinner goes then for an automation's export).
  final void Function()? laidOut;

  final List<({int page, List<DrawingStroke> strokes, Set<DrawingStroke> hidden, List<InkTextLine> lines})> _pending = [];

  PdfExportRun(this.ink, {this.prepared, this.laidOut});

  /// The same export again with the same readings (the second try after the first could not be done).
  PdfExportRun again() => PdfExportRun(ink, prepared: prepared, laidOut: laidOut);

  /// The lines of text for the handwriting [strokes] of [page]: empty now, filled by [readInk].
  List<InkTextLine> inkFor(int page, List<DrawingStroke> strokes, {Set<DrawingStroke> hidden = const {}}) {
    final lines = <InkTextLine>[];
    if (ink != null && strokes.isNotEmpty) _pending.add((page: page, strokes: strokes, hidden: hidden, lines: lines));
    return lines;
  }

  /// Tells that the editor is no longer needed, and reads the handwriting of the pages laid out.
  Future<void> readInk() async {
    final done = prepared;
    if (done != null) done();
    final text = ink;
    if (text == null) return;
    for (final p in _pending) {
      p.lines.addAll(await text.pageLines(p.page, p.strokes, hidden: p.hidden));
    }
  }
}

/// What went wrong with a PDF export, said so that a person can read it.
class PdfExportException implements Exception {
  final String message;
  PdfExportException(this.message);
  @override
  String toString() => message;
}

/// Builds the annotation page for [i], or null if it has none and no
/// [background] (page image for the rasterised export) was given.
Future<pw_widgets.Page?> buildOverlayPage(ExportScene scene, int i, PdfExportRun run,
    {Uint8List? background, bool blank = false, bool skipEmpty = false, bool commentsAsAnnotations = false}) async {
  await PdfTextFonts.load(); // (the text is set in embedded fonts, not the PDF standard ones)
  var highlights = scene.highlights[i] ?? [];
  // (what is on a hidden layer is left out)
  var boxes = (scene.textBoxes[i] ?? [])
      .where((b) => b.controller.text.trim().isNotEmpty && scene.layers.byId(b.layer).visible)
      .toList();
  if (commentsAsAnnotations) {
    // comments go into the PDF as comments (see _pdfComments): not drawn as well
    final ids = scene.commentBoxIds;
    highlights = highlights.where((h) => h.commentBox == null || !ids.contains(h.commentBox)).toList();
    boxes = boxes.where((b) => !ids.contains(b.id)).toList();
  }
  // (handwriting that is shown as text is printed as that text: the scene's strokes have none of its lines)
  final texts = scene.textsOf(i);
  final drawn = Set<DrawingStroke>.identity()..addAll(scene.strokes[i] ?? const []);
  final hidden = Set<DrawingStroke>.identity()..addAll([if (texts.isNotEmpty) for (final st in scene.allStrokes[i] ?? const <DrawingStroke>[]) if (!drawn.contains(st)) st]);
  // (the lines of the shown layers, in the order of the layers, with a see-through layer's opacity in their colour)
  final strokes = scene.layers.forExport((scene.strokes[i] ?? []).where((st) => st.points.length >= 2));
  final sensitivity =
      scene.sensitivity; // (as the pages on the screen have it)
  final shownStroke = {
    for (final st in scene.allStrokes[i] ?? const <DrawingStroke>[]) st.id: st,
  };
  final pictures = <(ImageItem, Uint8List)>[];
  for (final m in scene.images[i] ?? const <ImageItem>[]) {
    if (!scene.layers.byId(m.layer).visible) continue;
    final file = File(m.path);
    if (await file.exists()) pictures.add((m, await file.readAsBytes()));
  }
  if (blank && skipEmpty && !scene.isDocumentPage(i) && highlights.isEmpty && boxes.isEmpty && strokes.isEmpty &&
      pictures.isEmpty && texts.isEmpty) {
    return null;
  }
  // (a page added to the PDF has the paper's lines drawn on it, over the empty page of the file)
  final paper = blank || scene.nativePages.contains(i);
  if (!blank && background == null && highlights.isEmpty && boxes.isEmpty && strokes.isEmpty &&
      pictures.isEmpty && texts.isEmpty && !(paper && scene.background != PageBackground.blank)) {
    return null;
  }
  final documentPage = blank && scene.isDocumentPage(i);
  // (what the assistant made reads differently in an export: see originForExport)
  final footnotes = await scene.originNotes?.call();
  final written = documentPage ? originCopy(scene.document, footnotes) : scene.document;
  // Helvetica is not Flutter's font: leave room in case the text runs longer
  final pageHeight = documentPage ? scene.basePageHeight : scene.pageHeight(i);
  if (!scene.alive()) return null;
  // formulas are drawn as pictures first (the PDF cannot typeset LaTeX)
  final host = scene.host(); // (without a place to draw them, formulas are written out as they are)
  final docMath = documentPage && host != null
      ? await renderMathImages(host, mathIn([written.text]), fontSize: DocumentSheet.fontSize)
      : MathImages.empty;
  if (!scene.alive()) return null;
  final boxMath = <TextBoxWidgetModel, MathImages>{
    for (final box in boxes)
      box: host == null ? MathImages.empty : await renderMathImages(host, mathIn([box.controller.text]), fontSize: box.fontSize, color: box.style.textColor),
  };
  // what the handwriting says, as text under it that a PDF viewer can select (not what is on a hidden layer): read after the pages
  // are laid out (see PdfExportRun), and put in when the PDF is written
  final inkLines = run.inkFor(i, [for (final st in scene.allStrokes[i] ?? const <DrawingStroke>[]) if (scene.layers.byId(st.layer).visible) st], hidden: hidden);
  final lookMath = <PlacedLook, MathImages>{
    for (final p in texts)
      p: host == null ? MathImages.empty : await renderMathImages(host, _lookFormulas(p.look.text), fontSize: _lookSize, color: p.color),
  };
  // (pictures, lines and boxes lie over each other by their layers: see PageStacking)
  final stacking = PageStacking(
    scene.layers,
    pictures: {for (final p in pictures) scene.layers.indexOf(p.$1.layer)},
    ink: {for (final st in strokes) scene.layers.indexOf(st.layer)},
    boxes: {for (final b in boxes) scene.layers.indexOf(b.layer)},
  );
  final usualPictures = [for (final p in pictures) if (stacking.isUsualFor(StackKind.picture, scene.layers.indexOf(p.$1.layer))) p];
  final usualStrokes = [for (final st in strokes) if (stacking.isUsualFor(StackKind.ink, scene.layers.indexOf(st.layer))) st];
  final usualBoxes = [for (final b in boxes) if (stacking.isUsualFor(StackKind.box, scene.layers.indexOf(b.layer))) b];
  List<pw_widgets.Widget> picturesOf(Iterable<(ImageItem, Uint8List)> list) => [
    for (final (m, bytes) in list)
        pw_widgets.Positioned(
          left: m.position.dx,
          top: m.position.dy,
          child: pw_widgets.Opacity(
            opacity: scene.layers.byId(m.layer).opacity,
            child: pw_widgets.Image(pw_widgets.MemoryImage(bytes), width: m.size.width, height: m.size.height, fit: pw_widgets.BoxFit.fill),
          ),
        ),
  ];
  pw_widgets.Widget strokesOf(List<DrawingStroke> list) => pw_widgets.Positioned(
          left: 0,
          top: 0,
          child: pw_widgets.Builder(builder: (pw_widgets.Context context) {
            final document = context.document; // (a gradient is an object of the document)
            final labelFonts = PdfLabelFonts(document); // (so is a font)
            return pw_widgets.CustomPaint(
            size: pw.PdfPoint(scene.paperWidth, pageHeight),
            painter: (pw.PdfGraphics canvas, pw.PdfPoint size) {
              var blendNow = LayerBlend.normal;
              for (final st in list) {
              // a layer laid over the others by a blend mode: its lines are drawn with it (a clipped layer is not clipped here: the strokes are drawn one by one into one painter, and a clip to the lines of another layer needs those lines as a soft mask over a group of their own, which the pdf package does not offer)
              final blend = scene.layers.byId(st.layer).blend;
              if (blend != blendNow) {
                canvas.setGraphicState(pw.PdfGraphicState(blendMode: pdfBlendOf(blend)));
                blendNow = blend;
              }
              // a line of a brush (the roller, a brush of an extension): the pieces of its shape (made from the line as it is in
              // the note, which knows its shape already: a see-through layer's line is a copy, with the same points)
                final shape = st.brush == penBrushId ? null : brushShape(shownStroke[st.id] ??st);
                if (shape != null) {
                drawBrushOnPdf(canvas, size.y, st, shape);
                drawLabelOnPdf (canvas, size.y, st, labelFonts);
                continue;
              }
              // a line of the pen, thicker where it pressed harder, as on the screen
              if(drawsWithPressure(st, sensitivity)) {
                drawPressureLineOnPdf ( canvas, size.y, st,
                  pressureHalfWidths(st, sensitivity));
                  drawLabelOnPdf(canvas, size.y, st, labelFonts);
                  continue;
                }
                void trace() {
                  // PDF y axis points up, canvas y axis points down
                  canvas.moveTo(st.points.first.dx, size.y - st.points.first.dy);
                  for (final pt in st.points.skip(1)) {
                    canvas.lineTo(pt.dx, size.y - pt.dy);
                  }
                }

                final fill = st.fill;
                if (fill != null && st.isClosed) {
                  final gradient = st.gradient;
                  if (gradient != null) {
                    // the inside is the clip, and the gradient is laid over all of it (the PDF has no alpha in a colour: the
                    // two colours share the mean of their opacities)
                    final bounds = Path()..addPolygon(st.points, true);
                    final box = bounds.getBounds();
                    final centre = box.center;
                    final colours = [pw.PdfColor(fill.r, fill.g, fill.b), pw.PdfColor(gradient.end.r, gradient.end.g, gradient.end.b)];
                    pw.PdfPoint at(Offset o) => pw.PdfPoint(o.dx, size.y - o.dy);
                    final (from, to) = gradient.line(box);
                    final shading = gradient.radial
                        ? pw.PdfShading(document,
                            shadingType: pw.PdfShadingType.radial,
                            function: pw.PdfBaseFunction.colorsAndStops(document, colours),
                            start: at(centre),
                            end: at(centre),
                            radius0: 0,
                            radius1: math.max(1.0, math.sqrt(box.width * box.width + box.height * box.height) / 2),
                            extendStart: true,
                            extendEnd: true)
                        : pw.PdfShading(document,
                            shadingType: pw.PdfShadingType.axial,
                            function: pw.PdfBaseFunction.colorsAndStops(document, colours),
                            start: at(from),
                            end: at(to),
                            extendStart: true,
                            extendEnd: true);
                    canvas
                      ..saveContext()
                      ..setGraphicState(pw.PdfGraphicState(opacity: (fill.a + gradient.end.a) / 2));
                    trace();
                    canvas
                      ..clipPath()
                      ..applyShader(shading)
                      ..restoreContext();
                  } else {
                    canvas
                      ..saveContext()
                      ..setGraphicState(pw.PdfGraphicState(opacity: fill.a))
                      ..setFillColor(pw.PdfColor(fill.r, fill.g, fill.b));
                    trace();
                    canvas
                      ..fillPath()
                      ..restoreContext();
                  }
                }
                canvas
                  ..saveContext()
                  ..setGraphicState(pw.PdfGraphicState(
                      strokeOpacity: st.color.a, opacity: st.color.a))
                  ..setStrokeColor(pw.PdfColor(st.color.r, st.color.g, st.color.b))
                  ..setLineWidth(st.width)
                  ..setLineCap(pw.PdfLineCap.round)
                  ..setLineJoin(pw.PdfLineJoin.round);
                if (st.dash == StrokeDash.dashed) {
                  canvas.setLineDashPattern([math.max(8.0, st.width * 3.5), math.max(6.0, st.width * 2.5)]);
                } else if (st.dash == StrokeDash.dotted) {
                  canvas.setLineDashPattern([0.1, math.max(5.0, st.width * 2.2)]);
                }
                trace();
                canvas
                  ..strokePath()
                  ..restoreContext();
                drawLabelOnPdf(canvas, size.y, st, labelFonts);
              }
              if (blendNow != LayerBlend.normal) canvas.setGraphicState(pw.PdfGraphicState(blendMode: pw.PdfBlendMode.normal));
            },
          );
          }),
        );
  List<pw_widgets.Widget> boxesOf(Iterable<TextBoxWidgetModel> list) => [
      ...list.map((box) => pw_widgets.Positioned(
            left: box.position.dx,
            top: box.position.dy,
            child: pw_widgets.Opacity(
              opacity: scene.layers.byId(box.layer).opacity,
              child: pw_widgets.Container(
              width: box.size.width,
              // as tall as the box is in the editor (what it was pulled to, or its text),
              // and taller only if the text needs it
              constraints: pw_widgets.BoxConstraints(minHeight: exportBoxHeight(box.size.height, scene.shownHeightOf(box))),
              padding: const pw_widgets.EdgeInsets.all(8),
              decoration: pw_widgets.BoxDecoration(
                color: box.style.opacity <= 0 ? null : pdfColor(box.style.background, box.style.opacity),
                border: box.style.borderWidth <= 0
                    ? null
                    : pw_widgets.Border.all(color: pdfColor(box.style.borderColor), width: box.style.borderWidth),
                borderRadius: pw_widgets.BorderRadius.circular(box.style.radius),
              ),
              child: markdownToPdf(originCopy(box.controller, footnotes), box.fontSize,
                  math: boxMath[box]!, color: pdfColor(box.style.textColor), citations: scene.citationsOf(box.controller.text)),
            ),
            ),
          )),
  ];
  final under = <pw_widgets.Widget>[
      if (blank)
        pw_widgets.Positioned(
          left: 0,
          top: 0,
          child: pw_widgets.Container(
              width: scene.paperWidth,
              height: pageHeight,
              color: pw.PdfColors.white),
        ),
      if (paper && scene.background != PageBackground.blank)
        pw_widgets.Positioned(
          left: 0,
          top: 0,
          child: pw_widgets.CustomPaint(
            size: pw.PdfPoint(scene.paperWidth, pageHeight),
            painter: (pw.PdfGraphics canvas, pw.PdfPoint size) {
              canvas
                ..setStrokeColor(pw.PdfColor.fromInt(paperInk(scene.background).toARGB32()))
                ..setLineWidth(1);
              for (final (from, to) in paperLines(scene.background, Size(size.x, size.y))) {
                // PDF y axis points up, canvas y axis points down
                canvas
                  ..moveTo(from.dx, size.y - from.dy)
                  ..lineTo(to.dx, size.y - to.dy)
                  ..strokePath();
              }
              final dots = paperDots(scene.background, Size(size.x, size.y));
              if (dots.isNotEmpty) {
                canvas.setFillColor(pw.PdfColor.fromInt(paperDotColor.toARGB32()));
                for (final d in dots) {
                  canvas
                    ..drawEllipse(d.dx, size.y - d.dy, 1.2, 1.2)
                    ..fillPath();
                }
              }
            },
          ),
        ),
  ];
  final over = <pw_widgets.Widget>[
      if (background != null)
        pw_widgets.Positioned(
          left: 0,
          top: 0,
          child: pw_widgets.Image(pw_widgets.MemoryImage(background),
              width: scene.paperWidth, height: pageHeight, fit: pw_widgets.BoxFit.fill),
        ),
      ...picturesOf(usualPictures),
      if (highlights.isNotEmpty)
        pw_widgets.Positioned(
          left: 0,
          top: 0,
          child: pw_widgets.CustomPaint(
            size: pw.PdfPoint(scene.paperWidth, pageHeight),
            painter: (pw.PdfGraphics canvas, pw.PdfPoint size) {
              for (final h in highlights) {
                // PDF colours carry no alpha: use opacity + multiply so the
                // text under the highlight stays visible
                canvas
                  ..saveContext()
                  ..setGraphicState(pw.PdfGraphicState(
                      opacity: h.color.a, blendMode: pw.PdfBlendMode.multiply))
                  ..setFillColor(pw.PdfColor(h.color.r, h.color.g, h.color.b))
                  ..drawRect(h.rect.left, size.y - h.rect.bottom, h.rect.width, h.rect.height)
                  ..fillPath()
                  ..restoreContext();
              }
            },
          ),
        ),
      if (usualStrokes.isNotEmpty) strokesOf(usualStrokes),
      for (final p in texts) _lookOnPdf(p, lookMath[p]!, scene.layers.byId(p.strokes.first.layer).opacity),
      ...boxesOf(usualBoxes),
      if (run.ink != null)
        pw_widgets.Positioned(
          left: 0,
          top: 0,
          child: pw_widgets.Builder(builder: (pw_widgets.Context context) {
            if (inkLines.isEmpty) return pw_widgets.SizedBox();
            final font = pw.PdfFont.helvetica(context.document);
            return pw_widgets.CustomPaint(
              size: pw.PdfPoint(scene.paperWidth, pageHeight),
              painter: (pw.PdfGraphics canvas, pw.PdfPoint size) => drawInkText(canvas, size.y, inkLines, font),
            );
          }),
        ),
      // handwriting that is a link to a web address is one in the PDF too (a link to a note or a page has nothing to point at there)
      for (final (box, link) in inkLinkRects([...strokes, ...scene.layers.forExport(hidden)]))
        if (link.webAddress != null)
          pw_widgets.Positioned(
            left: box.left,
            top: box.top,
            child: pw_widgets.UrlLink(destination: link.webAddress.toString(), child: pw_widgets.SizedBox(width: math.max(1, box.width), height: math.max(1, box.height))),
          ),
      // (the parts that lie over those by their layers)
      for (final part in stacking.above) ...switch (part.kind) {
        StackKind.picture => picturesOf([for (final p in pictures) if (scene.layers.indexOf(p.$1.layer) == part.layer) p]),
        StackKind.ink => [strokesOf([for (final st in strokes) if (scene.layers.indexOf(st.layer) == part.layer) st])],
        StackKind.box => boxesOf([for (final b in boxes) if (scene.layers.indexOf(b.layer) == part.layer) b]),
      },
  ];
  if (documentPage) {
    // (the written document is set in pages, as it is on the screen: what does not fit on one goes on the next; what is drawn on the
    // page lies on the first)
    return pw_widgets.MultiPage(
      pageTheme: pw_widgets.PageTheme(
        pageFormat: pw.PdfPageFormat(scene.paperWidth, pageHeight),
        margin: pw_widgets.EdgeInsets.fromLTRB(scene.marginLeft, scene.marginTop, scene.marginRight, scene.marginBottom),
        buildBackground: (_) => pw_widgets.FullPage(ignoreMargins: true, child: pw_widgets.Stack(children: under)),
        buildForeground: (context) => context.pageNumber == 1 ? pw_widgets.FullPage(ignoreMargins: true, child: pw_widgets.Stack(children: over)) : pw_widgets.SizedBox(),
      ),
      build: (_) => markdownBlocksToPdf(written, DocumentSheet.fontSize,
          math: docMath, citations: scene.citationsOf(scene.document.text), bibliography: true),
    );
  }
  return pw_widgets.Page(
    pageFormat: pw.PdfPageFormat(scene.paperWidth, pageHeight),
    margin: pw_widgets.EdgeInsets.zero,
    build: (_) => pw_widgets.Stack(children: [...under, ...over]),
  );
}


/// The size handwriting shown as text is set at before it is fitted into its box.
const _lookSize = 20.0;

final _lookMathSpan = RegExp(r'\$\$([^$]+)\$\$|\$([^$]+)\$');

/// The formulas of a shown text, as [renderMathImages] takes them.
Set<(String, bool)> _lookFormulas(String text) => {
      for (final line in text.trim().split('\n'))
        for (final m in _lookMathSpan.allMatches(line.trim())) (m[1] ?? m[2]!, m.start == 0 && m.end == line.trim().length),
    };

/// Handwriting shown as text: its reading where the ink was, fitted into the same box.
pw_widgets.Widget _lookOnPdf(PlacedLook p, MathImages math, double opacity) {
  final style = pdfTextStyle(null).copyWith(fontSize: _lookSize, color: pdfColor(p.color, 1));
  pw_widgets.Widget line(String l) {
    final spans = <pw_widgets.InlineSpan>[];
    var at = 0;
    for (final m in _lookMathSpan.allMatches(l)) {
      if (m.start > at) spans.add(pw_widgets.TextSpan(text: l.substring(at, m.start)));
      final picture = math.of(m[1] ?? m[2]!, display: m.start == 0 && m.end == l.length);
      spans.add(picture == null
          ? pw_widgets.TextSpan(text: m[0])
          : pw_widgets.WidgetSpan(baseline: -picture.height * 0.25, child: pw_widgets.Image(pw_widgets.MemoryImage(picture.png), width: picture.width, height: picture.height)));
      at = m.end;
    }
    if (at < l.length) spans.add(pw_widgets.TextSpan(text: l.substring(at)));
    return pw_widgets.RichText(softWrap: false, text: pw_widgets.TextSpan(style: style, children: spans));
  }

  return pw_widgets.Positioned(
    left: p.bounds.left - 2,
    top: p.bounds.top - 2,
    child: pw_widgets.Opacity(
      opacity: opacity,
      child: pw_widgets.SizedBox(
        width: p.bounds.width + 4,
        height: p.bounds.height + 4,
        child: pw_widgets.FittedBox(
          fit: pw_widgets.BoxFit.contain,
          alignment: pw_widgets.Alignment.centerLeft,
          child: pw_widgets.Column(mainAxisSize: pw_widgets.MainAxisSize.min, crossAxisAlignment: pw_widgets.CrossAxisAlignment.start, children: [for (final l in p.look.text.trim().split('\n')) line(l.trim())]),
        ),
      ),
    ),
  );
}

/// What a comment says in an export, with the replies under it (who, when, what) and a last line when it was settled.
String commentTextWithThread(String said, CommentThread? thread) {
  if (thread == null) return said;
  final out = StringBuffer(said);
  for (final r in thread.replies) {
    final who = Author.parse(r.author)?.name.trim() ?? '';
    out.write('\n\n${who.isEmpty ? tr('Someone') : who} (${dateFormat('yMd').add_Hm().format(r.at)}): ${r.text}');
  }
  if (thread.resolved) {
    final who = Author.parse(thread.resolvedBy)?.name.trim() ?? '';
    out.write('\n\n${who.isEmpty ? tr('Resolved') : tr('Resolved by {name}', {'name': who})}');
  }
  return out.toString();
}

/// The comments of the note as comments of the PDF: each box of "Comment: ..." with
/// the text it is about marked, so that any PDF viewer lists them and shows the note.
Future<List<PdfComment>> pdfComments(ExportScene scene) async {
  final boxes = {
    for (final list in scene.textBoxes.values)
      for (final b in list) b.id: b,
  };
  final comments = <PdfComment>[];
  for (final entry in scene.highlights.entries) {
    final byBox = <String, List<PdfHighlight>>{};
    for (final h in entry.value) {
      if (h.commentBox != null && boxes.containsKey(h.commentBox)) {
        byBox.putIfAbsent(h.commentBox!, () => []).add(h);
      }
    }
    if (byBox.isEmpty) continue;
    // the page's size in points: what the marks (in page units) are scaled to
    final scale = scene.pdf!.pages[entry.key].width / scene.paperWidth; // (the size of every page is known when the PDF opens)
    byBox.forEach((id, marks) {
      // "Comment: what was said": the label is not part of the comment
      final box = boxes[id]!;
      final said = commentTextWithThread(box.controller.text.trim().replaceFirst(RegExp(r'^Comment:\s*', caseSensitive: false), '').trim(), box.style.thread);
      final color = marks.first.color;
      comments.add(PdfComment(
        page: entry.key,
        rects: [for (final m in marks) [m.rect.left * scale, m.rect.top * scale, m.rect.right * scale, m.rect.bottom * scale]],
        color: [color.r, color.g, color.b],
        opacity: color.a,
        contents: said,
      ));
    });
  }
  return comments;
}


/// What the handwriting says, to be put under it in the PDF about to be made; null: nothing is (the person switched it off). [alsoKnown]
/// is what an open note has read ahead (by the key of the block), [read] reads a block that has no text yet (null: none are read).
Future<PdfInkText?> newInkText(NoteRepository repository, String noteId, {Map<String, String> alsoKnown = const {}, Future<String> Function(List<DrawingStroke> strokes)? read, bool force = false}) async {
  // (the setting is what an export does when nothing is asked; the dialog of an export asks, and that is [force])
  if (!force && await repository.settings.get(pdfInkTextSetting) == '0') return null;
  // what was read for the search, and what the open note has read ahead
  final known = {for (final t in await repository.text.inkTexts(noteId)) t.key: t.text, ...alsoKnown};
  return PdfInkText(known: known, read: read);
}

/// Keeps what the export had to read, so that it is not read again (by the next export, a conversion or the search).
Future<void> keepExportReadings(NoteRepository repository, String noteId, PdfInkText? text) async {
  if (text == null || text.fresh.isEmpty) return;
  try {
    // (nothing is dropped here: only the reader of the open note knows which blocks are gone)
    await repository.text.saveInkText(noteId, text.fresh, {...text.known.keys});
  } catch (e) {
    debugPrint('[ink] could not keep the readings of the export: $e');
  }
}

/// Fallback for PDFs [mergeOverlay] cannot handle (encrypted, damaged): every page is rendered to an image and the annotations are
/// drawn on top.
/// [pdf] (of [pages] pages) with page [at] taken out and the pages of [written] put in its place. A PDF that cannot be rearranged is
/// given back as it is.
Future<Uint8List> _withWrittenDocument(Uint8List pdf, Uint8List written, int at, int pages) async {
  final PdfContentEditor editor;
  try {
    editor = await PdfContentEditor.open(pdf);
  } catch (e) {
    debugPrint('the written document could not be put in the PDF: $e');
    return pdf;
  }
  try {
    final added = await editor.insertPdf(written, at);
    await editor.arrange([for (var i = 0; i < pages + added; i++) if (i != at + added) i], await editor.pageSize(0));
    return await editor.save();
  } catch (e) {
    debugPrint('the written document could not be put in the PDF: $e');
    return pdf;
  } finally {
    await editor.close().catchError((Object _) {});
  }
}

Future<Uint8List> _exportPdfRasterized(ExportScene scene, PdfExportRun run, {String? reason}) async {
  String said(Object e) => '${reason != null ? '($reason) ' : ''}$e';
  if (scene.pdfPath == null) throw PdfExportException(said('there is no PDF'));
  try {
    final doc = pw_widgets.Document();
    // the page images the editor shows are the backgrounds
    for (var i = 0; i < scene.totalPages; i++) {
      final page = scene.isDocumentPage(i) ? await buildOverlayPage(scene, i, run, blank: true) : await buildOverlayPage(scene, i, run, background: await scene.pagePng(i));
      if (page != null) doc.addPage(page);
    }
    run.laidOut?.call();
    await run.readInk();
    return await doc.save();
  } catch (e) {
    throw PdfExportException(said(e));
  }
}

/// No PDF imported: every notebook page becomes a white page.
Future<Uint8List> _exportBlank(ExportScene scene, PdfExportRun run) async {
  await Future<void>.delayed(Duration.zero); // let the spinner paint
  final doc = pw_widgets.Document();
  // the trailing empty page is only there for the editor: skip empty pages
  var added = 0;
  for (var i = 0; i < scene.pageCount; i++) {
    final page = await buildOverlayPage(scene, i, run, blank: true, skipEmpty: true);
    if (page == null) continue;
    doc.addPage(page);
    added++;
  }
  if (added == 0) doc.addPage((await buildOverlayPage(scene, 0, run, blank: true))!);
  run.laidOut?.call();
  await run.readInk();
  return doc.save();
}

/// The links of the note's pages that [combined] (the files of a note with several PDFs put together, see [combinePdfFiles]) does not have:
/// PDFium leaves the links to pages out of pages it copies from another file, and resolves their named destinations in the first file.
/// Each goes to the page the note shows now (a link to a page taken out of the note is left out). A PDF that cannot be read here has none
/// to add.
Future<List<PdfLinkAnnotation>> linksToRestore(ExportScene scene, Uint8List combined) async {
  final doc = scene.pdf;
  if (doc == null || doc.layout == null) return const [];
  PdfDocument? written;
  try {
    written = await PdfDocument.openData(combined);
    final out = <PdfLinkAnnotation>[];
    for (var i = 0; i < doc.pages.length && i < written.pages.length; i++) {
      if (doc.layout![i].isBlank) continue;
      final wanted = <PdfLinkSpot>[];
      for (final l in (await loadPdfLinks(doc.pages[i])).links) {
        if (l.url != null) {
          wanted.add(l);
        } else {
          final shown = l.page == null ? null : doc.shownPageOf(i, l.page!);
          if (shown != null) wanted.add(PdfLinkSpot(rects: l.rects, page: shown));
        }
      }
      if (wanted.isEmpty) continue;
      for (final l in linksMissing(wanted, (await loadPdfLinks(written.pages[i])).links)) {
        out.add(PdfLinkAnnotation(
          page: i,
          rects: [for (final r in l.rects) [r.left, r.top, r.right, r.bottom]],
          uri: l.url?.toString(),
          destPage: l.page,
        ));
      }
    }
    return out;
  } catch (e) {
    debugPrint('the links of the PDF could not be carried over: $e');
    return const [];
  } finally {
    written?.dispose();
  }
}

/// What the export does with the note's form: values to give its fields (by name; the fields stay fillable unless [flatten]), and values to
/// write into pages as plain content ([marks]: the pages of a note with several PDFs lost the fields of every file but the first when
/// they were put together, so what was filled into those is written into the pages, and the form is made part of them).
Future<({Map<String, List<String>> values, bool flatten, List<PdfFormMark> marks})> formsToWrite(ExportScene scene, Uint8List combined) async {
  const nothing = (values: <String, List<String>>{}, flatten: false, marks: <PdfFormMark>[]);
  final source = scene.forms;
  if (source == null || source.files.isEmpty || (scene.formValues.isEmpty && !scene.flattenForms)) return nothing;
  final all = await source.all();
  if (scene.pdfTable == null) {
    return (
      values: {
        for (final f in all)
          if (f.file == 0 && scene.formValues.containsKey(f.key)) f.field.name: scene.formValues[f.key]!,
      },
      flatten: scene.flattenForms,
      marks: const <PdfFormMark>[],
    );
  }
  final layout = scene.pdfTable!.layout;
  final inCombined = {for (final f in readFormFields(combined)) f.name};
  final values = <String, List<String>>{};
  final marks = <PdfFormMark>[];
  for (final f in all) {
    final given = scene.formValues[f.key];
    if (f.file == 0 && inCombined.contains(f.field.name)) {
      if (given != null) values[f.field.name] = given;
      continue;
    }
    final value = given ?? (f.field.kind == PdfFormKind.checkbox || f.field.kind == PdfFormKind.radio ? [f.field.value.isEmpty ? 'Off' : f.field.value.first] : f.field.value);
    if (value.isEmpty || (value.length == 1 && value.first.isEmpty)) continue;
    for (final w in f.field.widgets) {
      final text = switch (f.field.kind) {
        PdfFormKind.text => f.field.password ? '*' * value.first.length : value.first,
        PdfFormKind.choice => shownText(value, f.field),
        _ => '',
      };
      final checked = value.first != 'Off' && (f.field.kind == PdfFormKind.radio ? w.onValue == value.first : true);
      for (var i = 0; i < layout.length; i++) {
        if (layout[i].isBlank || layout[i].file != f.file || layout[i].page != w.page) continue;
        marks.add(PdfFormMark(page: i, rect: w.rect, kind: f.field.kind, text: text, checked: checked, multiline: f.field.multiline, fontSize: f.field.fontSize));
      }
    }
  }
  return (values: values, flatten: true, marks: marks);
}

/// The note as the bytes of a PDF: an imported PDF with the note's drawing, text and comments merged onto it, a notebook as white pages
/// with what is on them, a PDF that cannot be merged onto as pictures of its pages with it drawn on. [run] has the text under the
/// handwriting and is told when the pages are laid out. Fails with a [PdfExportException] (or whatever went wrong) in words.
Future<Uint8List> renderNotePdf(ExportScene scene, PdfExportRun run) async {
  if (scene.infinite) throw PdfExportException(tr('A note that is an infinite canvas cannot be exported as a PDF'));
  if (scene.isBlank) return _exportBlank(scene, run);
  try {
    await Future<void>.delayed(Duration.zero); // let the spinner paint

    // 1. overlay: one page per page that has annotations
    final overlay = pw_widgets.Document();
    final targets = <int>[];
    // (the written document, on the pages added after the PDF: drawn as in a notebook, as tall as it is, and put in place of the empty
    // page of the file it is on; where the file cannot be rearranged here, it is drawn on that page as far as it goes)
    final documentAt = scene.hasDocument && pdfContentEditingSupported ? scene.documentPage : null;
    final written = pw_widgets.Document();
    if (documentAt != null) written.addPage((await buildOverlayPage(scene, documentAt, run, blank: true))!);
    for (var i = 0; i < scene.totalPages; i++) {
      if (i == documentAt) continue;
      final page = await buildOverlayPage(scene, i, run, commentsAsAnnotations: true);
      if (page == null) continue;
      targets.add(i);
      overlay.addPage(page);
    }
    final comments = await pdfComments(scene);
    // (a note with several PDFs: one PDF with their pages as the note shows them)
    final original = scene.pdfTable != null ? await combinePdfFiles(scene.pdfTable!) : Uint8List.fromList(await File(scene.pdfPath!).readAsBytes());
    // (a PDF of one file keeps its links as they are; where pages of several files were put together, those of the other files lost theirs)
    final links = scene.pdfTable != null ? await linksToRestore(scene, original) : const <PdfLinkAnnotation>[];
    final forms = await formsToWrite(scene, original);
    final formsChange = forms.values.isNotEmpty || forms.flatten || forms.marks.isNotEmpty;
    run.laidOut?.call();

    // 2. the handwriting, then merge onto the original
    await run.readInk();
    final merged = targets.isEmpty && comments.isEmpty && links.isEmpty && !formsChange
        ? original
        : mergeOverlay(original, targets.isEmpty ? null : await overlay.save(),
            targetPages: targets, comments: comments, links: links, formValues: forms.values, flattenForms: forms.flatten, formMarks: forms.marks);
    return documentAt == null ? merged : await _withWrittenDocument(merged, await written.save(), documentAt, scene.totalPages);
  } on UnsupportedPdfException catch (e) {
    // encrypted / damaged: use the rasterising export instead (the pages are drawn as pictures)
    if (!scene.alive()) throw PdfExportException('the note was closed');
    return _exportPdfRasterized(scene, run.again(), reason: e.message);
  }
}
