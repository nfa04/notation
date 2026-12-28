import 'course.dart';
import 'grades.dart';
import 'deadlines.dart';
import 'study_planner.dart';

/// The study plans of a course's exams. Pure: what is linked is in the courses (see [CourseRepository]), the plans are the planner's,
/// and nothing here measures anything.

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

/// Whether a study plan can be made for [p] of [course]: an exam without a grade, with a day that is today or still to come.
bool canPlanFor(Course course, Assessment p, DateTime now) =>
    p.kind == 'exam' && p.due != null && !isPracticePart(p) && p.gradeOn(course.scale) == null && daysUntil(p.due!, now) >= 0;

/// The plan of [p], a graded part of [course]; null when there is none (also when it was deleted). Of several, the newest.
StudyPlanEntry? linkedPlan(Course course, Assessment p, Map<String, PlanLink> links, Iterable<StudyPlanEntry> plans) =>
    (plans.where((e) => course.plans.contains(e.id) && links[e.id]?.part == p.id).toList()..sort((a, b) => a.id.compareTo(b.id))).lastOrNull;

/// A plan made by hand that can be taken for [p] instead of a second one: of this course (it says so, or a part of it is from one of
/// [noteIds], the course's notes), for no part yet, with the same exam day.
StudyPlanEntry? planToLink(Course course, Assessment p, Map<String, PlanLink> links, Iterable<StudyPlanEntry> plans, Set<String> noteIds) => p.due == null
    ? null
    : plans
        .where((e) => !links.containsKey(e.id) && _day(e.exam) == _day(p.due!) && (course.plans.contains(e.id) || e.units.any((u) => noteIds.contains(u.noteId))))
        .firstOrNull;

/// The day [plan] is offered to move to, because the day of its part [p] changed since it was linked (or since the person said to keep
/// the plan as it is); null: nothing to ask. A plan whose day the person set otherwise is left as it is.
DateTime? movedDay(StudyPlanEntry plan, Assessment p, PlanLink? link, DateTime now) {
  final due = p.due;
  if (due == null || link == null) return null;
  final day = _day(due);
  return day == _day(link.day) || day == _day(plan.exam) || daysUntil(day, now) < 0 ? null : day;
}
