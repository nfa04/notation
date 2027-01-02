import 'dart:math' as math;
import 'dart:ui';

import '../ink/ink_grouping.dart' show strokeBounds;
import 'package:notation_content/models/canvas_models.dart';

// A table drawn by hand (the geometry only, no widgets): the long, nearly straight lines that go across and down are the rulings
// (an outer box drawn as one stroke counts as its four sides), they are clustered into the rows' and columns' lines, and every other
// stroke is writing that belongs to the cell its centre is in. Slanted lines, lines that do not touch and lines drawn in pieces are
// tolerated; a line that does not reach across leaves the cells it should have divided as one.

/// The shortest ruling, in page units (the page is 800 wide).
const double _shortestRuling = 40;

/// How far a line may lean from level or upright, as the tangent of the angle (about 14 degrees).
const double _leanTan = 0.25;

/// Lines of the same row or column that are closer than this (where they cross the middle of the grid) are one line.
const double _sameLine = 12;

/// A line has to be at least this part of the longest of its direction to count as a ruling at all (pieces of one line are shorter).
const double _longEnough = 0.2;

/// A line that reaches across less of the grid than this is no ruling of the grid.
const double _reachesAcross = 0.7;

/// What a table drawn by hand was read as.
class InkTable {
  /// The rows and columns of cells (the first row is the head of the table).
  final int rows, columns;

  /// The outer box of the grid.
  final Rect bounds;

  /// The writing of each cell: `cells[row][column]`.
  final List<List<List<DrawingStroke>>> cells;

  /// The strokes that are the lines of the grid (and the lines that stopped short of the grid's far side, which are no writing either).
  final List<DrawingStroke> ruling;

  /// Strokes that are writing but fall outside the grid: they are left alone.
  final List<DrawingStroke> outside;

  /// Things the person should know, as a text with its values (to be shown with `tr`).
  final List<(String, Map<String, Object>)> notes;

  const InkTable({required this.rows, required this.columns, required this.bounds, required this.cells, required this.ruling, required this.outside, required this.notes});

  /// The strokes of the writing, in cell order.
  List<DrawingStroke> get writing => [for (final r in cells) for (final c in r) ...c];
}

/// What [readInkTable] found: a table, or why there is none (a text to be shown with `tr`).
class InkTableResult {
  final InkTable? table;
  final String? problem;

  const InkTableResult.found(InkTable this.table) : problem = null;
  const InkTableResult.none(String this.problem) : table = null;
}

const String noGridProblem = 'No table was found in the selection: it needs lines across and lines down that make at least two cells.';

/// One ruling: [pos] along the cross direction is `a + b * c` where `c` is the coordinate along the line ([from] to [to]).
class _Line {
  final bool horizontal;
  final double a, b, from, to;
  final DrawingStroke stroke;

  _Line(this.horizontal, this.a, this.b, this.from, this.to, this.stroke);

  double at(double c) => a + b * c;
  double get length => to - from;
}

