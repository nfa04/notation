import '../editor/text_box_editing.dart';
import '../pdf/open_pdf.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart' hide Text;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import '../data/lock_repository.dart' show LockRepository;
import '../data/note_repository.dart';
import '../export/widget_pictures.dart';
import '../markdown/document_images.dart';
import '../markdown/live_markdown.dart';
import '../markdown/markdown_view.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/models/layers.dart';
import '../models/canvas_view.dart';
import '../ink/ink_looks.dart';
import '../painters/canvas_painters.dart';
import '../widgets/shown_ink_text.dart';
import '../pdf/pdf_page_loader.dart';

/// Small pictures of the first page of the notes, for the cards of the dashboard and the folders. A picture is drawn once
/// (the first page of the PDF, the lines of the page, the writing and text on it) and kept as a file named after the note and
/// the time it was last changed, so a note that changed gets a new one and the old file goes.
class NotePreviews {
  final NoteRepository repository;

  /// Where the pictures are kept (the app's support directory when null).
  final Future<Directory> Function()? directory;

  /// A place in the app on screen, where the text of the notes is laid out out of sight (the way the editor shows it: Markdown, formulas,
  /// lists, tables); null, or one that is gone: the text is drawn plain.
  final BuildContext? Function()? context;

  /// How wide the pictures are, in pixels.
  static const width = 360;

  NotePreviews(this.repository, {this.directory, this.context});

  static const _maxAsked = 256;

  final Map<String, Future<File?>> _asked = {};
  Future<void> _queue = Future.value();

  /// The pictures there are of each note, read from the folder once and kept up to date: looking through the folder for those of
  /// a note after each picture takes as long as there are pictures.
  Future<Map<String, Set<String>>>? _files;

  Future<Map<String, Set<String>>> _filesIn(Directory dir) => _files ??= () async {
        final found = <String, Set<String>>{};
        await for (final f in dir.list()) {
          final name = p.basename(f.path), end = name.lastIndexOf('-');
          if (f is File && end > 0) (found[name.substring(0, end)] ??= {}).add(f.path);
        }
        return found;
      }();

  Future<Directory> _dir() async {
    if (directory != null) return (await directory!()).create(recursive: true);
    final support = (await getApplicationSupportDirectory()).path;
    // The browser kept blank pictures of PDFs (the page was let go of before it was drawn) under the names the right ones get, and
    // a picture is only drawn when there is none: those went to a folder of their own, so they are drawn anew, and the old folder goes.
    if (kIsWeb) {
      final old = Directory(p.join(support, 'previews'));
      if (old.existsSync()) old.delete(recursive: true).catchError((Object _) => old);
    }
    return Directory(p.join(support, kIsWeb ? 'previews-2' : 'previews')).create(recursive: true);
  }

  /// Whether this browser gives back the pixels that were drawn. Browsers that guard against fingerprinting (LibreWolf, Tor Browser,
  /// Firefox with resistFingerprinting) hand out made-up pixels when a page reads its canvas, and every picture would be stripes or
  /// noise: there, no pictures are drawn, and those kept from before (made the same way) go. Asked once, and only in the browser.
  static Future<bool>? _readBackWorks;
  static bool _cleared = false;

