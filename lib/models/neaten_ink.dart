import 'dart:math' as math;
import 'dart:ui';

import '../ink/ink_clusters.dart' show linesOfWriting;
import '../ink/ink_grouping.dart' show strokeBounds;
import 'brush.dart';
import 'package:notation_content/models/canvas_models.dart';

/// Neatens handwriting (the geometry only, no widgets): each line of writing is turned level, its words are put back on one baseline,
/// their sizes are drawn towards each other and the gaps between words towards the usual gap. Only the points move.
///
/// Returns one entry for each of [strokes]: the new points, or null for a stroke that stays as it is (a shape, a fill, a connector, a
/// drawing, a stroke that was not written with a writing brush, or one that would move by next to nothing).
List<List<Offset>?> neatenStrokes(List<DrawingStroke> strokes) {
  final out = List<List<Offset>?>.filled(strokes.length, null);
  final candidates = <DrawingStroke>[
    for (final s in strokes)
      if (_mayNeaten(s)) s,
  ];
  if (candidates.isEmpty) return out;
  final heights = [for (final s in candidates) strokeBounds(s).height]..sort();
  final letter = math.max(heights[heights.length ~/ 2], 1.0); // (the middle stroke is a letter or a part of one)
  // a stroke much taller than the usual letter, or very large, is a drawing
  final writing = [
    for (final s in candidates)
      if (strokeBounds(s).height <= 4 * letter && math.max(strokeBounds(s).width, strokeBounds(s).height) <= 30 * letter) s,
  ];
  if (writing.isEmpty) return out;

  final indexOf = {for (var i = 0; i < strokes.length; i++) strokes[i]: i};
  for (final line in linesOfWriting(writing)) {
    final moved = _neatenLine(line, letter);
    if (moved == null) continue;
    for (var i = 0; i < line.length; i++) {
      final from = line[i].points;
      final to = moved[i];
      var most = 0.0;
      for (var k = 0; k < to.length; k++) {
        most = math.max(most, (to[k] - from[k]).distance);
      }
      if (most > 0.05) out[indexOf[line[i]]!] = to;
    }
  }
  return out;
}

bool _mayNeaten(DrawingStroke s) =>
    s.points.length >= 2 && s.link == null && s.fill == null && s.gradient == null && s.curve == null && s.label == null && s.dash == StrokeDash.solid && Brushes.writes(s.brush) && !s.isClosed;

class _Word {
  final List<int> members; // indices into the line
  _Word(this.members);
}

