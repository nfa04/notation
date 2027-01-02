import 'dart:math' as math;
import 'dart:ui';

import 'package:notation_content/models/canvas_models.dart';

/// The opacity the highlighter draws with (the colour of its lines is see-through by this much).
const double highlighterOpacity = 0.35;

extension HighlighterStroke on DrawingStroke {
  /// Whether this is a line of the highlighter: the plain pen's look, a see-through colour of the highlighter's opacity, no fill. (How
  /// "erase only the highlighter" tells them from the pen's lines.)
  bool get isHighlighterLine => brush == penBrushId && fill == null && (color.a - highlighterOpacity).abs() < 0.02;
}

extension StrokeCutting on DrawingStroke {
  /// Whether the pixel eraser may cut this line into pieces: a plain written line. A connector, a label, a link, a fill or a curve that
  /// can be bent again are made of more than their points, so those are erased whole.
  bool get canBeCut => link == null && label == null && inkLink == null && fill == null && gradient == null && curve == null && points.length >= 2;

  /// What is left of the line when the eraser (a circle of [radius]) has passed over it from [from] (null: it is only at [at]): the
  /// pieces on either side of the cut, in order, with new ids and the same look. Empty when nothing of the line is left; null when the
  /// eraser did not touch a point of it.
  List<DrawingStroke>? cutBy(Offset at, double radius, {Offset? from}) {
    final reach = radius + width / 2, reach2 = reach * reach;
    final q = from ?? at;
    final minX = math.min(at.dx, q.dx) - reach, maxX = math.max(at.dx, q.dx) + reach;
    final minY = math.min(at.dy, q.dy) - reach, maxY = math.max(at.dy, q.dy) + reach;
    final box = points.box;
    if (maxX < box.left || minX > box.right || maxY < box.top || minY > box.bottom) return null;

    // (a long step of the pen between two points would take a bite out of the middle of a gap that no point is in: the steps that
    // reach the eraser are cut into short ones first)
    final pr = pressures;
    final pts = <Offset>[], prs = <int>[];
    final step = math.max(1.0, reach / 3);
    for (var i = 0; i < points.length; i++) {
      final a = points[i];
      pts.add(a);
      if (pr != null) prs.add(pr[i]);
      if (i + 1 >= points.length) break;
      final b = points[i + 1];
      if (maxX < math.min(a.dx, b.dx) || minX > math.max(a.dx, b.dx) || maxY < math.min(a.dy, b.dy) || minY > math.max(a.dy, b.dy)) continue;
      final n = ((b - a).distance / step).floor();
      for (var k = 1; k < n; k++) {
        final t = k / n;
        pts.add(Offset.lerp(a, b, t)!);
        if (pr != null) prs.add((pr[i] + (pr[i + 1] - pr[i]) * t).round());
      }
    }

    bool hit(Offset p) => _gap2(p.dx, p.dy, at.dx, at.dy, q.dx, q.dy) <= reach2;
    final gone = [for (final p in pts) hit(p)];
    if (!gone.contains(true)) return null;

    final pieces = <DrawingStroke>[];
    var from0 = -1;
    void close(int end) {
      if (from0 >= 0 && end - from0 >= 2) {
        pieces.add(DrawingStroke(
          color: color,
          width: width,
          points: pts.sublist(from0, end),
          author: author,
          synthetic: synthetic,
          dash: dash,
          pressures: pr == null ? null : prs.sublist(from0, end),
          brush: brush,
          layer: layer,
          group: group,
        ));
      }
      from0 = -1;
    }

    for (var i = 0; i < pts.length; i++) {
      if (gone[i]) {
        close(i);
      } else if (from0 < 0) {
        from0 = i;
      }
    }
    close(pts.length);
    return pieces;
  }
}

/// The square of the distance from (px, py) to the segment from (ax, ay) to (bx, by).
double _gap2(double px, double py, double ax, double ay, double bx, double by) {
  final abx = bx - ax, aby = by - ay;
  final len2 = abx * abx + aby * aby;
  final t = len2 == 0 ? 0.0 : (((px - ax) * abx + (py - ay) * aby) / len2).clamp(0.0, 1.0);
  final dx = px - (ax + abx * t), dy = py - (ay + aby * t);
  return dx * dx + dy * dy;
}
