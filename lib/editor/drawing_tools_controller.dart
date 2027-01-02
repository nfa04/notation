import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../editor/text_chain.dart';
import 'package:notation_content/models/canvas_models.dart';
import '../models/canvas_view.dart';
import '../models/color_sample.dart';
import 'package:notation_content/models/connector.dart';
import '../models/gradient.dart';
import '../models/guides.dart';
import 'package:notation_content/models/image_item.dart';
import '../models/region_fill.dart';
import '../models/shapes.dart';
import '../models/symmetry.dart';
import '../painters/onion_skin.dart';

/// Setting key controlling whether note exports include active study tape.
const exportStudyTapeSetting = 'export_study_tape';

/// Captured screenshot of the drawing surface for eyedropper sampling.
typedef EyedropperShot = ({
  ByteData bytes,
  int width,
  int height,
  double ratio,
  RenderRepaintBoundary box,
});

/// Current loupe overlay position and sampled colour.
typedef EyedropperLoupeState = ({Offset at, Color? color});

/// Current insert-space guide overlay state.
typedef GapGuideState = ({int page, double y, double delta, double x});

/// A planned fill-bucket insertion and any prior bucket fills it replaces.
typedef FillBucketPlan = ({
  DrawingStroke made,
  List<({int index, DrawingStroke stroke})> replaced,
});

/// State captured when an insert-space drag begins: every movable element on
/// the page whose top is below the drag line, with original positions so live
/// dragging never accumulates drift.
class GapDrag {
  final int page;
  final double y;
  final double startY;
  final List<({DrawingStroke stroke, List<Offset> points, StrokeLink? link})> strokes;
  final List<({TextBoxWidgetModel box, Offset at})> boxes;
  final List<({ImageItem image, Offset at})> images;

  /// Vertical drag bounds (up: never above the line; down: not off the page,
  /// or up to [canvasExtent] on an infinite canvas).
  final double minDelta;
  final double maxDelta;
  double delta = 0;

  GapDrag(
    this.page,
    this.y,
    this.startY,
    this.strokes,
    this.boxes,
    this.images,
    this.minDelta,
    this.maxDelta,
  );
}

/// Owns transient state for the drawing tools (eyedropper, fill bucket,
/// insert-space, study tape, shape tool, and live symmetry/guide snapping).
class DrawingToolsController extends ChangeNotifier {
  // Eyedropper
  bool _picking = false;
  int pickPointer = -1;
  Offset pickAt = Offset.zero;
  EyedropperShot? pickShot;
  Future<void>? pickShooting;
  final ValueNotifier<EyedropperLoupeState?> pickLoupe = ValueNotifier(null);

  // Fill bucket
  bool _bucket = false;
  FillGap _fillGap = FillGap.medium;

  // Insert-space
  bool _gapTool = false;
  GapDrag? gapDrag;
  final ValueNotifier<GapGuideState?> gapGuide = ValueNotifier(null);

  // Study tape
  bool _tapeTool = false;
  bool _exportTape = false;

  // Shape tool
  ShapeTool _shape = ShapeTool.freehand;
  StrokeDash _shapeDash = StrokeDash.solid;
  Color? _shapeFill;
  FillGradient? _shapeGradient;
  Offset shapeStart = Offset.zero;

  // Live symmetry copies & guide snapper for the active stroke
  List<DrawingStroke> symmetryCopies = [];
  List<Offset Function(Offset)> symmetryMaps = const [];
  GuideSnapper? snapper;

  bool get picking => _picking;
  bool get bucket => _bucket;
  FillGap get fillGap => _fillGap;
  bool get gapTool => _gapTool;
  bool get tapeTool => _tapeTool;
  bool get exportTape => _exportTape;
  ShapeTool get shape => _shape;
  StrokeDash get shapeDash => _shapeDash;
  Color? get shapeFill => _shapeFill;
  FillGradient? get shapeGradient => _shapeGradient;

  set picking(bool value) {
    if (_picking == value) return;
    _picking = value;
    notifyListeners();
  }

  set bucket(bool value) {
    if (_bucket == value) return;
    _bucket = value;
    notifyListeners();
  }

