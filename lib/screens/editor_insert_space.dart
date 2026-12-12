part of 'fixed_page_note_editor.dart';

/// What an insert-space drag has taken hold of: everything on the page whose top is below the line the pen went down on, as it
/// was when the pen went down (the live move is always worked out from these, so that dragging back leaves nothing off).
class _GapDrag {
  final int page;
  final double y;
  final double startY;
  final List<({DrawingStroke stroke, List<Offset> points, StrokeLink? link})> strokes;
  final List<({TextBoxWidgetModel box, Offset at})> boxes;
  final List<({ImageItem image, Offset at})> images;

  /// How far it may go up and down (up: never above the line; down: not off the page, unless the canvas has no edge).
  final double minDelta, maxDelta;
  double delta = 0;

  _GapDrag(this.page, this.y, this.startY, this.strokes, this.boxes, this.images, this.minDelta, this.maxDelta);
}

/// The insert-space tool: the pen goes down on a page at a height and is dragged down; everything below that height (drawings, text
/// boxes, pictures, shapes, connectors that go with what they join) moves down with it, live, and a drag up takes the space out again
/// (nothing goes above the line). Letting go is one step to take back. A thing is moved if its top is below the line (one that
/// crosses it stays), and only if its layer can be worked on (as with the lasso). On a page of fixed size the drag stops where the
/// lowest thing reaches the bottom of the page, so nothing is pushed off the page and lost; the infinite canvas has no page edge, only the end
/// of the surface it is kept on. It works in the page's (or the canvas') own coordinates, so on a canvas that is zoomed, moved or turned the line is the
/// canvas' horizontal (drawn turned with it) and the distance is the pen's along the canvas' vertical.
extension _EditorInsertSpace on _FixedPageNoteEditorState {
  /// Whether the tool takes the touches of the pen now.
  bool get _gapOn => _gapTool && _mode == CanvasInteractionMode.draw && !_erasing && !_lassoing && _on(Feature.insertSpace);

  /// Switches the tool on or off (from the button or the key); the draw mode is gone to if needed.
  void _toggleGapTool() {
    if (_mode != CanvasInteractionMode.draw) _selectMode(CanvasInteractionMode.draw);
    setState(() {
      _gapTool = !_gapTool;
      if (_gapTool) {
        _tapeTool = false;
        _picking = false;
        _bucket = false;
        _erasing = false;
        _lassoing = false;
        _lassoPath = null;
        _highlighter = false;
        _brush = penBrushId;
        _chosenDrawTool = null;
      }
    });
  }

  /// The pen went down on page [pageIndex] at [at]: takes hold of what is below.
  void _gapDown(int pageIndex, Offset at) {
    final y = at.dy;
    final pageHeight = _heightOf(pageIndex);
    // (a comment box stays where it is, gutter or not: it hangs on a highlight of the PDF text, and that does not move)
    final comments = _commentBoxIds();
    final boxes = [for (final b in _textBoxesPerPage[pageIndex] ?? const <TextBoxWidgetModel>[]) if (!comments.contains(b.id) && _boxEditable(b) && b.position.dy >= y) b];
    final images = [for (final m in _imagesPerPage[pageIndex] ?? const <ImageItem>[]) if (_imageEditable(m) && m.position.dy >= y) m];
    final strokes = _strokesPerPage[pageIndex] ?? const <DrawingStroke>[];
    double top(DrawingStroke s) => s.points.map((p) => p.dy).reduce(math.min);
    final plain = [for (final s in strokes) if (s.points.isNotEmpty && (s.link == null || !s.link!.isLinked) && _layers.editable(s) && top(s) >= y) s];
    // (a connector goes with what it joins, and only when all of that goes: otherwise it is routed again when the page is built)
    final ids = {for (final b in boxes) b.id, for (final m in images) m.id, for (final s in plain) s.id};
    final linked = [for (final s in strokes) if (s.points.isNotEmpty && s.link != null && s.link!.isLinked && _layers.editable(s) && s.link!.items.every(ids.contains)) s];
    final moving = [...plain, ...linked];
    var minTop = double.infinity, maxBottom = double.negativeInfinity;
    void take(double t, double b) {
      minTop = math.min(minTop, t);
      maxBottom = math.max(maxBottom, b);
    }
    for (final s in moving) {
      take(top(s), s.points.map((p) => p.dy).reduce(math.max));
    }
    for (final b in boxes) {
      take(b.position.dy, b.position.dy + _gapBoxHeight(b));
    }
    for (final m in images) {
      take(m.position.dy, m.position.dy + m.size.height);
    }
    final empty = moving.isEmpty && boxes.isEmpty && images.isEmpty;
    _gapDrag = _GapDrag(
      pageIndex,
      y,
      y,
      [for (final s in moving) (stroke: s, points: List.of(s.points), link: s.link)],
      [for (final b in boxes) (box: b, at: b.position)],
      [for (final m in images) (image: m, at: m.position)],
      empty ? 0 : -(minTop - y),
      // (the infinite canvas has no page edge, only the end of the surface it is kept on)
      empty ? 0 : math.max(0.0, (_infinite ? canvasExtent : pageHeight) - maxBottom),
    );
    _gapGuide.value = (page: pageIndex, y: y, delta: 0, x: at.dx);
  }

