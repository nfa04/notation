import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ink/ink_predictor.dart';

/// Samples at 120 Hz along [at] (seconds -> position).
InkPredictor fed(Offset Function(double t) at, {double to = 0.05, double rate = 120}) {
  final p = InkPredictor();
  for (var t = 0.0; t <= to + 1e-9; t += 1 / rate) {
    p.add(at(t), Duration(microseconds: (t * 1e6).round()));
  }
  return p;
}

double reachOf(InkPredictor p, Offset last, {double maxLength = 100}) {
  final g = p.predict(maxLength: maxLength);
  return g.isEmpty ? 0 : (g.last.at - last).distance;
}

void main() {
  test('a straight line at constant speed is predicted along the line, as far as the horizon', () {
    final p = fed((t) => Offset(600 * t, 100 + 300 * t));
    final last = Offset(600 * 0.05, 100 + 300 * 0.05);
    final g = p.predict(maxLength: 100);
    expect(g, isNotEmpty);
    // 1.5 frames of 16.667 ms at 670.8 px/s is about 16.8 px
    final speed = math.sqrt(600 * 600 + 300 * 300);
    expect((g.last.at - last).distance, closeTo(speed * 1.5 / 60, 1.0));
    // on the line (direction of the pen)
    final d = (g.last.at - last) / (g.last.at - last).distance;
    expect(d.dx, closeTo(600 / speed, 0.02));
    expect(d.dy, closeTo(300 / speed, 0.02));
    // nearest first
    expect((g.first.at - last).distance, lessThan((g.last.at - last).distance));
  });

  test('a circle is predicted close to where the pen goes', () {
    const r = 200.0, w = 4.0; // rad/s
    Offset on(double t) => Offset(300 + r * math.cos(w * t), 300 + r * math.sin(w * t));
    final p = fed(on, to: 0.1);
    final g = p.predict(maxLength: 100);
    expect(g, isNotEmpty);
    final truth = on(0.1 + 1.5 / 60);
    expect((g.last.at - truth).distance, lessThan(2.0));
  });

  test('slowing down shortens the tail', () {
    final steady = fed((t) => Offset(600 * t, 0));
    final slowing = fed((t) => Offset(600 * (t - 4 * t * t), 0));
    final a = reachOf(steady, Offset(600 * 0.05, 0));
    final b = reachOf(slowing, Offset(600 * (0.05 - 4 * 0.05 * 0.05), 0));
    expect(b, greaterThan(0));
    expect(b, lessThan(a));
  });

  test('a pen that stops leaves no tail, and a slow one neither', () {
    final stopped = fed((t) => Offset(600 * math.min(t, 0.02), 0));
    expect(stopped.predict(), isEmpty);
    expect(fed((t) => Offset(10 * t, 0)).predict(), isEmpty);
  });

  test('a sharp turn leaves no tail', () {
    final p = InkPredictor();
    var at = const Offset(0, 0);
    var i = 0;
    for (; i < 5; i++) {
      p.add(at, Duration(milliseconds: i * 8));
      at += const Offset(6, 0);
    }
    for (var k = 0; k < 2; k++, i++) {
      p.add(at, Duration(milliseconds: i * 8));
      at += const Offset(0, 6);
    }
    expect(p.predict(), isEmpty);
  });

  test('the cap is respected', () {
    final p = fed((t) => Offset(3000 * t, 0));
    expect(reachOf(p, Offset(3000 * 0.05, 0), maxLength: 5), closeTo(5, 1e-6));
    expect(reachOf(p, Offset(3000 * 0.05, 0), maxLength: 20), lessThanOrEqualTo(20 + 1e-6));
    expect(p.predict(maxLength: 0), isEmpty);
  });

  test('frames 0 predicts nothing, more frames reach further', () {
    final p = fed((t) => Offset(600 * t, 0));
    p.frames = 0;
    expect(p.predict(), isEmpty);
    p.frames = 1;
    final one = reachOf(p, Offset(30, 0));
    p.frames = 2;
    expect(reachOf(p, Offset(30, 0)), closeTo(one * 2, 0.5));
  });

  test('duplicate timestamps and zero time between samples are safe', () {
    final p = InkPredictor();
    for (var i = 0; i < 10; i++) {
      p.add(Offset(i * 5.0, 0), Duration.zero);
    }
    expect(p.length, 1);
    expect(p.predict(), isEmpty);
    // the same time twice in a moving line: the later sample wins, nothing is NaN
    final q = InkPredictor();
    for (var i = 0; i < 8; i++) {
      q.add(Offset(i * 8.0, 0), Duration(milliseconds: i * 8));
      q.add(Offset(i * 8.0 + 1, 0), Duration(milliseconds: i * 8));
    }
    for (final g in q.predict()) {
      expect(g.at.dx.isFinite && g.at.dy.isFinite, isTrue);
    }
    // time going backwards is ignored
    q.add(const Offset(0, 0), const Duration(milliseconds: 1));
    expect(q.predict().every((g) => g.at.dx.isFinite), isTrue);
  });

  test('the pressure carries the last value, and reset forgets everything', () {
    final p = InkPredictor();
    for (var i = 0; i < 8; i++) {
      p.add(Offset(i * 8.0, 0), Duration(milliseconds: i * 8), pressure: i == 7 ? 0.8 : 0.3);
    }
    final g = p.predict();
    expect(g, isNotEmpty);
    expect(g.every((x) => x.pressure == 0.8), isTrue);
    p.reset();
    expect(p.length, 0);
    expect(p.predict(), isEmpty);
  });
}
