import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/models/neaten_ink.dart';

const _black = Color(0xFF000000);

/// A letter-like stroke: up, over and down again, [h] high and [w] wide, standing on [base].
DrawingStroke _letter(double x, double base, {double h = 20, double w = 12}) => DrawingStroke(color: _black, width: 2, points: [
      for (var i = 0; i <= 8; i++) Offset(x + w * i / 8, base - h * math.sin(math.pi * i / 8)),
    ]);

/// A word of [n] letters from [x], [shift] to the baseline and slanted by [slope] (y per x) about x = 0.
List<DrawingStroke> _word(double x, double base, {int n = 3, double h = 20, double slope = 0}) {
  final w = 12 * h / 20;
  final letters = [for (var i = 0; i < n; i++) _letter(x + i * (w + 3), base, h: h, w: w)];
  if (slope == 0) return letters;
  return [for (final s in letters) DrawingStroke(color: _black, width: 2, points: [for (final p in s.points) Offset(p.dx, p.dy + slope * p.dx)])];
}

double _bottom(DrawingStroke s) => s.points.map((p) => p.dy).reduce(math.max);
double _left(Iterable<Offset> p) => p.map((q) => q.dx).reduce(math.min);
double _right(Iterable<Offset> p) => p.map((q) => q.dx).reduce(math.max);

List<DrawingStroke> _applied(List<DrawingStroke> strokes) {
  final out = neatenStrokes(strokes);
  return [
    for (var i = 0; i < strokes.length; i++)
      out[i] == null ? strokes[i] : DrawingStroke(color: _black, width: 2, points: out[i]!),
  ];
}

/// The angle of the line through the bottoms of the strokes, in degrees.
double _angle(List<DrawingStroke> strokes) {
  final xs = [for (final s in strokes) (_left(s.points) + _right(s.points)) / 2];
  final ys = [for (final s in strokes) _bottom(s)];
  final mx = xs.reduce((a, b) => a + b) / xs.length, my = ys.reduce((a, b) => a + b) / ys.length;
  var sxx = 0.0, sxy = 0.0;
  for (var i = 0; i < xs.length; i++) {
    sxx += (xs[i] - mx) * (xs[i] - mx);
    sxy += (xs[i] - mx) * (ys[i] - my);
  }
  return math.atan(sxy / sxx) * 180 / math.pi;
}

double _spread(List<double> v) {
  final m = v.reduce((a, b) => a + b) / v.length;
  return math.sqrt(v.fold(0.0, (a, b) => a + (b - m) * (b - m)) / v.length);
}

void main() {
  test('a slanted line becomes level', () {
    final strokes = [..._word(100, 300, slope: 0.18), ..._word(200, 300, slope: 0.18), ..._word(300, 300, slope: 0.18)];
    expect(_angle(strokes).abs(), greaterThan(8));
    final out = _applied(strokes);
    expect(_angle(out).abs(), lessThan(1));
  });

  test('a wavy baseline becomes flat', () {
    final offsets = [0.0, 9.0, -8.0, 7.0, -9.0];
    final words = [for (var i = 0; i < offsets.length; i++) _word(100 + i * 90.0, 300 + offsets[i])];
    final strokes = [for (final w in words) ...w];
    final before = [for (final w in words) w.map(_bottom).reduce(math.max)];
    final out = _applied(strokes);
    final after = [for (var i = 0; i < words.length; i++) out.sublist(i * 3, i * 3 + 3).map(_bottom).reduce(math.max)];
    expect(_spread(before), greaterThan(5));
    expect(_spread(after), lessThan(_spread(before) / 4));
  });

  test('a word that is too big is scaled towards the others, a small one up', () {
    final words = [_word(100, 300), _word(190, 300, h: 40), _word(320, 300), _word(410, 300, h: 14)];
    final out = _applied([for (final w in words) ...w]);
    double heightOf(int i) {
      final pts = [for (final s in out.sublist(i * 3, i * 3 + 3)) ...s.points];
      return pts.map((p) => p.dy).reduce(math.max) - pts.map((p) => p.dy).reduce(math.min);
    }

    expect(heightOf(1), lessThan(40));
    expect(heightOf(1), greaterThan(20));
    expect(heightOf(3), greaterThan(14));
    expect(heightOf(3), lessThan(20));
    expect((heightOf(1) - heightOf(0)).abs(), lessThan(40 - 20));
  });

  test('the gaps between words even out and the first word stays', () {
    final starts = [100.0, 190.0, 330.0, 400.0, 560.0];
    final words = [for (final x in starts) _word(x, 300)];
    final strokes = [for (final w in words) ...w];
    List<double> gaps(List<DrawingStroke> s) => [
          for (var i = 1; i < words.length; i++) _left(s.sublist(i * 3, i * 3 + 3).expand((e) => e.points)) - _right(s.sublist(i * 3 - 3, i * 3).expand((e) => e.points)),
        ];
    final out = _applied(strokes);
    expect(_spread(gaps(out)), lessThan(_spread(gaps(strokes)) * 0.6));
    expect(_left(out.first.points), closeTo(_left(strokes.first.points), 1e-6));
    for (final g in gaps(out)) {
      expect(g, greaterThan(0));
    }
  });

  test('a big drawing, a fill, a shape and a connector stay as they are', () {
    final writing = [..._word(100, 300), ..._word(190, 300), ..._word(280, 305)];
    final drawing = DrawingStroke(color: _black, width: 2, points: [for (var i = 0; i < 40; i++) Offset(120 + i * 8.0, 100 + (i.isEven ? 0 : 6) + i * 3.0)]);
    final tall = DrawingStroke(color: _black, width: 2, points: [for (var i = 0; i < 30; i++) Offset(400 + (i.isEven ? 0 : 5), 100 + i * 10.0)]);
    final filled = DrawingStroke(color: _black, width: 2, fill: const Color(0xFFFF0000), points: [const Offset(10, 10), const Offset(60, 12), const Offset(58, 70)]);
    final out = neatenStrokes([...writing, drawing, tall, filled]);
    expect(out[writing.length], isNull);
    expect(out[writing.length + 1], isNull);
    expect(out[writing.length + 2], isNull);
    expect(out.take(writing.length).any((e) => e != null), isTrue, reason: 'the writing next to them was neatened');
  });

  test('writing that is already neat, nothing, one stroke and a dot are safe', () {
    expect(neatenStrokes(const []), isEmpty);
    final neat = [..._word(100, 300), ..._word(190, 300)];
    expect(neatenStrokes(neat).every((e) => e == null), isTrue);
    final one = [_letter(100, 300)];
    expect(neatenStrokes(one).length, 1);
    final dot = [DrawingStroke(color: _black, width: 2, points: [const Offset(5, 5), const Offset(5, 5)])];
    expect(neatenStrokes(dot).length, 1);
    final single = [DrawingStroke(color: _black, width: 2, points: [const Offset(5, 5)])];
    expect(neatenStrokes(single), [null]);
  });
}
