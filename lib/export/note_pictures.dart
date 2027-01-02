// ignore_for_file: use_build_context_synchronously
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Text;

import '../editor/text_box_editing.dart';
import '../markdown/live_markdown.dart';
import '../markdown/markdown_view.dart';
import '../models/note_card.dart';
import '../widgets/board_card.dart';
import 'package:notation_content/models/canvas_models.dart';
import '../models/canvas_view.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/models/layers.dart';
import 'package:notation_content/models/page_background.dart';
import '../models/pdf_models.dart';
import '../painters/canvas_painters.dart';
import '../pdf/pdf_page_loader.dart';
import '../widgets/document_sheet.dart';
import '../widgets/shown_ink_text.dart';
import 'export_scene.dart';
import 'image_export.dart';
import 'note_pdf_export.dart' show exportBoxHeight;
import 'ora_export.dart';
import 'svg_export.dart';
import 'widget_pictures.dart';

/// The smallest box round [points].
Rect boundsOfPoints(List<Offset> points) {
  var l = double.infinity, t = double.infinity, r = double.negativeInfinity, b = double.negativeInfinity;
  for (final p in points) {
    l = math.min(l, p.dx);
    r = math.max(r, p.dx);
    t = math.min(t, p.dy);
    b = math.max(b, p.dy);
  }
  return Rect.fromLTRB(l, t, r, b);
}

/// What a text box is drawn as: the text, or on a board a note card (see `note_card.dart`) with the title of its note as it is now.
Widget boxBody(ExportScene scene, TextBoxWidgetModel box) {
  final id = scene.cards == null ? null : noteCardId(box.controller.text);
  if (id == null) return MarkdownView(controller: box.controller, fontSize: box.fontSize, textColor: box.style.textColor);
  return BoardCardView(info: scene.cards!.infoOf(id), width: box.size.width - 16, minHeight: math.max(0, box.size.height - 16));
}

/// Reads what the cards among [boxes] show, before they are drawn.
Future<void> ensureCards(ExportScene scene, Iterable<TextBoxWidgetModel> boxes) async {
  await scene.cards?.ensure([for (final b in boxes) ?noteCardId(b.controller.text)]);
}

/// The name that stands for the paper (with the page of a PDF, the written document and the highlights) among the layers of an export.
const paperLayer = '\u0000paper';