  set fillGap(FillGap value) {
    if (_fillGap == value) return;
    _fillGap = value;
    notifyListeners();
  }

  set gapTool(bool value) {
    if (_gapTool == value) return;
    _gapTool = value;
    notifyListeners();
  }

  set tapeTool(bool value) {
    if (_tapeTool == value) return;
    _tapeTool = value;
    notifyListeners();
  }

  set exportTape(bool value) {
    if (_exportTape == value) return;
    _exportTape = value;
    notifyListeners();
  }

  set shape(ShapeTool value) {
    if (_shape == value) return;
    _shape = value;
    notifyListeners();
  }

  set shapeDash(StrokeDash value) {
    if (_shapeDash == value) return;
    _shapeDash = value;
    notifyListeners();
  }

  set shapeFill(Color? value) {
    if (_shapeFill == value) return;
    _shapeFill = value;
    notifyListeners();
  }

  set shapeGradient(FillGradient? value) {
    if (_shapeGradient == value) return;
    _shapeGradient = value;
    notifyListeners();
  }

  /// Toggles the eyedropper, clearing mutually exclusive drawing tools when on.
  bool toggleEyedropper() {
    _picking = !_picking;
    if (_picking) {
      _bucket = false;
      _gapTool = false;
      _tapeTool = false;
    }
    notifyListeners();
    return _picking;
  }

  /// Clears transient eyedropper pointer/screenshot/loupe state.
  void resetPick() {
    pickPointer = -1;
    pickShot = null;
    pickShooting = null;
    pickLoupe.value = null;
  }

  /// Toggles the fill bucket, clearing mutually exclusive drawing tools when on.
  bool toggleBucket() {
    _bucket = !_bucket;
    if (_bucket) {
      _gapTool = false;
      _tapeTool = false;
      _picking = false;
    }
    notifyListeners();
    return _bucket;
  }

  /// Toggles the insert-space tool, clearing mutually exclusive tools when on.
  bool toggleGapTool() {
    _gapTool = !_gapTool;
    if (_gapTool) {
      _tapeTool = false;
      _picking = false;
      _bucket = false;
    }
    notifyListeners();
    return _gapTool;
  }

  /// Clears the active insert-space drag and guide line.
  void clearGapDrag() {
    gapDrag = null;
    gapGuide.value = null;
  }

  /// Toggles the study tape tool. Switches shape to rectangle when turned on
  /// and back to freehand when turned off.
  bool toggleTapeTool() {
    _tapeTool = !_tapeTool;
    if (_tapeTool) {
      _gapTool = false;
      _bucket = false;
      _picking = false;
      _shape = ShapeTool.rectangle;
    } else {
      _shape = ShapeTool.freehand;
    }
    notifyListeners();
    return _tapeTool;
  }

  /// Begins live symmetry copies for [stroke] around [centre].
  void startSymmetry(
    DrawingStroke stroke,
    Offset centre,
    Symmetry symmetry, {
    required bool enabled,
  }) {
    symmetryMaps = enabled ? symmetry.transforms(centre) : const [];
    symmetryCopies = createSymmetryCopies(stroke, symmetryMaps);
  }

  /// Appends [stroke]'s newest point to every live symmetry copy.
  void extendSymmetry(DrawingStroke stroke) {
    extendSymmetryCopies(stroke, symmetryCopies, symmetryMaps);
  }

  /// Rebuilds live symmetry copies (or [copies]) from all points of [stroke].
  void remakeSymmetry(DrawingStroke stroke, [List<DrawingStroke>? copies]) {
    remakeSymmetryCopies(stroke, copies ?? symmetryCopies, symmetryMaps);
  }

  /// Clears live symmetry copies and transforms after a stroke ends.
  void clearSymmetry() {
    symmetryCopies = [];
    symmetryMaps = const [];
  }

  /// Starts a [GuideSnapper] for a freehand stroke if guides are active.
  GuideSnapper? startSnapper({
    required bool guidesOn,
    required bool snapToGuides,
    required int page,
    required Offset start,
    required Size pageSize,
    required DrawingAid? aid,
    required List<Offset> vanishingPoints,
    bool hasActiveDrawTool = false,
  }) {
    snapper = buildGuideSnapper(
      guidesOn: guidesOn,
      snapToGuides: snapToGuides,
      shape: _shape,
      hasActiveDrawTool: hasActiveDrawTool,
      page: page,
      start: start,
      pageSize: pageSize,
      aid: aid,
      vanishingPoints: vanishingPoints,
    );
    return snapper;
  }

