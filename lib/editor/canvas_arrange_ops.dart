import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import '../data/note_repository.dart';
import '../models/arrange.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import '../models/neaten_ink.dart';
import '../models/shape_ops.dart';
import 'text_box_editing.dart';

/// How far a duplicated element is shifted from its original by default.
const double duplicateCopyShift = 24.0;

/// Snapshot of element geometry taken before or after an align/distribute step.
typedef ArrangeSnapshot = ({
  List<List<Offset>> points,
  List<Offset> boxes,
  List<Offset> images,
});

/// A planned align or distribute operation, ready to apply or wrap in an undo step.
typedef ArrangeMovePlan = ({
  List<ArrangeUnit> units,
  List<Offset> deltas,
  List<DrawingStroke> strokes,
  List<TextBoxWidgetModel> boxes,
  List<ImageItem> images,
  ArrangeSnapshot before,
  ArrangeSnapshot after,
});

/// Snapshot of element group ids taken before or after a group/ungroup step.
typedef GroupSnapshot = ({
  List<String> strokes,
  List<String> boxes,
  List<String> images,
});

/// The elements belonging to a page or selection group.
typedef ElementBundle = ({
  List<DrawingStroke> strokes,
  List<TextBoxWidgetModel> boxes,
  List<ImageItem> images,
});

/// A planned group/ungroup mutation with before and after snapshots.
typedef GroupChangePlan = ({
  List<DrawingStroke> strokes,
  List<TextBoxWidgetModel> boxes,
  List<ImageItem> images,
  GroupSnapshot before,
  GroupSnapshot after,
});

/// A planned boolean shape combination with original positions for undo.
typedef CombineShapesPlan = ({
  List<DrawingStroke> shapes,
  List<DrawingStroke> made,
  int insertAt,
  List<({int index, DrawingStroke stroke})> removed,
});

/// A planned handwriting neatening step with before/after point lists.
typedef NeatenPlan = ({
  List<DrawingStroke> strokes,
  List<List<Offset>> before,
  List<List<Offset>> after,
});

/// One thing that is lined up: a text box, a picture, overlapping drawings
/// (a shape with its lines is one unit), or everything sharing a group.
class ArrangeUnit {
  Rect bounds;
  final List<DrawingStroke> strokes;
  final List<TextBoxWidgetModel> boxes;
  final List<ImageItem> images;

  ArrangeUnit(
    this.bounds, {
    List<DrawingStroke>? strokes,
    List<TextBoxWidgetModel>? boxes,
    List<ImageItem>? images,
  })  : strokes = strokes ?? [],
        boxes = boxes ?? [],
        images = images ?? [];

  Set<String> get groups => {
        for (final s in strokes)
          if (s.group != noGroup) s.group,
        for (final b in boxes)
          if (b.group != noGroup) b.group,
        for (final m in images)
          if (m.group != noGroup) m.group,
      };
}

