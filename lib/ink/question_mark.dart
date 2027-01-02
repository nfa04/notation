import 'dart:math' as math;
import 'dart:ui';

import '../models/brush.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/stroke_bounds.dart';
import 'ink_clusters.dart' show largestStroke;

/// A question mark written by hand beside something: the pen's way of saying "I want to ask about this". It is found in the strokes
/// themselves, with nothing kept: the ink stays as it is, and the mark is there while the ink is (synced, undone and erased with it).
class QuestionMark {
  /// The hook, and the dot when there is one.
  final DrawingStroke hook;
  final DrawingStroke? dot;

  /// Where the two lie on the page.
  final Rect bounds;

  const QuestionMark(this.hook, this.dot, this.bounds);

  List<DrawingStroke> get strokes => [hook, ?dot];
}

/// How sure the shape of a stroke is of being the hook of a question mark: not one; one when a dot stands under it; one on its own.
enum QuestionHook { none, withDot, alone }

/// The height of a hook, in units of the page: about a line of writing.
const double _lowestHook = 12, _tallestHook = 130;

/// How far (in heights of the mark, taken to be at least 28) other writing has to stay to the side of it, and above and below it: a
/// question mark that ends a sentence stands a fraction of its height behind the word, one written beside a block stands well apart.
const double _apartBeside = 1.3;
const double _apartLevel = 0.35;

final Expando<(int, QuestionHook)> _hooks = Expando('question hooks');

/// [questionHook] of the points of [s], kept while the stroke stays as it is.
QuestionHook _hookOf(DrawingStroke s) {
  final stamp = s.stamp;
  final kept = _hooks[s];
  if (kept != null && kept.$1 == stamp) return kept.$2;
  final kind = questionHook(s.points);
  _hooks[s] = (stamp, kind);
  return kind;
}

/// Whether the stroke with the points [path] (pen down to pen up, y downwards) is the hook of a "?": it starts at the upper left going up
/// or right, turns clockwise over the top and down the right side, turns back the other way towards the middle, and ends going down at the
/// bottom. Look-alikes fail on one of these: a 2 ends to the right, a 7 and a ")" turn too little, an S starts at the right going left,
/// a J does not turn back, an n or h turns back at the start. Told strictly (see [QuestionHook.alone]) when no dot is there to help.
QuestionHook questionHook(List<Offset> path) {
  if (path.length < 6) return QuestionHook.none;
  var left = path.first.dx, right = left, top = path.first.dy, bottom = top;
  for (final p in path) {
    left = math.min(left, p.dx);
    right = math.max(right, p.dx);
    top = math.min(top, p.dy);
    bottom = math.max(bottom, p.dy);
  }
  final w = right - left, h = bottom - top;
  if (h < _lowestHook || h > _tallestHook || w < h * 0.2 || w > h * 1.05) return QuestionHook.none;

  // the same number of points whatever the pen sent, and smoothed: what a fast and a slow hand draw is told alike
  const n = 40;
  final even = _resample(path, n);
  if (even == null) return QuestionHook.none;
  final s = [even.first, for (var i = 1; i < n - 1; i++) (even[i - 1] + even[i] * 2 + even[i + 1]) / 4, even.last];
  var length = 0.0;
  for (var i = 1; i < n; i++) {
    length += (s[i] - s[i - 1]).distance;
  }
  if (length < h * 1.5 || length > h * 4.2) return QuestionHook.none;
  final at = [for (final p in s) Offset((p.dx - left) / w, (p.dy - top) / h)];

  double heading(int from, int to) => math.atan2(s[to].dy - s[from].dy, s[to].dx - s[from].dx) * 180 / math.pi;
  // the angle turned through up to each step, clockwise on the screen counting up
  final turned = <double>[0];
  var last = heading(0, 1);
  for (var i = 1; i < n - 1; i++) {
    final now = heading(i, i + 1);
    turned.add(turned.last + ((now - last + 180) % 360 - 180));
    last = now;
  }
  var most = 0;
  for (var i = 1; i < turned.length; i++) {
    if (turned[i] > turned[most]) most = i;
  }
  var low = 0.0;
  for (var i = 0; i <= most; i++) {
    low = math.min(low, turned[i]);
  }
  final bowl = turned[most] - low; // how far round the bowl goes
  final early = -low; // the other way, before the bowl
  var back = most;
  for (var i = most; i < turned.length; i++) {
    if (turned[i] < turned[back]) back = i;
  }
  final drop = turned[most] - turned[back]; // the turn back into the tail
  var curl = 0.0;
  for (var i = back; i < turned.length; i++) {
    curl = math.max(curl, turned[i] - turned[back]);
  }
  final start = heading(0, 3), end = heading(n - 6, n - 1);
  var rightmost = 0, highest = 0;
  for (var i = 1; i < n; i++) {
    if (at[i].dx > at[rightmost].dx) rightmost = i;
    if (at[i].dy < at[highest].dy) highest = i;
  }

  bool fits({required bool strict}) =>
      start >= -165 &&
      start <= 45 &&
      at.first.dx <= 0.55 &&
      at.first.dy <= 0.55 &&
      bowl >= (strict ? 165 : 155) &&
      bowl <= 320 &&
      early <= 45 &&
      most <= turned.length * 0.9 &&
      drop >= (strict ? 46 : 38) &&
      curl <= 50 &&
      end >= (strict ? 65 : 55) &&
      end <= (strict ? 120 : 130) &&
      at.last.dy >= 0.88 &&
      at.last.dx >= 0.12 &&
      at.last.dx <= (strict ? 0.76 : 0.84) &&
      at[rightmost].dy <= 0.62 &&
      rightmost <= n * 0.75 &&
      at[rightmost].dx - at.last.dx >= 0.2 &&
      highest <= n * 0.65;

  if (!fits(strict: false)) return QuestionHook.none;
  return fits(strict: true) ? QuestionHook.alone : QuestionHook.withDot;
}

