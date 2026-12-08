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
/// lowest thing reaches the bottom of the page, so nothing is pushed off the page and lost; the infinite canvas has no such stop.
extension _EditorInsertSpace on _FixedPageNoteEditorState {
  /// Whether the tool takes the touches of the pen now.
  bool get _gapOn => _gapTool && _mode == CanvasInteractionMode.draw && !_erasing && !_lassoing && _on(Feature.insertSpace);

  /// Switches the tool on or off (from the button or the key); the draw mode is gone to if needed.
  void _toggleGapTool() {
    if (_mode != CanvasInteractionMode.draw) _selectMode(CanvasInteractionMode.draw);
    setState(() {
      _gapTool = !_gapTool;
      if (_gapTool) {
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
    final boxes = [for (final b in _textBoxesPerPage[pageIndex] ?? const <TextBoxWidgetModel>[]) if (!_inGutter(b) && _boxEditable(b) && b.position.dy >= y) b];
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
      final r = _boxRect(b);
      take(r.top, r.bottom);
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
      empty || _infinite ? double.infinity : math.max(0.0, pageHeight - maxBottom),
    );
    _gapGuide.value = (page: pageIndex, y: y, delta: 0);
  }

  /// The pen is at [at]: everything taken hold of is put the drag's distance below where it was.
  void _gapMove(Offset at) {
    final drag = _gapDrag;
    if (drag == null) return;
    final delta = (at.dy - drag.startY).clamp(drag.minDelta, drag.maxDelta).toDouble();
    if (delta == drag.delta) return;
    _gapPlace(drag, delta);
    _gapGuide.value = (page: drag.page, y: drag.y, delta: delta);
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
  Widget _gapGuideLayer(int pageIndex, double pageHeight) => ValueListenableBuilder<({int page, double y, double delta})?>(
        valueListenable: _gapGuide,
        builder: (context, g, _) => g == null || g.page != pageIndex
            ? const SizedBox.shrink()
            : IgnorePointer(
                child: CustomPaint(
                  key: const ValueKey('gap-guide'),
                  painter: _GapGuidePainter(g.y, g.delta, Theme.of(context).colorScheme.primary),
                  size: Size(_paperWidth, pageHeight),
                ),
              ),
      );
}

class _GapGuidePainter extends CustomPainter {
  final double y, delta;
  final Color color;
  _GapGuidePainter(this.y, this.delta, this.color);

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
    // an arrow from the line to the new edge, in the middle of the page
    final x = size.width / 2;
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
  bool shouldRepaint(_GapGuidePainter old) => old.y != y || old.delta != delta || old.color != color;
}
