part of 'fixed_page_note_editor.dart';

/// Drawing on layers: the panel, and what the pen does when the layer it draws on cannot be drawn on.
extension _EditorLayers on _FixedPageNoteEditorState {
  /// The layer new lines go on: the one chosen, or the base layer if that one is gone.
  NoteLayer get _drawingLayer => _layers.byId(_activeLayer);

  /// The layer something placed by the app (a picture, a plot, a diagram) goes on: the one being drawn on, or the base layer if that
  /// one is hidden or locked (it would be out of reach at once).
  String get _placeLayer => _drawingLayer.editable ? _drawingLayer.id : baseLayerId;

  /// Whether the text box or the picture can be worked on: its layer is shown and not locked.
  bool _boxEditable(TextBoxWidgetModel b) => _layers.byId(b.layer).editable;
  bool _imageEditable(ImageItem m) => _layers.byId(m.layer).editable;

  /// How the pictures, lines and boxes of the page lie over each other, if the layers need that done (a picture of a higher layer over
  /// the lines of a lower one, or the other way round); null if the usual order - pictures, lines, boxes - is the right one.
  PageStacking? _stackingOf(int pageIndex) {
    if (_layers.isPlain) return null;
    final stacking = PageStacking(
      _layers,
      pictures: {for (final m in _imagesPerPage[pageIndex] ?? const <ImageItem>[]) _layers.indexOf(m.layer)},
      ink: {for (final s in _strokesPerPage[pageIndex] ?? const <DrawingStroke>[]) _layers.indexOf(s.layer)},
      boxes: {for (final b in _textBoxesPerPage[pageIndex] ?? const <TextBoxWidgetModel>[]) if (!_inGutter(b)) _layers.indexOf(b.layer)},
    );
    return stacking.isUsual ? null : stacking;
  }

  /// Whether the picture / the box is where a page puts it without any ordering.
  bool _imageUsual(PageStacking? s, ImageItem m) => s == null || s.isUsualFor(StackKind.picture, _layers.indexOf(m.layer));
  bool _boxUsual(PageStacking? s, TextBoxWidgetModel b) => s == null || s.isUsualFor(StackKind.box, _layers.indexOf(b.layer));

  /// The lines of the usual place: those of the layers that are not put in order one by one (all, with no ordering).
  Set<int>? _usualInk(PageStacking? s) => s?.usualLayers(StackKind.ink);

  /// Whether the line being drawn is drawn over the lines of the usual place (else among the ordered parts, over its own layer).
  bool _activeInUsualPlace(PageStacking? s) => s == null || _currentActiveStroke == null || s.isUsualFor(StackKind.ink, _layers.indexOf(_currentActiveStroke!.layer));

  /// The line being drawn, if it is drawn on [page] at this place: the usual place of [stacking], or the ordered part of the layer at
  /// [layer] in the stack. Asked at each paint, so that the layer that paints it is there before the line begins.
  DrawingStroke? _activeAt(int page, PageStacking? stacking, {int? layer}) {
    final s = _currentActiveStroke;
    if (s == null || _fastInkLine) return null; // (the native front-buffered layer draws it: see _startFastInk)
    final strokes = _strokesPerPage[page];
    if (strokes == null || strokes.isEmpty || !identical(strokes.last, s)) return null;
    if (layer == null) return _activeInUsualPlace(stacking) ? s : null;
    return _layers.indexOf(s.layer) == layer ? s : null;
  }

  /// Begins guessing where the pen goes next, for a line of freehand writing with a stylus that nothing else shapes: the stabiliser, a
  /// ruler or perspective guide and the repeats of symmetry all change where the line goes, so the guess would be wrong there.
  void _startPredictor(PointerEvent event, double? pressure) {
    _predictor = null;
    final frames = widget.stylus?.effectivePredictFrames ?? 1.5;
    final s = _currentActiveStroke;
    if (frames <= 0 || s == null || event.kind != PointerDeviceKind.stylus || _shape != ShapeTool.freehand || _highlighter) return;
    if (_stabiliser != null || _snapper != null || _symmetryCopies.isNotEmpty) return;
    final rawHz = View.of(context).display.refreshRate;
    final hz = rawHz > 0 ? rawHz.clamp(30.0, 240.0) : 60.0;
    final frame = Duration(microseconds: (1000000 / hz).round());
    _predictor = InkPredictor(frames: frames, frame: frame, minSpeed: 60 / _pageScale)..add(event.localPosition, event.timeStamp, pressure: pressure);
  }

