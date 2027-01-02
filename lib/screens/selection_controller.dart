import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../models/align_snap.dart';
import 'package:notation_content/models/canvas_models.dart';
import '../models/free_transform.dart';
import '../models/guides.dart';
import 'package:notation_content/models/image_item.dart';
import '../models/symmetry.dart';
import '../models/undo_stack.dart';

/// What the selection was like when a corner handle was taken (to scale from, and to take the resize back), and the corner pulled and
/// the corner that stays.
typedef ResizeStart = ({
  List<DrawingStroke> strokes,
  List<List<Offset>> points,
  List<TextBoxWidgetModel> boxes,
  List<(Offset, Size)> boxGeometry,
  List<ImageItem> images,
  List<(Offset, Size)> imageGeometry,
  Offset corner,
  Offset anchor,
  int page,
});

/// What is picked on a page and what is laid over it to work on it: the selection (drawings, text boxes, pictures), the resize and the
/// free transform that are going on, the lines that show where a moved thing lines up, the guides (overlay, perspective, ruler) and the
/// symmetry. The editor owns it and the page tiles listen to it, so that a handle that is pulled builds only the page it is on, not the
/// whole editor.
///
/// A change that is a gesture (a move of the pointer) calls [changed] with the page it is on; one that adds or takes away something the
/// rest of the editor shows (a button, a bar) is made inside the editor's own `setState`, as before.
class SelectionController extends ChangeNotifier {
  /// The drawings that are picked, and the text boxes and pictures the lasso took with them: they are moved, resized and deleted
  /// together, all on [page].
  List<DrawingStroke> strokes = [];
  List<TextBoxWidgetModel> boxes = [];
  List<ImageItem> images = [];
  int page = -1;

  /// The lines shown while something is moved, where it lines up with another thing, and the page they are on.
  List<AlignLine> alignLines = const [];
  int alignPage = -1;

  /// The resize that is going on (null: none), and how far its handle has been pulled, in page units.
  ResizeStart? resize;
  Offset resizePulled = Offset.zero;

  /// The free transform that is going on; null when none is.
  TransformSession? transform;

  /// The guides: an overlay (thirds...), the vanishing points of a perspective drawing (parts of the page, so that they are the same on
  /// every page), a ruler or set square on one page, and whether lines follow them.
  GuideOverlay overlay = GuideOverlay.none;
  List<Offset> vanishing = const [];
  DrawingAid? aid;
  bool snapToGuides = true;

  /// What a line is repeated as, and where the mirror or the centre of the turns is (a part of the page's width and height).
  Symmetry symmetry = Symmetry.off;
  Offset symmetryAt = const Offset(0.5, 0.5);
  DateTime? lastHandleTap;

  /// How many changes were announced, and the page of the last one (null: the change is on all of them).
  int version = 0;
  int? lastPage;

  /// Tells the listeners that something moved. [page] is the only page that shows it (null: any of them may).
  void changed([int? page]) {
    version++;
    lastPage = page;
    notifyListeners();
  }

  // ---- the selection ---------------------------------------------------------

  bool get hasSelection => strokes.isNotEmpty || boxes.isNotEmpty || images.isNotEmpty;

  /// Lets go of everything that was picked.
  void clear() {
    strokes = [];
    boxes = [];
    images = [];
  }

  /// [item] taken out of [list] if it is in, put at the end if it is not.
  static List<T> flip<T>(List<T> list, T item) => list.contains(item) ? [for (final x in list) if (x != item) x] : [...list, item];

  /// Everything of [a] and then what [b] has more, once each.
  static List<T> union<T>(List<T> a, List<T> b) => [...a, for (final x in b) if (!a.contains(x)) x];

  /// A tap with Shift held: the drawing, text box or picture joins the selection, or leaves it when it is in.
  void toggle({DrawingStroke? stroke, TextBoxWidgetModel? box, ImageItem? image}) {
    if (stroke != null) strokes = flip(strokes, stroke);
    if (box != null) boxes = flip(boxes, box);
    if (image != null) images = flip(images, image);
  }

  /// Moves what is picked by [delta]. A connector goes with the items it is fixed to; on its own it stays between them.
  void moveBy(Offset delta) {
    final ids = {for (final b in boxes) b.id, for (final m in images) m.id, for (final s in strokes) s.id};
    for (final st in strokes) {
      if (st.link != null && !st.link!.items.every(ids.contains)) continue;
      for (var i = 0; i < st.points.length; i++) {
        st.points[i] += delta;
      }
    }
    for (final b in boxes) {
      b.position += delta;
    }
    for (final m in images) {
      m.position += delta;
    }
  }

  // ---- resizing ----------------------------------------------------------------

  /// A handle at [corner] of the selection was taken; the corner [anchor] opposite to it stays where it is.
  bool beginResize(Offset corner, Offset anchor) {
    if (!hasSelection) return false;
    resize = (
      strokes: List.of(strokes),
      points: [for (final st in strokes) List.of(st.points)],
      boxes: List.of(boxes),
      boxGeometry: [for (final b in boxes) (b.position, b.size)],
      images: List.of(images),
      imageGeometry: [for (final m in images) (m.position, m.size)],
      corner: corner,
      anchor: anchor,
      page: page,
    );
    resizePulled = Offset.zero;
    return true;
  }