  /// Draws a few known colours, makes a PNG of them the way a picture is made, reads that back, and compares.
  @visibleForTesting
  static Future<bool> pixelsReadBackTrue() async {
    const colors = [Color(0xFFFF0000), Color(0xFF00FF00), Color(0xFF0000FF), Color(0xFFFFFFFF), Color(0xFF000000), Color(0xFF808040)];
    const side = 8;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    for (var i = 0; i < colors.length; i++) {
      canvas.drawRect(Rect.fromLTWH(i * side.toDouble(), 0, side.toDouble(), side.toDouble()), Paint()..color = colors[i]);
    }
    final picture = recorder.endRecording();
    final drawn = await picture.toImage(colors.length * side, side);
    picture.dispose();
    final png = await drawn.toByteData(format: ui.ImageByteFormat.png);
    drawn.dispose();
    if (png == null) return false;
    final codec = await ui.instantiateImageCodec(Uint8List.sublistView(png));
    final read = (await codec.getNextFrame()).image;
    codec.dispose();
    final rgba = await read.toByteData(format: ui.ImageByteFormat.rawRgba);
    final width = read.width;
    read.dispose();
    if (rgba == null || width != colors.length * side) return false;
    // the middle of each square (a guard adds noise to some pixels or replaces them all; a few steps of difference are allowed for
    // colour handling that is not exact)
    for (var i = 0; i < colors.length; i++) {
      for (final (x, y) in [(i * side + 2, 2), (i * side + 5, 5), (i * side + 3, 6)]) {
        final at = (y * width + x) * 4;
        final c = colors[i];
        final want = [(c.r * 255).round(), (c.g * 255).round(), (c.b * 255).round(), 255];
        for (var k = 0; k < 4; k++) {
          if ((rgba.getUint8(at + k) - want[k]).abs() > 3) return false;
        }
      }
    }
    return true;
  }

  /// The picture of the first page of note [id] as it was at [changed], or null if there is none to show (a locked note, no page).
  Future<File?> of(String id, DateTime changed, {bool locked = false}) {
    if (locked) return Future.value(null);
    final key = '$id-${changed.millisecondsSinceEpoch}';
    final cached = _asked.remove(key);
    if (cached != null) {
      _asked[key] = cached;
      return cached;
    }
    _asked.removeWhere((k, _) {
      final end = k.lastIndexOf('-');
      return end > 0 && k.substring(0, end) == id;
    });
    final future = () async {
      final dir = await _dir();
      if (kIsWeb) {
        final works = await (_readBackWorks ??= pixelsReadBackTrue().catchError((Object e) {
          debugPrint('Reading the canvas back failed: $e');
          return false;
        }));
        if (!works) {
          // (once: the first card to ask clears the folder of what was made before)
          if (!_cleared) {
            _cleared = true;
            debugPrint('This browser does not give back the pixels a page draws (protection against fingerprinting): no pictures of the notes');
            try {
              await for (final f in dir.list()) {
                if (f is File) await f.delete();
              }
            } catch (_) {}
            _files = null;
          }
          return null;
        }
      }
      final file = File(p.join(dir.path, '$key.png'));
      if (await file.exists()) return file;
      // one at a time: a long list must not draw fifty pages at once
      final done = Completer<File?>();
      _queue = _queue.then((_) async {
        try {
          done.complete(await _draw(id, file, dir));
        } catch (e, st) {
          debugPrint('The picture of note $id could not be drawn: $e\n$st');
          done.complete(null);
        }
      });
      return done.future;
    }();
    _asked[key] = future;
    while (_asked.length > _maxAsked) {
      _asked.remove(_asked.keys.first);
    }
    return future;
  }

