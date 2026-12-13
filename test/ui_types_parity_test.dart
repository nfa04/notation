import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:notation_content/src/ui_types_pure.dart' as p;

/// The content package has copies of the few types of `dart:ui` it uses (for a server, which has no `dart:ui`). Only here can the
/// copies and the real ones be had side by side, so this test holds them to doing exactly the same: every member of the copies is
/// called with random numbers and with the awkward ones (0, negative, huge, infinity, NaN) and the answer is compared bit for bit.
void main() {
  final rnd = math.Random(20261213);
  final specials = <double>[0, -0.0, 1, -1, 0.5, 1e-9, 1e9, -1e9, double.infinity, double.negativeInfinity, double.nan, 3.0000001, 255, 0.03928];
  double any() => rnd.nextInt(4) == 0 ? specials[rnd.nextInt(specials.length)] : (rnd.nextDouble() - 0.5) * math.pow(10, rnd.nextInt(6)).toDouble();
  double fin() => (rnd.nextDouble() - 0.5) * 2000;
  double t() => [0.0, 1.0, 0.5, -0.3, 1.7, rnd.nextDouble()][rnd.nextInt(6)];

  // two numbers are the same when they are equal or both NaN (and a zero has the same sign)
  bool same(num a, num b) => a is int || b is int ? a == b : (a.isNaN && b.isNaN) || (a == b && (a != 0 || (1 / a) == (1 / b)));

  void sameOffset(p.Offset a, ui.Offset b, String what) {
    expect(same(a.dx, b.dx) && same(a.dy, b.dy), isTrue, reason: '$what: ${a.dx},${a.dy} vs ${b.dx},${b.dy}');
  }

  void sameSize(p.Size a, ui.Size b, String what) {
    expect(same(a.width, b.width) && same(a.height, b.height), isTrue, reason: '$what: ${a.width},${a.height} vs ${b.width},${b.height}');
  }

  void sameRect(p.Rect a, ui.Rect b, String what) {
    expect(same(a.left, b.left) && same(a.top, b.top) && same(a.right, b.right) && same(a.bottom, b.bottom), isTrue, reason: '$what: $a vs $b');
  }

  void sameColor(p.Color a, ui.Color b, String what) {
    expect(same(a.a, b.a) && same(a.r, b.r) && same(a.g, b.g) && same(a.b, b.b), isTrue, reason: '$what: $a vs $b');
  }

  group('Offset', () {
    test('every member answers like the real one', () {
      for (var i = 0; i < 3000; i++) {
        final ax = any(), ay = any(), bx = any(), by = any(), k = any(), kk = any();
        final a = p.Offset(ax, ay), b = p.Offset(bx, by), ra = ui.Offset(ax, ay), rb = ui.Offset(bx, by);
        expect(same(a.dx, ra.dx) && same(a.dy, ra.dy), isTrue);
        expect(same(a.distance, ra.distance), isTrue, reason: 'distance $ax $ay');
        expect(same(a.distanceSquared, ra.distanceSquared), isTrue);
        expect(same(a.direction, ra.direction), isTrue);
        expect(a.isFinite, ra.isFinite);
        expect(a.isInfinite, ra.isInfinite);
        sameOffset(a + b, ra + rb, '+');
        sameOffset(a - b, ra - rb, '-');
        sameOffset(-a, -ra, 'unary -');
        sameOffset(a * k, ra * k, '*');
        sameOffset(a / k, ra / k, '/');
        sameOffset(a.scale(k, kk), ra.scale(k, kk), 'scale');
        sameOffset(a.translate(k, kk), ra.translate(k, kk), 'translate');
        expect(a == b, ra == rb);
        expect(a == a, ra == ra);
        expect(a < b, ra < rb);
        expect(a <= b, ra <= rb);
        expect(a > b, ra > rb);
        expect(a >= b, ra >= rb);
        final tt = t();
        sameOffset(p.Offset.lerp(a, b, tt)!, ui.Offset.lerp(ra, rb, tt)!, 'lerp');
        sameOffset(p.Offset.lerp(null, b, tt)!, ui.Offset.lerp(null, rb, tt)!, 'lerp from null');
        sameOffset(p.Offset.lerp(a, null, tt)!, ui.Offset.lerp(ra, null, tt)!, 'lerp to null');
        expect(p.Offset.lerp(null, null, tt), isNull);
        sameOffset(p.Offset.fromDirection(ax, ay), ui.Offset.fromDirection(ax, ay), 'fromDirection');
        sameOffset(p.Offset.fromDirection(ax), ui.Offset.fromDirection(ax), 'fromDirection 1');
        final s = p.Size(bx, by), rs = ui.Size(bx, by);
        final r = a & s, rr = ra & rs;
        sameRect(r, rr, '&');
      }
      // the integer-division and remainder operators on finite numbers (the real ones throw on NaN and infinity)
      for (var i = 0; i < 500; i++) {
        final x = fin(), y = fin(), k = fin() + 0.37;
        sameOffset(p.Offset(x, y) ~/ k, ui.Offset(x, y) ~/ k, '~/');
        sameOffset(p.Offset(x, y) % k, ui.Offset(x, y) % k, '%');
      }
    });

    test('the constants and the text', () {
      sameOffset(p.Offset.zero, ui.Offset.zero, 'zero');
      sameOffset(p.Offset.infinite, ui.Offset.infinite, 'infinite');
      expect(p.Offset(1.25, -3.75).toString(), ui.Offset(1.25, -3.75).toString());
      expect(p.Offset(1.25, -3.75).hashCode, p.Offset(1.25, -3.75).hashCode);
      expect(const p.Offset(1, 2) == const p.Offset(1, 2), isTrue);
    });
  });

  group('Size', () {
    test('every member answers like the real one', () {
      for (var i = 0; i < 3000; i++) {
        final w = any(), h = any(), w2 = any(), h2 = any(), k = any();
        final a = p.Size(w, h), ra = ui.Size(w, h);
        final b = p.Size(w2, h2), rb = ui.Size(w2, h2);
        final o = p.Offset(w2, h2), ro = ui.Offset(w2, h2);
        expect(same(a.width, ra.width) && same(a.height, ra.height), isTrue);
        expect(same(a.aspectRatio, ra.aspectRatio), isTrue, reason: 'aspectRatio $w $h');
        expect(a.isEmpty, ra.isEmpty);
        expect(a.isFinite, ra.isFinite);
        expect(a.isInfinite, ra.isInfinite);
        expect(same(a.shortestSide, ra.shortestSide), isTrue);
        expect(same(a.longestSide, ra.longestSide), isTrue);
        sameSize(a.flipped, ra.flipped, 'flipped');
        sameSize(a * k, ra * k, '*');
        sameSize(a / k, ra / k, '/');
        sameSize(a + o, ra + ro, 'Size + Offset');
        sameOffset((a - b) as p.Offset, (ra - rb) as ui.Offset, 'Size - Size');
        sameSize((a - o) as p.Size, (ra - ro) as ui.Size, 'Size - Offset');
        expect(a == b, ra == rb);
        expect(a < b, ra < rb);
        expect(a >= b, ra >= rb);
        expect(a.contains(o), ra.contains(ro));
        sameOffset(a.topLeft(o), ra.topLeft(ro), 'topLeft');
        sameOffset(a.topCenter(o), ra.topCenter(ro), 'topCenter');
        sameOffset(a.topRight(o), ra.topRight(ro), 'topRight');
        sameOffset(a.centerLeft(o), ra.centerLeft(ro), 'centerLeft');
        sameOffset(a.center(o), ra.center(ro), 'center');
        sameOffset(a.centerRight(o), ra.centerRight(ro), 'centerRight');
        sameOffset(a.bottomLeft(o), ra.bottomLeft(ro), 'bottomLeft');
        sameOffset(a.bottomCenter(o), ra.bottomCenter(ro), 'bottomCenter');
        sameOffset(a.bottomRight(o), ra.bottomRight(ro), 'bottomRight');
        final tt = t();
        sameSize(p.Size.lerp(a, b, tt)!, ui.Size.lerp(ra, rb, tt)!, 'lerp');
        sameSize(p.Size.lerp(null, b, tt)!, ui.Size.lerp(null, rb, tt)!, 'lerp from null');
        sameSize(p.Size.lerp(a, null, tt)!, ui.Size.lerp(ra, null, tt)!, 'lerp to null');
        sameSize(p.Size.square(w), ui.Size.square(w), 'square');
        sameSize(p.Size.fromWidth(w), ui.Size.fromWidth(w), 'fromWidth');
        sameSize(p.Size.fromHeight(h), ui.Size.fromHeight(h), 'fromHeight');
        sameSize(p.Size.fromRadius(w), ui.Size.fromRadius(w), 'fromRadius');
        sameSize(p.Size.copy(a), ui.Size.copy(ra), 'copy');
      }
      sameSize(p.Size.zero, ui.Size.zero, 'zero');
      sameSize(p.Size.infinite, ui.Size.infinite, 'infinite');
      expect(p.Size(1.25, 7).toString(), ui.Size(1.25, 7).toString());
    });
  });

  group('Rect', () {
    test('every member answers like the real one', () {
      for (var i = 0; i < 3000; i++) {
        final l = any(), tp = any(), r = any(), bt = any(), d = any(), dx = any(), dy = any();
        final a = p.Rect.fromLTRB(l, tp, r, bt), ra = ui.Rect.fromLTRB(l, tp, r, bt);
        final l2 = any(), t2 = any(), r2 = any(), b2 = any();
        final b = p.Rect.fromLTRB(l2, t2, r2, b2), rb = ui.Rect.fromLTRB(l2, t2, r2, b2);
        final o = p.Offset(dx, dy), ro = ui.Offset(dx, dy);
        expect(same(a.width, ra.width) && same(a.height, ra.height), isTrue);
        sameSize(a.size, ra.size, 'size');
        expect(a.isEmpty, ra.isEmpty);
        expect(a.isFinite, ra.isFinite);
        expect(a.isInfinite, ra.isInfinite);
        expect(a.hasNaN, ra.hasNaN);
        expect(same(a.shortestSide, ra.shortestSide), isTrue);
        expect(same(a.longestSide, ra.longestSide), isTrue);
        sameRect(a.shift(o), ra.shift(ro), 'shift');
        sameRect(a.translate(dx, dy), ra.translate(dx, dy), 'translate');
        sameRect(a.inflate(d), ra.inflate(d), 'inflate');
        sameRect(a.deflate(d), ra.deflate(d), 'deflate');
        sameRect(a.intersect(b), ra.intersect(rb), 'intersect');
        sameRect(a.expandToInclude(b), ra.expandToInclude(rb), 'expandToInclude');
        expect(a.overlaps(b), ra.overlaps(rb));
        expect(a.contains(o), ra.contains(ro));
        expect(a == b, ra == rb);
        expect(a == p.Rect.fromLTRB(l, tp, r, bt), ra == ui.Rect.fromLTRB(l, tp, r, bt));
        sameOffset(a.topLeft, ra.topLeft, 'topLeft');
        sameOffset(a.topCenter, ra.topCenter, 'topCenter');
        sameOffset(a.topRight, ra.topRight, 'topRight');
        sameOffset(a.centerLeft, ra.centerLeft, 'centerLeft');
        sameOffset(a.center, ra.center, 'center');
        sameOffset(a.centerRight, ra.centerRight, 'centerRight');
        sameOffset(a.bottomLeft, ra.bottomLeft, 'bottomLeft');
        sameOffset(a.bottomCenter, ra.bottomCenter, 'bottomCenter');
        sameOffset(a.bottomRight, ra.bottomRight, 'bottomRight');
        final tt = t();
        sameRect(p.Rect.lerp(a, b, tt)!, ui.Rect.lerp(ra, rb, tt)!, 'lerp');
        sameRect(p.Rect.lerp(null, b, tt)!, ui.Rect.lerp(null, rb, tt)!, 'lerp from null');
        sameRect(p.Rect.lerp(a, null, tt)!, ui.Rect.lerp(ra, null, tt)!, 'lerp to null');
        sameRect(p.Rect.fromLTWH(l, tp, d, dx), ui.Rect.fromLTWH(l, tp, d, dx), 'fromLTWH');
        sameRect(p.Rect.fromCenter(center: o, width: d, height: l), ui.Rect.fromCenter(center: ro, width: d, height: l), 'fromCenter');
        sameRect(p.Rect.fromCircle(center: o, radius: d), ui.Rect.fromCircle(center: ro, radius: d), 'fromCircle');
        sameRect(p.Rect.fromPoints(o, p.Offset(l, tp)), ui.Rect.fromPoints(ro, ui.Offset(l, tp)), 'fromPoints');
      }
      sameRect(p.Rect.zero, ui.Rect.zero, 'zero');
      sameRect(p.Rect.largest, ui.Rect.largest, 'largest');
      expect(const p.Rect.fromLTRB(1.25, 2, 3, 4).toString(), const ui.Rect.fromLTRB(1.25, 2, 3, 4).toString());
    });

    test('a record pattern reads the edges', () {
      final p.Rect a = p.Rect.fromLTRB(1, 2, 3, 4);
      final ui.Rect b = ui.Rect.fromLTRB(1, 2, 3, 4);
      final p.Rect(:left, :top, :right, :bottom) = a;
      final ui.Rect(left: left2, top: top2, right: right2, bottom: bottom2) = b;
      expect([left, top, right, bottom], [left2, top2, right2, bottom2]);
    });
  });

  group('Color', () {
    int u32() => rnd.nextInt(1 << 32);

    test('every member answers like the real one', () {
      final fixed = <int>[0, 0xFFFFFFFF, 0xFF000000, 0x00FFFFFF, 0x80808080, 0xFF0A0B0C, 0x66FFEB3B, 0x03030303];
      for (var i = 0; i < 4000; i++) {
        final v = i < fixed.length ? fixed[i] : u32(), w = u32();
        final a = p.Color(v), ra = ui.Color(v), b = p.Color(w), rb = ui.Color(w);
        sameColor(a, ra, 'Color(int)');
        expect(a.toARGB32(), ra.toARGB32());
        // ignore: deprecated_member_use
        expect(a.value, ra.value);
        // ignore: deprecated_member_use
        expect(a.alpha, ra.alpha);
        // ignore: deprecated_member_use
        expect(a.red, ra.red);
        // ignore: deprecated_member_use
        expect(a.green, ra.green);
        // ignore: deprecated_member_use
        expect(a.blue, ra.blue);
        // ignore: deprecated_member_use
        expect(same(a.opacity, ra.opacity), isTrue);
        expect(same(a.computeLuminance(), ra.computeLuminance()), isTrue, reason: 'luminance of $v');
        expect(a == b, ra == rb);
        expect(a == p.Color(v), ra == ui.Color(v));
        final x = fin().abs() / 2000, y = fin().abs() / 2000, z = fin().abs() / 2000, q = fin().abs() / 2000;
        sameColor(p.Color.from(alpha: x, red: y, green: z, blue: q), ui.Color.from(alpha: x, red: y, green: z, blue: q), 'Color.from');
        sameColor(a.withValues(alpha: x), ra.withValues(alpha: x), 'withValues alpha');
        sameColor(a.withValues(alpha: x, red: y, green: z, blue: q), ra.withValues(alpha: x, red: y, green: z, blue: q), 'withValues all');
        sameColor(a.withValues(), ra.withValues(), 'withValues none');
        sameColor(a.withValues(alpha: a.a * 0.37), ra.withValues(alpha: ra.a * 0.37), 'withValues scaled');
        sameColor(p.Color.alphaBlend(a, b), ui.Color.alphaBlend(ra, rb), 'alphaBlend');
        sameColor(p.Color.alphaBlend(a, const p.Color(0xFFFFFFFF)), ui.Color.alphaBlend(ra, const ui.Color(0xFFFFFFFF)), 'alphaBlend over white');
        final tt = t();
        sameColor(p.Color.lerp(a, b, tt)!, ui.Color.lerp(ra, rb, tt)!, 'lerp');
        sameColor(p.Color.lerp(null, b, tt)!, ui.Color.lerp(null, rb, tt)!, 'lerp from null');
        sameColor(p.Color.lerp(a, null, tt)!, ui.Color.lerp(ra, null, tt)!, 'lerp to null');
        expect(p.Color.lerp(null, null, tt), isNull);
        final n = rnd.nextInt(256), n2 = rnd.nextInt(256), n3 = rnd.nextInt(256), n4 = rnd.nextInt(256);
        sameColor(p.Color.fromARGB(n, n2, n3, n4), ui.Color.fromARGB(n, n2, n3, n4), 'fromARGB');
        sameColor(p.Color.fromRGBO(n2, n3, n4, x.clamp(0, 1)), ui.Color.fromRGBO(n2, n3, n4, x.clamp(0, 1)), 'fromRGBO');
        sameColor(a.withAlpha(n), ra.withAlpha(n), 'withAlpha');
        // ignore: deprecated_member_use
        sameColor(a.withOpacity(x.clamp(0, 1)), ra.withOpacity(x.clamp(0, 1)), 'withOpacity');
        sameColor(a.withRed(n), ra.withRed(n), 'withRed');
        sameColor(a.withGreen(n), ra.withGreen(n), 'withGreen');
        sameColor(a.withBlue(n), ra.withBlue(n), 'withBlue');
        expect(p.Color.getAlphaFromOpacity(x), ui.Color.getAlphaFromOpacity(x));
      }
    });

    test('the string form is the same bar the colour space', () {
      // (the real one also names the colour space; the copy only has sRGB)
      expect(const ui.Color(0xFF123456).toString().replaceAll(', colorSpace: ColorSpace.sRGB', ''), const p.Color(0xFF123456).toString());
    });
  });

  test('BlendMode has the same values in the same order', () {
    expect(p.BlendMode.values.map((e) => e.name).toList(), ui.BlendMode.values.map((e) => e.name).toList());
    for (final m in p.BlendMode.values) {
      expect(m.index, ui.BlendMode.values.byName(m.name).index);
    }
  });
}
