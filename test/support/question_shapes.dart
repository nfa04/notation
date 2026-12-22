import 'dart:math' as math;
import 'dart:ui';

/// Pen paths for the tests of the question mark: the "?" and what looks like one, drawn through a few places in units of their height.

/// A curve through [c] (Catmull-Rom), [n] points from each to the next.
List<Offset> curve(List<Offset> c, [int n = 8]) {
  final p = [c.first, ...c, c.last];
  final out = <Offset>[];
  for (var i = 1; i < p.length - 2; i++) {
    final p0 = p[i - 1], p1 = p[i], p2 = p[i + 1], p3 = p[i + 2];
    for (var k = 0; k < n; k++) {
      final t = k / n, t2 = t * t, t3 = t2 * t;
      out.add((p1 * 2 + (p2 - p0) * t + (p0 * 2 - p1 * 5 + p2 * 4 - p3) * t2 + (p1 * 3 - p0 - p2 * 3 + p3) * t3) * 0.5);
    }
  }
  return out..add(c.last);
}

/// Straight from each of [c] to the next, [n] points each.
List<Offset> straight(List<Offset> c, [int n = 8]) => [
      for (var i = 0; i + 1 < c.length; i++)
        for (var k = 0; k < n; k++) Offset.lerp(c[i], c[i + 1], k / n)!,
      c.last,
    ];

/// [path] (in units) [size] high per unit, leaning [slant] to the right, turned [turn] degrees, its origin at [at].
List<Offset> place(List<Offset> path, {Offset at = Offset.zero, double size = 40, double slant = 0, double turn = 0}) {
  final c = math.cos(turn * math.pi / 180), s = math.sin(turn * math.pi / 180);
  return [
    for (final p in path) at + Offset(c * (p.dx + slant * (1 - p.dy)) - s * p.dy, s * (p.dx + slant * (1 - p.dy)) + c * p.dy) * size,
  ];
}

/// Hooks of question marks, as people write them (the dot goes at [dotPath]).
const hooks = <String, List<Offset>>{
  'usual': [Offset(0.02, 0.22), Offset(0.12, 0.06), Offset(0.3, 0), Offset(0.5, 0.06), Offset(0.58, 0.2), Offset(0.5, 0.36), Offset(0.34, 0.48), Offset(0.28, 0.62), Offset(0.28, 0.78)],
  'narrow': [Offset(0, 0.2), Offset(0.2, 0), Offset(0.45, 0.02), Offset(0.55, 0.18), Offset(0.45, 0.35), Offset(0.25, 0.5), Offset(0.24, 0.75)],
  'round': [Offset(0.05, 0.3), Offset(0.05, 0.12), Offset(0.25, 0), Offset(0.5, 0.05), Offset(0.6, 0.22), Offset(0.55, 0.4), Offset(0.4, 0.48), Offset(0.3, 0.58), Offset(0.3, 0.78)],
};

const dotPath = [Offset(0.28, 0.96), Offset(0.29, 0.98)];

/// What must not be taken for the hook of a question mark.
final lookAlikes = <String, List<Offset>>{
  '2': [...curve(const [Offset(0.05, 0.2), Offset(0.3, 0), Offset(0.55, 0.15), Offset(0.45, 0.4), Offset(0.2, 0.65), Offset(0, 0.82)]), ...straight(const [Offset(0, 0.82), Offset(0.6, 0.82)])],
  '2 with a loop': curve(const [Offset(0.05, 0.2), Offset(0.3, 0), Offset(0.55, 0.15), Offset(0.45, 0.4), Offset(0.05, 0.82), Offset(0, 0.7), Offset(0.15, 0.72), Offset(0.6, 0.85)]),
  '7': straight(const [Offset(0, 0.02), Offset(0.6, 0), Offset(0.25, 0.8)], 12),
  '7 with a serif': straight(const [Offset(0, 0.15), Offset(0.02, 0), Offset(0.6, 0), Offset(0.25, 0.8)], 12),
  's': curve(const [Offset(0.5, 0.1), Offset(0.25, 0), Offset(0.05, 0.2), Offset(0.3, 0.4), Offset(0.55, 0.6), Offset(0.35, 0.8), Offset(0, 0.7)]),
  ')': curve(const [Offset(0, 0), Offset(0.35, 0.2), Offset(0.45, 0.4), Offset(0.35, 0.6), Offset(0, 0.8)]),
  '>': straight(const [Offset(0, 0), Offset(0.6, 0.4), Offset(0, 0.8)], 12),
  'J': curve(const [Offset(0.4, 0), Offset(0.42, 0.3), Offset(0.4, 0.65), Offset(0.25, 0.8), Offset(0.05, 0.72), Offset(0, 0.6)]),
  '1 with a flag': straight(const [Offset(0, 0.25), Offset(0.3, 0), Offset(0.3, 0.8)], 12),
  '!': straight(const [Offset(0.3, 0), Offset(0.3, 0.8)], 20),
  'zigzag': straight(const [Offset(0, 0), Offset(0.5, 0.15), Offset(0, 0.35), Offset(0.5, 0.55), Offset(0, 0.8)]),
  'loop': curve(const [Offset(0.3, 0), Offset(0.55, 0.2), Offset(0.55, 0.6), Offset(0.3, 0.8), Offset(0.05, 0.6), Offset(0.05, 0.2), Offset(0.3, 0)]),
  'n': [...straight(const [Offset(0, 0.3), Offset(0, 0.8), Offset(0, 0.45)]), ...curve(const [Offset(0, 0.45), Offset(0.2, 0.25), Offset(0.4, 0.3), Offset(0.45, 0.5), Offset(0.45, 0.8)])],
  '9': curve(const [Offset(0.5, 0.15), Offset(0.25, 0), Offset(0.05, 0.2), Offset(0.25, 0.4), Offset(0.5, 0.2), Offset(0.5, 0.1), Offset(0.48, 0.8)]),
  'P': [...straight(const [Offset(0, 0.8), Offset(0, 0)]), ...curve(const [Offset(0, 0), Offset(0.4, 0), Offset(0.55, 0.2), Offset(0.4, 0.4), Offset(0, 0.42)])],
  '3': curve(const [Offset(0.05, 0.1), Offset(0.3, 0), Offset(0.5, 0.15), Offset(0.25, 0.38), Offset(0.55, 0.55), Offset(0.35, 0.8), Offset(0, 0.7)]),
  'f': curve(const [Offset(0.55, 0.08), Offset(0.4, 0), Offset(0.28, 0.12), Offset(0.27, 0.4), Offset(0.26, 0.8)]),
  'c': curve(const [Offset(0.5, 0.1), Offset(0.2, 0.05), Offset(0, 0.4), Offset(0.2, 0.75), Offset(0.5, 0.7)]),
  'arch': curve(const [Offset(0, 0.8), Offset(0, 0.2), Offset(0.3, 0), Offset(0.6, 0.2), Offset(0.6, 0.8)]),
};
