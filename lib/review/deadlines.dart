import '../l10n/language.dart';
import 'course.dart';
import 'grades.dart';

/// The dated graded parts of the courses, as the calendar, the dashboard and the sheet of a deadline show them. Pure: nothing here is
/// kept, all of it is read from the courses.
class Deadline {
  final Course course;
  final Assessment part;

  const Deadline(this.course, this.part);

  /// When it is due (midnight when no time of day is said).
  DateTime get due => part.due!;

  /// Whether a time of day is said.
  bool get timed => due.hour != 0 || due.minute != 0;
}

/// The id of a part that a practice exam wrote into its course: it is a result, not a deadline.
bool isPracticePart(Assessment p) => p.id.startsWith('mock-');

/// The graded parts with a date and no grade yet, the soonest first (those the course header calls "Next up", and the past ones).
List<Deadline> deadlinesOf(Iterable<Course> courses) => [
      for (final c in courses)
        for (final p in c.parts)
          if (p.due != null && p.gradeOn(c.scale) == null && !isPracticePart(p)) Deadline(c, p),
    ]..sort((a, b) {
        final byDay = a.due.compareTo(b.due);
        return byDay != 0 ? byDay : a.part.name.compareTo(b.part.name);
      });

/// The calendar days from [now] to [due] (negative: past). Counted in UTC, so a clock change makes no day longer or shorter.
int daysUntil(DateTime due, DateTime now) => DateTime.utc(due.year, due.month, due.day).difference(DateTime.utc(now.year, now.month, now.day)).inDays;

/// How long a part that is over and has no grade stays in "Due next".
const overdueShownDays = 14;

/// The next few of [all] (sorted, see [deadlinesOf]): at most [max], of which at most [maxOverdue] that are past (the latest ones),
/// so that they never push out what is still to come.
List<Deadline> dueNext(List<Deadline> all, DateTime now, {int max = 4, int maxOverdue = 2}) {
  final past = [for (final d in all) if (daysUntil(d.due, now) case final n when n < 0 && n >= -overdueShownDays) d];
  final recent = past.length > maxOverdue ? past.sublist(past.length - maxOverdue) : past;
  return [...recent, for (final d in all) if (daysUntil(d.due, now) >= 0) d].take(max).toList();
}

/// "today", "tomorrow", "in 5 days", "yesterday", "3 days ago".
String dueWords(int days) => switch (days) {
      0 => tr('today'),
      1 => tr('tomorrow'),
      -1 => tr('yesterday'),
      > 1 => tr('in {n} days', {'n': days}),
      _ => tr('{n} days ago', {'n': -days}),
    };
