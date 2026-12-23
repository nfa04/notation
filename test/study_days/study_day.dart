import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind, kPrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// What the five study days (Part A of the plan) share: waiting for what real database and file work brings, and writing on the page
/// with the pen. Real IO only goes on inside [WidgetTester.runAsync], so every wait is a loop of real time and then a frame.

/// Waits until [done]; [step] is what of the day did not happen when it fails.
Future<void> waitUntil(WidgetTester tester, bool Function() done, String step, {int tries = 200}) async {
  for (var i = 0; i < tries && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(done(), isTrue, reason: step);
}

/// Waits until [finder] finds something.
Future<void> waitFor(WidgetTester tester, Finder finder, String step, {int tries = 200}) => waitUntil(tester, () => finder.evaluate().isNotEmpty, step, tries: tries);

/// Runs [work] (the database, a service) and gives what it gives. Its real IO goes on in [WidgetTester.runAsync], but it may have to wait
/// for something an editor began in the test's fake time (a write that holds the database), which only goes on with a frame: waiting
/// for it inside runAsync would wait for ever. So it is begun there, and waited for with real time and frames in turn.
Future<T> real<T>(WidgetTester tester, Future<T> Function() work, String step, {int tries = 600}) async {
  T? value;
  Object? error;
  var done = false;
  await tester.runAsync(() async {
    unawaited(work().then((v) {
      value = v;
      done = true;
    }, onError: (Object e, StackTrace s) {
      error = '$e\n$s';
      done = true;
    }));
  });
  await waitUntil(tester, () => done, step, tries: tries);
  if (error != null) fail('$step: $error');
  return value as T;
}

/// Taps [finder] once it can be hit: a panel or a bar slides in from the side and is found a while before it is there.
Future<void> tapWhenThere(WidgetTester tester, Finder finder, String step) async {
  await waitFor(tester, finder.hitTestable(), step);
  await tester.tap(finder);
}

/// Waits until what [read] reads (from the database) is [ok], and gives it back.
Future<T> waitStored<T>(WidgetTester tester, Future<T> Function() read, bool Function(T value) ok, String step, {int tries = 150}) async {
  late T value;
  for (var i = 0; i < tries; i++) {
    value = await real(tester, read, step);
    if (ok(value)) return value;
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(ok(value), isTrue, reason: '$step (last read: $value)');
  return value;
}

/// A screen of [size] for the rest of the test.
void screen(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// Where the point [p] of the first page (800 wide) is on the screen.
Offset onPage(WidgetTester tester, Offset p, {int page = 0}) {
  final found = find.byKey(ValueKey('page-$page'));
  // (the width as it is on the screen: a page may be drawn smaller or larger than it is laid out)
  return tester.getTopLeft(found) + p * ((tester.getTopRight(found).dx - tester.getTopLeft(found).dx) / 800);
}

var _pointer = 100;

/// One line written through [points] of the page.
Future<void> penLine(WidgetTester tester, List<Offset> points, {PointerDeviceKind kind = PointerDeviceKind.stylus, int page = 0}) async {
  final p = _pointer++;
  Offset at(Offset o) => onPage(tester, o, page: page);
  await tester.sendEventToBinding(PointerDownEvent(pointer: p, position: at(points.first), kind: kind, buttons: kPrimaryButton));
  for (final point in points.skip(1)) {
    await tester.sendEventToBinding(PointerMoveEvent(pointer: p, position: at(point), kind: kind, buttons: kPrimaryButton));
  }
  await tester.sendEventToBinding(PointerUpEvent(pointer: p, position: at(points.last), kind: kind));
  await tester.pump();
}

/// A "word" of [n] letters written with the pen, starting at [from] on the page.
Future<void> penWord(WidgetTester tester, Offset from, {int n = 4}) async {
  for (var i = 0; i < n; i++) {
    await penLine(tester, [for (var k = 0; k < 8; k++) from + Offset(i * 20 + 2.0 * k, k.isEven ? 0 : 22)]);
  }
}

const lassoTooltip = 'Lasso: draw around drawings, text boxes and pictures to select them';

/// Draws the lasso around [area] of the first page (the editor is in draw mode and the lasso is picked).
/// Where a pen has written, fingers scroll the page: the lasso is then drawn with the pen ([kind]).
Future<void> lassoAround(WidgetTester tester, Rect area, {PointerDeviceKind kind = PointerDeviceKind.touch}) async {
  final g = await tester.startGesture(onPage(tester, area.topLeft), kind: kind);
  for (final p in [area.topRight, area.bottomRight, area.bottomLeft, area.topLeft + const Offset(0, 5)]) {
    await g.moveTo(onPage(tester, p));
    await tester.pump();
  }
  await g.up();
  await tester.pumpAndSettle();
}