  /// Applies the active [snapper] to [pen], restarting [stroke] and its
  /// symmetry copies when a guide direction first locks in.
  Offset guided(DrawingStroke stroke, Offset pen) => applyGuideSnapper(
        snapper,
        stroke,
        pen,
        onRestart: () => remakeSymmetry(stroke),
      );

  /// Clears the active guide snapper after a stroke ends.
  void clearSnapper() {
    snapper = null;
  }

  @override
  void dispose() {
    pickLoupe.dispose();
    gapGuide.dispose();
    super.dispose();
  }
}

// ---------------------------------------------------------------------------
// Symmetry helpers & painter
// ---------------------------------------------------------------------------

/// Creates one initial symmetry copy stroke per transform in [maps].
List<DrawingStroke> createSymmetryCopies(
  DrawingStroke stroke,
  List<Offset Function(Offset)> maps,
) =>
    [
      for (final map in maps)
        DrawingStroke(
          color: stroke.color,
          width: stroke.width,
          points: [map(stroke.points.first)],
          author: stroke.author,
          dash: stroke.dash,
          fill: stroke.fill,
          gradient: stroke.gradient,
          pressures: stroke.pressures == null ? null : List.of(stroke.pressures!),
          brush: stroke.brush,
          layer: stroke.layer,
        ),
    ];

/// Appends the newest point and pressure sample of [stroke] to [copies].
void extendSymmetryCopies(
  DrawingStroke stroke,
  List<DrawingStroke> copies,
  List<Offset Function(Offset)> maps,
) {
  for (var i = 0; i < copies.length; i++) {
    final copy = copies[i];
    copy.points.add(maps[i](stroke.points.last));
    final pr = stroke.pressures;
    if (pr != null && pr.isNotEmpty) (copy.pressures ??= []).add(pr.last);
  }
}

/// Rebuilds all points and pressures of [copies] from [stroke].
void remakeSymmetryCopies(
  DrawingStroke stroke,
  List<DrawingStroke> copies,
  List<Offset Function(Offset)> maps,
) {
  for (var i = 0; i < copies.length; i++) {
    final copy = copies[i];
    copy.points
      ..clear()
      ..addAll([for (final p in stroke.points) maps[i](p)]);
    copy.pressures = stroke.pressures == null ? null : List.of(stroke.pressures!);
  }
}

/// A ring with a cross in it: the draggable centre handle for symmetry.
class SymmetryHandlePainter extends CustomPainter {
  final Color color;
  const SymmetryHandlePainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    canvas.drawCircle(c, 14, Paint()..color = color.withValues(alpha: 0.12));
    final line = Paint()
      ..color = color.withValues(alpha: 0.8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawCircle(c, 14, line);
    canvas.drawLine(c - const Offset(8, 0), c + const Offset(8, 0), line);
    canvas.drawLine(c - const Offset(0, 8), c + const Offset(0, 8), line);
  }

  @override
  bool shouldRepaint(covariant SymmetryHandlePainter old) => old.color != color;
}

// ---------------------------------------------------------------------------
// Guides helpers
// ---------------------------------------------------------------------------

/// Default length of a newly placed drawing aid.
double defaultAidLength(AidKind kind) => switch (kind) {
      AidKind.ruler => 420,
      AidKind.protractor || AidKind.circles => 180,
      _ => 300,
    };

/// Creates a [DrawingAid] placed near the top-left of the visible viewport.
DrawingAid createDrawingAid(AidKind kind, int page, double paperWidth, double scrolledY) =>
    DrawingAid(kind, page, Offset(paperWidth * 0.2, scrolledY + 260), length: defaultAidLength(kind));

