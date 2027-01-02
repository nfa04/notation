import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/replay/replay_timeline.dart';
import 'package:notes/screens/replay_screen.dart';

DrawingStroke _line(String id, {int points = 20, double x = 0}) => DrawingStroke(id: id, color: Colors.black, width: 2, points: [for (var i = 0; i < points; i++) Offset(x + i.toDouble(), i * 2.0)]);

void main() {
  test('the order is the stored order: pages ascending, each page as drawn', () {
    final a = _line('a'), b = _line('b'), c = _line('c');
    final lines = replayLinesOf({1: [c], 0: [a, b]});
    expect([for (final (p, s) in lines) '$p${s.id}'], ['0a', '0b', '1c']);
    final t = ReplayTimeline.build(lines);
    expect(t.steps.map((s) => s.stroke.id), ['a', 'b', 'c']);
    for (var i = 1; i < t.length; i++) {
      expect(t.steps[i].startMs, greaterThanOrEqualTo(t.steps[i - 1].endMs));
    }
    expect(t.steps.first.startMs, 0);
    expect(t.totalMs, t.steps.last.endMs);
  });

  test('empty lines are left out and an empty note gives an empty timeline', () {
    expect(replayLinesOf({0: [DrawingStroke(color: Colors.black, width: 1, points: const [])]}), isEmpty);
    expect(ReplayTimeline.build(const []).length, 0);
    expect(ReplayTimeline.build(const []).totalMs, 0);
  });

  test('sound marks give the times; lines between two marks are spread between them; a mark going back rises', () {
    final l = [for (final id in ['a', 'b', 'c', 'd', 'e']) (0, _line(id, points: 5))];
    final t = ReplayTimeline.build(l, anchorsMs: {'b': 10000, 'd': 20000});
    expect(t.steps[1].startMs - t.steps[0].startMs, greaterThanOrEqualTo(0));
    expect(t.steps[3].startMs - t.steps[1].startMs, 10000);
    expect(t.steps[2].startMs - t.steps[1].startMs, 5000);
    expect(t.steps[4].startMs, greaterThan(t.steps[3].startMs));
    final back = ReplayTimeline.build(l, anchorsMs: {'b': 9000, 'c': 100});
    expect(back.steps[2].startMs, greaterThanOrEqualTo(back.steps[1].startMs));
  });

  test('the scrubber position maps to the number of lines and back', () {
    final t = ReplayTimeline.build([for (var i = 0; i < 10; i++) (0, _line('s$i'))]);
    expect(t.countAtFraction(0), 1, reason: 'the first line starts at 0');
    expect(t.countAt(-1), 0);
    expect(t.countAtFraction(1), 10);
    expect(t.countAtFraction(0.5), inInclusiveRange(5, 6));
    expect(t.msAtFraction(1), t.totalMs);
    expect(t.msAtFraction(2), t.totalMs, reason: 'clamped');
    expect(t.fractionAt(t.totalMs ~/ 2), closeTo(0.5, 0.001));
    var last = 0;
    for (var f = 0.0; f <= 1.0; f += 0.05) {
      final n = t.countAtFraction(f);
      expect(n, greaterThanOrEqualTo(last));
      last = n;
    }
    expect(t.progressOf(0, t.steps[0].endMs), 1);
    expect(t.progressOf(1, t.steps[1].startMs), 0);
    expect(t.progressOf(1, (t.steps[1].startMs + t.steps[1].endMs) ~/ 2), closeTo(0.5, 0.01));
  });

  test('skip pauses shortens long waits and nothing else', () {
    final l = [for (final id in ['a', 'b', 'c']) (0, _line(id, points: 5))];
    final anchors = {'a': 0, 'b': 600000, 'c': 600500};
    final slow = ReplayTimeline.build(l, anchorsMs: anchors);
    final fast = ReplayTimeline.build(l, anchorsMs: anchors, skipPauses: true);
    expect(slow.totalMs, greaterThan(600000));
    expect(fast.steps[1].startMs - fast.steps[0].endMs, ReplayTimeline.defaultShortPauseMs);
    expect(fast.totalMs, lessThan(5000));
    expect(fast.steps[2].startMs - fast.steps[1].startMs, slow.steps[2].startMs - slow.steps[1].startMs, reason: 'a short wait is kept');
    // without long waits the two are the same
    final plain = [for (var i = 0; i < 4; i++) (0, _line('p$i'))];
    expect(ReplayTimeline.build(plain, skipPauses: true).totalMs, ReplayTimeline.build(plain).totalMs);
  });

  test('the part of a line is a copy and the line is untouched', () {
    final s = _line('x', points: 10);
    s.pressures = List.filled(10, 100);
    final half = partOfStroke(s, 0.5);
    expect(half.points.length, 5);
    expect(half.pressures!.length, 5);
    expect(s.points.length, 10);
    expect(s.pressures!.length, 10);
  });

  testWidgets('a replay plays, the scrubber and speed work, and the note is unchanged afterwards', (tester) async {
    final strokes = {
      0: [_line('a'), _line('b', x: 40)],
      1: [_line('c')],
    };
    String fingerprint() => [for (final e in strokes.entries) for (final s in e.value) '${e.key}${s.id}${s.points.length}${s.points.first}${s.points.last}${s.stamp}${s.color}${s.width}'].join('|');
    final before = fingerprint();
    await tester.pumpWidget(MaterialApp(home: ReplayScreen(lines: replayLinesOf(strokes))));
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byKey(const ValueKey('replay-speed-10')));
    await tester.tap(find.byKey(const ValueKey('replay-skip-pauses')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('3 / 3'), findsOneWidget);
    final slider = tester.widget<Slider>(find.byKey(const ValueKey('replay-scrubber')));
    expect(slider.value, 1.0);
    await tester.tap(find.byKey(const ValueKey('replay-play'))); // starts again from the beginning
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('replay-play'))); // pause
    await tester.pump();
    final bar = tester.getRect(find.byKey(const ValueKey('replay-scrubber')));
    await tester.tapAt(Offset(bar.left + 24, bar.center.dy)); // the left end of the bar
    await tester.pump();
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.tapAt(Offset(bar.right - 24, bar.center.dy)); // the right end
    await tester.pump();
    expect(find.text('3 / 3'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(fingerprint(), before);
    expect(strokes[0]!.length, 2);
  });

  testWidgets('an empty note says so', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ReplayScreen(lines: [])));
    expect(find.text('There is no writing to replay yet.'), findsOneWidget);
  });
}
