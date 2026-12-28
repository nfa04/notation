import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/devicesync/sync_library.dart' show syncedSetting;
import 'package:notes/nativeshare/shared_extras.dart';
import 'package:notes/review/course.dart';
import 'package:notes/review/course_plans.dart';
import 'package:notes/review/grades.dart';
import 'package:notes/review/study_planner.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  final now = DateTime(2027, 1, 10, 9);
  final part = Assessment(id: 'final', name: 'Final', due: DateTime(2027, 2, 5));
  StudyPlanEntry plan(String id, DateTime exam) => StudyPlanEntry(id: id, name: 'Plan $id', exam: exam);

  test('a plan can be made for an exam without a grade that is today or to come', () {
    const course = Course(folderId: 'f');
    expect(canPlanFor(course, part, now), isTrue);
    expect(canPlanFor(course, part, DateTime(2027, 2, 5, 23)), isTrue);
    expect(canPlanFor(course, part, DateTime(2027, 2, 6)), isFalse);
    expect(canPlanFor(course, part.copyWith(kind: 'assignment'), now), isFalse);
    expect(canPlanFor(course, part.copyWith(due: () => null), now), isFalse);
    expect(canPlanFor(course, part.copyWith(grade: () => 70), now), isFalse);
  });

  test('a link is kept with the course, survives a save that drops unknown fields, and a deleted plan shows nothing', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    await db.delete('settings');
    final courses = CourseRepository(SettingsRepository(db));
    addTearDown(courses.dispose);
    await courses.save(Course(folderId: 'f', parts: [part]));
    await courses.linkPlan('f', 'final', 'p1', part.due!);

    // (a version that does not know of parts saves the course again: only what Course has)
    await courses.save(Course.fromJson(courses.of('f')!.toJson())!);
    final again = CourseRepository(SettingsRepository(db));
    addTearDown(again.dispose);
    await again.load();
    final course = again.of('f')!;
    expect(course.plans, ['p1']);
    expect(again.links['p1']!.part, 'final');
    expect(linkedPlan(course, part, again.links, [plan('p1', part.due!)])?.id, 'p1');
    expect(linkedPlan(course, part, again.links, const []), isNull, reason: 'deleted');
    expect(syncedSetting('${CourseRepository.linkPrefix}p1'), isTrue);
  });

  test('a moved date is asked about once, and a day the person chose for the plan is left alone', () {
    final link = PlanLink('final', DateTime(2027, 2, 5));
    final moved = part.copyWith(due: () => DateTime(2027, 2, 12));
    expect(movedDay(plan('p', DateTime(2027, 2, 5)), part, link, now), isNull);
    // (the person set the plan to another day than the exam: nothing moved)
    expect(movedDay(plan('p', DateTime(2027, 2, 3)), part, link, now), isNull);
    expect(movedDay(plan('p', DateTime(2027, 2, 5)), moved, link, now), DateTime(2027, 2, 12));
    expect(movedDay(plan('p', DateTime(2027, 2, 12)), moved, link, now), isNull, reason: 'moved already');
    expect(movedDay(plan('p', DateTime(2027, 2, 5)), moved, PlanLink('final', DateTime(2027, 2, 12)), now), isNull, reason: 'kept as it is');
    expect(movedDay(plan('p', DateTime(2027, 2, 5)), moved, null, now), isNull);
  });

  test('a plan made by hand for the same day is found, one of another course is not', () {
    const course = Course(folderId: 'f', plans: ['mine']);
    final others = [plan('other', part.due!), plan('late', DateTime(2027, 3, 1)), plan('mine', part.due!)];
    expect(planToLink(course, part, const {}, others, const {})?.id, 'mine');
    expect(planToLink(const Course(folderId: 'f'), part, const {}, others, const {}), isNull);
    expect(planToLink(course, part, {'mine': PlanLink('midterm', part.due!)}, others, const {}), isNull, reason: 'it is for another part');
  });

  test('a shared course carries no plans', () {
    const course = Course(folderId: 'f', plans: ['p1'], target: 1);
    expect(SharedExtras.sanitized(course).containsKey('plans'), isFalse);
    expect(SharedExtras.mergeShared(course, const Course(folderId: 'f', teacher: 'T')).plans, ['p1']);
  });
}
