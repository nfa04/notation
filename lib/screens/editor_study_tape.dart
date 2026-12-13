part of 'fixed_page_note_editor.dart';

/// Whether the exports of a note hold the study tape that is still on (the default is that they do not).
const exportStudyTapeSetting = 'export_study_tape';

/// Study tape (see `lib/models/study_tape.dart`): a strip dragged over an answer hides it, a tap on the tape peels it back and another
/// puts it on again. The strips are lines of the page, so they are saved, synced and sent in live sessions with the rest of the page;
/// reading handwriting and searching never see them (a tape is not writing), and exports leave them out unless asked.
extension _EditorStudyTape on _FixedPageNoteEditorState {
  /// Whether the tool takes the pen's drags now.
  bool get _tapeOn => _tapeTool && _mode == CanvasInteractionMode.draw && !_erasing && !_lassoing && _on(Feature.studyTape);

  /// Switches the tool on or off (from the button); the draw mode is gone to if needed. A drag with it makes a rectangle of tape.
  void _toggleTapeTool() {
    if (_mode != CanvasInteractionMode.draw) _selectMode(CanvasInteractionMode.draw);
    setState(() {
      _tapeTool = !_tapeTool;
      if (_tapeTool) {
        _gapTool = false;
        _bucket = false;
        _picking = false;
        _erasing = false;
        _lassoing = false;
        _lassoPath = null;
        _highlighter = false;
        _brush = penBrushId;
        _chosenDrawTool = null;
        _shape = ShapeTool.rectangle;
      } else {
        _shape = ShapeTool.freehand;
      }
    });
  }

  /// The tapes of page [page] (all of them, in the order they lie).
  List<DrawingStroke> _tapesOf(int page) => [for (final s in _strokesPerPage[page] ?? const <DrawingStroke>[]) if (s.isTape) s];

  /// Peels [tape] back or puts it on again, as one step to take back.
  void _peelTape(DrawingStroke tape) {
    setState(() {
      toggleStudyTape(tape);
      _undoStack.push(UndoStep(() => toggleStudyTape(tape), () => toggleStudyTape(tape)));
    });
    _scheduleSave();
  }

  /// The pen was lifted after a drag (or a tap) with the tape tool on page [pageIndex]: [stroke] is the rectangle that was dragged
  /// (already taken off the page).
  void _tapeUp(int pageIndex, DrawingStroke stroke, bool tap) {
    final list = _strokesPerPage.putIfAbsent(pageIndex, () => []);
    if (tap) {
      final hit = studyTapeAt([for (final s in list) if (_layers.byId(s.layer).visible) s], _downAt);
      if (hit != null) _peelTape(hit);
      return;
    }
    final area = stroke.tapeArea;
    if (area.width < 12 || area.height < 8) return;
    _clearSelection();
    list.add(stroke);
    _undoStack.push(UndoStep(() => _strokesPerPage[pageIndex]?.remove(stroke), () => _strokesPerPage.putIfAbsent(pageIndex, () => []).add(stroke)));
  }

  /// Whether "Tape over the selection" is offered.
  bool get _canTapeSelection => _on(Feature.studyTape) && _selectedStrokePage >= 0 && _tightSelectionBounds() != null;

  /// Lays a strip of tape over what is selected.
  void _tapeOverSelection() {
    final page = _selectedStrokePage;
    var area = _tightSelectionBounds();
    if (page < 0 || area == null) return;
    area = area.inflate(6);
    if (!_infinite) area = area.intersect(Offset.zero & Size(_paperWidth, _heightOf(page)));
    if (area.width < 4 || area.height < 4) return;
    final tape = newStudyTape(area, author: _authorship.current, layer: _drawingLayer.id);
    setState(() {
      _clearSelection();
      _strokesPerPage.putIfAbsent(page, () => []).add(tape);
      _undoStack.push(UndoStep(() => _strokesPerPage[page]?.remove(tape), () => _strokesPerPage.putIfAbsent(page, () => []).add(tape)));
    });
    _scheduleSave();
  }

