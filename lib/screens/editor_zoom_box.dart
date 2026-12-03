part of 'fixed_page_note_editor.dart';

/// The zoom writing box (see [ZoomBoxController]): a strip at the bottom shows a small part of the page, the target, magnified. What the pen
/// writes in the strip goes to the page through the page's own pen handling: the strip turns each pointer event into the event the pen would
/// have made at that place of the page and hands it to what is under that place, so the brush, the pressure, the undo, the sync, the wet ink
/// of a live session and the reading of the ink are those of any other line.
const _zoomBoxSetting = 'zoom_box_level';

extension _EditorZoomBox on _FixedPageNoteEditorState {
  /// The draw bar's button, and what the palette's command does.
  Widget _zoomBoxButton() => ListenableBuilder(
        listenable: _zoomBox,
        builder: (context, _) => IconButton.filledTonal(
          key: const ValueKey('zoom-box-toggle'),
          isSelected: _zoomBox.on,
          style: toggleToolStyle(context),
          selectedIcon: const Icon(Symbols.zoom_in, size: 20, fill: 1),
          icon: const Icon(Symbols.zoom_in, size: 20),
          tooltip: tr('Zoom writing box: write in a magnified strip at the bottom, and the writing lands on the page'),
          onPressed: _toggleZoomBox,
        ),
      );

  /// Shows or hides the strip. Shown, the target is at the top of the part of the page that is on the screen.
  void _toggleZoomBox() {
    if (_infinite) return;
    if (_zoomBox.on) return _zoomBox.setOn(false);
    if (_mode != CanvasInteractionMode.draw) _selectMode(CanvasInteractionMode.draw);
    // (the strip writes: the eraser, the lasso, the eyedropper and the bucket are put down, the pen is taken up)
    if (_erasing || _lassoing) _chooseTool();
    _leaveSpecialTools();
    if (!_zoomBox.zoomRead) {
      _zoomBox.zoomRead = true;
      unawaited(widget.repository.settings.get(_zoomBoxSetting).then((v) {
        final z = double.tryParse(v ?? '');
        if (z != null && mounted) _zoomBox.setZoom(z);
      }));
    }
    _zoomBoxSetup();
    final (page, y) = _placeInPages(_pageScroll.hasClients ? _pageScroll.offset : 0);
    _zoomBox.setOn(true, onPage: page);
    _zoomBox.moveTo(Offset(_zoomBox.marginLeft, math.max(16.0, y + 16)), onPage: page);
  }

  /// Tells the controller what the page is like (every build of the editor does).
  void _zoomBoxSetup() {
    _zoomBox
      ..pageCount = (() => _pageCount)
      ..pageHeight = _shownPageHeight
      ..pageWidth = _paperWidth
      ..marginLeft = _marginLeft
      ..ruling = _background == PageBackground.lines || _background == PageBackground.grid ? paperSpacing : null;
  }

  /// Magnifies the strip more or less, and remembers it.
  void _zoomBoxMagnify(double zoom) {
    _zoomBox.setZoom(zoom);
    unawaited(widget.repository.settings.set(_zoomBoxSetting, '${_zoomBox.zoom}'));
  }