  Future<File?> _draw(String id, File file, Directory dir) async {
    if (!await repository.locks.isReadable(id)) return null;
    final note = await repository.loadNote(id);
    if (note == null) return null;
    try {

    final recorder = ui.PictureRecorder();
    ui.Image? pdfImage;
    late double aspect;
    final pdfPath = note.pdfPath;
    // (a note with several PDFs: the first page is the first of its table, which may be of any of them)
    final first = note.pdfs?.layout.firstOrNull;
    final shownPath = first == null || first.isBlank ? pdfPath : note.pdfs!.files[first.file].path;
    if (shownPath != null && await File(shownPath).exists()) {
      PdfDocument? doc;
      try {
        doc = await openPdfFile(shownPath);
        final pageNo = first == null || first.isBlank ? 0 : first.page;
        if (pageNo < doc.pages.length) {
          pdfImage = await renderPageImage(doc.pages[pageNo], width);
          aspect = pdfImage.height / pdfImage.width;
        }
      } finally {
        await doc?.dispose();
      }
    }
    // an infinite canvas shows the part that has something on it
    Rect? canvasView;
    if (pdfImage == null) {
      if (pdfPath != null) return null; // a PDF that cannot be read has nothing to show
      if (note.pageFormat.isInfinite) {
        canvasView = canvasWindow(
          canvasContentBounds(
            strokes: note.strokes.values.expand((e) => e),
            boxes: note.textBoxes.values.expand((e) => e),
            images: note.images.values.expand((e) => e),
          ),
          aspect: 0.75,
        );
        aspect = canvasView.height / canvasView.width;
      } else {
        aspect = note.pageFormat.aspect(landscape: note.landscape);
      }
    }
    final height = (width * aspect).round();
    // the pages are laid out as wide as the paper (an A4 sheet 800), a PDF's 800
    final units = canvasView?.width ?? (pdfPath != null ? 800.0 : note.pageFormat.widthUnits(landscape: note.landscape));
    final scale = width / units;
    final canvas = ui.Canvas(recorder);
    final painters = <TextPainter>[];
    canvas.drawRect(Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()), Paint()..color = Colors.white);
    if (pdfImage != null) {
      canvas.drawImageRect(pdfImage, Rect.fromLTWH(0, 0, pdfImage.width.toDouble(), pdfImage.height.toDouble()),
          Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()), Paint()..filterQuality = FilterQuality.medium);
      // (a first page that was added to the PDF has the paper's lines)
      if (note.nativePages.contains(0)) {
        canvas.save();
        canvas.scale(scale);
        PageBackgroundPainter(note.background,).paint(canvas, Size(units, units * aspect));
        canvas.restore();
      }
    } else {
      canvas.save();
      canvas.scale(scale);
      if (canvasView != null) {
        canvas.translate(-canvasView.left, -canvasView.top);
        CanvasBackgroundPainter(note.background, () => (rect: canvasView!, scale: scale)).paint(canvas, const Size(canvasExtent, canvasExtent));
      } else {
        PageBackgroundPainter(note.background,).paint(canvas, Size(units, units * aspect));
      }
      canvas.restore();
    }