/// [path] as [n] points the same distance apart; null when it has no length.
List<Offset>? _resample(List<Offset> path, int n) {
  var length = 0.0;
  for (var i = 1; i < path.length; i++) {
    length += (path[i] - path[i - 1]).distance;
  }
  if (length <= 0) return null;
  final step = length / (n - 1);
  final out = <Offset>[path.first];
  var from = path.first, done = 0.0;
  for (var i = 1; i < path.length && out.length < n - 1;) {
    final d = (path[i] - from).distance;
    if (done + d >= step && d > 0) {
      from = Offset.lerp(from, path[i], (step - done) / d)!;
      out.add(from);
      done = 0;
    } else {
      done += d;
      from = path[i];
      i++;
    }
  }
  while (out.length < n) {
    out.add(path.last);
  }
  return out;
}

/// A stroke as a part of writing that a question mark has to stand apart from (or be made of): an opaque pen line or dot, not a frame
/// or a long underline.
bool _writes(DrawingStroke s) {
  if (s.points.isEmpty || s.color.a <= 0.9 || !Brushes.writes(s.brush)) return false;
  final b = strokeBounds(s);
  return b.width <= largestStroke && b.height <= largestStroke;
}

/// The question marks among the [strokes] of one page: each a hook (with its dot) that stands apart from other writing. A mark that
/// could be the end of a written sentence, or part of a word or a drawing, is not one: a mark that is missed costs less than one that is
/// not meant.
List<QuestionMark> findQuestionMarks(Iterable<DrawingStroke> strokes) {
  final ink = [for (final s in strokes) if (_writes(s)) s];
  final out = <QuestionMark>[];
  for (final hook in ink) {
    if (hook.synthetic) continue;
    final kind = _hookOf(hook);
    if (kind == QuestionHook.none) continue;
    final body = strokeBounds(hook);
    final end = hook.points.last;
    final h = body.height;
    DrawingStroke? dot;
    for (final s in ink) {
      if (identical(s, hook)) continue;
      final d = strokeBounds(s);
      if (math.max(d.width, d.height) > math.min(18.0, math.max(6.0, h * 0.3))) continue;
      final gap = d.top - body.bottom;
      if (gap < -h * 0.08 || gap > h * 0.5 || (d.center.dx - end.dx).abs() > h * 0.4) continue;
      dot = s;
      break;
    }
    if (dot == null && kind != QuestionHook.alone) continue;
    final bounds = dot == null ? body : body.expandToInclude(strokeBounds(dot));
    final size = math.max(bounds.height, 28.0);
    final level = Rect.fromLTRB(bounds.left - size * _apartBeside, bounds.top - size * _apartLevel, bounds.right + size * _apartBeside, bounds.bottom + size * _apartLevel);
    var apart = true;
    for (final s in ink) {
      if (identical(s, hook) || identical(s, dot)) continue;
      final b = strokeBounds(s);
      if (b.left <= level.right && b.right >= level.left && b.top <= level.bottom && b.bottom >= level.top) {
        apart = false;
        break;
      }
    }
    if (apart) out.add(QuestionMark(hook, dot, bounds));
  }
  return out;
}

/// The [findQuestionMarks] of each page, looked for again only on a page whose strokes changed.
class PageQuestionMarks {
  final Map<int, (List<DrawingStroke>, List<int>, List<QuestionMark>)> _kept = {};

  List<QuestionMark> of(int page, List<DrawingStroke> strokes) {
    final kept = _kept[page];
    if (kept != null && kept.$1.length == strokes.length) {
      var same = true;
      for (var i = 0; i < strokes.length && same; i++) {
        same = identical(kept.$1[i], strokes[i]) && kept.$2[i] == strokes[i].stamp;
      }
      if (same) return kept.$3;
    }
    final found = findQuestionMarks(strokes);
    _kept[page] = (List.of(strokes), [for (final s in strokes) s.stamp], found);
    return found;
  }

  void keepOnly(Iterable<int> pages) {
    final alive = pages.toSet();
    _kept.removeWhere((k, _) => !alive.contains(k));
  }
}