/// The new points of each stroke of [line] (same order), or null if the line is left as it is.
List<List<Offset>>? _neatenLine(List<DrawingStroke> line, double letter) {
  final boxes = [for (final s in line) strokeBounds(s)];
  final box = boxes.reduce((a, b) => a.expandToInclude(b));
  if (box.height > 4 * letter) return null; // (more than a line of writing: a drawing among it)
  final pts = [for (final s in line) List<Offset>.of(s.points)];

  // ---- level: a straight line through the bottoms of the strokes, robust to descenders (strokes far off it are dropped, then it is fitted again)
  if (line.length >= 2 || box.width > 2 * box.height) {
    final anchors = [for (var i = 0; i < line.length; i++) _bottomAnchor(pts[i])];
    final fit = _robustLine(anchors);
    if (fit != null) {
      var angle = math.atan(fit);
      if (angle.abs() > 0.45) angle = 0; // (more than about 25 degrees is not writing that was meant to be level)
      if (angle != 0) {
        final c = box.center;
        final cos = math.cos(-angle), sin = math.sin(-angle);
        for (final l in pts) {
          for (var k = 0; k < l.length; k++) {
            final d = l[k] - c;
            l[k] = c + Offset(d.dx * cos - d.dy * sin, d.dx * sin + d.dy * cos);
          }
        }
      }
    }
  }

  // ---- words: strokes that follow each other with a gap no bigger than the letters' own gaps
  final order = [for (var i = 0; i < line.length; i++) i]..sort((a, b) => _bounds(pts[a]).left.compareTo(_bounds(pts[b]).left));
  final gaps = <double>[];
  var right = _bounds(pts[order.first]).right;
  for (final i in order.skip(1)) {
    final b = _bounds(pts[i]);
    gaps.add(math.max(0.0, b.left - right));
    right = math.max(right, b.right);
  }
  final letterGap = gaps.isEmpty ? 0.0 : (List.of(gaps)..sort())[gaps.length ~/ 2];
  final threshold = math.max(0.3 * letter, 2.5 * letterGap);
  final words = <_Word>[];
  right = double.negativeInfinity;
  for (final i in order) {
    final b = _bounds(pts[i]);
    if (words.isEmpty || b.left - right > threshold) {
      words.add(_Word([i]));
      right = b.right;
    } else {
      words.last.members.add(i);
      right = math.max(right, b.right);
    }
  }

  // ---- baseline of each word, flattened onto one line
  double baselineOf(_Word w) => _percentile([for (final i in w.members) for (final p in pts[i]) p.dy], 0.8);
  final level = _percentile([for (final w in words) baselineOf(w)], 0.5);
  for (final w in words) {
    final dy = level - baselineOf(w);
    if (dy == 0) continue;
    for (final i in w.members) {
      for (var k = 0; k < pts[i].length; k++) {
        pts[i][k] = pts[i][k].translate(0, dy);
      }
    }
  }

  // ---- size: towards the middle word, about the left end of the word's baseline
  if (words.length >= 2) {
    double sizeOf(_Word w) {
      final ys = [for (final i in w.members) for (final p in pts[i]) p.dy];
      return math.max(1.0, _percentile(ys, 0.8) - _percentile(ys, 0.1));
    }

    final target = _percentile([for (final w in words) sizeOf(w)], 0.5);
    for (final w in words) {
      final s = (1 + 0.6 * (target / sizeOf(w) - 1)).clamp(0.8, 1.25).toDouble();
      if ((s - 1).abs() < 1e-3) continue;
      final origin = Offset(w.members.map((i) => _bounds(pts[i]).left).reduce(math.min), level);
      for (final i in w.members) {
        for (var k = 0; k < pts[i].length; k++) {
          pts[i][k] = origin + (pts[i][k] - origin) * s;
        }
      }
    }

    // ---- spacing: the gaps between words towards the middle gap, the first word stays
    Rect wordBox(_Word w) => w.members.map((i) => _bounds(pts[i])).reduce((a, b) => a.expandToInclude(b));
    final between = [for (var j = 1; j < words.length; j++) wordBox(words[j]).left - wordBox(words[j - 1]).right];
    final middle = _percentile(between, 0.5);
    var carried = 0.0; // (how far the words before have moved the ones after)
    for (var j = 1; j < words.length; j++) {
      final want = math.max(0.0, between[j - 1] + 0.7 * (middle - between[j - 1]));
      carried += want - between[j - 1];
      if (carried.abs() < 1e-6) continue;
      for (final i in words[j].members) {
        for (var k = 0; k < pts[i].length; k++) {
          pts[i][k] = pts[i][k].translate(carried, 0);
        }
      }
    }
  }
  return pts;
}

/// (middle of the stroke, its low edge): a point on the line the stroke stands on.
Offset _bottomAnchor(List<Offset> p) {
  final b = _bounds(p);
  return Offset(b.center.dx, _percentile([for (final q in p) q.dy], 0.9));
}

/// The slope of a straight line through [pts] by least squares, after dropping the points that lie far off it (descenders, tall
/// letters); null when there is nothing to fit.
double? _robustLine(List<Offset> pts) {
  if (pts.length < 2) return null;
  var use = pts;
  double? slope;
  for (var round = 0; round < 3; round++) {
    final fit = _leastSquares(use);
    if (fit == null) break;
    slope = fit.$1;
    final resid = [for (final p in pts) (p.dy - (fit.$1 * p.dx + fit.$2)).abs()];
    final spread = math.max(_percentile(List.of(resid), 0.5) * 2, 1.0);
    final kept = [for (var i = 0; i < pts.length; i++) if (resid[i] <= 2.5 * spread) pts[i]];
    if (kept.length < 2 || kept.length == use.length) break;
    use = kept;
  }
  return slope;
}

(double, double)? _leastSquares(List<Offset> p) {
  final n = p.length;
  final mx = p.fold(0.0, (a, b) => a + b.dx) / n, my = p.fold(0.0, (a, b) => a + b.dy) / n;
  var sxx = 0.0, sxy = 0.0;
  for (final q in p) {
    sxx += (q.dx - mx) * (q.dx - mx);
    sxy += (q.dx - mx) * (q.dy - my);
  }
  if (sxx < 1e-9) return null;
  final m = sxy / sxx;
  return (m, my - m * mx);
}

Rect _bounds(List<Offset> p) {
  var l = p.first.dx, r = l, t = p.first.dy, b = t;
  for (final q in p) {
    if (q.dx < l) l = q.dx;
    if (q.dx > r) r = q.dx;
    if (q.dy < t) t = q.dy;
    if (q.dy > b) b = q.dy;
  }
  return Rect.fromLTRB(l, t, r, b);
}

double _percentile(List<double> v, double q) {
  final s = List.of(v)..sort();
  return s[((s.length - 1) * q).round()];
}
