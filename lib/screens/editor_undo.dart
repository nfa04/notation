part of 'fixed_page_note_editor.dart';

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
class _BoxCopy {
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

  _BoxCopy._({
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

  factory _BoxCopy(TextBoxWidgetModel box) {
    final spans = List<TextSpanAttribute>.unmodifiable([for (final a in box.attributes) a.copy()]);
    return _BoxCopy._(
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

class _ImageCopy {
  final ImageItem image;
  final Offset position;
  final Size size;
  final String layer;
  _ImageCopy(this.image)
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

/// Immutable per-page snapshot of text boxes, structurally shared across [_Meta] steps.
class _PageBoxesSnapshot {
  final List<_BoxCopy> boxes;
  final int fingerprint;

  _PageBoxesSnapshot._(this.boxes, this.fingerprint);

  factory _PageBoxesSnapshot.capture(int page, List<TextBoxWidgetModel> current, _PageBoxesSnapshot? previous) {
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
    final copies = List<_BoxCopy>.unmodifiable([
      for (var i = 0; i < current.length; i++)
        previous != null && i < previous.boxes.length && previous.boxes[i].matches(current[i])
            ? previous.boxes[i]
            : _BoxCopy(current[i]),
    ]);
    final fp = Object.hashAll([
      for (final b in copies)
        Object.hash(page, b.box.id, b.position, b.size, b.textSize, b.style, b.text, b.spansFingerprint, b.layer, b.chainId, b.chainOrder),
    ]);
    return _PageBoxesSnapshot._(copies, fp);
  }
}

/// Immutable per-page snapshot of images, structurally shared across [_Meta] steps.
class _PageImagesSnapshot {
  final List<_ImageCopy> images;
  final int fingerprint;

  _PageImagesSnapshot._(this.images, this.fingerprint);

  factory _PageImagesSnapshot.capture(int page, List<ImageItem> current, _PageImagesSnapshot? previous) {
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
    final copies = List<_ImageCopy>.unmodifiable([
      for (var i = 0; i < current.length; i++)
        previous != null && i < previous.images.length && previous.images[i].matches(current[i])
            ? previous.images[i]
            : _ImageCopy(current[i]),
    ]);
    final fp = Object.hashAll([
      for (final m in copies) Object.hash(page, m.image.id, m.position, m.size, m.layer),
    ]);
    return _PageImagesSnapshot._(copies, fp);
  }
}

/// Immutable per-page snapshot of PDF highlights, structurally shared across [_Meta] steps.
class _PageHighlightsSnapshot {
  final List<PdfHighlight> highlights;
  final int fingerprint;

  _PageHighlightsSnapshot._(this.highlights, this.fingerprint);

  factory _PageHighlightsSnapshot.capture(int page, List<PdfHighlight> current, _PageHighlightsSnapshot? previous) {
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
    return _PageHighlightsSnapshot._(copies, fp);
  }
}

/// Everything about a note that is not a pen stroke (those are taken back one by one): the title, the look of the pages, the
/// written document, the text boxes, the pictures and the highlights. Two of them are the same note when [fingerprint] is.
class _Meta {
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
  final Map<int, _PageBoxesSnapshot> boxes;
  final Map<int, _PageImagesSnapshot> images;
  final Map<int, _PageHighlightsSnapshot> highlights;
  final int fingerprint;

  _Meta._(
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

@visibleForTesting
Object? debugMetaBoxesPage(State state, int page) =>
    state is _FixedPageNoteEditorState ? state._metaBase?.boxes[page] : null;

@visibleForTesting
Object? debugMetaBoxCopy(State state, int page, int index) {
  if (state is! _FixedPageNoteEditorState) return null;
  final list = state._metaBase?.boxes[page]?.boxes;
  if (list == null || index < 0 || index >= list.length) return null;
  return list[index];
}

@visibleForTesting
Object? debugMetaImagesPage(State state, int page) =>
    state is _FixedPageNoteEditorState ? state._metaBase?.images[page] : null;

@visibleForTesting
Object? debugMetaHighlightsPage(State state, int page) =>
    state is _FixedPageNoteEditorState ? state._metaBase?.highlights[page] : null;

@visibleForTesting
Object? debugMetaDocumentSpans(State state) =>
    state is _FixedPageNoteEditorState ? state._metaBase?.documentSpans : null;

@visibleForTesting
int? debugMetaFingerprint(State state) =>
    state is _FixedPageNoteEditorState ? state._metaBase?.fingerprint : null;

@visibleForTesting
void debugRecordEditorMeta(State state) {
  if (state is _FixedPageNoteEditorState) state._recordMeta();
}

/// Taking back and redoing drawing, erasing and moving, and every other change to the note.
extension _EditorUndo on _FixedPageNoteEditorState {
  /// Puts [removed] (taken out of their pages) back where they were.
  void _putBack(List<({int page, int index, DrawingStroke stroke})> removed) {
    final ordered = [...removed]..sort((a, b) => a.index.compareTo(b.index));
    for (final r in ordered) {
      final list = _strokesPerPage.putIfAbsent(r.page, () => []);
      list.insert(r.index.clamp(0, list.length), r.stroke);
    }
  }

  /// A step that took [removed] (and [boxes] and [images]) away: undone by putting them back.
  void _pushRemoval(
    List<({int page, int index, DrawingStroke stroke})> removed, {
    List<({int page, int index, TextBoxWidgetModel box})> boxes = const [],
    List<({int page, int index, ImageItem image})> images = const [],
  }) {
    if (removed.isEmpty && boxes.isEmpty && images.isEmpty) return;
    final copy = List.of(removed), boxCopy = List.of(boxes), imageCopy = List.of(images);
    _undoStack.push(UndoStep(
      () {
        _putBack(copy);
        for (final r in boxCopy..sort((a, b) => a.index.compareTo(b.index))) {
          final list = _textBoxesPerPage.putIfAbsent(r.page, () => []);
          list.insert(r.index.clamp(0, list.length), r.box);
        }
        for (final r in imageCopy..sort((a, b) => a.index.compareTo(b.index))) {
          final list = _imagesPerPage.putIfAbsent(r.page, () => []);
          list.insert(r.index.clamp(0, list.length), r.image);
        }
      },
      () {
        for (final r in copy) {
          _strokesPerPage[r.page]?.remove(r.stroke);
        }
        for (final r in boxCopy) {
          _textBoxesPerPage[r.page]?.remove(r.box);
        }
        for (final r in imageCopy) {
          _imagesPerPage[r.page]?.remove(r.image);
        }
      },
    ));
  }

  void _commitErase() {
    _eraseLast = null; // (the next stroke of the eraser starts where it touches)
    _eraseKept.clear(); // (the writing it was held off is seen now)
    if (_erased.isEmpty) {
      _cutPieces.clear();
      return;
    }
    final pieces = {for (final e in _cutPieces.entries) e.key: List.of(e.value)};
    final removed = List.of(_erased);
    _erased.clear();
    _cutPieces.clear();
    if (removed.isEmpty) return;
    if (pieces.values.every((l) => l.isEmpty)) return _pushRemoval(removed);
    // one step for the whole gesture: the lines it cut (and took) come back and the pieces go, or the other way round
    _undoStack.push(UndoStep(
      () {
        for (final e in pieces.entries) {
          _strokesPerPage[e.key]?.removeWhere(e.value.contains);
        }
        _putBack(removed);
      },
      () {
        final at = <int, int>{}; // (the pieces go where the first of the lines they came from was)
        for (final r in removed) {
          at[r.page] = math.min(at[r.page] ?? r.index, r.index);
          _strokesPerPage[r.page]?.remove(r.stroke);
        }
        for (final e in pieces.entries) {
          final list = _strokesPerPage.putIfAbsent(e.key, () => []);
          list.insertAll((at[e.key] ?? list.length).clamp(0, list.length), e.value);
        }
      },
    ));
  }

  void _commitStrokeMove() {
    final start = _strokeDragStart;
    _strokeDragStart = null;
    if (start == null) return;
    final end = [for (final st in start.strokes) List.of(st.points)];
    final boxEnd = [for (final b in start.boxes) b.position];
    final imageEnd = [for (final m in start.images) m.position];
    final endPage = _selectedStrokePage;
    var changed = endPage != start.page;
    for (var i = 0; i < end.length && !changed; i++) {
      changed = end[i].length != start.points[i].length ||
          [for (var k = 0; k < end[i].length; k++) end[i][k] != start.points[i][k]].contains(true);
    }
    for (var i = 0; i < boxEnd.length && !changed; i++) {
      changed = boxEnd[i] != start.boxAt[i];
    }
    for (var i = 0; i < imageEnd.length && !changed; i++) {
      changed = imageEnd[i] != start.imageAt[i];
    }
    if (!changed) return;
    void place(List<List<Offset>> points, List<Offset> boxAt, List<Offset> imageAt, int from, int to) {
      for (var i = 0; i < start.strokes.length; i++) {
        start.strokes[i].points
          ..clear()
          ..addAll(points[i]);
      }
      for (var i = 0; i < start.boxes.length; i++) {
        start.boxes[i].position = boxAt[i];
      }
      for (var i = 0; i < start.images.length; i++) {
        start.images[i].position = imageAt[i];
      }
      if (from != to) {
        _strokesPerPage[from]?.removeWhere(start.strokes.contains);
        _strokesPerPage.putIfAbsent(to, () => []).addAll(start.strokes);
        _textBoxesPerPage[from]?.removeWhere(start.boxes.contains);
        _textBoxesPerPage.putIfAbsent(to, () => []).addAll(start.boxes);
        _imagesPerPage[from]?.removeWhere(start.images.contains);
        _imagesPerPage.putIfAbsent(to, () => []).addAll(start.images);
      }
    }

    _undoStack.push(UndoStep(
      () => place(start.points, start.boxAt, start.imageAt, endPage, start.page),
      () => place(end, boxEnd, imageEnd, start.page, endPage),
    ));
  }

  /// Wipes the drawings and highlights of the page on screen; one step to take back.
  void _clearPage() {
    final page = _visiblePage().$1;
    final strokes = List.of(_strokesPerPage[page] ?? const <DrawingStroke>[]);
    final highlights = List.of(_highlightsPerPage[page] ?? const <PdfHighlight>[]);
    if (strokes.isEmpty && highlights.isEmpty) return;
    setState(() {
      _strokesPerPage[page]?.clear();
      _highlightsPerPage[page]?.clear();
      _clearSelection();
      _undoStack.push(UndoStep(
        () {
          _strokesPerPage.putIfAbsent(page, () => []).addAll(strokes);
          _highlightsPerPage.putIfAbsent(page, () => []).addAll(highlights);
        },
        () {
          _strokesPerPage[page]?.clear();
          _highlightsPerPage[page]?.clear();
        },
      ));
    });
    _scheduleSave();
  }

  void _undoDrawing() {
    if (_currentActiveStroke != null) return; // the pen is on the page
    _flushMeta();
    setState(() {
      _clearSelection();
      _undoStack.undo();
      _metaBase = _captureMeta();
    });
    _agentChanges.reconcile(); // (a mark of the assistant goes with what was taken back, and comes back with it)
    _scheduleSave();
  }

  void _redoDrawing() {
    if (_currentActiveStroke != null) return;
    _flushMeta();
    setState(() {
      _clearSelection();
      _undoStack.redo();
      _metaBase = _captureMeta();
    });
    _agentChanges.reconcile(); // (a mark of the assistant goes with what was taken back, and comes back with it)
    _scheduleSave();
  }

  // ---- everything that is not a stroke: noticed a moment after it happened, and taken back as a whole

  _Meta _captureMeta([_Meta? previous]) {
    final prev = previous ?? _metaBase;
    final currentSpans = _documentController.attributes;
    final List<TextSpanAttribute> documentSpans;
    final int documentSpansFingerprint;
    if (prev != null && _sameSpans(prev.documentSpans, currentSpans)) {
      documentSpans = prev.documentSpans;
      documentSpansFingerprint = prev.documentSpansFingerprint;
    } else {
      documentSpans = List<TextSpanAttribute>.unmodifiable([for (final a in currentSpans) a.copy()]);
      documentSpansFingerprint = Object.hashAll([for (final a in documentSpans) a.fingerprint]);
    }
    final boxes = Map<int, _PageBoxesSnapshot>.unmodifiable({
      for (final e in _textBoxesPerPage.entries)
        e.key: _PageBoxesSnapshot.capture(e.key, e.value, prev?.boxes[e.key]),
    });
    final images = Map<int, _PageImagesSnapshot>.unmodifiable({
      for (final e in _imagesPerPage.entries)
        e.key: _PageImagesSnapshot.capture(e.key, e.value, prev?.images[e.key]),
    });
    final highlights = Map<int, _PageHighlightsSnapshot>.unmodifiable({
      for (final e in _highlightsPerPage.entries)
        e.key: _PageHighlightsSnapshot.capture(e.key, e.value, prev?.highlights[e.key]),
    });
    return _Meta._(
      _titleController.text,
      _background,
      _layers,
      _pageFormat,
      _landscape,
      _marginLeft,
      _marginRight,
      _marginTop,
      _marginBottom,
      _themeImage,
      _documentController.text,
      documentSpans,
      documentSpansFingerprint,
      boxes,
      images,
      highlights,
    );
  }

  void _applyMeta(_Meta m) {
    _titleController.text = m.title;
    _background = m.background;
    _layers = m.layers;
    _pageFormat = m.format;
    _landscape = m.landscape;
    _marginLeft = m.marginLeft;
    _marginRight = m.marginRight;
    _marginTop = m.marginTop;
    _marginBottom = m.marginBottom;
    _themeImage = m.themeImage;
    if (_documentController.text != m.documentText) _documentController.text = m.documentText;
    _documentController.attributes
      ..clear()
      ..addAll(m.documentSpans);
    _textBoxesPerPage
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
    _imagesPerPage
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
    _highlightsPerPage
      ..clear()
      ..addAll({for (final e in m.highlights.entries) e.key: List.of(e.value.highlights)});
    _originChanged(); // (a mark may have come back or gone)
    _boxes.layouts.clear();
    _boxes.reflowAll(); // (the frames of a chain show the parts of the text as it is now)
    final present = {for (final l in _textBoxesPerPage.values) for (final b in l) b};
    if (_activeSelectedBox != null && !present.contains(_activeSelectedBox)) _activeSelectedBox = null;
    final images = {for (final l in _imagesPerPage.values) for (final i in l) i};
    if (_selectedImage != null && !images.contains(_selectedImage)) _selectedImage = null;
  }

  /// Notes that something may have changed; a moment after the last change it is looked at ([_recordMeta]).
  void _metaSoon() {
    if (_metaBase == null) return;
    _metaTimer?.cancel();
    _metaTimer = Timer(const Duration(milliseconds: 600), _recordMeta);
  }

  /// Looks at the note now: if something other than strokes changed since the last step, that is a step.
  void _flushMeta() {
    if (_metaTimer?.isActive ?? false) {
      _metaTimer!.cancel();
      _recordMeta();
    }
  }

  void _recordMeta() {
    final before = _metaBase;
    if (!mounted || !_loaded || before == null) return;
    // not in the middle of drawing or of dragging something: the step is the whole movement
    if (_currentActiveStroke != null || _strokeDragStart != null || _drag != null) {
      _metaTimer = Timer(const Duration(milliseconds: 300), _recordMeta);
      return;
    }
    final after = _captureMeta(before);
    if (after.fingerprint == before.fingerprint) return;
    _recordingMeta = true;
    _undoStack.push(UndoStep(
      () => _applyMeta(before),
      () => _applyMeta(after),
    ));
    _recordingMeta = false;
    _metaBase = after;
    _undoTick.value++; // (the undo button; not a setState, which would put the saving off)
  }

  /// A step of the drawing was made, or the others changed the note: what is different now belongs to it, not to a step of its own.
  void _absorbMeta() {
    if (_recordingMeta || !_loaded) return;
    _metaBase = _captureMeta();
  }

  /// Erases what the eraser touches at [position] on [pageIndex], and on its way there from where it was at the event before (a quick
  /// sweep moves further than the eraser's size between two events, and would jump over a thin line).
  void _eraseAt(int pageIndex, Offset position) {
    final last = _eraseLast;
    _eraseLast = (page: pageIndex, at: position);
    final from = last != null && last.page == pageIndex ? last.at : null;
    final strokes = _strokesPerPage[pageIndex];
    if (strokes == null) return;
    var erased = false;
    final radius = _tools.eraserRadius, partly = _tools.erasesPartly, onlyHighlighter = _tools.erasesOnlyHighlighter;
    for (var i = strokes.length - 1; i >= 0; i--) {
      final stroke = strokes[i];
      if (onlyHighlighter && !stroke.isHighlighterLine) continue;
      if (!stroke.isNear(position, radius, from: from) || !_layers.editable(stroke)) continue;
      if (_inkFeatures.eraserKeeps(pageIndex, stroke)) continue; // (not drawn: its ink is shown first)
      // (the pixel eraser: what is left of the line on either side takes its place; one that is not a plain line goes whole)
      final pieces = partly && stroke.canBeCut ? stroke.cutBy(position, radius, from: from) : null;
      if (partly && pieces == null && stroke.canBeCut) continue; // (it is near, but no point of it is under the eraser: nothing to take)
      final madeNow = _cutPieces[pageIndex]?.remove(stroke) ?? false; // (a piece of an earlier pass of this gesture is not a line that was there before)
      if (!madeNow) _erased.add((page: pageIndex, index: i, stroke: stroke));
      strokes.removeAt(i);
      if (pieces != null && pieces.isNotEmpty) {
        strokes.insertAll(i, pieces);
        _cutPieces.putIfAbsent(pageIndex, () => []).addAll(pieces);
      }
      erased = true;
    }
    if (!erased) return;
    // (only the lines of the page are built again, not the editor, unless more than they changed)
    if (_erasesQuietly(pageIndex)) {
      _inkChanged(pageIndex);
    } else {
      setState(() {});
    }
  }

  /// Whether erasing on [page] changes nothing but its lines: nothing is selected (an erased line may have been), no connector there
  /// may have to follow a shape that went, and the page that is always left empty at the end is still where it was.
  bool _erasesQuietly(int page) =>
      _selection.isEmpty &&
      _groupBoxes.isEmpty &&
      _groupImages.isEmpty &&
      (_infinite || _pageCount == _shownPageCount) &&
      !(_strokesPerPage[page]?.any((s) => s.link?.isLinked ?? false) ?? false);
}