/// Reads the table of [strokes], or says why there is none. [strokes] without points are left out.
InkTableResult readInkTable(Iterable<DrawingStroke> strokes) {
  final all = [for (final s in strokes) if (s.points.isNotEmpty) s];
  final lines = <_Line>[];
  final ruling = <DrawingStroke>{};
  for (final s in all) {
    final box = _boxSides(s);
    if (box != null) {
      lines.addAll(box);
      ruling.add(s);
      continue;
    }
    final l = _lineOf(s);
    if (l != null) lines.add(l);
  }
  var hs = [for (final l in lines) if (l.horizontal) l], vs = [for (final l in lines) if (!l.horizontal) l];
  if (hs.length < 2 || vs.length < 2) return const InkTableResult.none(noGridProblem);
  final longestH = hs.map((l) => l.length).reduce(math.max), longestV = vs.map((l) => l.length).reduce(math.max);
  hs = [for (final l in hs) if (l.length >= longestH * _longEnough) l];
  vs = [for (final l in vs) if (l.length >= longestV * _longEnough) l];

  // the rulings, as lines of the grid: where they are, and how much of the grid's length each reaches
  var rows = _cluster(hs, vs), cols = _cluster(vs, hs);
  final notes = <(String, Map<String, Object>)>[];
  final left = <_Cluster>[]; // (lines that stopped short)
  for (var pass = 0; pass < 3; pass++) {
    if (rows.length < 2 || cols.length < 2) return const InkTableResult.none(noGridProblem);
    final x0 = cols.first.mid, x1 = cols.last.mid, y0 = rows.first.mid, y1 = rows.last.mid;
    bool keeps(_Cluster c, double lo, double hi) => c.reach(lo, hi) >= _reachesAcross * (hi - lo);
    final keptRows = [for (final c in rows) if (keeps(c, x0, x1)) c], keptCols = [for (final c in cols) if (keeps(c, y0, y1)) c];
    if (keptRows.length == rows.length && keptCols.length == cols.length) break;
    // (the ones that stop short are no lines of the grid; the grid is looked at again without them)
    left.addAll([for (final c in rows) if (!keptRows.contains(c)) c, for (final c in cols) if (!keptCols.contains(c)) c]);
    rows = keptRows;
    cols = keptCols;
  }
  if (rows.length < 2 || cols.length < 2 || (rows.length - 1) * (cols.length - 1) < 2) return const InkTableResult.none(noGridProblem);
  final bounds = Rect.fromLTRB(cols.first.mid, rows.first.mid, cols.last.mid, rows.last.mid);
  // a line that stops short, but is a good part of the grid long, was meant as a line of it; a shorter one is a letter (an l, a 1, a dash)
  var stopped = 0;
  for (final c in left) {
    final span = c.horizontal ? bounds.width : bounds.height;
    if (c.length >= 0.4 * span) {
      stopped++;
      for (final l in c.lines) {
        ruling.add(l.stroke);
      }
    }
  }
  if (stopped > 0) notes.add(('{n} lines do not reach across the table: the cells they should divide stay as one.', {'n': stopped}));
  for (final c in [...rows, ...cols]) {
    for (final l in c.lines) {
      ruling.add(l.stroke);
    }
  }

  final nr = rows.length - 1, nc = cols.length - 1;
  final cells = [for (var r = 0; r < nr; r++) [for (var c = 0; c < nc; c++) <DrawingStroke>[]]];
  final outside = <DrawingStroke>[];
  // the margin of the grid in which writing still belongs to its edge cells (a word that lies on the line)
  const slack = 6.0;
  for (final s in all) {
    if (ruling.contains(s)) continue;
    final b = strokeBounds(s);
    final cx = b.center.dx, cy = b.center.dy;
    final row = _slot(rows, cx, cy, slack), col = _slot(cols, cy, cx, slack);
    if (row < 0 || col < 0) {
      outside.add(s);
    } else {
      cells[row][col].add(s);
    }
  }
  return InkTableResult.found(InkTable(rows: nr, columns: nc, bounds: bounds, cells: cells, ruling: ruling.toList(), outside: outside, notes: notes));
}

/// The gap between the lines [lines] that [c] (the coordinate along the lines) and [across] (the one across them) fall in, or -1 when
/// outside by more than [slack].
int _slot(List<_Cluster> lines, double along, double across, double slack) {
  // (a leaning line is where it is at the writing: its place is read at that point)
  final at = [for (final l in lines) l.at(along)];
  if (across < at.first - slack || across > at.last + slack) return -1;
  for (var i = 0; i < at.length - 1; i++) {
    if (across < at[i + 1]) return i;
  }
  return at.length - 2;
}

/// The lines of one row or column of the grid.
class _Cluster {
  final bool horizontal;
  final List<_Line> lines;

  /// Where the grid's middle crosses it.
  final double mid;

  _Cluster(this.horizontal, this.lines, this.mid);

  /// The cluster's place where the other direction is at [c] (it may lean: the mean of its lines' places).
  double at(double c) => lines.map((l) => l.at(c)).reduce((a, b) => a + b) / lines.length;

  double get length => lines.map((l) => l.length).reduce(math.max);

  /// How much of [lo]..[hi] the lines of the cluster cover (pieces of one line drawn one after the other add up).
  double reach(double lo, double hi) {
    final spans = [for (final l in lines) (math.max(lo, l.from - 6), math.min(hi, l.to + 6))]..sort((a, b) => a.$1.compareTo(b.$1));
    var sum = 0.0;
    double? start, end;
    for (final (a, b) in spans) {
      if (b <= a) continue;
      if (end == null || a > end) {
        if (start != null) sum += end! - start;
        start = a;
        end = b;
      } else {
        end = math.max(end, b);
      }
    }
    if (start != null) sum += end! - start;
    return sum;
  }
}