/// A PNG of page [i] in the size of [preset].
///
/// With [only] the picture is of one layer of the note alone, see-through (for the layers of an OpenRaster file): its lines, pictures
/// and text boxes at full opacity, or with [paperLayer] the paper, the PDF page, the written document and the highlights.
/// [area] limits the picture to that part of the page (in the page's units): the picture of a card made from a selection.
Future<Uint8List> picturePage(ExportScene scene, int i, ImagePreset preset, {required bool seeThrough, String? only, double? across, Rect? area}) async {
  final onPaper = only == paperLayer, onLayer = only != null && !onPaper;
  final window = area ?? (scene.infinite ? scene.canvasPicture() : null);
  final size = window?.size ?? Size(scene.paperWidth, scene.pageHeight(i));
  final whole = Offset.zero & Size(scene.paperWidth, scene.pageHeight(i)); // (the page: where its PDF and its lines lie when only a part is drawn)
  var plan = planImage(preset, size);
  if (across != null) {
    // (a small picture for a list of pages: [across] pixels wide)
    final scale = across / size.width;
    final w = across.round(), h = math.max(1, (size.height * scale).round());
    plan = ImagePlan(w, h, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), scale);
  }

  final boxes = [
    for (final b in scene.textBoxes[i] ?? const <TextBoxWidgetModel>[])
      if (b.controller.text.trim().isNotEmpty && (onLayer ? b.layer == only : (!onPaper && scene.layers.byId(b.layer).visible)) && !scene.inGutterOf(b)) b,
  ];
  // handwriting shown as text: its text, and the lines without it. With no app on screen to set the text in, the ink is drawn.
  final host = scene.textsOf(i).isEmpty ? null : scene.host();
  final texts = [
    if (host != null)
      for (final p in scene.textsOf(i))
        if (!onPaper && (onLayer ? p.strokes.first.layer == only : scene.layers.byId(p.strokes.first.layer).visible)) p,
  ];
  final inkOf = host == null ? scene.allStrokes : scene.strokes;
  final strokes = [for (final s in inkOf[i] ?? const <DrawingStroke>[]) if (s.points.length >= 2 && !onPaper && (!onLayer || s.layer == only)) s];
  final highlights = onLayer ? const <PdfHighlight>[] : (scene.highlights[i] ?? const <PdfHighlight>[]);
  final stacking = scene.stackingOf(i);
  final document = scene.isDocumentPage(i) && !onLayer;

  final pictures = <(ImageItem, ui.Image)>[];
  ui.Image? paperPage;
  final shots = <WidgetPicture>[];
  try {
    for (final m in scene.images[i] ?? const <ImageItem>[]) {
      if (onPaper || (onLayer ? m.layer != only : !scene.layers.byId(m.layer).visible)) continue;
      final file = File(m.path);
      if (!await file.exists()) continue;
      try {
        final codec = await ui.instantiateImageCodec(await file.readAsBytes());
        final frame = await codec.getNextFrame();
        codec.dispose();
        pictures.add((m, frame.image));
      } catch (e) {
        debugPrint('a picture could not be read for the export: $e');
      }
    }
    // the page of the PDF, as sharp as the picture is
    if (!onLayer && !scene.isBlank && scene.pdf != null && i < scene.pdf!.pages.length) {
      // (for a part of the page, the whole page as sharp as the part is)
      paperPage = await renderPageImage(scene.pdf!.pages[i], area == null ? plan.page.width.round() : math.min(4000, (whole.width * plan.scale).round()));
    }
    await ensureCards(scene, boxes);
    if (!scene.alive()) throw StateError('the note was closed');
    // the written document and the text boxes: drawn the way the editor draws them (formulas, lists, code), as pictures
    final widgets = <Widget>[
      if (document)
        SizedBox(
          width: scene.paperWidth - scene.marginLeft - scene.marginRight,
          child: LiveMarkdownView(controller: scene.document, fontSize: DocumentSheet.fontSize),
        ),
      for (final box in boxes)
        Container(
          width: box.size.width,
          constraints: BoxConstraints(minHeight: exportBoxHeight(box.size.height, scene.shownHeightOf(box))),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: box.style.fill,
            borderRadius: BorderRadius.circular(box.style.radius),
            border: box.style.borderWidth > 0 ? Border.all(color: box.style.borderColor, width: box.style.borderWidth) : null,
          ),
          child: boxBody(scene, box),
        ),
      for (final p in texts) shownLookBox(p),
    ];
    final taken = widgets.isEmpty ? const <WidgetPicture?>[] : await pictureWidgets(scene.context(), widgets, pixelRatio: plan.scale);
    shots.addAll(taken.whereType<WidgetPicture>());
    final documentShot = document ? taken.first : null;
    final boxShots = <TextBoxWidgetModel, WidgetPicture>{
      for (var k = 0; k < boxes.length; k++)
        if (taken[k + (document ? 1 : 0)] != null) boxes[k]: taken[k + (document ? 1 : 0)]!,
    };
    final textShots = [
      for (var k = 0; k < texts.length; k++)
        if (taken[widgets.length - texts.length + k] case final shot?) (texts[k], shot),
    ];
    // (a text there is no picture of: its ink is drawn, so that the writing is never missing)
    for (var k = 0; k < texts.length; k++) {
      if (taken[widgets.length - texts.length + k] == null) strokes.addAll([for (final s in texts[k].strokes) if (s.points.length >= 2 && (!onLayer || s.layer == only)) s]);
    }

    final sensitivity = scene.sensitivity;
    void drawShot(Canvas canvas, WidgetPicture shot, Offset at, double opacity) => canvas.drawImageRect(
          shot.image,
          Rect.fromLTWH(0, 0, shot.image.width.toDouble(), shot.image.height.toDouble()),
          at & shot.size,
          Paint()..color = Color.fromRGBO(255, 255, 255, opacity),
        );
    void drawPictures(Canvas canvas, Iterable<(ImageItem, ui.Image)> list) {
      for (final (m, image) in list) {
        canvas.drawImageRect(
          image,
          Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
          m.position & m.size,
          Paint()
            ..color = Color.fromRGBO(255, 255, 255, onLayer ? 1 : scene.layers.byId(m.layer).opacity)
            ..filterQuality = FilterQuality.medium,
        );
      }
    }

    void drawBoxes(Canvas canvas, Iterable<TextBoxWidgetModel> list) {
      for (final box in list) {
        final shot = boxShots[box];
        if (shot != null) drawShot(canvas, shot, box.position, onLayer ? 1 : scene.layers.byId(box.layer).opacity);
      }
    }

    // (each text in the place of its lines: with the usual ones, or with those of its layer where that lies over other things)
    void drawTexts(Canvas canvas, bool Function(int layer) here) {
      for (final (p, shot) in textShots) {
        final layer = p.strokes.first.layer;
        if (here(scene.layers.indexOf(layer))) drawShot(canvas, shot, p.bounds.topLeft - const Offset(2, 2), onLayer ? 1 : scene.layers.byId(layer).opacity);
      }
    }

    return await drawImage(plan, (canvas) {
      final bounds = window ?? Offset.zero & size;
      if (window != null) canvas.translate(-window.left, -window.top);
      canvas.clipRect(bounds);
      if (onLayer) {
        drawPictures(canvas, pictures);
        paintStrokes(canvas, strokes, sensitivity);
        drawTexts(canvas, (_) => true);
        drawBoxes(canvas, boxes);
        return;
      }
      if (!seeThrough) canvas.drawRect(bounds, Paint()..color = Colors.white);
      if (paperPage != null) {
        canvas.drawImageRect(paperPage, Rect.fromLTWH(0, 0, paperPage.width.toDouble(), paperPage.height.toDouble()), area == null ? bounds : whole,
            Paint()..filterQuality = FilterQuality.medium);
      }
      // (the paper's lines: on a blank page, a page added to a PDF, and the canvas)
      if (!seeThrough && scene.background != PageBackground.blank && (scene.isBlank || scene.nativePages.contains(i) || scene.infinite)) {
        if (scene.infinite && window != null) {
          CanvasBackgroundPainter(scene.background, () => (rect: window, scale: plan.scale)).paint(canvas, const Size(canvasExtent, canvasExtent));
        } else {
          PageBackgroundPainter(scene.background).paint(canvas, whole.size);
        }
      }
      if (documentShot != null) drawShot(canvas, documentShot, Offset(scene.marginLeft, scene.marginTop), 1);
      drawPictures(canvas, [for (final p in pictures) if (scene.imageUsual(stacking, p.$1)) p]);
      for (final h in highlights) {
        canvas.drawRect(h.rect, Paint()
          ..color = h.color
          ..blendMode = BlendMode.multiply);
      }
      if (onPaper) return;
      paintLayered(canvas, strokes, sensitivity, scene.layers, only: scene.usualInk(stacking));
      drawTexts(canvas, (layer) => stacking == null || stacking.isUsualFor(StackKind.ink, layer));
      drawBoxes(canvas, [for (final b in boxes) if (scene.boxUsual(stacking, b)) b]);
      // (the parts that lie over those by their layers)
      for (final part in stacking?.above ?? const <StackPart>[]) {
        switch (part.kind) {
          case StackKind.picture:
            drawPictures(canvas, [for (final p in pictures) if (scene.layers.indexOf(p.$1.layer) == part.layer) p]);
          case StackKind.ink:
            paintLayered(canvas, strokes, sensitivity, scene.layers, only: {part.layer});
            drawTexts(canvas, (layer) => layer == part.layer);
          case StackKind.box:
            drawBoxes(canvas, [for (final b in boxes) if (scene.layers.indexOf(b.layer) == part.layer) b]);
        }
      }
    }, around: seeThrough || onLayer ? null : Colors.white);
  } finally {
    for (final p in pictures) {
      p.$2.dispose();
    }
    paperPage?.dispose();
    for (final s in shots) {
      s.dispose();
    }
  }
}

