import 'dart:async';

import 'package:flutter/painting.dart';

import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/models/layers.dart';
import 'package:notation_content/models/page_background.dart';
import 'package:notation_content/models/page_format.dart';
import '../models/pdf_models.dart';
import 'package:notation_content/models/rich_text.dart';
import '../models/undo_stack.dart';
import 'note_doc.dart';

bool _sameSpan(TextSpanAttribute a, TextSpanAttribute b) =>
    a.start == b.start && a.end == b.end && a.type == b.type && a.value == b.value;

bool _sameSpans(List<TextSpanAttribute> a, List<TextSpanAttribute> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!_sameSpan(a[i], b[i])) return false;
  }
  return true;
}

/// A text box as it was: the box itself (kept, so that older steps still find it) and what can change in it.
class BoxCopy {
  final TextBoxWidgetModel box;
  final Offset position;
  final Size size;
  final String text;
  final List<TextSpanAttribute> spans;
  final int spansFingerprint;
  final double textSize;
  final TextBoxStyle style;
  final String layer;
  final String? chainId;
  final int chainOrder;

  BoxCopy._({
    required this.box,
    required this.layer,
    required this.chainId,
    required this.chainOrder,
    required this.position,
    required this.size,
    required this.text,
    required this.spans,
    required this.spansFingerprint,
    required this.textSize,
    required this.style,
  });

  factory BoxCopy(TextBoxWidgetModel box) {
    final spans = List<TextSpanAttribute>.unmodifiable([for (final a in box.attributes) a.copy()]);
    return BoxCopy._(
      box: box,
      layer: box.layer,
      chainId: box.chainId,
      chainOrder: box.chainOrder,
      position: box.position,
      size: box.size,
      text: box.text,
      spans: spans,
      spansFingerprint: Object.hashAll([for (final a in spans) a.fingerprint]),
      textSize: box.fontSize,
      style: box.style,
    );
  }

  bool matches(TextBoxWidgetModel b) =>
      identical(box, b) &&
      layer == b.layer &&
      chainId == b.chainId &&
      chainOrder == b.chainOrder &&
      position == b.position &&
      size == b.size &&
      textSize == b.fontSize &&
      style == b.style &&
      text == b.text &&
      _sameSpans(spans, b.attributes);

  void restore() {
    box.layer = layer;
    box.chainId = chainId;
    box.chainOrder = chainOrder;
    box.position = position;
    box.size = size;
    if (box.text != text) box.text = text;
    if (!_sameSpans(box.attributes, spans)) {
      box.attributes
        ..clear()
        ..addAll(spans);
    }
    box.fontSize = textSize;
    box.style = style;
  }
}

class ImageCopy {
  final ImageItem image;
  final Offset position;
  final Size size;
  final String layer;
  ImageCopy(this.image)
      : layer = image.layer,
        position = image.position,
        size = image.size;

  bool matches(ImageItem m) =>
      identical(image, m) && layer == m.layer && position == m.position && size == m.size;

  void restore() {
    image.layer = layer;
    image.position = position;
    image.size = size;
  }
}

/// Immutable per-page snapshot of text boxes, structurally shared across [NoteMeta] steps.
class PageBoxesSnapshot {
  final List<BoxCopy> boxes;
  final int fingerprint;

  PageBoxesSnapshot._(this.boxes, this.fingerprint);

  factory PageBoxesSnapshot.capture(int page, List<TextBoxWidgetModel> current, PageBoxesSnapshot? previous) {
    if (previous != null && previous.boxes.length == current.length) {
      var allMatch = true;
      for (var i = 0; i < current.length; i++) {
        if (!previous.boxes[i].matches(current[i])) {
          allMatch = false;
          break;
        }
      }
      if (allMatch) return previous;
    }
    final copies = List<BoxCopy>.unmodifiable([
      for (var i = 0; i < current.length; i++)
        previous != null && i < previous.boxes.length && previous.boxes[i].matches(current[i])
            ? previous.boxes[i]
            : BoxCopy(current[i]),
    ]);
    final fp = Object.hashAll([
      for (final b in copies)
        Object.hash(page, b.box.id, b.position, b.size, b.textSize, b.style, b.text, b.spansFingerprint, b.layer, b.chainId, b.chainOrder),
    ]);
    return PageBoxesSnapshot._(copies, fp);
  }
}