/// Puts the lines [of] that lie in the same place (read in the middle of the other direction's lines [crossing]) in one cluster each,
/// first to last.
List<_Cluster> _cluster(List<_Line> of, List<_Line> crossing) {
  if (of.isEmpty) return const [];
  // the middle of the other lines' extent: where a leaning line is read
  final mid = crossing.isEmpty ? 0.0 : (crossing.map((l) => l.at((l.from + l.to) / 2)).reduce(math.min) + crossing.map((l) => l.at((l.from + l.to) / 2)).reduce(math.max)) / 2;
  final sorted = [...of]..sort((a, b) => a.at(mid).compareTo(b.at(mid)));
  final groups = <List<_Line>>[];
  for (final l in sorted) {
    if (groups.isNotEmpty && (l.at(mid) - groups.last.map((g) => g.at(mid)).reduce((a, b) => a + b) / groups.last.length).abs() <= _sameLine) {
      groups.last.add(l);
    } else {
      groups.add([l]);
    }
  }
  return [for (final g in groups) _Cluster(of.first.horizontal, g, g.map((l) => l.at(mid)).reduce((a, b) => a + b) / g.length)];
}

/// A stroke that is a nearly straight, nearly level or upright line, as its ruling; null for anything else.
_Line? _lineOf(DrawingStroke s) {
  final pts = s.points;
  if (pts.length < 2) return null;
  final b = strokeBounds(s);
  final horizontal = b.width >= b.height;
  final length = horizontal ? b.width : b.height;
  if (length < _shortestRuling) return null;
  // least squares: the cross coordinate as a line of the one along it
  final n = pts.length;
  var sa = 0.0, sc = 0.0, saa = 0.0, sac = 0.0;
  var path = 0.0;
  Offset? last;
  for (final p in pts) {
    final along = horizontal ? p.dx : p.dy, cross = horizontal ? p.dy : p.dx;
    sa += along;
    sc += cross;
    saa += along * along;
    sac += along * cross;
    if (last != null) path += (p - last).distance;
    last = p;
  }
  final den = n * saa - sa * sa;
  if (den.abs() < 1e-9) return null;
  final slope = (n * sac - sa * sc) / den;
  final offset = (sc - slope * sa) / n;
  if (slope.abs() > _leanTan) return null;
  // the line may not wander off or double back: a word, a zigzag or a loop is not a ruling
  final from = horizontal ? b.left : b.top, to = horizontal ? b.right : b.bottom;
  var stray = 0.0;
  for (final p in pts) {
    final along = horizontal ? p.dx : p.dy, cross = horizontal ? p.dy : p.dx;
    stray = math.max(stray, (cross - (offset + slope * along)).abs());
  }
  if (stray > math.max(6.0, 0.07 * length) || path > 1.3 * length / math.sqrt(1 + slope * slope)) return null;
  return _Line(horizontal, offset, slope, from, to, s);
}

/// The four sides of a stroke that goes round a box (one drawn in one go, a corner possibly left open), or null.
List<_Line>? _boxSides(DrawingStroke s) {
  final pts = s.points;
  if (pts.length < 4) return null;
  final b = strokeBounds(s);
  if (b.width < _shortestRuling || b.height < _shortestRuling) return null;
  final tol = math.max(8.0, 0.08 * math.min(b.width, b.height));
  var path = 0.0;
  Offset? last;
  var near = 0;
  var top = false, bottom = false, leftSide = false, rightSide = false;
  for (final p in pts) {
    if (last != null) path += (p - last).distance;
    last = p;
    final t = (p.dy - b.top).abs() <= tol, bo = (b.bottom - p.dy).abs() <= tol, l = (p.dx - b.left).abs() <= tol, r = (b.right - p.dx).abs() <= tol;
    if (t || bo || l || r) near++;
    top |= t;
    bottom |= bo;
    leftSide |= l;
    rightSide |= r;
  }
  if (near < 0.9 * pts.length || !(top && bottom && leftSide && rightSide) || path < 1.4 * (b.width + b.height)) return null;
  return [
    _Line(true, b.top, 0, b.left, b.right, s),
    _Line(true, b.bottom, 0, b.left, b.right, s),
    _Line(false, b.left, 0, b.top, b.bottom, s),
    _Line(false, b.right, 0, b.top, b.bottom, s),
  ];
}
