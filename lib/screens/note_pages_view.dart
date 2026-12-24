part of 'history_panel.dart';

/// The pages of a note read from a file (a version), as they look in the editor but without anything to touch,
/// with the changes of [diff] marked on them. [newer]: the note shown is the newer side of the comparison (things
/// that were removed are shown as outlines of where they were); else the older side (things that were added since
/// are outlines).
class NotePagesView extends StatefulWidget {
  final ParsedNoteFile file;
  final VersionDiff? diff;
  final bool newer;

  /// Colour what each person added in their own colour.
  final bool byAuthor;

  /// Colour each thing by the version it is from.
  final NoteBlame? blame;

  /// Told where a page was tapped, in the page's own measure.
  final void Function(int page, Offset at)? onTapPage;

  /// Scrolls the pages; given to move two of these together.
  final ScrollController? controller;

  const NotePagesView({super.key, required this.file, this.diff, this.newer = false, this.byAuthor = false, this.blame, this.onTapPage, this.controller});

  @override
  State<NotePagesView> createState() => _NotePagesViewState();
}

class _NotePagesViewState extends State<NotePagesView> implements NotePageMarks {
  NoteData get _note => widget.file.note;

  late final List<String> _authorNames = [for (final p in NoteAuthors.of(widget.file.note).people) p.name];

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: NotePagesBuilder(
        file: widget.file,
        marks: this,
        builder: (context, shown) => ListView.builder(
          controller: widget.controller,
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
          itemCount: shown.count,
          itemBuilder: (context, i) => notePageSlot(widget.onTapPage == null
              ? shown.page(i)
              : GestureDetector(behavior: HitTestBehavior.opaque, onTapUp: (d) => widget.onTapPage!(i, d.localPosition), child: shown.page(i))),
        ),
      ),
    );
  }

  @override
  Iterable<int> get pages => [for (final e in widget.diff?.elements ?? const <ElementChange>[]) e.page];

  /// The text boxes, pictures and highlights of page [index] with their authors, to frame in their colours.
  List<({Rect rect, Color color})> _framesOn(int index) {
    Color colorOf(ElementKind kind, String id, String? author) {
      final blame = widget.blame;
      if (blame == null) return NoteAuthors.colorOf(author, _authorNames);
      return _VersionViewState.blameColor(blame.origin['${kind.name}:$id'] ?? blame.versions.length, blame.versions.length);
    }

    return [
      for (final b in _note.textBoxes[index] ?? const <TextBoxWidgetModel>[])
        (rect: b.position & Size(b.size.width, b.size.height < 40 ? 40 : b.size.height), color: colorOf(ElementKind.box, b.id, b.author)),
      for (final m in _note.images[index] ?? const <ImageItem>[]) (rect: m.position & m.size, color: colorOf(ElementKind.image, m.id, m.author)),
      for (final h in _note.highlights[index] ?? const <PdfHighlight>[]) (rect: h.rect, color: colorOf(ElementKind.mark, h.id, h.author)),
    ];
  }

  /// With a comparison, what did not change is faded.
  @override
  Widget faded(int index, String key, Widget child) {
    final diff = widget.diff;
    return diff == null || diff.onPage(index).any((c) => '${c.kind.name}:${c.id}' == key) ? child : Opacity(opacity: 0.35, child: child);
  }

  /// Text stands for the writing unless its lines are what is looked at: coloured by who wrote them, or changed.
  @override
  bool showsText(int index, PlacedLook look) {
    if (widget.byAuthor || widget.blame != null) return false;
    final ids = look.look.ids.toSet();
    return !(widget.diff?.onPage(index).any((c) => c.kind == ElementKind.stroke && ids.contains(c.id)) ?? false);
  }

  /// Drawings that changed are drawn in colour (as they were, and as they are).
  @override
  Widget ink(int index, List<DrawingStroke> strokes) {
    final diff = widget.diff;
    final changes = diff?.onPage(index) ?? const <ElementChange>[];
    return CustomPaint(
      key: widget.blame != null
          ? ValueKey('blame-ink-$index')
          : widget.byAuthor
              ? ValueKey('author-ink-$index')
              : (diff == null ? null : ValueKey('diff-ink-$index')),
      painter: widget.blame != null
          ? _ColouredInkPainter(strokes, (s) => _VersionViewState.blameColor(widget.blame!.origin['stroke:${s.id}'] ?? widget.blame!.versions.length, widget.blame!.versions.length))
          : widget.byAuthor
              ? _ColouredInkPainter(strokes, (s) => NoteAuthors.colorOf(s.author, _authorNames))
              : diff == null
                  ? UnifiedInkPainter(strokes: strokes, layers: _note.layers)
                  : _DiffInkPainter(strokes, [for (final c in changes) if (c.kind == ElementKind.stroke) c]),
    );
  }

  /// The other things that changed are framed, and so is what each person or version added.
  @override
  List<Widget> over(int index) {
    final changes = widget.diff?.onPage(index) ?? const <ElementChange>[];
    return [
      if (widget.byAuthor || widget.blame != null)
        Positioned.fill(child: CustomPaint(key: ValueKey('${widget.blame != null ? 'blame' : 'author'}-marks-$index'), painter: _ColouredFramesPainter(_framesOn(index)))),
      if (changes.any((c) => c.kind != ElementKind.stroke))
        Positioned.fill(
          child: CustomPaint(
            key: ValueKey('diff-marks-$index'),
            painter: _ChangesPainter([for (final c in changes) if (c.kind != ElementKind.stroke) c], shownIsNewer: widget.newer),
          ),
        ),
    ];
  }
}