  /// Asks for a picture of the PDF page under the target made as sharp as the strip shows it (it is asked for when the target moved, not
  /// at each frame; until it is there, the page's own picture is shown, a little blurred).
  void _sharpenZoomTarget() {
    final doc = _pdfDocument;
    final page = _zoomBox.page;
    if (!mounted || !_zoomBox.on || _isBlank || doc == null || _nativePages.contains(page) || page >= doc.pages.length) return;
    final target = _zoomBox.target;
    final pixels = _zoomBox.zoom * _pageScale * _devicePixelRatio; // (pixels of the screen a unit of the page takes in the strip)
    if (_zoomBox.backdropCovers(page, target, pixels) || _zoomBox.backdropBusy) return;
    _zoomBox.backdropBusy = true;
    final epoch = _pagesEpoch;
    _jobs.add(PageJob(page, PageJobKind.zoomBox), (run) async {
      final width = math.min(8192, (_paperWidth * pixels).round());
      final pdfPage = doc.pages[page];
      final h = _shownPageHeight(page);
      // a little more round the target, for the moves that come next
      final grown = Rect.fromLTRB(
        math.max(0.0, target.left - target.width / 4),
        math.max(0.0, target.top - target.height / 2),
        math.min(_paperWidth, target.right + target.width / 2),
        math.min(h, target.bottom + target.height / 2),
      );
      final k = width / _paperWidth;
      final fullHeight = width * pdfPage.height / pdfPage.width;
      final region = Rect.fromLTRB((grown.left * k).floorToDouble(), (grown.top * k).floorToDouble(), math.min(width.toDouble(), (grown.right * k).ceilToDouble()), math.min(fullHeight.floorToDouble(), (grown.bottom * k).ceilToDouble()));
      if (region.width < 1 || region.height < 1) return null;
      final image = await renderPageRegion(pdfPage, width, region, cancel: _cancelOnDrop(run, pdfPage), priority: PdfPageRenderPriority.high);
      return (image: image, rect: Rect.fromLTRB(region.left / k, region.top / k, region.right / k, region.bottom / k), pixels: k);
    }).then((made) {
      _zoomBox.backdropBusy = false;
      if (made == null) return;
      if (!mounted || epoch != _pagesEpoch) return made.image.dispose();
      _zoomBox.setBackdrop(made.image, made.rect, page, made.pixels);
      // (the target may have moved on meanwhile)
      _sharpenZoomTarget();
    }, onError: (Object e) {
      _zoomBox.backdropBusy = false;
      if (e is! PageJobDropped) debugPrint('sharp writing box picture failed: $e');
    });
  }