  /// Whether anything visible on [pageIndex] paints above the active ink layer, so a native overlay above Flutter would draw in the
  /// wrong order.
  bool _hasContentAboveActiveInk(int pageIndex) {
    if (_layers.isPlain) return false;
    final activeIdx = _layers.indexOf(_drawingLayer.id);
    final stacking = _stackingOf(pageIndex);
    if (stacking != null && stacking.above.any((p) => p.layer > activeIdx || (p.layer == activeIdx && p.kind == StackKind.box))) {
      return true;
    }
    if ((_imagesPerPage[pageIndex] ?? const <ImageItem>[]).any((m) => _layers.byId(m.layer).visible && _layers.indexOf(m.layer) > activeIdx)) {
      return true;
    }
    if ((_strokesPerPage[pageIndex] ?? const <DrawingStroke>[]).any((st) => _layers.byId(st.layer).visible && _layers.indexOf(st.layer) > activeIdx)) {
      return true;
    }
    if ((_textBoxesPerPage[pageIndex] ?? const <TextBoxWidgetModel>[]).any((b) => !_inGutter(b) && _layers.byId(b.layer).visible && _layers.indexOf(b.layer) > activeIdx)) {
      return true;
    }
    return false;
  }

  /// Hands the line just begun to the native layer, when it can draw it as the Flutter path would: the plain round pen with a stylus,
  /// freehand, no stabiliser, ruler or perspective guide, no symmetry, no tape, no extension tool. In every other case (and when
  /// native says it cannot) nothing changes. Nothing is asked of native while the setting is off.
  void _startFastInk(PointerEvent event, double? pressure, {int? pageIndex}) {
    final s = _currentActiveStroke, settings = widget.stylus;
    if (settings == null || !settings.fastInk || kIsWeb || (defaultTargetPlatform != TargetPlatform.android && defaultTargetPlatform != TargetPlatform.iOS)) return;
    if (_zoomBox.feeding || _zoomBox.sending) return;
    if (_drawingLayer.opacity < 1.0) return;
    if (!_layers.isPlain) {
      final pages = pageIndex != null ? [pageIndex] : {..._imagesPerPage.keys, ..._strokesPerPage.keys, ..._textBoxesPerPage.keys};
      if (pages.any(_hasContentAboveActiveInk)) return;
    }
    if (s == null || event.kind != PointerDeviceKind.stylus || _shape != ShapeTool.freehand || _highlighter || _tapeOn) return;
    if (s.color.a < 1 || s.brush != penBrushId || _activeDrawTool != null || _stabiliser != null || _snapper != null || _symmetryCopies.isNotEmpty) return;
    if (FastInk.available == null) {
      unawaited(FastInk.check()); // (this line is the Flutter one; the next may be native)
      return;
    }
    if (FastInk.available != true) return;
    _fastInkLine = true;
    _predictor = null;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final scale = _pageScale <= 0 ? 1.0 : _pageScale;
    unawaited(FastInk.begin(
      color: s.color,
      width: s.width,
      scale: scale,
      pixelRatio: ratio,
      sensitivity: pressure == null ? 0 : (settings.effectiveSensitivity),
      curve: settings.curve,
      tilt: settings.tilt,
    ).then((ok) {
      // (native cannot draw it after all: Flutter shows the line from here on)
      if (!ok && _fastInkLine && identical(_currentActiveStroke, s)) {
        _fastInkLine = false;
        _inkTick.value++;
      }
    }));
  }