/// The drawings of a page, each in a colour of its own ([colorOf]: of who drew it, or of the version it is from).
class _ColouredInkPainter extends CustomPainter {
  final List<DrawingStroke> strokes;
  final Color Function(DrawingStroke stroke) colorOf;

  _ColouredInkPainter(this.strokes, this.colorOf);

  @override
  void paint(Canvas canvas, Size size) {
    for (final s in strokes) {
      if (s.points.length < 2) continue;
      final path = Path()..moveTo(s.points.first.dx, s.points.first.dy);
      for (var i = 1; i < s.points.length; i++) {
        path.lineTo(s.points[i].dx, s.points[i].dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = colorOf(s)
          ..strokeWidth = s.width < 2 ? 2 : s.width
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ColouredInkPainter old) => true;
}

/// A frame in its own colour round each text box, picture and highlight.
class _ColouredFramesPainter extends CustomPainter {
  final List<({Rect rect, Color color})> frames;

  _ColouredFramesPainter(this.frames);

  @override
  void paint(Canvas canvas, Size size) {
    for (final f in frames) {
      final rect = RRect.fromRectAndRadius(f.rect.inflate(3), const Radius.circular(4));
      canvas.drawRRect(rect, Paint()..color = f.color.withValues(alpha: 0.12));
      canvas.drawRRect(
        rect,
        Paint()
          ..color = f.color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ColouredFramesPainter old) => true;
}

/// The drawings of a page with a comparison: those that did not change faded, the ones that were added green, removed
/// red, and a changed one both ways: red as it was, green as it is.
class _DiffInkPainter extends CustomPainter {
  final List<DrawingStroke> strokes;
  final List<ElementChange> changes;

  _DiffInkPainter(this.strokes, this.changes);

  static const added = Color(0xFF2E9E44), removed = Color(0xFFE53935);

  @override
  void paint(Canvas canvas, Size size) {
    final involved = {for (final c in changes) c.id};
    for (final s in strokes) {
      if (!involved.contains(s.id)) _draw(canvas, s, s.color.withValues(alpha: 0.25));
    }
    for (final c in changes) {
      final older = c.older is DrawingStroke ? c.older as DrawingStroke : null;
      final newer = c.newer is DrawingStroke ? c.newer as DrawingStroke : null;
      switch (c.change) {
        case ChangeKind.added:
          if (newer != null) _draw(canvas, newer, added, glow: true);
        case ChangeKind.removed:
          if (older != null) _draw(canvas, older, removed, glow: true);
        case ChangeKind.changed:
          if (older != null) _draw(canvas, older, removed.withValues(alpha: 0.7), glow: true);
          if (newer != null) _draw(canvas, newer, added, glow: true);
      }
    }
  }

  static void _draw(Canvas canvas, DrawingStroke s, Color color, {bool glow = false}) {
    if (s.points.length < 2) return;
    final path = Path()..moveTo(s.points.first.dx, s.points.first.dy);
    for (var i = 1; i < s.points.length; i++) {
      path.lineTo(s.points[i].dx, s.points[i].dy);
    }
    Paint paint(Color c, double width) => Paint()
      ..color = c
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    // a soft band under it, so that a thin line in a changed colour is easy to see
    if (glow) canvas.drawPath(path, paint(color.withValues(alpha: 0.18), s.width + 10));
    canvas.drawPath(path, paint(color, s.width < 2 ? 2 : s.width));
  }

  @override
  bool shouldRepaint(covariant _DiffInkPainter old) => old.strokes != strokes || old.changes != changes;
}

/// Marks changes on a page: added green, removed red, changed orange. What is not on the page shown (removed, when the
/// newer side is shown; added, when the older side is) is drawn as a dashed outline of where it is.
class _ChangesPainter extends CustomPainter {
  final List<ElementChange> changes;
  final bool shownIsNewer;

  _ChangesPainter(this.changes, {required this.shownIsNewer});

  @override
  void paint(Canvas canvas, Size size) {
    for (final c in changes) {
      final color = switch (c.change) {
        ChangeKind.added => Colors.green,
        ChangeKind.removed => Colors.red,
        ChangeKind.changed => Colors.orange,
      };
      final absent = shownIsNewer ? c.change == ChangeKind.removed : c.change == ChangeKind.added;
      final rect = RRect.fromRectAndRadius(c.rect.inflate(4), const Radius.circular(4));
      if (!absent) canvas.drawRRect(rect, Paint()..color = color.withValues(alpha: 0.15));
      final outline = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5;
      if (absent) {
        _dashed(canvas, rect, outline);
      } else {
        canvas.drawRRect(rect, outline);
      }
    }
  }

  static void _dashed(Canvas canvas, RRect rect, Paint paint) {
    final path = Path()..addRRect(rect);
    for (final metric in path.computeMetrics()) {
      for (double d = 0; d < metric.length; d += 12) {
        canvas.drawPath(metric.extractPath(d, d + 7), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ChangesPainter old) => old.changes != changes || old.shownIsNewer != shownIsNewer;
}

/// The two sides of a comparison next to each other (above each other where it is narrow), scrolled as one.
class _SideBySide extends StatefulWidget {
  final ParsedNoteFile older, newer;
  final VersionDiff diff;

  const _SideBySide({super.key, required this.older, required this.newer, required this.diff});

  @override
  State<_SideBySide> createState() => _SideBySideState();
}

class _SideBySideState extends State<_SideBySide> {
  final _left = ScrollController(), _right = ScrollController();
  bool _moving = false;

  @override
  void initState() {
    super.initState();
    _left.addListener(() => _follow(_left, _right));
    _right.addListener(() => _follow(_right, _left));
  }

  void _follow(ScrollController from, ScrollController to) {
    if (_moving || !from.hasClients || !to.hasClients) return;
    final at = from.offset.clamp(to.position.minScrollExtent, to.position.maxScrollExtent);
    if (at == to.offset) return;
    _moving = true;
    to.jumpTo(at);
    _moving = false;
  }

  @override
  void dispose() {
    _left.dispose();
    _right.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final wide = box.maxWidth >= 600;
        Widget side(String name, ParsedNoteFile file, ScrollController controller, bool newer) => Expanded(
              child: Column(children: [
                Padding(padding: const EdgeInsets.all(4), child: Text.verbatim(name, style: Theme.of(context).textTheme.labelSmall)),
                Expanded(child: NotePagesView(key: ValueKey('side-$newer'), file: file, diff: widget.diff, newer: newer, controller: controller)),
              ]),
            );
        return Flex(direction: wide ? Axis.horizontal : Axis.vertical, children: [
          side(tr('Before'), widget.older, _left, false),
          wide ? const VerticalDivider(width: 1) : const Divider(height: 1),
          side(tr('After'), widget.newer, _right, true),
        ]);
      });
}