  /// The pen is at [at]: everything taken hold of is put the drag's distance below where it was.
  void _gapMove(Offset at) {
    final drag = _gapDrag;
    if (drag == null) return;
    final delta = (at.dy - drag.startY).clamp(drag.minDelta, drag.maxDelta).toDouble();
    if (delta == drag.delta) {
      final g = _gapGuide.value;
      if (g != null && g.x != at.dx) _gapGuide.value = (page: g.page, y: g.y, delta: g.delta, x: at.dx);
      return;
    }
    _gapPlace(drag, delta);
    _gapGuide.value = (page: drag.page, y: drag.y, delta: delta, x: at.dx);
    _sel.changed(drag.page);
  }

  /// Puts the things of [drag] where they are when the space is [delta] tall.
  void _gapPlace(_GapDrag drag, double delta) {
    drag.delta = delta;
    final by = Offset(0, delta);
    for (final s in drag.strokes) {
      final points = s.stroke.points;
      for (var i = 0; i < points.length && i < s.points.length; i++) {
        points[i] = s.points[i] + by;
      }
      final link = s.link;
      if (link != null) s.stroke.link = link.copyWith(from: _gapEnd(link.from, by), to: _gapEnd(link.to, by));
    }
    for (final b in drag.boxes) {
      b.box.position = b.at + by;
    }
    for (final m in drag.images) {
      m.image.position = m.at + by;
    }
  }

  /// How tall [box] is: as it is laid out when it is on screen, else measured from its text as the live renderer would lay it out (a box that
  /// is not built has no size to ask, and the height it was pulled to, [TextBoxWidgetModel.size], is only the least it keeps).
  double _gapBoxHeight(TextBoxWidgetModel box) {
    final shown = _laidOutHeight(box);
    if (shown != null) return math.max(shown, 30.0);
    return math.max(measuredBoxHeight(context, box), 30.0);
  }

  /// A free end of a connector goes with the line; one fixed to an item follows the item.
  LinkEnd _gapEnd(LinkEnd end, Offset by) => end.isFree ? LinkEnd.free(end.point + by) : end.copyWith(point: end.point + by);

  /// The pen was lifted: what moved stays, as one step to take back.
  void _gapUp() {
    final drag = _gapDrag;
    _gapDrag = null;
    _gapGuide.value = null;
    setState(() => _penDown = false);
    if (drag == null || drag.delta == 0) return;
    final delta = drag.delta;
    _undoStack.push(UndoStep(
      () {
        _gapPlace(drag, 0);
        _sel.changed(drag.page);
      },
      () {
        _gapPlace(drag, delta);
        _sel.changed(drag.page);
      },
    ));
    _scheduleSave();
  }

  /// The touch was cut off (another finger, the system): what moved is put back.
  void _gapCancel() {
    final drag = _gapDrag;
    if (drag == null) return;
    _gapDrag = null;
    _gapGuide.value = null;
    _gapPlace(drag, 0);
    setState(() => _penDown = false);
  }

  /// The line the space opens from, and an arrow at the other edge of the space, over the page while the pen drags.
  Widget _gapGuideLayer(int pageIndex, double pageHeight) => ValueListenableBuilder<({int page, double y, double delta, double x})?>(
        valueListenable: _gapGuide,
        builder: (context, g, _) => g == null || g.page != pageIndex
            ? const SizedBox.shrink()
            : IgnorePointer(
                child: CustomPaint(
                  key: const ValueKey('gap-guide'),
                  painter: _GapGuidePainter(g.y, g.delta, g.x, Theme.of(context).colorScheme.primary),
                  size: Size(_paperWidth, pageHeight),
                ),
              ),
      );
}

class _GapGuidePainter extends CustomPainter {
  final double y, delta, x;
  final Color color;
  _GapGuidePainter(this.y, this.delta, this.x, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = color
      ..strokeWidth = 1.5;
    if (delta != 0) {
      canvas.drawRect(Rect.fromLTRB(0, math.min(y, y + delta), size.width, math.max(y, y + delta)), Paint()..color = color.withValues(alpha: 0.12));
    }
    canvas.drawLine(Offset(0, y), Offset(size.width, y), line);
    if (delta == 0) return;
    final end = y + delta;
    canvas.drawLine(Offset(0, end), Offset(size.width, end), Paint()
      ..color = color.withValues(alpha: 0.5)
      ..strokeWidth = 1.5);
    // an arrow from the line to the new edge, where the pen is (the middle of a canvas that is 100000 wide would be out of sight)
    final dir = delta > 0 ? 1.0 : -1.0;
    canvas.drawLine(Offset(x, y), Offset(x, end), line);
    canvas.drawPath(
      Path()
        ..moveTo(x, end)
        ..lineTo(x - 7, end - 10 * dir)
        ..lineTo(x + 7, end - 10 * dir)
        ..close(),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_GapGuidePainter old) => old.y != y || old.delta != delta || old.x != x || old.color != color;
}

/// The height a text box has when it is laid out without being shown: its text measured at its width (less the padding and the border),
/// never under the height it was pulled to. A frame of a chain of boxes has the height it was made with.
double measuredBoxHeight(BuildContext context, TextBoxWidgetModel box) {
  if (box.inChain) return box.size.height;
  final border = box.style.borderWidth;
  final inner = box.size.width - 2 * (boxPadding + border);
  if (inner <= 0 || box.text.isEmpty) return box.size.height;
  final text = measureChainText(context, box.text, box.attributes, box.fontSize, box.style.textColor, inner);
  return math.max(box.size.height, text + 2 * (boxPadding + border));
}