/// Builds a [GuideSnapper] for a stroke starting at [start] on [page], or null
/// when snapping is disabled or no guide edges/arcs/directions apply.
GuideSnapper? buildGuideSnapper({
  required bool guidesOn,
  required bool snapToGuides,
  required ShapeTool shape,
  required bool hasActiveDrawTool,
  required int page,
  required Offset start,
  required Size pageSize,
  required DrawingAid? aid,
  required List<Offset> vanishingPoints,
}) {
  if (!guidesOn || !snapToGuides || shape != ShapeTool.freehand || hasActiveDrawTool) return null;
  final snapper = GuideSnapper(
    start,
    edges: aid != null && aid.page == page ? aid.edges : const [],
    arcs: aid != null && aid.page == page ? aid.arcs : const [],
    directions: vanishingPoints.isEmpty ? const [] : perspectiveDirections(start, vanishingPoints),
  );
  return snapper.active ? snapper : null;
}

/// Applies [snapper] to [pen], restarting [stroke] from [snapper.start] when a
/// guide direction first engages.
Offset applyGuideSnapper(
  GuideSnapper? snapper,
  DrawingStroke stroke,
  Offset pen, {
  void Function()? onRestart,
}) {
  if (snapper == null) return pen;
  final r = snapper.apply(pen);
  if (r.restart) {
    stroke.points
      ..clear()
      ..add(snapper.start);
    final pr = stroke.pressures;
    if (pr != null && pr.isNotEmpty) stroke.pressures = [pr.first];
    onRestart?.call();
  }
  return r.point;
}

// ---------------------------------------------------------------------------
// Onion skin helpers
// ---------------------------------------------------------------------------

/// Default onion-skin tint for earlier frames (red).
const Color onionBackColor = Color(0xFFE53935);

/// Default onion-skin tint for the next frame (green).
const Color onionNextColor = Color(0xFF43A047);

/// Opacities for 1, 2, and 3 frames back.
const List<double> onionBackOpacities = [0.30, 0.18, 0.10];

/// Opacity for the next frame.
const double onionNextOpacity = 0.25;

/// Builds the [OnionGhost] list shown over [pageIndex].
List<OnionGhost> onionGhostsForPage(
  int pageIndex,
  Map<int, List<DrawingStroke>> strokesPerPage, {
  required int back,
  required bool next,
}) {
  final clampedBack = back.clamp(0, onionBackOpacities.length);
  return [
    for (var k = clampedBack; k >= 1; k--)
      if (pageIndex - k >= 0 && (strokesPerPage[pageIndex - k] ?? const <DrawingStroke>[]).isNotEmpty)
        OnionGhost(strokesPerPage[pageIndex - k]!, onionBackColor, onionBackOpacities[k - 1]),
    if (next && (strokesPerPage[pageIndex + 1] ?? const <DrawingStroke>[]).isNotEmpty)
      OnionGhost(strokesPerPage[pageIndex + 1]!, onionNextColor, onionNextOpacity),
  ];
}

// ---------------------------------------------------------------------------
// Eyedropper helpers & painter
// ---------------------------------------------------------------------------

/// Captures [boundary] as straight RGBA bytes at [devicePixelRatio].
Future<EyedropperShot?> captureEyedropperShot(
  RenderRepaintBoundary boundary, {
  required double devicePixelRatio,
  bool Function()? isStillMounted,
}) async {
  if (!boundary.hasSize) return null;
  if (kDebugMode && boundary.debugNeedsPaint) await WidgetsBinding.instance.endOfFrame;
  if ((isStillMounted != null && !isStillMounted()) || !boundary.attached) return null;
  final ratio = devicePixelRatio <= 0 ? 1.0 : devicePixelRatio;
  final image = await boundary.toImage(pixelRatio: ratio);
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    if (bytes == null) return null;
    return (bytes: bytes, width: image.width, height: image.height, ratio: ratio, box: boundary);
  } finally {
    image.dispose();
  }
}

/// Reads the colour under [global] from a captured [EyedropperShot].
Color? sampleEyedropperShot(
  EyedropperShot? shot,
  Offset global, {
  required Color ground,
}) {
  if (shot == null || !shot.box.attached) return null;
  final local = shot.box.globalToLocal(global) * shot.ratio;
  return colorAtPixel(shot.bytes, shot.width, shot.height, local.dx.floor(), local.dy.floor(), ground: ground);
}