/// Immutable per-page snapshot of images, structurally shared across [NoteMeta] steps.
class PageImagesSnapshot {
  final List<ImageCopy> images;
  final int fingerprint;

  PageImagesSnapshot._(this.images, this.fingerprint);

  factory PageImagesSnapshot.capture(int page, List<ImageItem> current, PageImagesSnapshot? previous) {
    if (previous != null && previous.images.length == current.length) {
      var allMatch = true;
      for (var i = 0; i < current.length; i++) {
        if (!previous.images[i].matches(current[i])) {
          allMatch = false;
          break;
        }
      }
      if (allMatch) return previous;
    }
    final copies = List<ImageCopy>.unmodifiable([
      for (var i = 0; i < current.length; i++)
        previous != null && i < previous.images.length && previous.images[i].matches(current[i])
            ? previous.images[i]
            : ImageCopy(current[i]),
    ]);
    final fp = Object.hashAll([
      for (final m in copies) Object.hash(page, m.image.id, m.position, m.size, m.layer),
    ]);
    return PageImagesSnapshot._(copies, fp);
  }
}

/// Immutable per-page snapshot of PDF highlights, structurally shared across [NoteMeta] steps.
class PageHighlightsSnapshot {
  final List<PdfHighlight> highlights;
  final int fingerprint;

  PageHighlightsSnapshot._(this.highlights, this.fingerprint);

  factory PageHighlightsSnapshot.capture(int page, List<PdfHighlight> current, PageHighlightsSnapshot? previous) {
    if (previous != null && previous.highlights.length == current.length) {
      var allMatch = true;
      for (var i = 0; i < current.length; i++) {
        if (!identical(previous.highlights[i], current[i]) && previous.highlights[i].id != current[i].id) {
          allMatch = false;
          break;
        }
      }
      if (allMatch) return previous;
    }
    final copies = List<PdfHighlight>.unmodifiable(current);
    final fp = Object.hashAll([
      for (final h in copies) Object.hash(page, h.id),
    ]);
    return PageHighlightsSnapshot._(copies, fp);
  }
}

/// Everything about a note that is not a pen stroke (those are taken back one by one): the title, the look of the pages, the
/// written document, the text boxes, the pictures and the highlights. Two of them are the same note when [fingerprint] is.
class NoteMeta {
  final String title;
  final PageBackground background;
  final LayerStack layers;
  final PageFormat format;
  final bool landscape;
  final double marginLeft, marginRight, marginTop, marginBottom;
  final String? themeImage;
  final String documentText;
  final List<TextSpanAttribute> documentSpans;
  final int documentSpansFingerprint;
  final Map<int, PageBoxesSnapshot> boxes;
  final Map<int, PageImagesSnapshot> images;
  final Map<int, PageHighlightsSnapshot> highlights;
  final int fingerprint;

  NoteMeta._(
    this.title,
    this.background,
    this.layers,
    this.format,
    this.landscape,
    this.marginLeft,
    this.marginRight,
    this.marginTop,
    this.marginBottom,
    this.themeImage,
    this.documentText,
    this.documentSpans,
    this.documentSpansFingerprint,
    this.boxes,
    this.images,
    this.highlights,
  ) : fingerprint = Object.hashAll([
          title,
          background,
          layers.fingerprint,
          format,
          landscape,
          marginLeft,
          marginRight,
          marginTop,
          marginBottom,
          themeImage,
          documentText,
          documentSpansFingerprint,
          for (final e in boxes.entries)
            if (e.value.boxes.isNotEmpty) e.value.fingerprint,
          for (final e in images.entries)
            if (e.value.images.isNotEmpty) e.value.fingerprint,
          for (final e in highlights.entries)
            if (e.value.highlights.isNotEmpty) e.value.fingerprint,
        ]);
}

/// What can be taken back in the open note. Lines are steps of [stack] made by who draws and erases them; everything else (the title,
/// the look of the pages, the written document, boxes, pictures, highlights) is noticed a moment after it happened, by comparing the note
/// with how it was ([base]), and taken back as a whole.
class NoteUndo {
  NoteUndo(this.doc, {required bool Function() ready, required bool Function() busy, required VoidCallback restored, required VoidCallback recorded})
      : _ready = ready,
        _busy = busy,
        _restored = restored,
        _recorded = recorded;

  final NoteDoc doc;
  final UndoStack stack = UndoStack();

  /// The note as it was at the last step; null until it is loaded.
  NoteMeta? base;

  /// Whether the note is loaded and still shown.
  final bool Function() _ready;

