import 'package:notation_content/ui_types.dart';

import 'canvas_models.dart';

/// The box round the points of [s], kept while the stroke stays as it is.
Rect strokeBounds(DrawingStroke s) {
  // (kept while the stroke stays as it is: the writing is grouped again after every change, and most strokes did not change)
  final key = s.stamp;
  final kept = _bounds[s];
  if (kept != null && kept.$1 == key) return kept.$2;
  var left = s.points.first.dx, right = left, top = s.points.first.dy, bottom = top;
  for (final p in s.points) {
    if (p.dx < left) left = p.dx;
    if (p.dx > right) right = p.dx;
    if (p.dy < top) top = p.dy;
    if (p.dy > bottom) bottom = p.dy;
  }
  final r = Rect.fromLTRB(left, top, right, bottom);
  _bounds[s] = (key, r);
  return r;
}

final Expando<(int, Rect)> _bounds = Expando('stroke bounds');