/// A ring showing the colour under the pointer (outer ring and top inner half)
/// contrasted with the current pen colour (bottom inner half).
class LoupePainter extends CustomPainter {
  final Color? picked;
  final Color? current;
  final Color? edge;

  const LoupePainter(this.picked, this.current, this.edge);

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    canvas.drawCircle(c, r, Paint()..color = const Color(0x40000000));
    canvas.drawCircle(c, r - 1, Paint()..color = picked ?? const Color(0xFFBDBDBD));
    final inner = Rect.fromCircle(center: c, radius: r - 14);
    canvas.drawArc(inner, math.pi, math.pi, true, Paint()..color = picked ?? const Color(0xFFBDBDBD));
    canvas.drawArc(inner, 0, math.pi, true, Paint()..color = current ?? const Color(0xFF000000));
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = edge ?? const Color(0xFF757575);
    canvas.drawCircle(c, r - 14, line);
    canvas.drawCircle(c, r - 1, line);
  }

  @override
  bool shouldRepaint(LoupePainter old) => old.picked != picked || old.current != current || old.edge != edge;
}

// ---------------------------------------------------------------------------
// Fill bucket helpers
// ---------------------------------------------------------------------------

/// User-facing English message key (for `tr(...)`) explaining why a fill failed.
String fillBucketProblemMessage(RegionProblem problem) => switch (problem) {
      RegionProblem.noLines => 'There are no lines to close an area yet: draw the outline first.',
      RegionProblem.open => 'That area is not closed. Close the lines, or turn gap closing up (the button beside the bucket).',
      RegionProblem.onLine => 'That is on a line: touch the area beside it.',
    };

/// Bounding rectangle of [points].
Rect fillBoundsOfPoints(List<Offset> points) {
  var l = double.infinity;
  var t = double.infinity;
  var r = double.negativeInfinity;
  var b = double.negativeInfinity;
  for (final p in points) {
    l = math.min(l, p.dx);
    r = math.max(r, p.dx);
    t = math.min(t, p.dy);
    b = math.max(b, p.dy);
  }
  return Rect.fromLTRB(l, t, r, b);
}

/// Computes the region fill at [at] using visible strokes in [pageStrokes].
({FillBucketPlan? plan, RegionProblem? problem}) planFillBucket({
  required List<DrawingStroke> pageStrokes,
  required Offset at,
  required Size paper,
  required bool infinite,
  required FillGap fillGap,
  required Color fillColor,
  required String layer,
  required bool Function(DrawingStroke) strokeVisible,
  String? author,
}) {
  final walls = [
    for (final s in pageStrokes)
      if (strokeVisible(s)) s,
  ];
  final found = regionAround(at, walls, page: infinite ? null : Offset.zero & paper, gap: fillGap.units);
  final outline = found.outline;
  if (outline == null) return (plan: null, problem: found.problem);

  final made = DrawingStroke(
    color: const Color(0x00000000),
    width: 1,
    points: outline,
    author: author,
    fill: fillColor,
    layer: layer,
  );
  final box = fillBoundsOfPoints(outline).inflate(3);
  final replaced = [
    for (final (i, s) in pageStrokes.indexed)
      if (isBucketFill(s) &&
          s.layer == layer &&
          pointInPolygon(at, s.points) &&
          box.contains(fillBoundsOfPoints(s.points).topLeft) &&
          box.contains(fillBoundsOfPoints(s.points).bottomRight))
        (index: i, stroke: s),
  ];
  return (plan: (made: made, replaced: replaced), problem: null);
}

/// Applies [plan] to [pageStrokes], placing bucket fills underneath ink lines.
void applyFillBucket(List<DrawingStroke> pageStrokes, FillBucketPlan plan) {
  for (final r in plan.replaced) {
    pageStrokes.remove(r.stroke);
  }
  final firstLine = pageStrokes.indexWhere((s) => !isBucketFill(s));
  pageStrokes.insert(firstLine < 0 ? pageStrokes.length : firstLine, plan.made);
}

