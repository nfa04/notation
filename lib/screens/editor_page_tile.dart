part of 'fixed_page_note_editor.dart';

/// A ring where the pen hovers over the page, as big as the line it would draw.
class _HoverRing extends CustomPainter {
  final Offset at;
  final double radius;
  final Color color;
  const _HoverRing(this.at, this.radius, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final r = radius < 2 ? 2.0 : radius;
    canvas.drawCircle(at, r, Paint()..color = Colors.white.withValues(alpha: 0.5)..style = PaintingStyle.stroke..strokeWidth = 2.5);
    canvas.drawCircle(at, r, Paint()..color = color.withValues(alpha: 0.9)..style = PaintingStyle.stroke..strokeWidth = 1);
  }

  @override
  bool shouldRepaint(_HoverRing old) => old.at != at || old.radius != radius || old.color != color;
}

/// White paper with a spinner: a page that is being read or drawn.
/// What is on screen of a page, rendered as sharp as the zoom needs: [rect] is where it goes, in units of the page, and [fullWidth]
/// the width in pixels the whole page would have at that sharpness.
class _SharpPatch {
  final ui.Image image;
  final Rect rect;
  final int fullWidth;
  _SharpPatch(this.image, this.rect, this.fullWidth);

  void dispose() => image.dispose();
}

/// A page's tile that is built again when the selection controller says something on this page moved (a handle that is pulled, a thing
/// that is dragged), and for a change of the guides or the symmetry (which are on every page). The editor is not built for it.
class _SelectionScoped extends StatefulWidget {
  final int index;
  final SelectionController controller;

  /// What else a page shows: the layers' opacities and the like, and the marks and underlines of what was read of the writing; the
  /// page is built again when these change.
  final Listenable also;
  final Widget Function() build;
  const _SelectionScoped({required this.index, required this.controller, required this.also, required this.build});

  @override
  State<_SelectionScoped> createState() => _SelectionScopedState();
}