  /// The pictures and the text boxes of [page], laid out as on the page, magnified like the strip (no touches).
  Widget _zoomPageContent(int page) {
    final h = _shownPageHeight(page);
    return IgnorePointer(
      child: ClipRect(
        child: ListenableBuilder(
          listenable: _zoomBox,
          builder: (context, _) {
            final t = _zoomBox.target;
            return OverflowBox(
              alignment: Alignment.topLeft,
              minWidth: 0,
              maxWidth: double.infinity,
              minHeight: 0,
              maxHeight: double.infinity,
              child: Transform.scale(
                scale: 1 / _zoomBox.unitsPerPixel,
                alignment: Alignment.topLeft,
                child: Transform.translate(
                  offset: -t.topLeft,
                  child: SizedBox(
                    width: _paperWidth,
                    height: h,
                    child: Stack(clipBehavior: Clip.none, children: [
                      for (final m in _imagesPerPage[page] ?? const <ImageItem>[])
                        Positioned(
                          left: m.position.dx,
                          top: m.position.dy,
                          width: m.size.width,
                          height: m.size.height,
                          child: Image.file(File(m.path), fit: BoxFit.fill, errorBuilder: (_, _, _) => const SizedBox.shrink()),
                        ),
                      for (final box in _textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[])
                        Positioned(
                          left: box.position.dx,
                          top: box.position.dy,
                          child: Container(
                            width: box.size.width,
                            constraints: BoxConstraints(minHeight: box.size.height),
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(color: box.style.fill, borderRadius: BorderRadius.circular(box.style.radius)),
                            child: MarkdownView(controller: box.controller, fontSize: box.fontSize, textColor: box.style.textColor),
                          ),
                        ),
                    ]),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// The pictures the strip can draw the PDF page from, the coarsest first: the page's own, the sharper one of the zoom, the one asked
  /// for by the strip. A page that is not read yet is asked for (and the strip is painted again when it is there).
  List<(ui.Image, Rect)> _zoomPictures(int page) {
    if (_isBlank || _pdfDocument == null || _nativePages.contains(page)) return const [];
    final read = _pagesRead[page];
    if (read == null || !read.alive) {
      unawaited(_getOrLoadPage(page).then((_) => mounted ? _zoomBox.changed() : null, onError: (Object _) {}));
    }
    final sharp = _hiRes[page]?.value;
    final mine = _zoomBox.backdropPage == page ? _zoomBox.backdropImage : null;
    return [
      if (read != null && read.alive) (read.image, Rect.fromLTWH(0, 0, _paperWidth, _shownPageHeight(page))),
      if (sharp != null) (sharp.image, sharp.rect),
      if (mine != null) (mine, _zoomBox.backdropRect),
    ];
  }

  /// Brings the target into sight above the strip (the strip takes room from the pages, so what is above it is what can be seen).
  void _followZoomTarget() {
    if (!mounted || !_zoomBox.on || !_pageScroll.hasClients) return;
    final t = _zoomBox.target;
    final s = _pageScale;
    final top = _pageTop(_zoomBox.page) + _rulerExtent + 16 + t.top * s;
    final bottom = top + t.height * s;
    final pos = _pageScroll.position;
    var to = pos.pixels;
    if (top < to + 8) {
      to = top - 8;
    } else if (bottom > to + pos.viewportDimension - 8) {
      to = bottom - pos.viewportDimension + 8;
    }
    to = to.clamp(pos.minScrollExtent, pos.maxScrollExtent).toDouble();
    if ((to - pos.pixels).abs() > 1) unawaited(_pageScroll.animateTo(to, duration: const Duration(milliseconds: 160), curve: Curves.easeOut));
  }

  /// The render box of the tile of [page], if it is built.
  RenderBox? _zoomTile(int page) {
    final box = _tileKeys[page]?.currentContext?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box : null;
  }

  /// The strip with its buttons, under the pages (nothing while it is off or the pen is not the tool).
  Widget _zoomBoxStrip() {
    _zoomBoxSetup();
    return ListenableBuilder(
      listenable: Listenable.merge([_zoomBox, _view]),
      builder: (context, _) {
        if (!_zoomBox.on || _mode != CanvasInteractionMode.draw || _infinite) return const SizedBox.shrink();
        final height = (MediaQuery.sizeOf(context).height * 0.2).clamp(110.0, 220.0);
        return SafeArea(
          top: false,
          child: Material(
            color: Theme.of(context).colorScheme.surfaceContainerHigh,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              _zoomBoxControls(),
              SizedBox(
                height: height,
                child: _ZoomStrip(
                  key: const ValueKey('zoom-strip'),
                  controller: _zoomBox,
                  pageScale: _pageScale,
                  tile: () => _zoomTile(_zoomBox.page),
                  follow: _followZoomTarget,
                  sharpen: _sharpenZoomTarget,
                  // (under the pictures and boxes of the page: the paper and the PDF; over them: the lines)
                  under: () => ZoomStripPainter(_zoomBox, () => const <DrawingStroke>[], _layers, _background, 0, _zoomBox, pictures: () => _zoomPictures(_zoomBox.page)),
                  content: () => _zoomPageContent(_zoomBox.page),
                  painter: () => ZoomStripPainter(
                    _zoomBox,
                    () => _strokesPerPage[_zoomBox.page] ?? const <DrawingStroke>[],
                    _layers,
                    _background,
                    widget.stylus?.effectiveSensitivity ?? 0.6,
                    Listenable.merge([_zoomBox, _inkTick, _inkRevisionOf(_zoomBox.page)]),
                    ink: true,
                  ),
                ),
              ),
            ]),
          ),
        );
      },
    );
  }

  Widget _zoomBoxControls() {
    final step = _zoomBox.targetSize.width * ZoomBoxController.stepOf;
    Widget button(String key, IconData icon, String tip, VoidCallback onPressed) => IconButton(
          key: ValueKey(key),
          visualDensity: VisualDensity.compact,
          // (the zoom box moves on the page, which is never mirrored: its arrows keep pointing left and right)
          icon: Icon(icon, size: 20, textDirection: TextDirection.ltr),
          tooltip: tip,
          onPressed: onPressed,
        );
    return SizedBox(
      height: 40,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          button('zoom-box-left', Symbols.chevron_left, tr('Move the writing box left'), () => _zoomBox.nudge(Offset(-step, 0))),
          button('zoom-box-right', Symbols.chevron_right, tr('Move the writing box right'), () => _zoomBox.nudge(Offset(step, 0))),
          button('zoom-box-newline', Symbols.keyboard_return, tr('Start of the next line'), _zoomBox.newLine),
          const SizedBox(width: 8),
          button('zoom-box-less', Symbols.remove, tr('Magnify less'), () => _zoomBoxMagnify(_zoomBox.zoom - 1)),
          Text('${_zoomBox.zoom.round()}x', key: const ValueKey('zoom-box-level')),
          button('zoom-box-more', Symbols.add, tr('Magnify more'), () => _zoomBoxMagnify(_zoomBox.zoom + 1)),
          const SizedBox(width: 8),
          button('zoom-box-close', Symbols.close, tr('Close the zoom writing box'), () => _zoomBox.setOn(false)),
        ]),
      ),
    );
  }

  /// The outline of the target over [pageIndex] and the grip that moves it; nothing while the target is on another page.
  Widget _zoomTargetLayer(int pageIndex, double pageHeight) {
    return Positioned.fill(
      child: ListenableBuilder(
        listenable: _zoomBox,
        builder: (context, _) {
          if (!_zoomBox.on || _zoomBox.page != pageIndex) return const SizedBox.shrink();
          final r = _zoomBox.target;
          final scale = _pageScale;
          final color = Theme.of(context).colorScheme.primary;
          final grip = 36 / scale; // (as much on the screen as a finger needs)
          return _ZoomLayerGate(_zoomBox, child: Stack(children: [
            Positioned.fromRect(
              rect: r,
              child: IgnorePointer(
                child: DecoratedBox(
                  key: const ValueKey('zoom-target'),
                  decoration: BoxDecoration(border: Border.all(color: color, width: 2 / scale), color: color.withValues(alpha: 0.06)),
                ),
              ),
            ),
            Positioned(
              left: r.left,
              top: math.max(0.0, r.top - grip),
              width: grip,
              height: grip,
              child: ElementDragDetector(
                key: const ValueKey('zoom-target-grip'),
                onDragUpdate: (delta) => _zoomBox.nudge(delta),
                child: Tooltip(
                  message: tr('Drag to move the writing box'),
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(grip / 4)),
                    child: Icon(Symbols.drag_pan, size: grip * 0.7, color: Theme.of(context).colorScheme.onPrimary),
                  ),
                ),
              ),
            ),
          ]));
        },
      ),
    );
  }
}

/// The outline and grip over the page take the pen and the fingers of the page, but not the pen of the strip, which writes through them.
class _ZoomLayerGate extends SingleChildRenderObjectWidget {
  final ZoomBoxController controller;
  const _ZoomLayerGate(this.controller, {super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderZoomLayerGate(controller);

  @override
  void updateRenderObject(BuildContext context, _RenderZoomLayerGate renderObject) => renderObject.controller = controller;
}

class _RenderZoomLayerGate extends RenderProxyBox {
  ZoomBoxController controller;
  _RenderZoomLayerGate(this.controller);

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) => !controller.feeding && super.hitTest(result, position: position);
}

/// The strip: paints the target magnified and passes what is written on it to the page.
class _ZoomStrip extends StatefulWidget {
  final ZoomBoxController controller;
  final double pageScale;

  /// The tile of the page the target is on (null if it is not built).
  final RenderBox? Function() tile;

  /// The target moved: bring it into sight.
  final VoidCallback follow;

  /// The target moved: ask for a sharper picture of the PDF under it (a moment after it stopped).
  final VoidCallback sharpen;

  /// The paper and the PDF (under), the pictures and text boxes of the page (content), and the lines (painter).
  final CustomPainter Function() under;
  final Widget Function() content;
  final CustomPainter Function() painter;

  const _ZoomStrip({super.key, required this.controller, required this.pageScale, required this.tile, required this.follow, required this.sharpen, required this.under, required this.content, required this.painter});

  @override
  State<_ZoomStrip> createState() => _ZoomStripState();
}

class _ZoomStripState extends State<_ZoomStrip> {
  int? _pointer;
  HitTestResult? _hit;
  Matrix4? _toGlobal;
  double _lastX = 0;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_moved);
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.follow());
    _moved();
  }