/// Reverts [plan] on [pageStrokes], restoring any replaced fills.
void undoFillBucket(List<DrawingStroke> pageStrokes, FillBucketPlan plan) {
  pageStrokes.remove(plan.made);
  for (final r in plan.replaced) {
    pageStrokes.insert(r.index.clamp(0, pageStrokes.length), r.stroke);
  }
}

// ---------------------------------------------------------------------------
// Insert-space helpers & painter
// ---------------------------------------------------------------------------

/// Captures every movable element on [pageIndex] whose top lies at or below
/// [at.dy]. Comment boxes stay anchored to PDF highlights and are excluded.
GapDrag buildGapDrag({
  required int pageIndex,
  required Offset at,
  required double pageHeight,
  required bool infinite,
  required Iterable<TextBoxWidgetModel> pageBoxes,
  required Iterable<ImageItem> pageImages,
  required Iterable<DrawingStroke> pageStrokes,
  required Set<String> commentBoxIds,
  required bool Function(TextBoxWidgetModel) boxEditable,
  required bool Function(ImageItem) imageEditable,
  required bool Function(DrawingStroke) strokeEditable,
  required double Function(TextBoxWidgetModel) boxHeight,
}) {
  final y = at.dy;
  final boxes = [
    for (final b in pageBoxes)
      if (!commentBoxIds.contains(b.id) && boxEditable(b) && b.position.dy >= y) b,
  ];
  final images = [
    for (final m in pageImages)
      if (imageEditable(m) && m.position.dy >= y) m,
  ];
  double topOf(DrawingStroke s) => s.points.map((p) => p.dy).reduce(math.min);
  final plain = [
    for (final s in pageStrokes)
      if (s.points.isNotEmpty && (s.link == null || !s.link!.isLinked) && strokeEditable(s) && topOf(s) >= y) s,
  ];
  final ids = {for (final b in boxes) b.id, for (final m in images) m.id, for (final s in plain) s.id};
  final linked = [
    for (final s in pageStrokes)
      if (s.points.isNotEmpty && s.link != null && s.link!.isLinked && strokeEditable(s) && s.link!.items.every(ids.contains)) s,
  ];
  final moving = [...plain, ...linked];
  var minTop = double.infinity;
  var maxBottom = double.negativeInfinity;
  void take(double t, double b) {
    minTop = math.min(minTop, t);
    maxBottom = math.max(maxBottom, b);
  }

  for (final s in moving) {
    take(topOf(s), s.points.map((p) => p.dy).reduce(math.max));
  }
  for (final b in boxes) {
    take(b.position.dy, b.position.dy + boxHeight(b));
  }
  for (final m in images) {
    take(m.position.dy, m.position.dy + m.size.height);
  }
  final empty = moving.isEmpty && boxes.isEmpty && images.isEmpty;
  return GapDrag(
    pageIndex,
    y,
    y,
    [for (final s in moving) (stroke: s, points: List<Offset>.of(s.points), link: s.link)],
    [for (final b in boxes) (box: b, at: b.position)],
    [for (final m in images) (image: m, at: m.position)],
    empty ? 0 : -(minTop - y),
    empty ? 0 : math.max(0.0, (infinite ? canvasExtent : pageHeight) - maxBottom),
  );
}

/// Shifts a connector endpoint by [by].
LinkEnd shiftGapEnd(LinkEnd end, Offset by) => end.isFree ? LinkEnd.free(end.point + by) : end.copyWith(point: end.point + by);

/// Moves every item in [drag] to [delta] pixels below its starting position.
void placeGapDrag(GapDrag drag, double delta) {
  drag.delta = delta;
  final by = Offset(0, delta);
  for (final s in drag.strokes) {
    final points = s.stroke.points;
    for (var i = 0; i < points.length && i < s.points.length; i++) {
      points[i] = s.points[i] + by;
    }
    final link = s.link;
    if (link != null) s.stroke.link = link.copyWith(from: shiftGapEnd(link.from, by), to: shiftGapEnd(link.to, by));
  }
  for (final b in drag.boxes) {
    b.box.position = b.at + by;
  }
  for (final m in drag.images) {
    m.image.position = m.at + by;
  }
}