/// Bounding box of [points] (caller must ensure [points] is non-empty).
Rect boundsOfPoints(List<Offset> points) {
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

/// Bounding box of [stroke]'s points, or null if the stroke has no points.
Rect? strokeBoundsOf(DrawingStroke stroke) => stroke.points.isEmpty ? null : boundsOfPoints(stroke.points);

// ---------------------------------------------------------------------------
// Alignment snap targets
// ---------------------------------------------------------------------------

/// Boxes on a page that a dragged item can align against: text boxes (outside
/// the comment gutter), images, and shape-like strokes. Plain handwriting is
/// excluded so individual ink strokes do not pull dragged objects.
List<Rect> collectAlignTargets({
  required Iterable<TextBoxWidgetModel> boxes,
  required Iterable<ImageItem> images,
  required Iterable<DrawingStroke> strokes,
  required Set<Object> exclude,
  required Rect Function(TextBoxWidgetModel) boxRect,
  required bool Function(TextBoxWidgetModel) inGutter,
  required bool Function(DrawingStroke) strokeEditable,
  double minShapeLongestSide = 24,
}) {
  final out = <Rect>[];
  for (final b in boxes) {
    if (!exclude.contains(b) && !inGutter(b)) out.add(boxRect(b));
  }
  for (final m in images) {
    if (!exclude.contains(m)) out.add(m.position & m.size);
  }
  for (final s in strokes) {
    if (exclude.contains(s) || s.points.length < 2 || !strokeEditable(s)) continue;
    final shape = s.isClosed || s.fill != null || s.curve != null || s.points.length <= 8;
    if (!shape) continue;
    final r = boundsOfPoints(s.points);
    if (r.longestSide >= minShapeLongestSide) out.add(r);
  }
  return out;
}

// ---------------------------------------------------------------------------
// Align & distribute
// ---------------------------------------------------------------------------

/// Builds the list of [ArrangeUnit]s for the current selection. Connectors
/// (`link != null`) move with what they join and are excluded. Overlapping
/// strokes form a single unit, and members sharing any group id are merged.
List<ArrangeUnit> buildArrangeUnits({
  required Iterable<DrawingStroke> strokes,
  required Iterable<TextBoxWidgetModel> boxes,
  required Iterable<ImageItem> images,
  required Rect Function(TextBoxWidgetModel) boxRect,
}) {
  final activeStrokes = [
    for (final s in strokes)
      if (s.points.isNotEmpty && s.link == null) s,
  ];
  final rects = [for (final s in activeStrokes) boundsOfPoints(s.points)];
  final units = [
    for (final group in overlapGroups(rects))
      ArrangeUnit(
        group.map((i) => rects[i]).reduce((a, b) => a.expandToInclude(b)),
        strokes: [for (final i in group) activeStrokes[i]],
      ),
    for (final b in boxes) ArrangeUnit(boxRect(b), boxes: [b]),
    for (final m in images) ArrangeUnit(m.position & m.size, images: [m]),
  ];

  // Members of a group act as one unit regardless of distance.
  final merged = <ArrangeUnit>[];
  for (final u in units) {
    final same = merged.where((m) => m.groups.intersection(u.groups).isNotEmpty).toList();
    if (same.isEmpty) {
      merged.add(u);
      continue;
    }
    final into = same.first;
    for (final other in [...same.skip(1), u]) {
      into.bounds = into.bounds.expandToInclude(other.bounds);
      into.strokes.addAll(other.strokes);
      into.boxes.addAll(other.boxes);
      into.images.addAll(other.images);
      merged.remove(other);
    }
  }
  return merged;
}

/// Captures point and position snapshots for [strokes], [boxes], and [images].
ArrangeSnapshot captureArrangeSnapshot(
  List<DrawingStroke> strokes,
  List<TextBoxWidgetModel> boxes,
  List<ImageItem> images,
) =>
    (
      points: [for (final s in strokes) List<Offset>.of(s.points)],
      boxes: [for (final b in boxes) b.position],
      images: [for (final m in images) m.position],
    );

/// Restores [strokes], [boxes], and [images] to a captured [ArrangeSnapshot].
void restoreArrangeSnapshot(
  List<DrawingStroke> strokes,
  List<TextBoxWidgetModel> boxes,
  List<ImageItem> images,
  ArrangeSnapshot snapshot,
) {
  for (var i = 0; i < strokes.length; i++) {
    strokes[i].points
      ..clear()
      ..addAll(snapshot.points[i]);
  }
  for (var i = 0; i < boxes.length; i++) {
    boxes[i].position = snapshot.boxes[i];
  }
  for (var i = 0; i < images.length; i++) {
    images[i].position = snapshot.images[i];
  }
}

/// Applies [deltas] in place to each unit in [units].
void applyArrangeDeltas(List<ArrangeUnit> units, List<Offset> deltas) {
  for (var i = 0; i < units.length; i++) {
    final d = deltas[i];
    if (d == Offset.zero) continue;
    for (final s in units[i].strokes) {
      for (var k = 0; k < s.points.length; k++) {
        s.points[k] += d;
      }
    }
    for (final b in units[i].boxes) {
      b.position += d;
    }
    for (final m in units[i].images) {
      m.position += d;
    }
    units[i].bounds = units[i].bounds.shift(d);
  }
}

/// Computes an align (`to != null`) or distribute (`horizontal`) plan for
/// [units]. Returns null when nothing would move.
ArrangeMovePlan? planArrangeUnits(
  List<ArrangeUnit> units, {
  AlignTo? to,
  bool? horizontal,
}) {
  final rects = [for (final u in units) u.bounds];
  final deltas = to != null ? alignDeltas(rects, to) : distributeDeltas(rects, horizontal: horizontal ?? true);
  if (deltas.every((d) => d == Offset.zero)) return null;
  final strokes = [for (final u in units) ...u.strokes];
  final boxes = [for (final u in units) ...u.boxes];
  final images = [for (final u in units) ...u.images];
  final before = captureArrangeSnapshot(strokes, boxes, images);
  final after = (
    points: [
      for (final (i, u) in units.indexed)
        for (final s in u.strokes)
          [for (final p in s.points) p + deltas[i]],
    ],
    boxes: [
      for (final (i, u) in units.indexed)
        for (final b in u.boxes) b.position + deltas[i],
    ],
    images: [
      for (final (i, u) in units.indexed)
        for (final m in u.images) m.position + deltas[i],
    ],
  );
  return (
    units: units,
    deltas: deltas,
    strokes: strokes,
    boxes: boxes,
    images: images,
    before: before,
    after: after,
  );
}

// ---------------------------------------------------------------------------
// Groups
// ---------------------------------------------------------------------------

/// Non-empty group ids present among the provided elements.
Set<String> selectedGroupIds({
  Iterable<DrawingStroke> strokes = const [],
  Iterable<TextBoxWidgetModel> boxes = const [],
  Iterable<ImageItem> images = const [],
}) =>
    {
      for (final s in strokes)
        if (s.group != noGroup) s.group,
      for (final b in boxes)
        if (b.group != noGroup) b.group,
      for (final m in images)
        if (m.group != noGroup) m.group,
    };

/// Whether the selection can be grouped: at least two elements that are not
/// already all in the same single group.
bool mayGroupElements({
  required Iterable<DrawingStroke> strokes,
  required Iterable<TextBoxWidgetModel> boxes,
  required Iterable<ImageItem> images,
}) {
  final count = strokes.length + boxes.length + images.length;
  if (count < 2) return false;
  final groups = selectedGroupIds(strokes: strokes, boxes: boxes, images: images);
  final ungrouped = strokes.any((s) => s.group == noGroup) ||
      boxes.any((b) => b.group == noGroup) ||
      images.any((m) => m.group == noGroup);
  return ungrouped || groups.length > 1;
}

/// Whether any element in the selection belongs to a group.
bool mayUngroupElements({
  required Iterable<DrawingStroke> strokes,
  required Iterable<TextBoxWidgetModel> boxes,
  required Iterable<ImageItem> images,
}) =>
    selectedGroupIds(strokes: strokes, boxes: boxes, images: images).isNotEmpty;

/// Collects all editable elements on a page that belong to any group id in
/// [groups] and are not already present in the current selection lists.
ElementBundle missingGroupMembers({
  required Set<String> groups,
  required Iterable<DrawingStroke> pageStrokes,
  required Iterable<TextBoxWidgetModel> pageBoxes,
  required Iterable<ImageItem> pageImages,
  required Iterable<DrawingStroke> selectedStrokes,
  required Iterable<TextBoxWidgetModel> selectedBoxes,
  required Iterable<ImageItem> selectedImages,
  required bool Function(DrawingStroke) strokeEditable,
  required bool Function(TextBoxWidgetModel) boxEditable,
  required bool Function(ImageItem) imageEditable,
}) {
  if (groups.isEmpty) return (strokes: const [], boxes: const [], images: const []);
  final sSet = selectedStrokes.toSet();
  final bSet = selectedBoxes.toSet();
  final mSet = selectedImages.toSet();
  return (
    strokes: [
      for (final s in pageStrokes)
        if (groups.contains(s.group) && !sSet.contains(s) && strokeEditable(s)) s,
    ],
    boxes: [
      for (final b in pageBoxes)
        if (groups.contains(b.group) && !bSet.contains(b) && boxEditable(b)) b,
    ],
    images: [
      for (final m in pageImages)
        if (groups.contains(m.group) && !mSet.contains(m) && imageEditable(m)) m,
    ],
  );
}

/// Collects all editable members of group [groupId] on a page.
ElementBundle collectGroupMembers({
  required String groupId,
  required Iterable<DrawingStroke> pageStrokes,
  required Iterable<TextBoxWidgetModel> pageBoxes,
  required Iterable<ImageItem> pageImages,
  required bool Function(DrawingStroke) strokeEditable,
  required bool Function(TextBoxWidgetModel) boxEditable,
  required bool Function(ImageItem) imageEditable,
}) {
  if (groupId == noGroup) return (strokes: const [], boxes: const [], images: const []);
  return (
    strokes: [for (final s in pageStrokes) if (s.group == groupId && strokeEditable(s)) s],
    boxes: [for (final b in pageBoxes) if (b.group == groupId && boxEditable(b)) b],
    images: [for (final m in pageImages) if (m.group == groupId && imageEditable(m)) m],
  );
}

/// Applies group ids from [snapshot] to [strokes], [boxes], and [images].
void applyGroupSnapshot(
  List<DrawingStroke> strokes,
  List<TextBoxWidgetModel> boxes,
  List<ImageItem> images,
  GroupSnapshot snapshot,
) {
  for (var i = 0; i < strokes.length; i++) {
    strokes[i].group = snapshot.strokes[i];
  }
  for (var i = 0; i < boxes.length; i++) {
    boxes[i].group = snapshot.boxes[i];
  }
  for (var i = 0; i < images.length; i++) {
    images[i].group = snapshot.images[i];
  }
}

/// Builds a [GroupChangePlan] that sets every element's group to [groupId]
/// (use [noGroup] to ungroup).
GroupChangePlan planGroupChange({
  required Iterable<DrawingStroke> strokes,
  required Iterable<TextBoxWidgetModel> boxes,
  required Iterable<ImageItem> images,
  required String groupId,
}) {
  final s = List<DrawingStroke>.of(strokes);
  final b = List<TextBoxWidgetModel>.of(boxes);
  final m = List<ImageItem>.of(images);
  return (
    strokes: s,
    boxes: b,
    images: m,
    before: (
      strokes: [for (final item in s) item.group],
      boxes: [for (final item in b) item.group],
      images: [for (final item in m) item.group],
    ),
    after: (
      strokes: List<String>.filled(s.length, groupId),
      boxes: List<String>.filled(b.length, groupId),
      images: List<String>.filled(m.length, groupId),
    ),
  );
}

// ---------------------------------------------------------------------------
// Duplication
// ---------------------------------------------------------------------------

/// Offset for duplicating [bounds] on a page of [pageSize]: down and right, or
/// flipped up/left when that would fall outside the page.
Offset duplicateShiftFor(Rect bounds, Size pageSize, {double shift = duplicateCopyShift}) {
  final dx = bounds.right + shift <= pageSize.width ? shift : (bounds.left - shift >= 0 ? -shift : 0.0);
  final dy = bounds.bottom + shift <= pageSize.height ? shift : (bounds.top - shift >= 0 ? -shift : 0.0);
  return Offset(dx, dy);
}

/// Combined bounding rectangle of the given elements, or null if empty.
Rect? duplicateBoundsOf({
  required List<DrawingStroke> strokes,
  required List<TextBoxWidgetModel> boxes,
  required List<ImageItem> images,
  required Rect Function(TextBoxWidgetModel) boxRect,
}) {
  Rect? bounds;
  void add(Rect r) => bounds = bounds == null ? r : bounds!.expandToInclude(r);
  for (final s in strokes) {
    final r = strokeBoundsOf(s);
    if (r != null) add(r);
  }
  for (final b in boxes) {
    add(boxRect(b));
  }
  for (final m in images) {
    add(m.position & m.size);
  }
  return bounds;
}

/// Clones [item] shifted by [shift] with its own backing file copy.
ImageItem cloneImageItem(
  ImageItem item,
  Offset shift, {
  String? author,
  String Function()? idFactory,
}) {
  final id = (idFactory ?? NoteRepository.newId)();
  var path = item.path;
  try {
    final dot = item.path.lastIndexOf('.');
    final copy = '${dot < 0 ? item.path : item.path.substring(0, dot)}-copy-$id${dot < 0 ? '' : item.path.substring(dot)}';
    File(item.path).copySync(copy);
    path = copy;
  } on FileSystemException {
    // Missing backing file stays missing on the copy.
  }
  return ImageItem(
    id: id,
    path: path,
    position: item.position + shift,
    size: item.size,
    author: author,
    layer: item.layer,
  );
}

/// Clones [box] shifted by [shift] including text and copied rich-text
/// attributes. The caller must attach editor listeners to the returned box.
TextBoxWidgetModel cloneTextBox(
  TextBoxWidgetModel box,
  Offset shift, {
  String? author,
  String Function()? idFactory,
}) {
  final copy = TextBoxWidgetModel(
    id: (idFactory ?? newElementId)(),
    position: box.position + shift,
    size: box.size,
    initialText: box.controller.text,
    fontSize: box.fontSize,
    style: box.style,
    author: author,
    layer: box.layer,
  );
  copy.controller.attributes.addAll([for (final a in box.controller.attributes) a.copy()]);
  return copy;
}

/// Assigns fresh group ids to any group copied with more than one member;
/// singletons copied alone lose their group id.
void remapDuplicateGroups({
  required List<DrawingStroke> originalStrokes,
  required List<TextBoxWidgetModel> originalBoxes,
  required List<ImageItem> originalImages,
  required List<DrawingStroke> newStrokes,
  required List<TextBoxWidgetModel> newBoxes,
  required List<ImageItem> newImages,
  String Function()? groupIdFactory,
}) {
  final counts = <String, int>{};
  void count(String g) {
    if (g != noGroup) counts[g] = (counts[g] ?? 0) + 1;
  }

  for (final s in originalStrokes) {
    count(s.group);
  }
  for (final b in originalBoxes) {
    count(b.group);
  }
  for (final m in originalImages) {
    count(m.group);
  }

  final makeId = groupIdFactory ?? newElementId;
  final fresh = {
    for (final e in counts.entries)
      if (e.value > 1) e.key: makeId(),
  };

  for (var i = 0; i < originalStrokes.length; i++) {
    newStrokes[i].group = fresh[originalStrokes[i].group] ?? noGroup;
  }
  for (var i = 0; i < originalBoxes.length; i++) {
    newBoxes[i].group = fresh[originalBoxes[i].group] ?? noGroup;
  }
  for (var i = 0; i < originalImages.length; i++) {
    newImages[i].group = fresh[originalImages[i].group] ?? noGroup;
  }
}

/// Creates shifted clones of [strokes], [boxes], and [images] with remapped
/// groups. Caller is responsible for attaching box listeners, inserting into
/// page collections, updating selection, and recording an undo step.
ElementBundle duplicateElements({
  required Size pageSize,
  required Rect Function(TextBoxWidgetModel) boxRect,
  List<DrawingStroke> strokes = const [],
  List<TextBoxWidgetModel> boxes = const [],
  List<ImageItem> images = const [],
  String? author,
  String Function()? imageIdFactory,
  String Function()? elementIdFactory,
}) {
  final bounds = duplicateBoundsOf(strokes: strokes, boxes: boxes, images: images, boxRect: boxRect);
  final shift = bounds == null ? const Offset(duplicateCopyShift, duplicateCopyShift) : duplicateShiftFor(bounds, pageSize);

  final newStrokes = [for (final s in strokes) s.copyAt(shift, author: author)];
  final newBoxes = [for (final b in boxes) cloneTextBox(b, shift, author: author, idFactory: elementIdFactory)];
  final newImages = [for (final m in images) cloneImageItem(m, shift, author: author, idFactory: imageIdFactory)];

  remapDuplicateGroups(
    originalStrokes: strokes,
    originalBoxes: boxes,
    originalImages: images,
    newStrokes: newStrokes,
    newBoxes: newBoxes,
    newImages: newImages,
    groupIdFactory: elementIdFactory,
  );
  return (strokes: newStrokes, boxes: newBoxes, images: newImages);
}

// ---------------------------------------------------------------------------
// Shape boolean operations
// ---------------------------------------------------------------------------

/// Selected closed non-connector strokes ordered lowest on the page first.
List<DrawingStroke> selectedClosedShapes(
  List<DrawingStroke> pageStrokes,
  Iterable<DrawingStroke> selection,
) {
  final selected = selection.toSet();
  return [
    for (final s in pageStrokes)
      if (selected.contains(s) && s.isClosed && s.link == null) s,
  ];
}

/// Plans replacing selected closed shapes with the result of [op], styled
/// after the lowest selected shape. Returns null if fewer than two closed
/// shapes are selected.
CombineShapesPlan? planCombineShapes({
  required List<DrawingStroke> pageStrokes,
  required Iterable<DrawingStroke> selection,
  required ShapeOp op,
  String? author,
}) {
  final shapes = selectedClosedShapes(pageStrokes, selection);
  if (shapes.length < 2) return null;
  final outlines = combineShapes([for (final s in shapes) s.points], op);
  final base = shapes.first;
  bool isHole(int i, List<Offset> o) => i > 0 && outlines.take(i).any((big) => insideOutline(big, o.first));
  final made = <DrawingStroke>[
    for (final (i, o) in outlines.indexed)
      DrawingStroke(
        color: base.color,
        width: base.width,
        points: o,
        author: author,
        dash: base.dash,
        fill: isHole(i, o) ? null : base.fill,
        gradient: isHole(i, o) ? null : base.gradient,
        brush: base.brush,
        layer: base.layer,
      ),
  ];
  return (
    shapes: shapes,
    made: made,
    insertAt: pageStrokes.indexOf(base),
    removed: [for (final s in shapes) (index: pageStrokes.indexOf(s), stroke: s)],
  );
}

/// Applies [plan] to [pageStrokes] in place.
void applyCombineShapes(List<DrawingStroke> pageStrokes, CombineShapesPlan plan) {
  pageStrokes.removeWhere(plan.shapes.contains);
  pageStrokes.insertAll(plan.insertAt.clamp(0, pageStrokes.length), plan.made);
}

/// Reverts [plan] on [pageStrokes] in place, restoring original z-order.
void undoCombineShapes(List<DrawingStroke> pageStrokes, CombineShapesPlan plan) {
  pageStrokes.removeWhere(plan.made.contains);
  final sorted = List.of(plan.removed)..sort((a, b) => a.index.compareTo(b.index));
  for (final r in sorted) {
    pageStrokes.insert(r.index.clamp(0, pageStrokes.length), r.stroke);
  }
}

// ---------------------------------------------------------------------------
// Neaten handwriting
// ---------------------------------------------------------------------------

/// Plans neatening the eligible handwriting strokes in [selection]. Returns
/// null when no stroke changes.
NeatenPlan? planNeatenStrokes(Iterable<DrawingStroke> selection) {
  final strokes = [
    for (final s in selection)
      if (s.link == null && s.points.length >= 2) s,
  ];
  if (strokes.isEmpty) return null;
  final result = neatenStrokes(strokes);
  final changed = [
    for (var i = 0; i < strokes.length; i++)
      if (result[i] != null) i,
  ];
  if (changed.isEmpty) return null;
  final target = [for (final i in changed) strokes[i]];
  return (
    strokes: target,
    before: [for (final s in target) List<Offset>.of(s.points)],
    after: [for (final i in changed) result[i]!],
  );
}

/// Writes [points] into [strokes] in place.
void applyNeatenPoints(List<DrawingStroke> strokes, List<List<Offset>> points) {
  for (var i = 0; i < strokes.length; i++) {
    strokes[i].points
      ..clear()
      ..addAll(points[i]);
  }
}