  Timer? _sharpenTimer;
  Rect? _sharpenedFor;

  @override
  void dispose() {
    _sharpenTimer?.cancel();
    widget.controller.removeListener(_moved);
    super.dispose();
  }

  void _moved() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.follow();
    });
    // (only when the target went somewhere else: a line written or a new picture does not ask again)
    final t = widget.controller.target;
    if (t == _sharpenedFor) return;
    _sharpenedFor = t;
    _sharpenTimer?.cancel();
    _sharpenTimer = Timer(const Duration(milliseconds: 150), widget.sharpen);
  }

  Offset _global(Offset local) => MatrixUtils.transformPoint(_toGlobal!, widget.controller.toPage(local));

  void _send(PointerEvent e) {
    for (final entry in _hit!.path) {
      entry.target.handleEvent(e.transformed(entry.transform), entry);
    }
  }

  void _down(PointerDownEvent e) {
    if (_pointer != null) return; // (one pen at a time: a second finger would only pinch the page)
    final tile = widget.tile();
    if (tile == null) return;
    _toGlobal = tile.getTransformTo(null);
    final result = HitTestResult();
    widget.controller.feeding = true;
    final global = _global(e.localPosition);
    BoxHitTestResult.wrap(result).addWithPaintTransform(transform: _toGlobal, position: global, hitTest: (r, p) => tile.hitTest(r, position: p));
    widget.controller.feeding = false;
    if (result.path.isEmpty) return;
    _pointer = e.pointer;
    _hit = result;
    _lastX = e.localPosition.dx;
    _send(e.copyWith(position: global));
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer != _pointer) return;
    _lastX = e.localPosition.dx;
    _send(e.copyWith(position: _global(e.localPosition), delta: e.delta * widget.controller.unitsPerPixel));
  }

  void _end(PointerEvent e) {
    if (e.pointer != _pointer) return;
    _send(e.copyWith(position: _global(e.localPosition)));
    _pointer = null;
    _hit = null;
    if (e is PointerUpEvent) {
      // (after the line is on the page: the target moves on, and the page follows it)
      widget.controller.advanceAfter(_lastX);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        if (widget.controller.configure(box.biggest, widget.pageScale)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) widget.controller.changed();
          });
        }
        return ClipRect(
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _down,
            onPointerMove: _move,
            onPointerUp: _end,
            onPointerCancel: _end,
            child: Stack(fit: StackFit.expand, children: [
              ListenableBuilder(
                listenable: widget.controller,
                builder: (context, _) => RepaintBoundary(child: CustomPaint(painter: widget.under(), size: box.biggest)),
              ),
              widget.content(),
              ListenableBuilder(
                listenable: widget.controller,
                builder: (context, _) => RepaintBoundary(child: CustomPaint(painter: widget.painter(), size: box.biggest)),
              ),
            ]),
          ),
        );
      },
    );
  }
}

