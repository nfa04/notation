import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/models/ink_table.dart';

DrawingStroke line(Offset a, Offset b, {int steps = 8}) =>
    DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i <= steps; i++) a + (b - a) * (i / steps)]);

DrawingStroke word(Offset at) => DrawingStroke(color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i < 12; i++) at + Offset(i * 2.0, 6 * math.sin(i.toDouble()))]);

/// A grid of [rows] x [cols] cells of [cw] x [ch] from [origin], every line leaning by [lean] (a fraction) and a little off.
List<DrawingStroke> grid(Offset origin, int rows, int cols, {double cw = 120, double ch = 60, double lean = 0.04, bool box = false, Set<int> skipV = const {}}) {
  final out = <DrawingStroke>[];
  final w = cols * cw, h = rows * ch;
  if (box) {
    out.add(DrawingStroke(color: const Color(0xFF000000), width: 3, points: [
      origin, origin + Offset(w, 3), origin + Offset(w + 2, h), origin + Offset(2, h - 2), origin + const Offset(1, 2),
    ]));
  }
  for (var r = box ? 1 : 0; r <= (box ? rows - 1 : rows); r++) {
    final y = origin.dy + r * ch;
    out.add(line(Offset(origin.dx - 4, y), Offset(origin.dx + w + 3, y + w * lean)));
  }
  for (var c = box ? 1 : 0; c <= (box ? cols - 1 : cols); c++) {
    if (skipV.contains(c)) continue;
    final x = origin.dx + c * cw;
    out.add(line(Offset(x, origin.dy - 3), Offset(x + h * lean, origin.dy + h + 4)));
  }
  return out;
}

void main() {
  test('a 3x3 grid with a slight slant gives nine cells with the writing in them', () {
    const o = Offset(100, 100);
    final strokes = grid(o, 3, 3);
    final marks = <(int, int), DrawingStroke>{};
    for (var r = 0; r < 3; r++) {
      for (var c = 0; c < 3; c++) {
        marks[(r, c)] = word(o + Offset(c * 120 + 25, r * 60 + 24 + c * 120 * 0.04));
        strokes.add(marks[(r, c)]!);
      }
    }
    final t = readInkTable(strokes).table!;
    expect((t.rows, t.columns), (3, 3));
    for (var r = 0; r < 3; r++) {
      for (var c = 0; c < 3; c++) {
        expect(t.cells[r][c], [marks[(r, c)]], reason: 'cell $r,$c');
      }
    }
    expect(t.ruling.length, 8);
    expect(t.outside, isEmpty);
    expect(t.bounds.width, closeTo(360, 20));
  });

  test('an outer box drawn as one stroke is its four sides', () {
    const o = Offset(50, 80);
    final strokes = grid(o, 2, 3, box: true, lean: 0);
    final a = word(o + const Offset(20, 20)), b = word(o + const Offset(260, 80));
    strokes.addAll([a, b]);
    final t = readInkTable(strokes).table!;
    expect((t.rows, t.columns), (2, 3));
    expect(t.cells[0][0], [a]);
    expect(t.cells[1][2], [b]);
    expect(t.writing.length, 2);
  });

  test('a line drawn in two pieces is one line', () {
    final strokes = grid(Offset.zero, 2, 2, lean: 0).where((s) => !(s.points.first.dy.round() == 60 && s.points.first.dx < 0)).toList();
    strokes
      ..add(line(const Offset(-4, 60), const Offset(130, 61)))
      ..add(line(const Offset(125, 60), const Offset(243, 60)));
    final t = readInkTable(strokes).table!;
    expect((t.rows, t.columns), (2, 2));
  });

  test('a line that stops short leaves the cells it should divide as one, and says so', () {
    final strokes = grid(Offset.zero, 3, 3, lean: 0, skipV: {2});
    strokes.add(line(const Offset(240, 0), const Offset(240, 100))); // (more than half the height: no ruling that reaches across, but long)
    final w = word(const Offset(30, 20));
    strokes.add(w);
    final t = readInkTable(strokes).table!;
    expect((t.rows, t.columns), (3, 2));
    expect(t.notes, isNotEmpty);
    expect(t.cells[0][0], [w]);
  });

  test('a missing line down leaves one wide cell', () {
    final strokes = grid(Offset.zero, 2, 3, lean: 0, skipV: {1, 2}); // (only the outer verticals)
    final t = readInkTable(strokes).table!;
    expect((t.rows, t.columns), (2, 1));
  });

  test('writing outside the grid is left out, and short upright strokes are writing', () {
    final strokes = grid(const Offset(100, 100), 2, 2, lean: 0);
    final outside = word(const Offset(400, 400));
    final one = line(const Offset(130, 110), const Offset(130, 150)); // (a 1 in a cell: 40 long, but not half the grid)
    strokes.addAll([outside, one]);
    final t = readInkTable(strokes).table!;
    expect(t.outside, [outside]);
    expect(t.cells[0][0], [one]);
  });

  test('no grid in plain writing or in a single line', () {
    expect(readInkTable([word(const Offset(10, 10)), word(const Offset(10, 60))]).table, isNull);
    expect(readInkTable([line(Offset.zero, const Offset(200, 0))]).problem, noGridProblem);
    expect(readInkTable(const []).problem, noGridProblem);
    // two lines across and no line down
    expect(readInkTable([line(Offset.zero, const Offset(200, 0)), line(const Offset(0, 50), const Offset(200, 50))]).table, isNull);
  });
}
