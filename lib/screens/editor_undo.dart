part of 'fixed_page_note_editor.dart';

@visibleForTesting
Object? debugMetaBoxesPage(State state, int page) =>
    state is _FixedPageNoteEditorState ? state._undo.base?.boxes[page] : null;

@visibleForTesting
Object? debugMetaBoxCopy(State state, int page, int index) {
  if (state is! _FixedPageNoteEditorState) return null;
  final list = state._undo.base?.boxes[page]?.boxes;
  if (list == null || index < 0 || index >= list.length) return null;
  return list[index];
}

@visibleForTesting
Object? debugMetaImagesPage(State state, int page) =>
    state is _FixedPageNoteEditorState ? state._undo.base?.images[page] : null;

@visibleForTesting
Object? debugMetaHighlightsPage(State state, int page) =>
    state is _FixedPageNoteEditorState ? state._undo.base?.highlights[page] : null;

@visibleForTesting
Object? debugMetaDocumentSpans(State state) =>
    state is _FixedPageNoteEditorState ? state._undo.base?.documentSpans : null;

@visibleForTesting
int? debugMetaFingerprint(State state) =>
    state is _FixedPageNoteEditorState ? state._undo.base?.fingerprint : null;

@visibleForTesting
void debugRecordEditorMeta(State state) {
  if (state is _FixedPageNoteEditorState) state._recordMeta();
}

/// Taking back and redoing drawing, erasing and moving, and every other change to the note.
extension _EditorUndo on _FixedPageNoteEditorState {
  /// A step that took [removed] (and [boxes] and [images]) away (see [NoteSession.commitRemoval]).
  void _pushRemoval(List<RemovedStroke> removed, {List<RemovedBox> boxes = const [], List<RemovedImage> images = const []}) =>
      _noteSession.commitRemoval(removed, boxes: boxes, images: images);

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
    _noteSession.commitErase(removed, pieces);
  }

  /// Takes [moved] from page [from] of [pages] to page [to]: to the end, or to the places they have in [order].
  void _moveAmong<T>(Map<int, List<T>> pages, List<T> moved, int from, int to, List<T>? order) {
    pages[from]?.removeWhere(moved.contains);
    final list = pages.putIfAbsent(to, () => []);
    if (order == null) return list.addAll(moved);
    int at(T item) => order.indexOf(item);
    for (final item in [...moved]..sort((a, b) => at(a).compareTo(at(b)))) {
      list.insert(at(item) < 0 ? list.length : math.min(at(item), list.length), item);
    }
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
      // (back where it was, each thing takes its old place among the others again, or it would lie on top of them)
      final back = to == start.page;
      if (from == to && !back) return;
      _moveAmong(_strokesPerPage, start.strokes, from, to, back ? start.strokeOrder : null);
      _moveAmong(_textBoxesPerPage, start.boxes, from, to, back ? start.boxOrder : null);
      _moveAmong(_imagesPerPage, start.images, from, to, back ? start.imageOrder : null);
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
      _undo.base = _captureMeta();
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
      _undo.base = _captureMeta();
    });
    _agentChanges.reconcile(); // (a mark of the assistant goes with what was taken back, and comes back with it)
    _scheduleSave();
  }

  // ---- everything that is not a stroke: noticed a moment after it happened, and taken back as a whole

  NoteMeta _captureMeta([NoteMeta? previous]) => _undo.capture(previous);

  /// Looks at the note now: if something other than strokes changed since the last step, that is a step.
  void _flushMeta() => _undo.flush();

  void _recordMeta() => _undo.record();

  /// A step of the drawing was made, or the others changed the note: what is different now belongs to it, not to a step of its own.
  void _absorbMeta() => _undo.absorb();

  /// After a step put the note back as it was: what is shown of it follows, and what is gone is not selected.
  void _metaRestored() {
    _originChanged(); // (a mark may have come back or gone)
    _boxes.layouts.clear();
    _boxes.reflowAll(); // (the frames of a chain show the parts of the text as it is now)
    final present = {for (final l in _textBoxesPerPage.values) for (final b in l) b};
    if (_activeSelectedBox != null && !present.contains(_activeSelectedBox)) _activeSelectedBox = null;
    final images = {for (final l in _imagesPerPage.values) for (final i in l) i};
    if (_selectedImage != null && !images.contains(_selectedImage)) _selectedImage = null;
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