    // What is on the page, as the editor shows it: the written document (a page of the blank notebook, not a canvas), the pictures,
    // the highlights, the lines and the text boxes, in the order of the layers, hidden layers left out.
    final layers = note.layers;
    final document = pdfPath == null && canvasView == null && note.documentText.trim().isNotEmpty;
    final boxes = [
      for (final b in note.textBoxes[0] ?? const <TextBoxWidgetModel>[])
        if (layers.byId(b.layer).visible && b.text.trim().isNotEmpty) b,
    ];
    // handwriting shown as text (nothing is worked out for a note that has none): set by the widgets, like the other text
    final shownInk = note.inkLooks.isEmpty ? null : ShownInk({0: note.strokes[0] ?? const []}, note.inkLooks, visible: (s) => layers.byId(s.layer).visible);
    final texts = shownInk?.texts[0] ?? const <PlacedLook>[];
    final textShots = <(PlacedLook, WidgetPicture)>[];
    final pictures = <(ImageItem, ui.Image)>[];
    final shots = <WidgetPicture>[];
    WidgetPicture? documentShot;
    final boxShots = <TextBoxWidgetModel, WidgetPicture>{};
    final marks = LiveMarkdownController();
    late final ui.Image image;
    try {
      for (final m in note.images[0] ?? const <ImageItem>[]) {
        if (!layers.byId(m.layer).visible) continue;
        try {
          final f = File(m.path);
          if (!await f.exists()) continue;
          // (decoded no larger than they are shown)
          final shown = (m.size.width * scale * 2).ceil().clamp(1, 2048);
          final codec = await ui.instantiateImageCodec(await f.readAsBytes(), targetWidth: shown);
          final frame = await codec.getNextFrame();
          codec.dispose();
          pictures.add((m, frame.image));
        } catch (e) {
          debugPrint('A picture of note $id could not be drawn into its preview: $e');
        }
      }

      // The text (the document and the boxes: Markdown, formulas, lists, tables, code) is laid out by the widgets of the editor, drawn out
      // of sight. Without the app on screen, or when that takes too long, a plain text stands in.
      if (document) await DocumentImages.init().catchError((Object _) {}); // (pictures in the text)
      final host = context?.call();
      if (host != null && host.mounted && (document || boxes.isNotEmpty || texts.isNotEmpty)) {
        try {
          marks
            ..text = note.documentText
            ..attributes.addAll(note.documentSpans)
            ..readingView = true;
          final taken = await pictureWidgets(
            host,
            [
              if (document)
                SizedBox(
                  width: units - note.marginLeft - note.marginRight,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    LiveMarkdownView(controller: marks, fontSize: 16),
                    ReferenceList(text: note.documentText, fontSize: 16, appended: true),
                  ]),
                ),
              for (final box in boxes)
                Container(
                  width: box.size.width,
                  constraints: BoxConstraints(minHeight: box.size.height),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: box.style.fill,
                    borderRadius: BorderRadius.circular(box.style.radius),
                    border: box.style.borderWidth > 0 ? Border.all(color: box.style.borderColor, width: box.style.borderWidth) : null,
                  ),
                  child: MarkdownView(controller: box.controller, fontSize: box.fontSize, textColor: box.style.textColor),
                ),
              for (final p in texts) shownLookBox(p),
            ],
            pixelRatio: scale * 2,
            settle: const Duration(seconds: 3),
          ).timeout(const Duration(seconds: 15));
          shots.addAll(taken.whereType<WidgetPicture>());
          if (document) documentShot = taken.first;
          for (var k = 0; k < boxes.length; k++) {
            final shot = taken[k + (document ? 1 : 0)];
            if (shot != null) boxShots[boxes[k]] = shot;
          }
          for (var k = 0; k < texts.length; k++) {
            final shot = taken[taken.length - texts.length + k];
            if (shot != null) textShots.add((texts[k], shot));
          }
        } catch (e) {
          debugPrint('The text of note $id could not be laid out for its preview: $e');
        }
      }

      canvas.save();
      canvas.clipRect(Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()));
      canvas.scale(scale);
      if (canvasView != null) canvas.translate(-canvasView.left, -canvasView.top);

      void drawPictures(Iterable<(ImageItem, ui.Image)> list) {
        for (final (m, image) in list) {
          canvas.drawImageRect(
            image,
            Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
            m.position & m.size,
            Paint()
              ..color = Color.fromRGBO(255, 255, 255, layers.byId(m.layer).opacity)
              ..filterQuality = FilterQuality.medium,
          );
        }
      }

      void drawBoxes(Iterable<TextBoxWidgetModel> list) {
        for (final box in list) {
          final opacity = layers.byId(box.layer).opacity;
          final shot = boxShots[box];
          if (shot != null) {
            canvas.drawImageRect(shot.image, Rect.fromLTWH(0, 0, shot.image.width.toDouble(), shot.image.height.toDouble()), box.position & shot.size,
                Paint()
                  ..color = Color.fromRGBO(255, 255, 255, opacity)
                  ..filterQuality = FilterQuality.medium);
          } else if (boxShots.isEmpty) {
            // (no picture of the widgets: the text alone)
            final text = TextPainter(
              text: TextSpan(text: box.text, style: TextStyle(color: box.style.textColor.withValues(alpha: opacity), fontSize: box.fontSize)),
              textDirection: TextDirection.ltr,
              maxLines: 30,
            )..layout(maxWidth: box.size.width > 0 ? box.size.width : 260);
            text.paint(canvas, box.position);
            painters.add(text);
          }
        }
      }

      // the order of the layers: pictures, lines and boxes of a layer lie over those of the layers below
      final stacking = layers.isPlain
          ? null
          : PageStacking(
              layers,
              pictures: {for (final m in note.images[0] ?? const <ImageItem>[]) layers.indexOf(m.layer)},
              ink: {for (final s in note.strokes[0] ?? const <DrawingStroke>[]) layers.indexOf(s.layer)},
              boxes: {for (final b in boxes) layers.indexOf(b.layer)},
            );
      final order = stacking == null || stacking.isUsual ? null : stacking;
      // (lines are left out only for a text that there is a picture of: otherwise the ink stays)
      final hidden = Set<DrawingStroke>.identity()..addAll([for (final (p, _) in textShots) ...p.strokes]);
      final strokes = [for (final s in note.strokes[0] ?? const <DrawingStroke>[]) if (!hidden.contains(s)) s];
      void drawTexts(bool Function(int layer) here) {
        for (final (p, shot) in textShots) {
          final layer = p.strokes.first.layer;
          if (!here(layers.indexOf(layer))) continue;
          canvas.drawImageRect(shot.image, Rect.fromLTWH(0, 0, shot.image.width.toDouble(), shot.image.height.toDouble()), (p.bounds.topLeft - const Offset(2, 2)) & shot.size,
              Paint()
                ..color = Color.fromRGBO(255, 255, 255, layers.byId(layer).opacity)
                ..filterQuality = FilterQuality.medium);
        }
      }

      final inkSize = canvasView != null ? const Size(canvasExtent, canvasExtent) : Size(units, units * aspect);

      if (documentShot != null) {
        canvas.drawImageRect(documentShot.image, Rect.fromLTWH(0, 0, documentShot.image.width.toDouble(), documentShot.image.height.toDouble()),
            Offset(note.marginLeft, note.marginTop) & documentShot.size, Paint()..filterQuality = FilterQuality.medium);
      } else if (document) {
        final text = TextPainter(
          text: TextSpan(text: note.documentText, style: const TextStyle(color: Colors.black87, fontSize: 16, height: 1.3)),
          textDirection: TextDirection.ltr,
          maxLines: 60,
        )..layout(maxWidth: units - note.marginLeft - note.marginRight);
        text.paint(canvas, Offset(note.marginLeft, note.marginTop));
        painters.add(text);
      }
      drawPictures([for (final p in pictures) if (order == null || order.isUsualFor(StackKind.picture, layers.indexOf(p.$1.layer))) p]);
      // (on a page of a PDF the marker tints the printed text without dimming it)
      HighlightsPainter(highlights: note.highlights[0] ?? const [], behindText: pdfPath != null).paint(canvas, inkSize);
      UnifiedInkPainter(strokes: strokes, layers: layers, only: order?.usualLayers(StackKind.ink)).paint(canvas, inkSize);
      drawTexts((layer) => order == null || order.isUsualFor(StackKind.ink, layer));
      drawBoxes([for (final b in boxes) if (order == null || order.isUsualFor(StackKind.box, layers.indexOf(b.layer))) b]);
      // (the parts that lie over those by their layers)
      for (final part in order?.above ?? const <StackPart>[]) {
        switch (part.kind) {
          case StackKind.picture:
            drawPictures([for (final p in pictures) if (layers.indexOf(p.$1.layer) == part.layer) p]);
          case StackKind.ink:
            UnifiedInkPainter(strokes: strokes, layers: layers, only: {part.layer}).paint(canvas, inkSize);
            drawTexts((layer) => layer == part.layer);
          case StackKind.box:
            drawBoxes([for (final b in boxes) if (layers.indexOf(b.layer) == part.layer) b]);
        }
      }
      canvas.restore();

      final picture = recorder.endRecording();
      // (what is drawn lives outside the memory of Dart, which does not see it fill up: let go of it now, not at the next collection)
      for (final t in painters) {
        t.dispose();
      }
      image = await picture.toImage(width, height);
      picture.dispose();
    } finally {
      // (not before: the picture only points at the page, and in the browser a page let go of by now is drawn as nothing)
      pdfImage?.dispose();
      for (final p in pictures) {
        p.$2.dispose();
      }
      for (final s in shots) {
        s.dispose();
      }
      marks.dispose();
    }
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (bytes == null) return null;
    await file.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
    // the pictures of earlier states of this note are not needed any more
    final kept = (await _filesIn(dir))[id] ??= {};
    // (awaited: whoever asked for the new picture finds the old ones gone, and nothing is left deleting after the note is closed)
    await Future.wait([
      for (final old in kept)
        if (old != file.path) File(old).delete().then((_) {}, onError: (Object _) {}),
    ]);
    kept
      ..clear()
      ..add(file.path);
    return file;
    } finally {
      // (dispose all text box controllers across all pages, including early PDF-failure returns)
      for (final list in note.textBoxes.values) {
        for (final b in list) {
          b.dispose();
        }
      }
    }
  }

  /// Removes (and by default zero-overwrites) every preview picture of [noteId].
  static Future<void> forget(
    String noteId, {
    required Future<Directory> Function() supportDirectory,
    bool wipe = true,
  }) async {
    final support = await supportDirectory();
    final dir = Directory(p.join(support.path, kIsWeb ? 'previews-2' : 'previews'));
    if (!await dir.exists()) return;
    await for (final f in dir.list(followLinks: false)) {
      if (f is! File) continue;
      final name = p.basename(f.path);
      final end = name.lastIndexOf('-');
      if (end > 0 && name.substring(0, end) == noteId && name.endsWith('.png')) {
        if (wipe) {
          await LockRepository.wipeFile(f.path);
        } else {
          try {
            await f.delete();
          } on FileSystemException {
            // already gone
          }
        }
      }
    }
  }

  /// Removes the pictures of notes that no longer exist.
  Future<void> tidy(Set<String> existing) async {
    final dir = await _dir();
    await for (final f in dir.list()) {
      final name = p.basename(f.path);
      final id = name.contains('-') ? name.substring(0, name.lastIndexOf('-')) : name;
      if (f is File && !existing.contains(id)) f.delete().catchError((Object _) => f);
    }
  }
}

