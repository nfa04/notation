
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/work_check.dart';
import 'package:notes/margin/margin_work.dart';

const _bounds = Rect.fromLTWH(100, 100, 200, 40);

WorkLine _line(int n, WorkVerdict v, {Set<String> depends = const {}, bool judged = true}) =>
    WorkLine(number: n, page: 0, bounds: _bounds, block: 'k$n', read: 'x = $n', verdict: v, depends: depends, judged: judged);

void main() {
  test('a mark goes when its line, or a line it rests on, changes', () {
    var there = {'k1', 'k2', 'k3'};
    final marks = WorkMarks(lines: (page) => {for (final k in there) k: _bounds}, changed: () {});
    marks.show(0, WorkResult([_line(1, WorkVerdict.right), _line(2, WorkVerdict.wrong), _line(3, WorkVerdict.carried, depends: {'k2'}), _line(4, WorkVerdict.unsure, judged: false)]));
    expect(marks.marks().map((m) => m.block), ['k1', 'k2', 'k3'], reason: 'a line nothing judged has no mark');
    there = {'k1', 'k3'};
    expect(marks.marks().map((m) => m.block), ['k1']);
    marks.clear();
    expect(marks.marks(), isEmpty);
  });

  testWidgets('the list says who judged each line, and a tap gives the line back', (tester) async {
    WorkLine? tapped;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 320,
          child: WorkResultList(WorkResult([_line(1, WorkVerdict.right), _line(2, WorkVerdict.carried)], 'Line 1 is right.'), onTapLine: (l) => tapped = l),
        ),
      ),
    ));
    expect(find.text('Line 1 is right.'), findsOneWidget);
    expect(find.text('Carries on the mistake'), findsOneWidget);
    expect(find.text('Checker'), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('work-row-2')));
    expect(tapped?.number, 2);
  });
}