  /// Puts all the tape of the visible page on ([peel] false) or peels it back, as one step to take back.
  void _setAllTape({required bool peel}) {
    final page = _visiblePage().$1;
    final changed = setStudyTapes(_strokesPerPage[page] ?? const <DrawingStroke>[], peeled: peel);
    if (changed.isEmpty) return;
    setState(() {
      _undoStack.push(UndoStep(() => setStudyTapes(changed, peeled: !peel), () => setStudyTapes(changed, peeled: peel)));
    });
    _scheduleSave();
  }

  /// Whether cards can be made of the tape of the page that is shown.
  bool get _canMakeTapeCards => widget.cards != null && _on(Feature.flashcards) && _tapesOf(_visiblePage().$1).isNotEmpty;

  /// Makes a card of each taped part of the page that is shown: the page without the tape is the picture, each strip covers its
  /// part and is asked for in turn, the others staying covered (the same cards as covers drawn on a picture by hand).
  Future<void> _makeCardsFromTape() async {
    final cards = widget.cards;
    final page = _visiblePage().$1;
    final tapes = _tapesOf(page);
    if (cards == null || tapes.isEmpty) return;
    var area = tapes.map((t) => t.tapeArea).reduce((a, b) => a.expandToInclude(b)).inflate(24);
    if (!_infinite) area = area.intersect(Offset.zero & Size(_paperWidth, _heightOf(page)));
    if (area.width < 4 || area.height < 4) return;
    final messenger = ScaffoldMessenger.of(context);
    final scale = (1200 / area.width).clamp(1.0, 3.0);
    final width = (area.width * scale).round(), height = math.max(1, (area.height * scale).round());
    final Uint8List png;
    try {
      png = await picturePage(_exportScene(tape: StudyTapeInExport.none), page, ImagePreset.screen, seeThrough: false, area: area, across: width.toDouble());
    } catch (e) {
      if (mounted) messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Could not make the picture: {error}', {'error': userMessage(e)}))));
      return;
    }
    if (!mounted) return;
    final picture = await cards.putPicture(png, width: width, height: height);
    final base = RegionCard(picture: picture, width: width, height: height, note: widget.noteId, page: page, area: [area.left, area.top, area.width, area.height]);
    final made = CardDraft(kind: CardDraftKind.covers, masks: tapeCovers(tapes, area), hideAll: true).cards(base);
    final added = await cards.addAll(widget.noteId, made);
    if (!mounted) return;
    messenger.showSnackBar(SnackBar(
      key: const ValueKey('cards-made'),
      content: Text.verbatim(added == 0 ? tr('These cards are kept for review already.') : trCount(added, '{n} card kept for review', '{n} cards kept for review')),
    ));
  }

  /// The menu beside the tape button (it is there while the tool is on).
  Widget _tapeMenu() => PopupMenuButton<String>(
        key: const ValueKey('study-tape-menu'),
        tooltip: tr('Study tape: hide or show all, make cards'),
        padding: EdgeInsets.zero,
        iconSize: 20,
        icon: const Icon(Symbols.more_vert, size: 20),
        onSelected: (what) {
          switch (what) {
            case 'hide':
              _setAllTape(peel: false);
            case 'show':
              _setAllTape(peel: true);
            case 'cards':
              unawaited(_makeCardsFromTape());
            case 'export':
              setState(() => _exportTape = !_exportTape);
              unawaited(widget.repository.settings.set(exportStudyTapeSetting, _exportTape ? '1' : '0'));
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(key: const ValueKey('study-tape-hide-all'), value: 'hide', child: Text(tr('Hide all'))),
          PopupMenuItem(key: const ValueKey('study-tape-show-all'), value: 'show', child: Text(tr('Show all'))),
          if (_canMakeTapeCards) PopupMenuItem(key: const ValueKey('study-tape-cards'), value: 'cards', child: Text(tr('Make cards from tape'))),
          CheckedPopupMenuItem(key: const ValueKey('study-tape-export'), value: 'export', checked: _exportTape, child: Text(tr('Include study tape'))),
        ],
      );
}