/// What the strip shows. Under the page's pictures and text boxes: the paper, the ruling and - for a PDF - the picture of the page, from
/// the sharpest there is, cropped to the target and scaled up. Over them ([ink]): the lines, and the part where a line makes the target
/// move on tinted. Painted again at every move of the pen through the listenable (the line is in the page's list as soon as it begins).
class ZoomStripPainter extends CustomPainter {
  final ZoomBoxController box;
  final List<DrawingStroke> Function() strokes;
  final LayerStack layers;
  final PageBackground background;
  final double pressureSensitivity;
  final bool ink;

  /// The pictures of the PDF page to draw (each with where it is on the page), the coarsest first.
  final List<(ui.Image, Rect)> Function()? pictures;

  /// How many pictures the last paint drew (for the tests).
  @visibleForTesting
  int picturesDrawn = 0;

  ZoomStripPainter(this.box, this.strokes, this.layers, this.background, this.pressureSensitivity, Listenable repaint, {this.ink = false, this.pictures}) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final t = box.target;
    final s = 1 / box.unitsPerPixel;
    if (!ink) {
      canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
      canvas.save();
      canvas.scale(s);
      canvas.translate(-t.left, -t.top);
      final drawn = pictures?.call() ?? const <(ui.Image, Rect)>[];
      picturesDrawn = 0;
      for (final (image, rect) in drawn) {
        if (!rect.overlaps(t)) continue;
        canvas.drawImageRect(image, Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()), rect, Paint()..filterQuality = FilterQuality.medium);
        picturesDrawn++;
      }
      if (drawn.isEmpty) PageBackgroundPainter(background).paint(canvas, Size(box.pageWidth, box.pageHeight(box.page)));
      canvas.restore();
      return;
    }
    canvas.save();
    canvas.scale(s);
    canvas.translate(-t.left, -t.top);
    final near = t.inflate(4);
    final visible = [
      for (final st in layers.ordered(strokes()))
        if (strokeExtent(st).overlaps(near)) st,
    ];
    paintStrokes(canvas, visible, pressureSensitivity);
    canvas.restore();
    canvas.drawRect(Rect.fromLTWH(size.width * ZoomBoxController.advanceFrom, 0, size.width * (1 - ZoomBoxController.advanceFrom), size.height), Paint()..color = const Color(0x142196F3));
  }

  @override
  bool shouldRepaint(covariant ZoomStripPainter old) => true;
}