class _SelectionScopedState extends State<_SelectionScoped> {
  /// The change of the controller this tile was last built for (or knew it need not be).
  int _seen = -1;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    widget.also.addListener(_layersChanged);
  }

  void _layersChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(_SelectionScoped old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
    if (old.also != widget.also) {
      old.also.removeListener(_layersChanged);
      widget.also.addListener(_layersChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    widget.also.removeListener(_layersChanged);
    super.dispose();
  }

  void _changed() {
    final c = widget.controller;
    // a change on another page, and the only one since this was built: nothing here moved
    if (_seen + 1 == c.version && c.lastPage != null && c.lastPage != widget.index) {
      _seen = c.version;
      return;
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    _seen = widget.controller.version;
    return widget.build();
  }
}

/// Tells the editor while a page is built (on screen or about to be): the work for a page that is shown is never dropped.
class _BuiltPage extends StatefulWidget {
  final int index;
  final void Function(int index, bool shown) onShown;
  final Widget child;
  const _BuiltPage({required this.index, required this.onShown, required this.child});

  @override
  State<_BuiltPage> createState() => _BuiltPageState();
}

class _BuiltPageState extends State<_BuiltPage> {
  @override
  void initState() {
    super.initState();
    widget.onShown(widget.index, true);
  }

  @override
  void didUpdateWidget(_BuiltPage old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index) {
      old.onShown(old.index, false);
      widget.onShown(widget.index, true);
    }
  }

  @override
  void dispose() {
    widget.onShown(widget.index, false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The picture of a PDF page. It keeps a handle of the image of its own, so that the page being let go of by the editor (it is far from
/// the one in view) or read again (the PDF changed) does not take the picture from under it; until the new picture is there the old
/// one stays.
class _PageImage extends StatefulWidget {
  final PdfPageData data;
  final double? width;
  final double? height;
  final FilterQuality quality;

  const _PageImage({required this.data, this.width, this.height, this.quality = FilterQuality.low});

  @override
  State<_PageImage> createState() => _PageImageState();
}

class _PageImageState extends State<_PageImage> {
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    _image = widget.data.alive ? widget.data.image.clone() : null; // (data that was let go of before it got here: wait for the new)
  }

  @override
  void didUpdateWidget(_PageImage old) {
    super.didUpdateWidget(old);
    if (!identical(old.data, widget.data) && widget.data.alive) {
      _image?.dispose();
      _image = widget.data.image.clone();
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (image == null) return const _PageSpinner();
    return RawImage(image: image, width: widget.width, height: widget.height, fit: BoxFit.fill, filterQuality: widget.quality);
  }
}

class _PageSpinner extends StatelessWidget {
  final String? label;
  const _PageSpinner({this.label});

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: Colors.white,
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(width: 28, height: 28, child: CircularProgressIndicator.adaptive(strokeWidth: 3)),
            if (label != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text.verbatim(label!, style: const TextStyle(color: Colors.black54))),
          ]),
        ),
      );
}

/// The paper of each sheet of a written document, with nothing of the gaps between them.
class _SheetsClipper extends CustomClipper<Path> {
  final int sheets;
  final double height;
  final double gap;
  const _SheetsClipper({required this.sheets, required this.height, required this.gap});

  @override
  Path getClip(Size size) {
    final path = Path();
    if (sheets <= 1) return path..addRect(Offset.zero & size,); // (one sheet: the paper is as tall as the page, which may grow with its content)
    for (var k = 0; k < sheets; k++) {
      path.addRect(Rect.fromLTWH(0, k * (height + gap), size.width, height));
    }
    return path;
  }

  @override
  bool shouldReclip(_SheetsClipper old) => old.sheets != sheets || old.height != height || old.gap != gap;
}

/// One page as it is laid out on screen: the text layer, the drawing layer and what is on it.
extension _EditorPageTile on _FixedPageNoteEditorState {

  /// What the menu of the selection on page [pageIndex] offers: the selection's own (Copy...), looking up, the extensions, summing up,
  /// and marking it. [hide] closes the menu; [menuAt] is where it is, for the colours.
  List<ContextMenuButtonItem> _selectionMenuItems(int pageIndex, SelectableRegionState region, VoidCallback hide, Offset menuAt) {
    final picked = _currentSelectedText;
    final anchor = _onPageText(pageIndex) ?? _atMenu(menuAt);
    // the same for every selection, first: Ask about this, Explain, Make cards, Link to, Copy
    final buttonItems = <ContextMenuButtonItem>[
      ..._sharedMenuItems(
        SelectionReading(kind: _isDocumentPage(pageIndex) ? SelectionKind.documentText : SelectionKind.pdfText, text: picked?.trim() ?? '', noteId: widget.noteId, page: pageIndex),
        hide,
        prepare: () async {
          final at = await _positionUnderSelection(pageIndex, picked);
          return (summary) => _addTextBoxAt(pageIndex, at, initialText: summary, width: 320, textSize: 12, runOnPages: true);
        },
        anchor: anchor,
      ),
      // (the selection's own, Copy and the like, close this menu too when it was opened by the editor)
      for (final item in region.contextMenuButtonItems)
        item.copyWith(onPressed: () {
          item.onPressed?.call();
          hide();
        }),
    ];
    buttonItems.addAll(
      _lookupItems(_currentSelectedText, hide),
    );
    buttonItems.addAll(_extensionItemsForReading(_currentSelectedText, hide));
    buttonItems.addAll(_summarizeItems(
      picked,
      hide,
      () async {
        final at = await _positionUnderSelection(pageIndex, picked);
        return (summary) => _addTextBoxAt(pageIndex, at, initialText: summary, width: 320, textSize: 12, runOnPages: true);
      },
      anchor: anchor,
    ));
    buttonItems.add(
      ContextMenuButtonItem(
        label: 'Highlight',
        onPressed: () {
          hide();
          _applyHighlightOrCommentToSelection(
            pageIndex,
            _currentSelectedText,
            isComment: false,
          );
        },
      ),
    );
    // the colours, as a menu where the toolbar was: picking one marks the text in it (and it is the colour from then on)
    buttonItems.add(
      ContextMenuButtonItem(
        label: tr('Highlight colour'),
        onPressed: () {
          hide();
          _highlightInColour(pageIndex, picked, menuAt);
        },
      ),
    );
    if (_isDocumentPage(pageIndex)
        ? _documentHighlighted(_selectedDocumentRanges(pageIndex, picked))
        : (_highlightsPerPage[pageIndex] ?? const <PdfHighlight>[]).any((h) => h.commentBox == null)) {
      buttonItems.add(
        ContextMenuButtonItem(
          label: tr('Remove highlight'),
          onPressed: () {
            hide();
            _removeHighlightFromSelection(pageIndex, picked);
          },
        ),
      );
    }
    buttonItems.add(
      ContextMenuButtonItem(
        label: 'Comment',
        onPressed: () {
          hide();
          _applyHighlightOrCommentToSelection(
            pageIndex,
            _currentSelectedText,
            isComment: true,
          );
        },
      ),
    );

    return buttonItems;
  }

  /// Opens the selection's menu on page [pageIndex] (when there is a selection there): a mouse let go of one, and Flutter opens it
  /// only on a right click. The same menu as there, in the strip a finger gets, over the selection.
  void _showSelectionMenu(int pageIndex) {
    if (!mounted || _mode != CanvasInteractionMode.selectText || _boxJustMade) return;
    final text = _currentSelectedText;
    if (_currentSelectedPageIndex != pageIndex || text == null || text.trim().isEmpty) return;
    final region = _areaKeys[pageIndex]?.currentState?.selectableRegion;
    if (region == null || !region.mounted) return;
    final anchors = region.contextMenuAnchors;
    final items = _selectionMenuItems(pageIndex, region, _mouseMenu.remove, anchors.primaryAnchor);
    _mouseMenu.show(
      context: region.context,
      contextMenuBuilder: (context) => menuAtScreenSize(
        region.context,
        TextSelectionToolbar(
          key: const ValueKey('mouse-selection-menu'),
          anchorAbove: anchors.primaryAnchor,
          anchorBelow: anchors.secondaryAnchor ?? anchors.primaryAnchor,
          children: [
            for (final (i, item) in items.indexed)
              TextSelectionToolbarTextButton(
                padding: TextSelectionToolbarTextButton.getPadding(i, items.length),
                onPressed: item.onPressed,
                child: Text(AdaptiveTextSelectionToolbar.getButtonLabel(context, item)),
              ),
          ],
        ),
      ),
    );
  }
  /// The page of the written document ([index], see `_documentAt`) in document mode: the editable sheet with the page's drawings
  /// and text boxes drawn over it, not reacting to input.
  Widget _buildDocumentEditorPage([int index = 0]) {
    final stacking = _stackingOf(index);
    return Stack(
      children: [
        DocumentSheet(
          controller: _documentController,
          width: _paperWidth,
          minHeight: basePageHeight,
          background: _background,
          marginLeft: _marginLeft,
          marginRight: _marginRight,
          marginTop: _marginTop,
          marginBottom: _marginBottom,
          menuBuilder: (context, menu) => _calculateMenu(_MenuOn.blocks(menu), _documentController),
          selectionControls: selectionControlsAtZoom(() => _pageScale),
          onLink: _openLink,
          onCitation: (run) => _editCitation(_documentController, run),
          spell: widget.spell,
          pageHeight: _pageless ? null : basePageHeight,
          shadow: !_pageless,
          sheetGap: _FixedPageNoteEditorState._sheetGap,
          blocksKey: _documentEditor,
          onHeight: _pageless
              ? (h) {
                  if ((h - _documentContentHeight).abs() > 1) setState(() => _documentContentHeight = h);
                }
              : null,
          onContent: _insertKeyboardPicture,
          onLaidOut: _documentLaidOut,
          onSheets: (sheets) => setState(() {
            _writtenSheets = sheets;
            if (!_pageless) _documentContentHeight = sheets * (basePageHeight - _marginTop - _marginBottom);
          }),
        ),
        Positioned.fill(
          // (nothing of the drawing is for a screen reader to act on: the taps over shown text are, see below)
          child: ExcludeSemantics(child: IgnorePointer(
            // (drawings, pictures and boxes are cut at the paper's edge, as on every other page: not drawn over its borders or in the gap between sheets)
            child: ClipPath(
              clipper: _SheetsClipper(sheets: _sheetsOfDocument, height: basePageHeight, gap: _FixedPageNoteEditorState._sheetGap),
              child: Stack(
              clipBehavior: Clip.none,
              children: [
                for (final m in _imagesPerPage[index] ?? const <ImageItem>[])
                  if (_imageUsual(stacking, m)) _imageWidget(index, m),
                Positioned.fill(
                  child: CustomPaint(
                    painter: HighlightsPainter(
                      highlights: _highlightsPerPage[index] ?? [],
                    ),
                  ),
                ),
                Positioned.fill(
                  child: CustomPaint(
                    painter: UnifiedInkPainter(
                      strokes: _strokesPerPage[index] ?? [],
                      layers: _layers,
                      pressureSensitivity: widget.stylus?.effectiveSensitivity ?? 0.6,
                      only: _usualInk(stacking),
                      hidden: _inkHidden(index),
                    ),
                  ),
                ),
                _shownTextLayer(index),
                ...(_textBoxesPerPage[index] ?? []).where((b) => !_inGutter(b) && _boxUsual(stacking, b)).map(_buildFloatingTextBox),
                if (stacking != null) ..._stackedAbove(stacking, index),
              ],
            ),
            ),
          )),
        ),
        // a tap on writing shown as text opens it, as on every page
        _shownTextTaps(index),
        if (_lookPeek != null) ?_lookPeekBar(index),
      ],
    );
  }

  // ---- taking back drawing (undo and redo)

  /// [page] is null for a page of the blank notebook (white, no text layer).
  Widget _buildPageTile(int pageIndex, PdfPageData? page) {
    final pageHeight = page == null
        ? _shownPageHeight(pageIndex)
        : _paperWidth * page.pageHeight / page.pageWidth;
    // a written document that is longer than a page: each sheet is a page of its own, with the space between them
    final split = page == null && _isDocumentPage(pageIndex) && _documentSheets > 1;
    _syncConnectors(pageIndex); // (before the lines are painted: the connectors follow their items)
    final pageStrokes = _strokesPerPage[pageIndex] ?? [];
    final pageBoxes = _textBoxesPerPage[pageIndex] ?? [];
    final stacking = _stackingOf(pageIndex);
    final pageHighlights = _highlightsPerPage[pageIndex] ?? [];

    final tile = Container(
      key: _tileKeys.putIfAbsent(pageIndex, () => GlobalKey()),
      width: _paperWidth,
      height: pageHeight,
      // (none for the sheets of a document, which have their own: and nothing of the tile takes a tap that is for what is on them, below it)
      decoration: split
          ? null
          : BoxDecoration(
        color: Colors.white, // (paper: the dark theme does not darken a page, and a page still being drawn must not show as a black sheet)
        boxShadow: _infinite || _pageless
            ? null // (a canvas has no edge to cast one, nor has paper that is the whole window)
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.15),
                  blurRadius: 16,
                  offset: const Offset(0, 4),
                ),
              ],
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
        Positioned.fill(child: ClipRect(
        child: Stack(
          children: [
            // Z-INDEX 0: Original Document Render / blank paper / written document
            if (page == null && _isDocumentPage(pageIndex) && !split)
              CustomPaint(
                painter: PageBackgroundPainter(_background),
                size: Size(_paperWidth, pageHeight),
              ),
            if (split)
              const SizedBox.shrink()
            else if (page == null && _isDocumentPage(pageIndex))
              Builder(
                builder: (_) {
                  _measureDocument();
                  return Padding(
                    padding: EdgeInsets.fromLTRB(
                      _marginLeft,
                      _marginTop,
                      _marginRight,
                      _marginBottom,
                    ),
                    // (as tall as the text is: inside the page's own height it would be cut at the page's end, and what is measured
                    // here to make the page that tall would never be more than that)
                    child: OverflowBox(
                      alignment: Alignment.topLeft,
                      minHeight: 0,
                      maxHeight: double.infinity,
                      child: LiveMarkdownView(
                        key: _documentMeasureKey,
                        controller: _documentController,
                        fontSize: DocumentSheet.fontSize,
                        inTurn: _readPieces,
                        actions: LiveMarkdownActions(onHeading: _readHeading),
                      ),
                    ),
                  );
                },
              )
            else if (page == null && _infinite)
              CustomPaint(
                painter: CanvasBackgroundPainter(_background, _viewWindow, repaint: _viewTick),
                size: Size(_paperWidth, pageHeight),
              )
            else if (page == null)
              CustomPaint(
                painter: PageBackgroundPainter(_background),
                size: Size(_paperWidth, pageHeight),
              )
            else
              Builder(
                builder: (context) {
                  // zoomed in: ask for a sharper picture of what is on screen of this page (shown over the normal one)
                  // (asked when the editor is built, not when the picture comes: that only draws this page again)
                  if (_hiResWidth > 0) {
                    WidgetsBinding.instance.addPostFrameCallback(
                      (_) => _requestHiRes(pageIndex),
                    );
                  }
                  return Stack(
                    children: [
                      _PageImage(data: page, width: _paperWidth, height: pageHeight),
                      Positioned.fill(
                        child: ValueListenableBuilder<_SharpPatch?>(
                          valueListenable: _sharpNotifier(pageIndex),
                          builder: (_, sharp, _) => sharp == null
                              ? const SizedBox.shrink()
                              : Stack(children: [
                                  Positioned.fromRect(
                                    rect: sharp.rect,
                                    child: RawImage(image: sharp.image, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
                                  ),
                                ]),
                        ),
                      ),
                    ],
                  );
                },
              ),

            // pictures sit on the page, under the highlights, drawings and text boxes
            // (those of a higher layer than some of the lines or boxes are over these: see [_stackedAbove])
            for (final m in _imagesPerPage[pageIndex] ?? const <ImageItem>[])
              if (_imageUsual(stacking, m)) _imageWidget(pageIndex, m),

            // Z-INDEX 1: Annotations (Highlights)
            // (not in the way of the written document, which is below it: what is on that is tapped through it)
            IgnorePointer(
              ignoring: _isDocumentPage(pageIndex),
              child: CustomPaint(
                painter: HighlightsPainter(highlights: pageHighlights, behindText: _pdfDocument != null),
                size: Size(_paperWidth, pageHeight),
              ),
            ),

            if (page != null) ValueListenableBuilder<PdfPageWords?>(
              valueListenable: _wordsNotifier(pageIndex),
              builder: (_, words, _) => words == null ? const SizedBox.shrink() : _findOverlay(pageIndex, words),
            ),
            if (page != null) ValueListenableBuilder<PdfPageWords?>(
              valueListenable: _wordsNotifier(pageIndex),
              builder: (_, words, _) => words == null ? const SizedBox.shrink() : _coachPdfOverlay(pageIndex, words),
            ),
            _coachInkOverlay(pageIndex),
            _inkFindOverlay(pageIndex),
            _citedOutline(pageIndex),
            _followOverlay(pageIndex),
            _inkLinkOverlay(pageIndex),
            ?_pdfFileLabel(pageIndex),

            // Z-INDEX 2: Selectable Text Layer with Unrestricted Double-Tap Detection
            Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (e) {
                _mouseMenu.remove();
                _menuOnUp = e.kind == PointerDeviceKind.mouse && e.buttons == kPrimaryMouseButton && _mode == CanvasInteractionMode.selectText;
                if (_tripleClick(e)) {
                  _menuOnUp = false;
                  _addTextBoxAt(pageIndex, e.localPosition);
                }
              },
              // the mouse let go of a selection (a drag, or a double click on a word): its menu opens, as it does by itself for a finger
              onPointerUp: (e) {
                if (!_menuOnUp || _infinite) return;
                _menuOnUp = false;
                // (after the selection has taken the release itself: it is under this listener, so it had it first)
                scheduleMicrotask(() => _showSelectionMenu(pageIndex));
              },
              onPointerSignal: (_) => _mouseMenu.remove(), // (the wheel moves the page away from the menu)
              child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTapUp: (d) {
                if (_boxJustMade) return;
                if (_mode == CanvasInteractionMode.selectText && _editHighlightAt(pageIndex, d.localPosition, d.globalPosition)) return;
                setState(() {
                  _activeSelectedBox = null;
                  _selectedImage = null;
                });
              },
              // A double tap makes a text box with a finger or a pen. A mouse does not take
              // part at all (it needs three clicks, above): a double click is the text
              // layer's own, which selects the word under it.
              child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              supportedDevices: const {PointerDeviceKind.touch, PointerDeviceKind.stylus, PointerDeviceKind.invertedStylus, PointerDeviceKind.unknown},
              onDoubleTapDown: (details) => _addTextBoxAt(pageIndex, details.localPosition),
              // (a canvas has no text to select, and the selection would take the drags that move the canvas)
              child: _infinite ? const SizedBox.expand() : SelectionArea(
                key: _areaKeys.putIfAbsent(pageIndex, () => GlobalKey<SelectionAreaState>()),
                selectionControls: selectionControlsAtZoom(() => _pageScale, stretch: (type) => _handleStretch(pageIndex, type)),
                onSelectionChanged: (content) {
                  setState(() {
                    final text = content?.plainText.trim();
                    if (text != null && text.isNotEmpty) {
                      _currentSelectedText = text;
                      _currentSelectedPageIndex = pageIndex;
                    } else if (_currentSelectedPageIndex == pageIndex) {
                      _currentSelectedText = null;
                      _currentSelectedPageIndex = null;
                      _mouseMenu.remove();
                    }
                  });
                },
                contextMenuBuilder: (context, selectableRegionState) {
                  // (read once: reading the anchors forgets where the right click was)
                  final anchors = selectableRegionState.contextMenuAnchors;
                  return menuAtScreenSize(
                    selectableRegionState.context,
                    AdaptiveTextSelectionToolbar.buttonItems(
                      anchors: anchors,
                      buttonItems: _selectionMenuItems(pageIndex, selectableRegionState, selectableRegionState.hideToolbar, anchors.primaryAnchor),
                    ),
                  );
                },
                // one render object for the words of the page (see PdfTextLayer): where the finger lands is the word it lands on. The words come after the picture (they are read apart, after the pictures on screen).
                child: page == null
                    // (the written document: its words are those of how it is laid out; any other page of the notebook has none)
                    ? (_isDocumentPage(pageIndex)
                        ? ValueListenableBuilder<PdfPageWords?>(
                            valueListenable: _wordsNotifier(pageIndex),
                            builder: (_, words, _) => words == null
                                ? const SizedBox.expand()
                                : PdfTextLayer(key: _layerKeys.putIfAbsent(pageIndex, () => GlobalKey()), page: words, width: _paperWidth, height: pageHeight, labelled: false),
                          )
                        : const Stack())
                    : ValueListenableBuilder<PdfPageWords?>(
                        valueListenable: _wordsNotifier(_requestWords(pageIndex)),
                        builder: (_, words, _) => words == null
                            ? const SizedBox.expand()
                            : PdfTextLayer(key: _layerKeys.putIfAbsent(pageIndex, () => GlobalKey()), page: words, width: _paperWidth, height: pageHeight),
                      ),
              ),
              ),
              ),
            ),

            // (the faint lines of the pages next to this one, for drawing frames of an animation)
            ..._onionLayers(pageIndex, pageHeight),

            // Z-INDEX 3: Vector Drawing Ink Layer - the finished lines as one kept picture, the line being drawn above it
            // (each in a layer of its own, so that a move of the pen paints only that line)
            // (built again on its own when a line is written: see _inkChanged)
            IgnorePointer(
              ignoring: true,
              child: RepaintBoundary(
                child: ValueListenableBuilder<int>(
                  valueListenable: _inkRevisionOf(pageIndex),
                  builder: (context, _, _) => CustomPaint(
                    painter: InkLayerPainter(strokes: _strokesPerPage[pageIndex] ?? pageStrokes, skip: _currentActiveStroke ?? _penEditing, layers: _layers, pressureSensitivity: widget.stylus?.effectiveSensitivity ?? 0.6, only: _usualInk(stacking), pixelScale: _inkPixelScale, hidden: _inkHidden(pageIndex)),
                    isComplex: true,
                    size: Size(_paperWidth, pageHeight),
                  ),
                ),
              ),
            ),
            // (the handwriting shown as text, where the ink of it is)
            _shownTextLayer(pageIndex),
            // (always there, so that a line begun needs no build: it paints the line only while it is being drawn here)
            IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: ActiveInkPainter(() => _activeAt(pageIndex, stacking), repaint: _inkTick, pressureSensitivity: widget.stylus?.effectiveSensitivity ?? 0.6, alongside: () => _symmetryCopies, tail: _inkTail),
                  size: Size(_paperWidth, pageHeight),
                ),
              ),
            ),

            // the lines others are drawing right now (gone when they are finished: they then are lines of the note)
            if (_live != null)
              IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    key: const ValueKey('wet-ink'),
                    painter: WetInkPainter(_live!.wet, pageIndex, _live!.site, pressureSensitivity: widget.stylus?.effectiveSensitivity ?? 0.6),
                    size: Size(_paperWidth, pageHeight),
                  ),
                ),
              ),

            // the guides: an overlay, the spokes of a perspective drawing, a ruler or a set square
            if (_mode == CanvasInteractionMode.draw && _guidesShown) _guidesLayer(pageIndex, pageHeight),

            // where what is being moved lines up with something else
            if (_alignLines.isNotEmpty && _alignPage == pageIndex) _alignLinesLayer(pageHeight),

            // where symmetry repeats what is drawn: the mirror lines or the spokes, about the middle of the page
            if (_mode == CanvasInteractionMode.draw && _on(Feature.symmetry) && !_symmetry.isOff)
              IgnorePointer(
                child: CustomPaint(
                  key: const ValueKey('symmetry-guide'),
                  painter: SymmetryGuidePainter(_symmetry, _symmetryCentre(pageHeight), Theme.of(context,).colorScheme.primary.withValues(alpha: 0.35)),
                  size: Size(_paperWidth, pageHeight),
                ),
              ),

            // the line the pen for curves is making
            if (_penPath != null) _penToolLayer(pageIndex, pageHeight),

            if (_lassoPath != null && _lassoPage == pageIndex)
              IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: LassoPainter(
                      _lassoPath!,
                      Theme.of(context).colorScheme.primary,
                      repaint: _inkTick,
                    ),
                    size: Size(_paperWidth, pageHeight),
                  ),
                ),
              ),

            // a short tap on a drawing picks it (text selection underneath keeps working)
            if (_mode == CanvasInteractionMode.selectText)
              Positioned.fill(
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (e) {
                    _downAt = e.localPosition;
                    _downTime = DateTime.now();
                    _travel = 0;
                  },
                  onPointerMove: (e) => _travel = math.max(
                    _travel,
                    (e.localPosition - _downAt).distance,
                  ),
                  onPointerUp: (e) {
                    // a finger may let go too, even when a pen has been used: only
                    // a pen that is down now means the hand is resting on the page
                    _drawsWith(e);
                    if (_penDown || _travel >= 6 || _boxJustMade) return; // (the tap that made a text box is not one on the page)
                    if (DateTime.now().difference(_downTime) >
                        const Duration(milliseconds: 350)) {
                      return;
                    }
                    // (writing shown as text: a tap shows its ink for a moment)
                    if (!_addingToSelection && _peekAt(pageIndex, e.localPosition)) return;
                    final strokes =
                        _strokesPerPage[pageIndex] ?? const <DrawingStroke>[];
                    final i = strokes.lastIndexWhere(
                      (st) => _layers.editable(st) && st.pickedAt(e.localPosition, 10),
                    );
                    if (_addingToSelection) {
                      // Shift: the drawing joins what is selected, or leaves it; a tap on nothing keeps the selection as it is
                      if (i >= 0) setState(() => _toggleInSelection(pageIndex, stroke: strokes[i]));
                      return;
                    }
                    // (ink that is a link opens it; to select it, lasso it in the draw mode)
                    final link = _inkLinkAtPoint(pageIndex, e.localPosition);
                    if (link != null) {
                      unawaited(_openInkLink(link));
                      return;
                    }
                    // (study tape: a tap peels it back, or puts it on again)
                    final tapeHit = _on(Feature.studyTape) ? studyTapeAt([for (final st in strokes) if (_layers.byId(st.layer).visible) st], e.localPosition) : null;
                    if (tapeHit != null) {
                      _peelTape(tapeHit);
                      return;
                    }
                    if (i >= 0) unawaited(_jumpSoundTo(strokes[i].id));
                    if (i < 0 &&
                        _selection.isEmpty &&
                        _selectedImage == null &&
                        _activeSelectedBox == null) {
                      return;
                    }
                    // a tap picks what is under it, and lets go of everything else
                    setState(() {
                      _selection = i < 0 ? [] : [strokes[i]];
                      _selectedStrokePage = pageIndex;
                      _selectedImage = null;
                      _activeSelectedBox = null;
                    });
                    FocusManager.instance.primaryFocus?.unfocus();
                  },
                ),
              ),

            // moving and resizing pictures: above the text layer, which would take the touches
            if (_mode == CanvasInteractionMode.selectText)
              for (final m in _imagesPerPage[pageIndex] ?? const <ImageItem>[])
                _imageWidget(pageIndex, m, controls: true),

            // the form fields of the PDF page: what was filled in is shown in every mode, and fields are filled in by a tap where the hand and not the pen is at work
            if (page != null && _pdfDocument != null)
              PdfFormLayer(controller: _forms, pageIndex: pageIndex, width: _paperWidth, height: pageHeight, interactive: _mode == CanvasInteractionMode.selectText, canTap: () => !_penDown),

            // the links of the PDF page: a box where the mouse is over one, and a tap follows it (only here, where the hand and not the pen is at work)
            if (_mode == CanvasInteractionMode.selectText && page != null)
              PdfLinkLayer(controller: _pdfLinks, pageIndex: pageIndex, width: _paperWidth, height: pageHeight, canFollow: () => !_penDown),

            // Z-INDEX 4: Drawing Interceptor (Active only in Draw Mode)
            if (_mode == CanvasInteractionMode.draw)
              Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (event) {
                  if (_xform != null) return; // (a free transform is going on: the pen draws nothing)
                  if (_alongsideWriting(event)) return; // (a palm beside the pen)
                  // a finger that does not write (it scrolls) taps linked ink to open it; so does a click with Ctrl or Command
                  if (!_drawsWith(event) && event.kind == PointerDeviceKind.touch && _inkLinkAtPoint(pageIndex, event.localPosition) != null) {
                    _inkLinkTap = (pointer: event.pointer, at: event.localPosition, time: DateTime.now(), page: pageIndex);
                  }
                  if (event.kind == PointerDeviceKind.mouse && (HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed)) {
                    final link = _inkLinkAtPoint(pageIndex, event.localPosition);
                    if (link != null) {
                      unawaited(_openInkLink(link));
                      return;
                    }
                  }
                  if (!_drawsWith(event)) return;
                  if (event.kind == PointerDeviceKind.touch && (_touches.isNotEmpty || _touchGesture)) return; // (a second finger: the two scroll)
                  if (event.kind == PointerDeviceKind.mouse && (event.buttons & kMiddleMouseButton) != 0) return; // (it moves the canvas)
                  // the side button of the pen, set to run a trigger: it does that and does not draw
                  final trigger = _barrelHeld(event) ? _barrelAction.trigger : null;
                  if (trigger != null) {
                    widget.onTrigger?.call(trigger);
                    return;
                  }
                  if (!_erasesWith(event) && _tripleClick(event)) {
                    _addTextBoxAt(pageIndex, event.localPosition); // three quick clicks of the mouse
                    return;
                  }
                  _stylusDown =
                      event.kind == PointerDeviceKind.stylus ||
                      event.kind == PointerDeviceKind.invertedStylus;
                  _penPointer = event.pointer;
                  final wasDown = _penDown;
                  _penDown = true; // freezes the page list (only the list listens: nothing else is built for it)
                  // (whatever the pen does other than write a line builds the editor, as it always did)
                  void built() {
                    if (!wasDown) setState(() {});
                  }
                  if (_picksWith(event)) {
                    built();
                    return _pickDown(event.position, event.pointer); // (the pen's side button, set to pick a colour)
                  }
                  if (_erasesWith(event)) {
                    // (nothing shown depends on the pen being down but the page list's scrolling: erasing builds what it changes)
                    _eraseLast = null;
                    return _eraseAt(pageIndex, event.localPosition);
                  }
                  if (_gapOn && !_lassosWith(event)) {
                    // (insert space: the pen goes down on a line and drags what is below it; nothing is drawn)
                    setState(() => _penDown = true);
                    return _gapDown(pageIndex, event.localPosition);
                  }
                  if (_bucketOn && !_lassosWith(event)) {
                    built();
                    return _fillAt(pageIndex, event.localPosition, Size(_paperWidth, pageHeight)); // (the bucket: a touch fills, nothing is drawn)
                  }
                  _downAt = event.localPosition;
                  _downTime = DateTime.now();
                  _travel = 0;
                  // pressing on the selected drawing drags it instead of writing
                  final selBounds = _selectedStrokePage == pageIndex
                      ? _selectionBounds()
                      : null;
                  _draggingStroke =
                      selBounds != null &&
                      selBounds.contains(event.localPosition) &&
                      !_addingToSelection; // (Shift: a tap there picks what is under it, for the selection)
                  if (_draggingStroke) {
                    built();
                    _startStrokeDrag(
                      event.position,
                      pointer: event.pointer,
                    ); // followed by the page area
                    return;
                  }
                  if (_lassosWith(event)) {
                    setState(() {
                      if (!_addingToSelection) _clearSelection(); // (Shift: what the lasso takes is added to it)
                      _lassoPath = [event.localPosition];
                      _lassoPage = pageIndex;
                    });
                    return;
                  }
                  if (!_drawingLayer.editable) {
                    built();
                    _layerBlocked(); // (the layer is hidden or locked: nothing would show)
                    return;
                  }
                  if (_penToolOn) {
                    built();
                    _penToolDown(pageIndex, event.localPosition, touch: event.kind == PointerDeviceKind.touch);
                    return;
                  }
                  final tape = _tapeOn && _shape == ShapeTool.rectangle;
                  final brush = _highlighter || _shape != ShapeTool.freehand && _activeDrawTool == null ? null : Brushes.byId(_brush);
                  final brushWidth = brush?.widthScale ?? 1.0;
                  // a line begins: the layer of the line being drawn is there on every page already and paints it at the next tick,
                  // so nothing is built (the editor is, when the line needs what a build does: symmetry, guides, connectors)
                  final quiet = _writesQuietly;
                  void begin() {
                    _currentActiveStroke = DrawingStroke(
                      color: tape
                          ? studyTapeColor
                          : _highlighter
                          ? _selectedPenColor.withValues(
                              alpha: _highlighterOpacity,
                            )
                          : _selectedPenColor,
                      width: _highlighter ? _highlighterWidth : _strokeWidth * brushWidth,
                      points: [event.localPosition],
                      author: _authorship.current,
                      dash: _shape == ShapeTool.freehand || tape ? StrokeDash.solid : _shapeDash,
                      fill: tape ? studyTapeColor : _shape == ShapeTool.freehand ? null : _shapeFill,
                      gradient: _shape == ShapeTool.freehand || tape ? null : _shapeGradient,
                      brush: tape ? tapeBrushId : brush?.id ?? penBrushId,
                      layer: _drawingLayer.id,
                    );
                    // a pen that can tell how hard it presses: the line is thicker where it pressed harder
                    final pressure = _shape == ShapeTool.freehand && !_highlighter && (brush?.usesPressure ?? true) && (widget.stylus?.pressure ?? true) ? _pressureOf(event, first: true) : null;
                    if (pressure != null) _currentActiveStroke!.pressures = [(pressure * 255).round()];
                    _stabiliser = _shape == ShapeTool.freehand && _on(Feature.stabiliser) && _stabiliserStrength > 0 ? (LineStabiliser(_stabiliserStrength)..start(event.localPosition)) : null;
                    _snapper = _startSnapper(pageIndex, event.localPosition, Size(_paperWidth, pageHeight));
                    // (a line begun beside the edge of a ruler begins on it)
                    if (_snapper != null && _snapper!.following) _currentActiveStroke!.points[0] = _snapper!.apply(event.localPosition).point;
                    _startSymmetry(_currentActiveStroke!, _symmetryCentre(pageHeight));
                    _startPredictor(event, pressure);
                    _startFastInk(event, pressure);
                    _shapeStart = event.localPosition;
                    _connectFrom = _connecting ? _connectHitAt(pageIndex, event.localPosition) : null;
                    _connectOver = null;
                    _strokesPerPage
                        .putIfAbsent(pageIndex, () => [])
                        .add(_currentActiveStroke!);
                  }
                  if (quiet) {
                    begin();
                    _inkTick.value++;
                    _scheduleSave(); // (what a setState does besides building)
                  } else {
                    setState(begin);
                  }
                  if (!_lassoing && _currentActiveStroke != null) {
                    _live?.drawing(pageIndex, _currentActiveStroke!); // (the others see it grow, with its repeats)
                    for (final copy in _symmetryCopies) {
                      _live?.drawing(pageIndex, copy);
                    }
                  }
                },
                onPointerHover: (event) {
                  if (_penPath != null && _penPage == pageIndex) {
                    _penHover = event.localPosition; // (the line follows the pen to where the next point would be)
                    _inkTick.value++;
                  }
                  if (!(widget.stylus?.hoverRing ?? true) || _lassoing || (event.kind != PointerDeviceKind.stylus && event.kind != PointerDeviceKind.mouse)) return;
                  final erasing = _erasesWith(event);
                  _hover.value = (page: pageIndex, at: event.localPosition, radius: erasing ? _tools.eraserRadius : (_highlighter ? _highlighterWidth : _strokeWidth) / 2, erasing: erasing);
                },
                onPointerMove: (event) {
                  if (!_drawsWith(event) || _alongsideWriting(event)) return;
                  if (event.kind == PointerDeviceKind.touch && _touchGesture) return;
                  if (event.pointer == _pickPointer) return _pickMove(event.position);
                  if (_erasesWith(event)) {
                    if (_currentActiveStroke != null) {
                      _currentActiveStroke = null;
                      _predictor = null;
                      _endFastInk();
                      _inkTick.value++; // (its layer shows it no more)
                    }
                    return _eraseAt(pageIndex, event.localPosition);
                  }
                  if (_gapDrag != null) return _gapMove(event.localPosition);
                  _travel = math.max(
                    _travel,
                    (event.localPosition - _downAt).distance,
                  );
                  if (_draggingStroke) {
                    return; // the page area moves it, also onto other pages
                  }
                  if (_penGrab != null) return _penToolMove(event.localPosition);
                  // (no setState while the pen moves: the tick paints the line or the lasso again, and nothing is built)
                  if (_lassoPath != null) {
                    _lassoPath!.add(event.localPosition);
                    _inkTick.value++;
                    return;
                  }
                  if (_currentActiveStroke != null) {
                    final stroke = _currentActiveStroke!;
                    if (_shape == ShapeTool.freehand) {
                      // (with the stabiliser the line trails the pen on a string, and a wobble of the pen inside it shows nothing)
                      final at = _stabiliser == null ? event.localPosition : _stabiliser!.follow(event.localPosition);
                      _predictor?.add(event.localPosition, event.timeStamp, pressure: _lastPressure);
                      // a point closer than about half a pixel to the last one shows nothing new
                      if (at == null) return;
                      final guided = _guided(stroke, at,); // (along the edge of a ruler, or the way of a perspective drawing)
                      if (stroke.points.isNotEmpty && (guided - stroke.points.last).distance < _inkTolerance) return;
                      stroke.points.add(guided);
                      final pr = stroke.pressures;
                      if (pr != null) pr.add(((_pressureOf(event) ?? pr.last / 255) * 255).round());
                      _extendSymmetry(stroke);
                    } else if (_shape == ShapeTool.connector) {
                      _previewConnector(pageIndex, stroke, event.localPosition); // (it snaps to the item it is over)
                    } else {
                      // a shape between where the pen went down and where it is now (Shift: even sides, 45 degrees)
                      stroke.points
                        ..clear()
                        ..addAll(shapePoints(_shape, _shapeStart, event.localPosition,
                            constrain: HardwareKeyboard.instance.isShiftPressed));
                      _remakeSymmetry(stroke);
                    }
                    _inkTick.value++;
                    _live?.drawing(pageIndex, stroke);
                    for (final copy in _symmetryCopies) {
                      _live?.drawing(pageIndex, copy);
                    }
                  }
                },
                onPointerUp: (event) {
                  final linkTap = _inkLinkTap;
                  if (linkTap != null && linkTap.pointer == event.pointer) {
                    _inkLinkTap = null;
                    final link = _inkLinkAtPoint(linkTap.page, linkTap.at);
                    if (link != null && (event.localPosition - linkTap.at).distance < 10 && DateTime.now().difference(linkTap.time) < const Duration(milliseconds: 400)) {
                      unawaited(_openInkLink(link));
                      return;
                    }
                  }
                  if (event.kind == PointerDeviceKind.touch && _touchGesture) return;
                  if (_alongsideWriting(event)) return;
                  if (event.pointer == _pickPointer) {
                    _stylusDown = false;
                    unawaited(_pickUp());
                    return;
                  }
                  _commitErase();
                  if (_gapDrag != null) {
                    _stylusDown = false;
                    return _gapUp();
                  }
                  if (_penGrab != null) {
                    _stylusDown = false;
                    if (_penDown && event.pointer == _penPointer) setState(() => _penDown = false);
                    return _penToolUp();
                  }
                  final stroke = _currentActiveStroke;
                  _currentActiveStroke = null;
                  _predictor = null;
                  _endFastInk();
                  final copies = _symmetryCopies; // (the repeats of the line join the page with it, or are dropped with it)
                  _symmetryCopies = [];
                  if (stroke != null && _stabiliser != null && _shape == ShapeTool.freehand && _travel >= 6) {
                    // the line trails the pen: it is brought up to where the pen was lifted
                    for (final p in _stabiliser!.finish(event.localPosition)) {
                      stroke.points.add(_guided(stroke, p));
                      final pr = stroke.pressures;
                      if (pr != null && pr.isNotEmpty) pr.add(pr.last);
                    }
                  }
                  _stabiliser = null;
                  _snapper = null;
                  _stylusDown = false;
                  final moved = _draggingStroke && _travel > 4;
                  final tap =
                      _travel < 6 &&
                      DateTime.now().difference(_downTime) <
                          const Duration(milliseconds: 350) &&
                      !_erasesWith(event);
                  // a line written (or a dot) changes only the lines of the page: their layer is built again, not the editor
                  final nothingSelected = _selection.isEmpty && _groupBoxes.isEmpty && _groupImages.isEmpty;
                  var quiet = false;
                  void finish() {
                    if (_penDown && event.pointer == _penPointer) _penDown = false;
                    if (_draggingStroke) {
                      // a tap on the selection keeps it; a drag moved it
                    } else if (_lassoPath != null) {
                      final shape = _lassoPath!;
                      _lassoPath = null;
                      final adding = _addingToSelection && _hasSelection;
                      if (adding) _gatherSelection(pageIndex,); // (the lasso is on the page of the group: it can be added to)
                      // everything that can be placed on the page: drawings, text boxes, pictures
                      final strokes = [
                        for (final st
                            in _strokesPerPage[pageIndex] ??
                                const <DrawingStroke>[])
                          if (_layers.editable(st) && st.mostlyInside(shape)) st,
                      ];
                      final boxes = [
                        for (final b in _textBoxesPerPage[pageIndex] ?? const <TextBoxWidgetModel>[])
                          if (!_inGutter(b) && _boxEditable(b) && _rectMostlyInside(_boxRect(b), shape)) b,
                      ];
                      final images = [
                        for (final m in _imagesPerPage[pageIndex] ?? const <ImageItem>[])
                          if (_imageEditable(m) && _rectMostlyInside(m.position & m.size, shape)) m,
                      ];
                      _selection = adding ? _union(_selection, strokes) : strokes;
                      _groupBoxes = adding ? _union(_groupBoxes, boxes) : boxes;
                      _groupImages = adding ? _union(_groupImages, images) : images;
                      if (_groupBoxes.isNotEmpty || _groupImages.isNotEmpty) {
                        _activeSelectedBox = null; // one selection at a time
                        _selectedImage = null;
                      }
                      _selectedStrokePage = pageIndex;
                      // (a tap with the lasso that took nothing: on writing shown as text it shows the ink)
                      if (_travel < 6 && !_hasSelection) _peekAt(pageIndex, _downAt);
                    } else if (stroke != null && tap && !_addingToSelection && _tapOnShownText(pageIndex, stroke, _downAt)) {
                      // a tap on writing shown as text shows its ink for a moment: no dot is written on what is not seen
                      _clearSelection();
                    } else if (stroke != null && _travel < 6 && _shape == ShapeTool.freehand && !_erasesWith(event) && !_addingToSelection && _selection.isEmpty && _groupBoxes.isEmpty && _groupImages.isEmpty && event.kind != PointerDeviceKind.mouse) {
                      // a dot (of an i, a full stop): a short tap with a pen or finger writes one while nothing is selected
                      _clearSelection();
                      if (stroke.points.length < 2 || stroke.points.every((p) => p == stroke.points.first)) {
                        stroke.points
                          ..clear()
                          ..addAll([_downAt, _downAt + const Offset(0.1, 0)]);
                      }
                      stroke.pressures = null;
                      _undoStack.push(UndoStep(
                        () => _strokesPerPage[pageIndex]?.remove(stroke),
                        () => _strokesPerPage.putIfAbsent(pageIndex, () => []).add(stroke),
                      ));
                      quiet = _writesQuietly && nothingSelected && copies.isEmpty;
                    } else if (stroke != null && isTapeBrush(stroke.brush)) {
                      // a drag with the tape tool lays a strip (a tap peels the tape under it back, or puts it on again)
                      _strokesPerPage[pageIndex]?.remove(stroke);
                      _tapeUp(pageIndex, stroke, tap);
                    } else if (stroke != null && tap && _connecting && _connectFrom != null && _connectFrom!.anchor != Anchor.auto) {
                      // a tap on the dot of a side of an item: a new box grows out of it
                      _strokesPerPage[pageIndex]?.remove(stroke);
                      final from = _connectFrom!;
                      _connectFrom = null;
                      _clearSelection();
                      _growBoxFrom(pageIndex, from);
                    } else if (stroke != null && tap) {
                      // a short tap is no line: it picks the drawing under the pen
                      _strokesPerPage[pageIndex]?.remove(stroke);
                      final hit =
                          (_strokesPerPage[pageIndex] ??
                                  const <DrawingStroke>[])
                              .lastWhere(
                                (st) => _layers.editable(st) && st.pickedAt(_downAt, 10),
                                orElse: () => DrawingStroke(
                                  color: Colors.black,
                                  width: 0,
                                  points: const [],
                                ),
                              );
                      if (_addingToSelection) {
                        if (hit.points.isNotEmpty) _toggleInSelection(pageIndex, stroke: hit); // Shift: with the others, or out of them
                      } else {
                        _clearSelection();
                        if (hit.points.isNotEmpty) _selection = [hit];
                        _selectedStrokePage = pageIndex;
                      }
                    } else if (stroke != null && _activeDrawTool != null) {
                      // a drag with the tool of an extension: the line is only the preview of what the extension draws
                      _clearSelection();
                      _strokesPerPage[pageIndex]?.remove(stroke);
                      final tool = _activeDrawTool!;
                      final start = _shapeStart, end = event.localPosition;
                      if (_shape == ShapeTool.freehand) stroke.simplify(_inkTolerance);
                      unawaited(_runDrawTool(tool, pageIndex, _shape == ShapeTool.freehand ? stroke.points : [start, end], _shape == ShapeTool.freehand ? stroke.pressures : null, Size(_paperWidth, pageHeight)));
                    } else if (stroke != null) {
                      _clearSelection(); // writing something new
                      final pr = stroke.pressures;
                      if (pr != null) {
                        // a pen that always says the same has no pressure to show
                        final lo = pr.reduce(math.min), hi = pr.reduce(math.max);
                        if (hi - lo < 12 || pr.length != stroke.points.length) stroke.pressures = null;
                      }
                      if (_shape == ShapeTool.freehand) stroke.simplify(_inkTolerance);
                      if (_shape == ShapeTool.connector) _finishConnector(pageIndex, stroke, event.localPosition);
                      if (_straighten && _shape == ShapeTool.freehand) {
                        final line = straightLine(stroke.points, looseness: _straightenLooseness);
                        final shape = line == null ? snapToShape(stroke.points, looseness: _straightenLooseness) : null; // (a drawing very close to a rectangle, ellipse, ...)
                        final made = line ?? shape?.points;
                        if (made != null) {
                          stroke.points
                            ..clear()
                            ..addAll(made);
                          stroke.pressures = null;
                        }
                      }
                      if (copies.isNotEmpty) {
                        _remakeSymmetry(stroke, copies,); // (as the line came out: simpler, perhaps straight)
                        _strokesPerPage.putIfAbsent(pageIndex, () => []).addAll(copies);
                      }
                      final made = [stroke, ...copies];
                      _undoStack.push(UndoStep(
                        () => _strokesPerPage[pageIndex]?.removeWhere(made.contains),
                        () => _strokesPerPage.putIfAbsent(pageIndex, () => []).addAll(made),
                      ));
                      quiet = _writesQuietly && nothingSelected && copies.isEmpty;
                    } else if (stroke == null && _erasesWith(event)) {
                      // the eraser lifted: what it erased was built as it went (and became one step to take back, above)
                      quiet = _erasesQuietly(pageIndex);
                    }
                    _draggingStroke = false;
                  }
                  finish();
                  // the layer of the line being drawn is told too: with no build it would keep showing its last picture of the line,
                  // over the finished one (a line looked doubled, and once erased it stayed until the next line was begun)
                  _inkTick.value++;
                  if (quiet && (_infinite || _pageCount == _shownPageCount)) {
                    _inkChanged(pageIndex);
                  } else {
                    setState(() {});
                  }
                  if (moved) _scheduleSave();
                  // the line is a part of the note now (and goes as a change of it), or it was a tap and is gone
                  if (stroke != null) {
                    for (final s in [stroke, ...copies]) {
                      _live?.drawingEnded(s.id, kept: _strokesPerPage[pageIndex]?.contains(s) ?? false);
                    }
                  }
                },
                onPointerCancel: (event) {
                  if (_alongsideWriting(event)) return; // (the system lets go of a palm when the pen goes down: the line goes on)
                  _commitErase();
                  _gapCancel();
                  _penGrab = null;
                  final cut = _currentActiveStroke; // what was being drawn stays, and can be taken back
                  final cutCopies = _symmetryCopies;
                  _symmetryCopies = [];
                  _stabiliser = null;
                  _snapper = null;
                  if (cut != null) {
                    if (cutCopies.isNotEmpty) _strokesPerPage.putIfAbsent(pageIndex, () => []).addAll(cutCopies);
                    final made = [cut, ...cutCopies];
                    _undoStack.push(UndoStep(
                      () => _strokesPerPage[pageIndex]?.removeWhere(made.contains),
                      () => _strokesPerPage.putIfAbsent(pageIndex, () => []).addAll(made),
                    ));
                  }
                  _currentActiveStroke = null;
                  _predictor = null;
                  _endFastInk();
                  _inkTick.value++; // (see the lifting of the pen)
                  _lassoPath = null;
                  _draggingStroke = false;
                  _stylusDown = false;
                  if (_penDown) setState(() => _penDown = false);
                  if (cut != null) {
                    for (final s in [cut, ...cutCopies]) {
                      _live?.drawingEnded(s.id, kept: true);
                    }
                  }
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onDoubleTapDown: (details) {
                    // a mouse needs three clicks (see _tripleClick)
                    if (details.kind == PointerDeviceKind.mouse) return;
                    // writing with a pen is full of quick taps (dots, lifts between letters),
                    // and a resting palm taps too: with a pen they use the long press below
                    if (_penDown || _fingersScroll) return;
                    _addTextBoxAt(pageIndex, details.localPosition);
                  },
                  onLongPressStart: (details) {
                    if (_stylusDown) {
                      _addTextBoxAt(pageIndex, details.localPosition);
                    }
                  },
                  onTap: () => setState(() {
                    if (!_justGrewBox && !_boxJustMade) _activeSelectedBox = null; // (the tap that grew a box from a side is not one on the page)
                  }),
                  child: Container(
                    width: _paperWidth,
                    height: pageHeight,
                    color: Colors.transparent,
                  ),
                ),
              ),

            // the handle that moves the centre of the symmetry: above the pen's layer, which would take its touches
            if (_mode == CanvasInteractionMode.draw && _on(Feature.symmetry) && !_symmetry.isOff && _currentActiveStroke == null) _symmetryHandle(pageHeight),
            if (_mode == CanvasInteractionMode.draw && !_infinite) _zoomTargetLayer(pageIndex, pageHeight), // (the writing box's target)
            ..._guideHandles(pageIndex, pageHeight),

            // the sides of the items a connector can be fixed to
            if (_connecting || _selectedConnectorOn(pageIndex) != null)
              IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _ConnectorHandles(_connectItems(pageIndex), () => _connectOver?.id, Theme.of(context).colorScheme.primary, repaint: _inkTick, ends: () => _connecting ? null : _selectedConnectorOn(pageIndex)),
                    size: Size(_paperWidth, pageHeight),
                  ),
                ),
              ),

            // where the pen hovers: a ring the size of the line
            ValueListenableBuilder<({int page, Offset at, double radius, bool erasing})?>(
              valueListenable: _hover,
              builder: (context, h, _) => h == null || h.page != pageIndex || _mode != CanvasInteractionMode.draw
                  ? const SizedBox.shrink()
                  : IgnorePointer(
                      // (the colour is the pen's: it listens, so that a colour that is picked is seen without a build of the editor)
                      child: ListenableBuilder(
                        listenable: _tools,
                        builder: (context, _) => CustomPaint(
                          painter: _HoverRing(h.at, h.radius, h.erasing ? Colors.grey.shade700 : _selectedPenColor),
                          size: Size(_paperWidth, pageHeight),
                        ),
                      ),
                    ),
            ),

            _gapGuideLayer(pageIndex, pageHeight), // (the insert-space tool's line and arrow)

            _selectionOverlay(pageIndex),
            if (_lookPeek != null) ?_lookPeekBar(pageIndex),

            // Z-INDEX 5: Floating Text Boxes
            ...pageBoxes.where((box) => !_inGutter(box) && _boxUsual(stacking, box)).map((box) => _buildFloatingTextBox(box)),

            // what lies over those by its layer
            if (stacking != null) ..._stackedAbove(stacking, pageIndex),

            ..._connectorEndHandles(pageIndex), // (above the boxes: the ends lie on their edges)

            if (_penPath != null) _penToolBar(pageIndex, pageHeight),

            // what the maths check found, beside the lines
            ..._markWidgets(pageIndex),

            // the words of the handwriting that are not spelled right
            ..._spellWidgets(pageIndex),
          ],
        ),
      )),
        // A hairline round the page, painted over it so it takes no room: on the white of the light theme the shadow alone is not an
        // edge. A layer of its own over the page, not the foregroundDecoration of the tile: Firefox's WebAssembly renderer drew that
        // one without the page's zoom, a line across the page where the unzoomed page would end (2026-11-30).
        if (!split && !_infinite && !_pageless)
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(decoration: BoxDecoration(border: Border.all(color: Colors.black.withValues(alpha: 0.10)))),
            ),
          ),
          _pageSemanticsLayer(pageIndex, pageHeight), // (what a screen reader says of the page)
        ],
      ),
    );
    if (!split) return tile;
    return SizedBox(
      width: _paperWidth,
      height: pageHeight,
      child: Stack(clipBehavior: Clip.none, children: [..._documentSheetWidgets(), tile]),
    );
  }

  /// The sheets of a written document that is longer than a page: paper with its ruling, and the part of the text that is on it. All of
  /// the text is laid out once, unseen, which is what is measured; each sheet near the screen shows the pieces of it that are on that
  /// sheet (a whole copy of the text on every sheet took seconds to open with a long document).
  List<Widget> _documentSheetWidgets() {
    final width = _paperWidth - _marginLeft - _marginRight;
    final room = basePageHeight - _marginTop - _marginBottom;
    final edges = [0.0, ..._docBreaks];
    _measureDocument();
    return [
      Positioned(
        left: _marginLeft,
        top: _marginTop,
        width: width,
        child: Offstage(
          child: LiveMarkdownView(key: _documentMeasureKey, controller: _documentController, fontSize: DocumentSheet.fontSize, inTurn: _readPieces, actions: LiveMarkdownActions(onHeading: _readHeading)),
        ),
      ),
      for (var k = 0; k < edges.length; k++)
        Positioned(
          key: ValueKey('document-sheet-$k'),
          left: 0,
          top: k * (basePageHeight + _FixedPageNoteEditorState._sheetGap),
          width: _paperWidth,
          height: basePageHeight,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.white,
              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.15), blurRadius: 16, offset: const Offset(0, 4))],
            ),
            child: ClipRect(
              child: Stack(children: [
                Positioned.fill(child: CustomPaint(painter: PageBackgroundPainter(_background))),
                Positioned(
                  left: _marginLeft,
                  top: _marginTop,
                  width: width,
                  height: k + 1 < edges.length ? edges[k + 1] - edges[k] : room,
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.topLeft,
                      minHeight: 0,
                      maxHeight: double.infinity,
                      child: ListenableBuilder(
                        listenable: _readSheets,
                        builder: (_, _) {
                          final pieces = _readPieces.shown;
                          final tops = _docPieceTops;
                          final (near, nearEnd) = _sheetsNear.value;
                          if (k < near || k > nearEnd || tops.isEmpty) return const SizedBox.shrink();
                          final here = piecesBetween(tops, edges[k], k + 1 < edges.length ? edges[k + 1] : double.infinity);
                          final end = math.min(here.end, pieces.length);
                          if (here.first >= end) return const SizedBox.shrink();
                          return Transform.translate(
                            offset: Offset(0, here.top - edges[k]),
                            child: LiveMarkdownView(
                              controller: _documentController,
                              fontSize: DocumentSheet.fontSize,
                              pieces: pieces.sublist(here.first, end),
                              first: here.first,
                              ended: _readPieces.whole && end == pieces.length,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ),
    ];
  }
}