  /// The handle moved by [screenDelta] (the page is shown at [pageScale]). The selection keeps its proportions (the drawing is only
  /// made bigger or smaller), unless [free] is set, which pulls the width and the height on their own. Does not notify.
  void resizeBy(Offset screenDelta, double pageScale, {bool free = false}) {
    final start = resize;
    if (start == null) return;
    resizePulled += screenDelta / pageScale;
    final v = start.corner - start.anchor;
    final to = start.corner + resizePulled - start.anchor;
    double clampScale(double s) => s.isFinite ? s.clamp(0.05, 20.0) : 1.0;
    final double sx, sy;
    if (free) {
      sx = clampScale(v.dx.abs() < 1 ? 1 : to.dx / v.dx);
      sy = clampScale(v.dy.abs() < 1 ? 1 : to.dy / v.dy);
    } else {
      // along the diagonal, so the shape stays what it is
      final s = clampScale((to.dx * v.dx + to.dy * v.dy) / (v.dx * v.dx + v.dy * v.dy));
      sx = sy = s;
    }
    Offset scaled(Offset p) => start.anchor + Offset((p.dx - start.anchor.dx) * sx, (p.dy - start.anchor.dy) * sy);
    for (var i = 0; i < start.strokes.length; i++) {
      final points = start.strokes[i].points;
      for (var k = 0; k < points.length; k++) {
        points[k] = scaled(start.points[i][k]);
      }
    }
    for (var i = 0; i < start.boxes.length; i++) {
      final (position, size) = start.boxGeometry[i];
      start.boxes[i]
        ..position = scaled(position)
        ..size = Size(math.max(40.0, size.width * sx), size.height * sy);
    }
    for (var i = 0; i < start.images.length; i++) {
      final (position, size) = start.imageGeometry[i];
      start.images[i]
        ..position = scaled(position)
        ..size = Size(math.max(16.0, size.width * sx), math.max(16.0, size.height * sy));
    }
  }

  /// The handle was let go: the step that takes the resize back (and does it again), or null when nothing changed. Does not notify.
  UndoStep? endResize() {
    final start = resize;
    resize = null;
    if (start == null) return null;
    final endPoints = [for (final st in start.strokes) List.of(st.points)];
    final endBoxes = [for (final b in start.boxes) (b.position, b.size)];
    final endImages = [for (final m in start.images) (m.position, m.size)];
    var changed = false;
    for (var i = 0; i < endPoints.length && !changed; i++) {
      for (var k = 0; k < endPoints[i].length && !changed; k++) {
        changed = endPoints[i][k] != start.points[i][k];
      }
    }
    for (var i = 0; i < endBoxes.length && !changed; i++) {
      changed = endBoxes[i] != start.boxGeometry[i];
    }
    for (var i = 0; i < endImages.length && !changed; i++) {
      changed = endImages[i] != start.imageGeometry[i];
    }
    if (!changed) return null;
    void place(List<List<Offset>> points, List<(Offset, Size)> boxGeometry, List<(Offset, Size)> imageGeometry) {
      for (var i = 0; i < start.strokes.length; i++) {
        start.strokes[i].points
          ..clear()
          ..addAll(points[i]);
      }
      for (var i = 0; i < start.boxes.length; i++) {
        start.boxes[i]
          ..position = boxGeometry[i].$1
          ..size = boxGeometry[i].$2;
      }
      for (var i = 0; i < start.images.length; i++) {
        start.images[i]
          ..position = imageGeometry[i].$1
          ..size = imageGeometry[i].$2;
      }
    }

    return UndoStep(
      () => place(start.points, start.boxGeometry, start.imageGeometry),
      () => place(endPoints, endBoxes, endImages),
    );
  }

  // ---- guides ------------------------------------------------------------------

  /// Whether anything is laid over the pages.
  bool get guidesShown => overlay != GuideOverlay.none || vanishing.isNotEmpty || aid != null;

  /// The vanishing points on a page of [size], in page units.
  List<Offset> vanishingOn(Size size) => [for (final v in vanishing) Offset(v.dx * size.width, v.dy * size.height)];

  /// Vanishing point [i] pulled to [to] (page units on a page of [size]); it stays on the page.
  void moveVanishing(int i, Offset to, Size size) {
    if (i < 0 || i >= vanishing.length) return;
    final moved = [...vanishing];
    moved[i] = Offset((to.dx / size.width).clamp(0.0, 1.0), (to.dy / size.height).clamp(0.0, 1.0));
    vanishing = moved;
  }

  /// The pivot of the ruler or set square pulled to [to]; it stays on the page.
  void moveAid(Offset to, Size size) {
    final a = aid;
    if (a == null) return;
    aid = a.copyWith(origin: Offset(to.dx.clamp(0.0, size.width), to.dy.clamp(0.0, size.height)));
  }

  /// The end of the ruler or set square pulled to [to]: it turns and is made longer or shorter.
  void turnAid(Offset to) {
    final a = aid;
    if (a == null) return;
    final v = to - a.origin;
    aid = a.copyWith(angle: math.atan2(v.dy, v.dx), length: v.distance);
  }

  // ---- symmetry ----------------------------------------------------------------

  /// The centre of the symmetry on a page of [pageWidth] by [pageHeight].
  Offset symmetryCentre(double pageWidth, double pageHeight) => Offset(symmetryAt.dx * pageWidth, symmetryAt.dy * pageHeight);

  /// The centre pulled to [to] (page units); it stays on the page.
  void moveSymmetry(Offset to, double pageWidth, double pageHeight) {
    symmetryAt = Offset((to.dx / pageWidth).clamp(0.0, 1.0), (to.dy / pageHeight).clamp(0.0, 1.0));
  }

  /// A tap on the handle of the symmetry at [now]: two taps close together bring the centre back to the middle (and say true).
  bool tapSymmetryHandle(DateTime now) {
    final last = lastHandleTap;
    if (last != null && now.difference(last) < const Duration(milliseconds: 400)) {
      symmetryAt = const Offset(0.5, 0.5);
      lastHandleTap = null;
      return true;
    }
    lastHandleTap = now;
    return false;
  }
}