Future<Uint8List> pngOf(ui.Image image) async => (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();

/// Page [i] as the text of an SVG file.
Future<String> svgPage(ExportScene scene, int i, {required bool seeThrough}) async {
  final window = scene.infinite ? scene.canvasPicture() : null;
  final size = window?.size ?? Size(scene.paperWidth, scene.pageHeight(i));
  final view = window ?? Offset.zero & size;
  final sensitivity = scene.sensitivity;
  final defs = SvgDefs();
  final behind = <String>[];
  final parts = <int, SvgLayerParts>{};
  SvgLayerParts partsOf(String layer) => parts.putIfAbsent(scene.layers.indexOf(layer), SvgLayerParts.new);

  // a picture of a line that cannot be written as shapes (a brush that blurs, text along a line)
  Future<String?> raster(DrawingStroke s) async {
    final box = boundsOfPoints(s.points).inflate(s.width * 2 + 24);
    final scale = math.min(2.0, 4096 / math.max(box.width, box.height));
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..scale(scale)
      ..translate(-box.left, -box.top);
    paintStrokes(canvas, [s], sensitivity);
    final image = await recorder.endRecording().toImage(math.max(1, (box.width * scale).ceil()), math.max(1, (box.height * scale).ceil()));
    try {
      return svgImage(await pngOf(image), 'image/png', box);
    } finally {
      image.dispose();
    }
  }

  // under the layers: the paper, the page of a PDF, the written document, the highlights
  if (!seeThrough) behind.add('<rect id="paper" x="${view.left}" y="${view.top}" width="${view.width}" height="${view.height}" fill="#ffffff"/>');
  if (!scene.isBlank && scene.pdf != null && i < scene.pdf!.pages.length) {
    final page = await renderPageImage(scene.pdf!.pages[i], (size.width * 2).round());
    try {
      behind.add(svgImage(await pngOf(page), 'image/png', view));
    } finally {
      page.dispose();
    }
  }
  if (!seeThrough && scene.background != PageBackground.blank && window == null && (scene.isBlank || scene.nativePages.contains(i))) behind.add(svgPaper(scene.background, size));

  final boxes = [
    for (final b in scene.textBoxes[i] ?? const <TextBoxWidgetModel>[])
      if (b.controller.text.trim().isNotEmpty && scene.layers.byId(b.layer).visible && !scene.inGutterOf(b)) b,
  ];
  final document = scene.isDocumentPage(i);
  // (handwriting shown as text goes in as a picture of the text, set as on the screen; with no app on screen, as its ink)
  final host = scene.textsOf(i).isEmpty ? null : scene.host();
  final texts = [if (host != null) for (final p in scene.textsOf(i)) if (scene.layers.byId(p.strokes.first.layer).visible) p];
  await ensureCards(scene, boxes);
  if (!scene.alive()) throw StateError('the note was closed');
  final widgets = [
      if (document)
        SizedBox(
          width: scene.paperWidth - scene.marginLeft - scene.marginRight,
          child: LiveMarkdownView(controller: scene.document, fontSize: DocumentSheet.fontSize),
        ),
      for (final box in boxes)
        Container(
          width: box.size.width,
          constraints: BoxConstraints(minHeight: exportBoxHeight(box.size.height, scene.shownHeightOf(box))),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: box.style.fill,
            borderRadius: BorderRadius.circular(box.style.radius),
            border: box.style.borderWidth > 0 ? Border.all(color: box.style.borderColor, width: box.style.borderWidth) : null,
          ),
          child: boxBody(scene, box),
        ),
      for (final p in texts) shownLookBox(p),
  ];
  final taken = widgets.isEmpty ? const <WidgetPicture?>[] : await pictureWidgets(scene.context(), widgets, pixelRatio: 2);
  // (a text there is no picture of: its ink is drawn, so that the writing is never missing)
  final untaken = [for (var k = 0; k < texts.length; k++) if (taken[widgets.length - texts.length + k] == null) ...texts[k].strokes];
  try {
    if (document && taken.first != null) behind.add(svgImage(await pngOf(taken.first!.image), 'image/png', Offset(scene.marginLeft, scene.marginTop) & taken.first!.size));
    for (var k = 0; k < boxes.length; k++) {
      final shot = taken[k + (document ? 1 : 0)];
      if (shot != null) partsOf(boxes[k].layer).boxes.add(svgImage(await pngOf(shot.image), 'image/png', boxes[k].position & shot.size));
    }
    for (var k = 0; k < texts.length; k++) {
      final shot = taken[widgets.length - texts.length + k];
      if (shot != null) partsOf(texts[k].strokes.first.layer).ink.add(svgImage(await pngOf(shot.image), 'image/png', (texts[k].bounds.topLeft - const Offset(2, 2)) & shot.size));
    }
  } finally {
    for (final s in taken) {
      s?.dispose();
    }
  }
  for (final h in scene.highlights[i] ?? const <PdfHighlight>[]) {
    behind.add('<rect x="${h.rect.left}" y="${h.rect.top}" width="${h.rect.width}" height="${h.rect.height}" fill="${svgColor(h.color)}"${h.color.a >= 1 ? '' : ' fill-opacity="${h.color.a.toStringAsFixed(3)}"'} style="mix-blend-mode:multiply"/>');
  }

  for (final m in scene.images[i] ?? const <ImageItem>[]) {
    if (!scene.layers.byId(m.layer).visible) continue;
    final file = File(m.path);
    if (!await file.exists()) continue;
    final ext = m.path.toLowerCase().split('.').last;
    final mime = switch (ext) { 'jpg' || 'jpeg' => 'image/jpeg', 'gif' => 'image/gif', 'webp' => 'image/webp', 'bmp' => 'image/bmp', _ => 'image/png' };
    partsOf(m.layer).pictures.add(svgImage(await file.readAsBytes(), mime, m.position & m.size));
  }
  for (final s in [...?(host == null ? scene.allStrokes : scene.strokes)[i], ...untaken]) {
    if (s.points.length < 2 || !scene.layers.byId(s.layer).visible) continue;
    final svg = await svgStroke(s, sensitivity: sensitivity, defs: defs, raster: raster);
    if (svg.isNotEmpty) partsOf(s.layer).ink.add(svg);
  }
  return svgDocument(view: view, layers: scene.layers, parts: parts, defs: defs, behind: behind, title: scene.title);
}

