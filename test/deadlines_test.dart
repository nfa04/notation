import 'package:flutter_test/flutter_test.dart';
import 'package:notes/review/course.dart';
import 'package:notes/review/deadlines.dart';
import 'package:notes/review/grades.dart';

void main() {
  Assessment part(String id, DateTime? due, {double? grade}) => Assessment(id: id, name: id, due: due, grade: grade);
  Course course(List<Assessment> parts) => Course(folderId: 'f', parts: parts);

  test('the dated parts without a grade are the deadlines, the soonest first', () {
    final all = deadlinesOf([
      course([part('later', DateTime(2027, 2, 20)), part('undated', null), part('graded', DateTime(2027, 2, 1), grade: 80)]),
      course([part('sooner', DateTime(2027, 2, 3)), part('mock-1', DateTime(2027, 2, 2))]),
    ]);
    expect(all.map((d) => d.part.id), ['sooner', 'later']);
  });

  test('days are calendar days: at midnight and over a clock change', () {
    expect(daysUntil(DateTime(2027, 3, 1), DateTime(2027, 3, 1, 23, 59)), 0);
    expect(daysUntil(DateTime(2027, 3, 1), DateTime(2027, 2, 28, 23, 59)), 1);
    expect(daysUntil(DateTime(2027, 3, 1, 14), DateTime(2027, 3, 1)), 0);
    // (the clocks go forward on 28 March and back on 31 October 2027 in Europe: those days are 23 and 25 hours long)
    expect(daysUntil(DateTime(2027, 3, 29), DateTime(2027, 3, 28)), 1);
    expect(daysUntil(DateTime(2027, 4, 2), DateTime(2027, 3, 26)), 7);
    expect(daysUntil(DateTime(2027, 11, 1), DateTime(2027, 10, 31)), 1);
    expect([for (final n in [0, 1, 5, -1, -3]) dueWords(n)], ['today', 'tomorrow', 'in 5 days', 'yesterday', '3 days ago']);
  });

  test('due next: the next four, past ones for two weeks only and never more than two of them', () {
    final now = DateTime(2027, 3, 20, 12);
    final all = deadlinesOf([
      course([
        part('long-ago', DateTime(2027, 3, 1)),
        part('p3', DateTime(2027, 3, 10)),
        part('p2', DateTime(2027, 3, 18)),
        part('p1', DateTime(2027, 3, 19)),
        part('today', DateTime(2027, 3, 20)),
        part('n1', DateTime(2027, 3, 21)),
        part('n2', DateTime(2027, 4, 2)),
      ]),
    ]);
    expect(dueNext(all, now).map((d) => d.part.id), ['p2', 'p1', 'today', 'n1']);
    expect(dueNext(all, DateTime(2027, 5, 1)), isEmpty);
  });
}