/// The picture of the first page of a note, drawn faintly over what is behind it (the banner of the note).
class NotePreviewImage extends StatelessWidget {
  final NotePreviews? previews;
  final String noteId;
  final DateTime changed;
  final bool locked;
  final double opacity;
  final BorderRadius borderRadius;
  final BoxFit fit;
  final Alignment alignment;

  const NotePreviewImage({
    super.key,
    required this.previews,
    required this.noteId,
    required this.changed,
    this.locked = false,
    this.opacity = 0.8,
    this.borderRadius = BorderRadius.zero,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.topCenter,
  });

  @override
  Widget build(BuildContext context) {
    final service = previews;
    if (service == null || locked) return const SizedBox.shrink();
    return FutureBuilder<File?>(
      future: service.of(noteId, changed, locked: locked),
      builder: (context, snapshot) {
        final file = snapshot.data;
        return AnimatedOpacity(
          duration: MediaQuery.maybeOf(context)?.disableAnimations ?? false ? Duration.zero : const Duration(milliseconds: 250),
          opacity: file == null ? 0 : opacity,
          child: file == null
              ? const SizedBox.expand()
              : ClipRRect(
                  borderRadius: borderRadius,
                  child: ExcludeSemantics(
                    child: Image.file(file, key: ValueKey(file.path), fit: fit, alignment: alignment, gaplessPlayback: true, errorBuilder: (_, _, _) => const SizedBox.shrink()),
                  ),
                ),
        );
      },
    );
  }
}