/// Page [i] as the bytes of an .ora file.
Future<Uint8List> oraPage(ExportScene scene, int i, ImagePreset preset, {required bool seeThrough}) async {
  final plan = planImage(preset, scene.pictureSize(i));
  final merged = await picturePage(scene, i, preset, seeThrough: seeThrough);
  final files = <String, Uint8List>{};
  final names = <String, String>{};
  // (a layer with nothing on it is a one-pixel picture, not a page-sized empty one)
  final blank = await blankPng();
  for (final l in scene.layers.layers) {
    if (l.isGroup) continue;
    final has = (scene.allStrokes[i] ?? const <DrawingStroke>[]).any((s) => s.layer == l.id && s.points.length >= 2) ||
        (scene.images[i] ?? const <ImageItem>[]).any((m) => m.layer == l.id) ||
        (scene.textBoxes[i] ?? const <TextBoxWidgetModel>[]).any((b) => b.layer == l.id && b.controller.text.trim().isNotEmpty);
    final file = 'data/layer${names.length + 1}.png';
    names[l.id] = file;
    files[file] = has ? await picturePage(scene, i, preset, seeThrough: true, only: l.id) : blank;
  }
  const paperFile = 'data/paper.png';
  files[paperFile] = await picturePage(scene, i, preset, seeThrough: seeThrough, only: paperLayer);
  final xml = oraStackXml(width: plan.width, height: plan.height, layers: scene.layers, srcOf: (l) => names[l.id]!, paper: paperFile);
  return oraArchive(stackXml: xml, layerPngs: files, merged: merged, thumbnail: await thumbnailOf(merged));
}

Future<Uint8List> blankPng() async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder);
  final picture = recorder.endRecording();
  final image = await picture.toImage(1, 1);
  try {
    return await pngOf(image);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

/// A picture of at most 256 pixels across the long side, from [png].
Future<Uint8List> thumbnailOf(Uint8List png) async {
  final probe = await ui.instantiateImageCodec(png);
  final first = (await probe.getNextFrame()).image;
  final wide = first.width >= first.height;
  first.dispose();
  probe.dispose();
  final codec = await ui.instantiateImageCodec(png, targetWidth: wide ? 256 : null, targetHeight: wide ? null : 256);
  final frame = (await codec.getNextFrame()).image;
  codec.dispose();
  try {
    return await pngOf(frame);
  } finally {
    frame.dispose();
  }
}