/// Measures a text box's laid-out height when it is off-screen and has no
/// live render box to query.
double measuredBoxHeight(BuildContext context, TextBoxWidgetModel box) {
  if (box.inChain) return box.size.height;
  final border = box.style.borderWidth;
  final inner = box.size.width - 2 * (boxPadding + border);
  if (inner <= 0 || box.text.isEmpty) return box.size.height;
  final text = measureChainText(context, box.text, box.attributes, box.fontSize, box.style.textColor, inner);
  return math.max(box.size.height, text + 2 * (boxPadding + border));
}

/// Draws the horizontal line and arrow for the insert-space drag gesture.
class GapGuidePainter extends CustomPainter {
  final double y;
  final double delta;
  final double x;
  final Color color;

  const GapGuidePainter(this.y, this.delta, this.x, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = color
      ..strokeWidth = 1.5;
    if (delta != 0) {
      canvas.drawRect(
        Rect.fromLTRB(0, math.min(y, y + delta), size.width, math.max(y, y + delta)),
        Paint()..color = color.withValues(alpha: 0.12),
      );
    }
    canvas.drawLine(Offset(0, y), Offset(size.width, y), line);
    if (delta == 0) return;
    final end = y + delta;
    canvas.drawLine(
      Offset(0, end),
      Offset(size.width, end),
      Paint()
        ..color = color.withValues(alpha: 0.5)
        ..strokeWidth = 1.5,
    );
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
  bool shouldRepaint(GapGuidePainter old) => old.y != y || old.delta != delta || old.x != x || old.color != color;
}

// ---------------------------------------------------------------------------
// Study tape helpers
// ---------------------------------------------------------------------------

/// All study tape strokes in [strokes], preserving z-order.
List<DrawingStroke> tapesOf(Iterable<DrawingStroke> strokes) => [
      for (final s in strokes)
        if (s.isTape) s,
    ];

/// Whether a dragged rectangle is large enough to become a study tape strip.
bool isValidTapeArea(Rect area) => area.width >= 12 && area.height >= 8;

/// Finds the topmost visible study tape at [at], or null.
DrawingStroke? hitTestStudyTape(
  Iterable<DrawingStroke> strokes,
  Offset at, {
  required bool Function(DrawingStroke) strokeVisible,
}) =>
    studyTapeAt([for (final s in strokes) if (strokeVisible(s)) s], at);

/// Computes the padded/clipped tape area for [selectionBounds], or null if too small.
Rect? studyTapeRectForSelection(
  Rect? selectionBounds,
  Size pageSize, {
  required bool infinite,
}) {
  if (selectionBounds == null) return null;
  var area = selectionBounds.inflate(6);
  if (!infinite) area = area.intersect(Offset.zero & pageSize);
  if (area.width < 4 || area.height < 4) return null;
  return area;
}

/// Creates a study tape covering [selectionBounds], or null if too small.
DrawingStroke? createTapeForSelection(
  Rect? selectionBounds,
  Size pageSize, {
  required bool infinite,
  required String layer,
  String? author,
}) {
  final area = studyTapeRectForSelection(selectionBounds, pageSize, infinite: infinite);
  if (area == null) return null;
  return newStudyTape(area, author: author, layer: layer);
}

/// Computes the padded/clipped bounding area covering all [tapes] for card
/// creation, or null when empty or too small.
Rect? studyTapeCardsArea(
  List<DrawingStroke> tapes,
  Size pageSize, {
  required bool infinite,
}) {
  if (tapes.isEmpty) return null;
  var area = tapes.map((t) => t.tapeArea).reduce((a, b) => a.expandToInclude(b)).inflate(24);
  if (!infinite) area = area.intersect(Offset.zero & pageSize);
  if (area.width < 4 || area.height < 4) return null;
  return area;
}

/// Flips a study tape between covered and peeled (wrapper around [toggleStudyTape]).
void flipStudyTape(DrawingStroke tape) => toggleStudyTape(tape);

/// Sets [peeled] on all study tapes in [strokes] and returns the ones changed.
List<DrawingStroke> applyAllStudyTapes(Iterable<DrawingStroke> strokes, {required bool peeled}) =>
    setStudyTapes(strokes, peeled: peeled);