  /// The line is over (or dropped): native clears its drawing once Flutter has painted what the line became, or immediately when [cancel]
  /// is true.
  void _endFastInk({bool cancel = false}) {
    if (!_fastInkLine) return;
    _fastInkLine = false;
    if (cancel) {
      unawaited(FastInk.cancel());
      return;
    }
    final line = FastInk.line; // (the next line may have begun when this one is on the screen)
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(FastInk.end(line)));
    WidgetsBinding.instance.scheduleFrame();
  }

  /// Responds to Apple Pencil hardware gestures (`lib/ink/apple_pencil.dart`).
  void _onApplePencilEvent(ApplePencilEvent event) {
    if (!mounted || _mode != CanvasInteractionMode.draw || event.action == ApplePencilAction.ignore) return;
    if (!(widget.paneActive?.call() ?? true) || !TickerMode.valuesOf(context).enabled || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    switch (event.action) {
      case ApplePencilAction.showColorPalette:
      case ApplePencilAction.showInkAttributes:
        unawaited(_openColorSheet());
      case ApplePencilAction.switchEraser:
      case ApplePencilAction.switchPrevious:
      case ApplePencilAction.defaultAction:
        final trigger = widget.stylus?.barrel.trigger;
        if (trigger != null) {
          widget.onTrigger?.call(trigger);
        } else {
          _chooseTool(erase: !_erasing);
        }
      case ApplePencilAction.ignore:
        break;
    }
  }

  /// What the painter of the line being drawn adds to it: the points the pen is expected to reach (never part of the line).
  ({List<Offset> points, List<int>? pressures})? _inkTail() {
    final p = _predictor, s = _currentActiveStroke;
    if (p == null || s == null) return null;
    final scale = _pageScale <= 0 ? 1.0 : _pageScale;
    final guess = p.predict(maxLength: (s.width * 2).clamp(8 / scale, 20 / scale));
    if (guess.isEmpty) return null;
    return (points: [for (final g in guess) g.at], pressures: s.pressures == null ? null : [for (final g in guess) ((g.pressure ?? 0.5) * 255).round()]);
  }

  /// Whether a line can begin and end with no build of the editor: not when what is built depends on the line being drawn (the
  /// handle of the symmetry and the guides hide while it is, a connector snaps to what it is over).
  bool get _writesQuietly => _shape != ShapeTool.connector && !(_on(Feature.symmetry) && !_symmetry.isOff) && !_guidesShown;

  /// What the page shows over everything in its usual places: the parts of [stacking] that are over others, one after the other -
  /// each layer's pictures, lines (the line being drawn among them) and boxes. They take no touches (the pen and the fingers go to
  /// what is under them, the boxes excepted).
  List<Widget> _stackedAbove(PageStacking stacking, int pageIndex) {
    final sensitivity = widget.stylus?.effectiveSensitivity ?? 0.6;
    return [
      for (final part in stacking.above) ...switch (part.kind) {
        StackKind.picture => [
            for (final m in _imagesPerPage[pageIndex] ?? const <ImageItem>[])
              if (_layers.indexOf(m.layer) == part.layer) _imageWidget(pageIndex, m),
          ],
        StackKind.ink => [
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: ValueListenableBuilder<int>(
                    valueListenable: _inkRevisionOf(pageIndex),
                    builder: (context, _, _) => CustomPaint(
                      painter: InkLayerPainter(strokes: _strokesPerPage[pageIndex] ?? const <DrawingStroke>[], skip: _currentActiveStroke ?? _penEditing, layers: _layers, pressureSensitivity: sensitivity, only: {part.layer}, pixelScale: _inkPixelScale, hidden: _inkFeatures.inkHidden(pageIndex)),
                      isComplex: true,
                    ),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: ActiveInkPainter(() => _activeAt(pageIndex, stacking, layer: part.layer), repaint: _inkTick, pressureSensitivity: sensitivity, alongside: () => _symmetryCopies, tail: _inkTail),
                  ),
                ),
              ),
            ),
          ],
        StackKind.box => [
            for (final b in _textBoxesPerPage[pageIndex] ?? const <TextBoxWidgetModel>[])
              if (!_inGutter(b) && _layers.indexOf(b.layer) == part.layer) _buildFloatingTextBox(b),
          ],
      },
    ];
  }

  /// The layer of the pictures to trace.
  static const referenceLayerId = 'reference';

  /// Puts the picture on a layer of its own at the very bottom - faded, and locked so that it stays where it is and the pen draws
  /// over it - to draw over (the layer is made once; later reference pictures join it). It is one step to take back, as a change of the
  /// layers. The layers' panel unlocks it, or moves a picture off it.
  void _useAsReference(ImageItem item) {
    setState(() {
      if (!_layers.layers.any((l) => l.id == referenceLayerId)) {
        _layers = LayerStack([NoteLayer(referenceLayerId, 'Reference', locked: true, opacity: 0.4), ..._layers.layers]);
      }
      item.layer = referenceLayerId;
      _selectedImage = null;
      _dropClosedFromSelection();
    });
  }

  /// Lets go of what is selected on a layer that was hidden or locked just now.
  void _dropClosedFromSelection() {
    _selection.removeWhere((s) => !_layers.editable(s));
    _groupBoxes.removeWhere((b) => !_boxEditable(b));
    _groupImages.removeWhere((m) => !_imageEditable(m));
    if (_activeSelectedBox != null && !_boxEditable(_activeSelectedBox!)) {
      _activeSelectedBox!.focusNode.unfocus();
      _activeSelectedBox = null;
    }
    if (_selectedImage != null && !_imageEditable(_selectedImage!)) _selectedImage = null;
  }

  /// The layers beside the note on a wide screen (the button opens and shuts them), else in a dialog.
  Future<void> _openLayers({bool toggle = false}) async {
    if (_panelActions.roomForSidePanel) {
      if (toggle || !_layersOpen) _panelActions.toggleSidePanel(SidePanel.layers);
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) => LayersDialog(layers: _layers, active: _drawingLayer.id, selectedCount: _selectedCount, onChanged: _setLayers, onMoveSelection: _moveSelectionToLayer),
    );
  }

  /// How many drawings, boxes and pictures are selected.
  int get _selectedCount => _selection.length + _groupBoxes.length + _groupImages.length + (_activeSelectedBox != null ? 1 : 0) + (_selectedImage != null ? 1 : 0);

  void _setLayers(LayerStack layers, String active) {
    final before = _lay.look;
    _layers = layers;
    _activeLayer = active;
    // only opacities moved (a slider is dragged): the panel and the pages show it, the editor's own build has nothing new to show
    // (the pages of a written document and a presentation are not pages that listen, so they take a build)
    if (_lay.look == before && _mode != CanvasInteractionMode.document && !_presenting) {
      _lay.changed();
      _scheduleSave();
      return;
    }
    setState(_dropClosedFromSelection);
    _lay.changed();
  }

  Widget _layersPanel({required VoidCallback onClose}) => ListenableBuilder(
        listenable: _lay,
        builder: (context, _) => LayersPanel(
          key: const ValueKey('layers-panel'),
          layers: _layers,
          active: _drawingLayer.id,
          selectedCount: _selectedCount,
          onChanged: _setLayers,
          onMoveSelection: _moveSelectionToLayer,
          onClose: onClose,
        ),
      );

  /// Puts what is selected (drawings, text boxes, pictures) on the layer [id], as one step to take back.
  void _moveSelectionToLayer(String id) {
    bool elsewhere(String layer) => _layers.byId(layer).id != id;
    final boxes = {..._groupBoxes, ?_activeSelectedBox};
    final images = {..._groupImages, ?_selectedImage};
    final moved = <({String from, void Function(String) set})>[
      for (final s in _selection)
        if (elsewhere(s.layer)) (from: s.layer, set: (v) => s.layer = v),
      for (final b in boxes)
        if (elsewhere(b.layer)) (from: b.layer, set: (v) => b.layer = v),
      for (final m in images)
        if (elsewhere(m.layer)) (from: m.layer, set: (v) => m.layer = v),
    ];
    if (moved.isEmpty) return;
    setState(() {
      for (final m in moved) {
        m.set(id);
      }
    });
    _absorbMeta(); // (the boxes and pictures are part of this step, not another one a moment later)
    _undoStack.push(UndoStep(
      () {
        for (final m in moved) {
          m.set(m.from);
        }
      },
      () {
        for (final m in moved) {
          m.set(id);
        }
      },
    ));
    _scheduleSave();
  }

  /// Says why the pen drew nothing: the layer is hidden or locked.
  void _layerBlocked() {
    final layer = _drawingLayer;
    ScaffoldMessenger.maybeOf(context)
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(
        key: const ValueKey('layer-blocked'),
        content: Text(tr(layer.visible ? 'The layer "{layer}" is locked: unlock it, or choose another layer, to draw.' : 'The layer "{layer}" is hidden: show it, or choose another layer, to draw.', {'layer': tr(layer.name)})),
        action: SnackBarAction(label: tr('Layers'), onPressed: _openLayers),
      ));
  }

  Widget _layersButton() {
    final scheme = Theme.of(context).colorScheme;
    final on = !_layers.isPlain || _layersOpen;
    return IconButton(
      key: const ValueKey('layers-button'),
      tooltip: tr('Layers: {layer}', {'layer': tr(_drawingLayer.name)}),
      style: on ? IconButton.styleFrom(backgroundColor: scheme.secondaryContainer, foregroundColor: scheme.onSecondaryContainer) : null,
      icon: const Icon(Symbols.layers, size: 20),
      onPressed: () => _openLayers(toggle: true),
    );
  }
}