  /// Whether a line is being drawn or something dragged: the step is then the whole movement, and is looked at later.
  final bool Function() _busy;

  /// A step put the note back: what is shown of it has to follow.
  final VoidCallback _restored;

  /// A step that was noticed is on the stack.
  final VoidCallback _recorded;

  Timer? _timer;
  bool _recording = false;

  NoteMeta capture([NoteMeta? previous]) {
    final prev = previous ?? base;
    final currentSpans = doc.document.attributes;
    final List<TextSpanAttribute> documentSpans;
    final int documentSpansFingerprint;
    if (prev != null && _sameSpans(prev.documentSpans, currentSpans)) {
      documentSpans = prev.documentSpans;
      documentSpansFingerprint = prev.documentSpansFingerprint;
    } else {
      documentSpans = List<TextSpanAttribute>.unmodifiable([for (final a in currentSpans) a.copy()]);
      documentSpansFingerprint = Object.hashAll([for (final a in documentSpans) a.fingerprint]);
    }
    final boxes = Map<int, PageBoxesSnapshot>.unmodifiable({
      for (final e in doc.textBoxes.entries)
        e.key: PageBoxesSnapshot.capture(e.key, e.value, prev?.boxes[e.key]),
    });
    final images = Map<int, PageImagesSnapshot>.unmodifiable({
      for (final e in doc.images.entries)
        e.key: PageImagesSnapshot.capture(e.key, e.value, prev?.images[e.key]),
    });
    final highlights = Map<int, PageHighlightsSnapshot>.unmodifiable({
      for (final e in doc.highlights.entries)
        e.key: PageHighlightsSnapshot.capture(e.key, e.value, prev?.highlights[e.key]),
    });
    return NoteMeta._(
      doc.title.text,
      doc.background,
      doc.lay.stack,
      doc.pageFormat,
      doc.landscape,
      doc.layout.marginLeft,
      doc.layout.marginRight,
      doc.layout.marginTop,
      doc.layout.marginBottom,
      doc.themeImage,
      doc.document.text,
      documentSpans,
      documentSpansFingerprint,
      boxes,
      images,
      highlights,
    );
  }

  void _apply(NoteMeta m) {
    doc.title.text = m.title;
    doc.background = m.background;
    doc.lay.stack = m.layers;
    doc.pageFormat = m.format;
    doc.landscape = m.landscape;
    doc.layout.marginLeft = m.marginLeft;
    doc.layout.marginRight = m.marginRight;
    doc.layout.marginTop = m.marginTop;
    doc.layout.marginBottom = m.marginBottom;
    doc.themeImage = m.themeImage;
    if (doc.document.text != m.documentText) doc.document.text = m.documentText;
    doc.document.attributes
      ..clear()
      ..addAll(m.documentSpans);
    doc.textBoxes
      ..clear()
      ..addAll({
        for (final e in m.boxes.entries)
          e.key: [
            for (final c in e.value.boxes)
              () {
                c.restore();
                return c.box;
              }(),
          ],
      });
    doc.images
      ..clear()
      ..addAll({
        for (final e in m.images.entries)
          e.key: [
            for (final c in e.value.images)
              () {
                c.restore();
                return c.image;
              }(),
          ],
      });
    doc.highlights
      ..clear()
      ..addAll({for (final e in m.highlights.entries) e.key: List.of(e.value.highlights)});
    _restored();
  }


  /// Notes that something may have changed; a moment after the last change it is looked at ([record]).
  void soon() {
    if (base == null) return;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 600), record);
  }

  /// Looks at the note now: if something other than strokes changed since the last step, that is a step.
  void flush() {
    if (_timer?.isActive ?? false) {
      _timer!.cancel();
      record();
    }
  }

  void record() {
    final before = base;
    if (!_ready() || before == null) return;
    if (_busy()) {
      _timer = Timer(const Duration(milliseconds: 300), record);
      return;
    }
    final after = capture(before);
    if (after.fingerprint == before.fingerprint) return;
    _recording = true;
    stack.push(UndoStep(
      () => _apply(before),
      () => _apply(after),
    ));
    _recording = false;
    base = after;
    _recorded();
  }

  /// A step of the drawing was made, or the others changed the note: what is different now belongs to it, not to a step of its own.
  void absorb() {
    if (_recording || !_ready()) return;
    base = capture();
  }

  void dispose() => _timer?.cancel();
}
