import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/review/mastery.dart';
import 'package:notes/review/mastery_repository.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/review/study_progress.dart';
import 'package:notes/review/study_schedule.dart';

void main() {
  const a = StudyUnit(id: 'a', noteId: 'n', title: 'A', minutes: 30);
  const b = StudyUnit(id: 'b', noteId: 'n', title: 'B', minutes: 30);
  final now = DateTime(2026, 11, 22, 12);

  BookedSession session(DateTime start, String unit, {WorkKind kind = WorkKind.learn, bool credited = false, bool gone = false, bool skipped = false}) =>
      BookedSession(PlannedSession(start, 30, [SessionItem(kind, unitId: unit, minutes: 30)]), 'S', credited: credited, gone: gone, skipped: skipped);

  StudyPlanEntry plan({Map<String, UnitProgress> progress = const {}, List<BookedSession> sessions = const []}) =>
      StudyPlanEntry(id: 'p', name: 'P', exam: DateTime(2026, 12, 2), units: const [a, b], progress: progress, sessions: sessions);

  test('learning counts 60 %, going over it as well counts all of it, and a part that was not learnt is not helped by a review', () {
    expect(PlanProgress.of(plan(), now).readiness, 0);
    expect(PlanProgress.of(plan(progress: {'a': (learned: 1.0, reviewed: 0.0)}), now).readiness, closeTo(0.3, 1e-9));
    expect(PlanProgress.of(plan(progress: {'a': (learned: 1.0, reviewed: 1.0), 'b': (learned: 1.0, reviewed: 1.0)}), now).readiness, closeTo(1, 1e-9));
    expect(PlanProgress.of(plan(progress: {'a': (learned: 0.0, reviewed: 1.0)}), now).readiness, 0);
  });

  test('a plan without parts has none to be ready in', () {
    final p = PlanProgress.of(StudyPlanEntry(id: 'p', name: 'P', exam: DateTime(2026, 12, 2)), now);
    expect(p.hasParts, isFalse);
    expect(p.readiness, 0);
  });

  test('on track, ahead and behind are told from what the sessions that are over promised', () {
    final over = now.subtract(const Duration(days: 1));
    final late = [session(over, 'a'), session(over.add(const Duration(hours: 1)), 'b')];
    // nothing done of two sessions that are over: behind, and both are counted as missed
    final behind = PlanProgress.of(plan(sessions: late), now);
    expect(behind.pace, PlanPace.behind);
    expect(behind.missed, 2);
    // both done
    final done = PlanProgress.of(plan(progress: {'a': (learned: 1.0, reviewed: 0.0), 'b': (learned: 1.0, reviewed: 0.0)}, sessions: [for (final s in late) s.copyWith(credited: true)]), now);
    expect(done.pace, PlanPace.onTrack);
    expect(done.missed, 0);
    // more done than promised
    final ahead = PlanProgress.of(plan(progress: {'a': (learned: 1.0, reviewed: 1.0), 'b': (learned: 1.0, reviewed: 0.0)}, sessions: [late.first.copyWith(credited: true)]), now);
    expect(ahead.pace, PlanPace.ahead);
  });

  test('sessions taken out of the calendar or made again do not count against the person', () {
    final over = now.subtract(const Duration(days: 1));
    final p = PlanProgress.of(plan(sessions: [session(over, 'a', gone: true), session(over.add(const Duration(hours: 1)), 'b', skipped: true)]), now);
    expect(p.pace, PlanPace.onTrack);
    expect(p.missed, 0);
    expect(p.sessionsAll, 1);
  });

  test('the next session is the first one to come that is not done; the time left counts the ones to come', () {
    final s1 = session(now.add(const Duration(days: 2)), 'b');
    final s2 = session(now.add(const Duration(days: 1)), 'a');
    final s3 = session(now.add(const Duration(days: 3)), 'a', credited: true);
    final p = PlanProgress.of(plan(sessions: [s1, s2, s3]), now);
    expect(p.next!.key, s2.key);
    expect(p.minutesLeft, 60);
    expect(p.sessionsDone, 1);
    expect(p.sessionsAll, 3);
    expect(p.daysLeft, 10);
  });

  test('the curve climbs with the sessions that were planned and with the ones that were done, and stops at today', () {
    final d0 = DateTime(2026, 11, 20, 16), d1 = DateTime(2026, 11, 21, 16), d2 = DateTime(2026, 11, 24, 16);
    final e = plan(sessions: [session(d0, 'a', credited: true), session(d1, 'b'), session(d2, 'a', kind: WorkKind.review)]);
    final c = PlanProgress.curve(e, now);
    expect(c.first.day, DateTime(2026, 11, 20));
    expect(c.last.day, DateTime(2026, 12, 2));
    expect(c.first.planned, closeTo(0.3, 1e-9));
    expect(c.first.actual, closeTo(0.3, 1e-9));
    // the day after: b was planned but not done
    expect(c[1].planned, closeTo(0.6, 1e-9));
    expect(c[1].actual, closeTo(0.3, 1e-9));
    // after today there is no actual, and the plan goes on climbing
    expect(c.firstWhere((p) => p.day == DateTime(2026, 11, 23)).actual, isNull);
    expect(c.last.planned, greaterThan(0.6));
    for (var i = 1; i < c.length; i++) {
      expect(c[i].planned, greaterThanOrEqualTo(c[i - 1].planned));
    }
  });

  test('pointing at a day to come gives the work still to do by then; at a day that is over, the work done since', () {
    final d0 = DateTime(2026, 11, 20, 16), d1 = DateTime(2026, 11, 22, 16), d2 = DateTime(2026, 11, 24, 16), d3 = DateTime(2026, 11, 26, 16);
    final e = plan(sessions: [session(d0, 'a', credited: true), session(d1, 'b'), session(d2, 'a', kind: WorkKind.review), session(d3, 'b', kind: WorkKind.review)]);
    final soon = workAround(e, now, DateTime(2026, 11, 24));
    expect(soon.ahead, isTrue);
    expect([for (final w in soon.work) (w.unit!.id, w.kind)], [('b', WorkKind.learn), ('a', WorkKind.review)]);
    final back = workAround(e, now, DateTime(2026, 11, 19));
    expect(back.ahead, isFalse);
    expect([for (final w in back.work) (w.unit!.id, w.kind)], [('a', WorkKind.learn)]);
    expect(workAround(e, now, DateTime(2026, 11, 20)).work, isEmpty);
  });

  test('parts are told apart by how far they are, and the focus is what has most left to do', () {
    expect(partStanding(null), PartStanding.notStarted);
    expect(partStanding((learned: 0.5, reviewed: 0.0)), PartStanding.learning);
    expect(partStanding((learned: 1.0, reviewed: 0.2)), PartStanding.toGoOver);
    expect(partStanding((learned: 1.0, reviewed: 1.0)), PartStanding.done);
    final e = plan(progress: {'a': (learned: 1.0, reviewed: 1.0), 'b': (learned: 0.5, reviewed: 0.0)});
    expect([for (final u in focusParts(e)) u.id], ['b']);
    expect([for (final u in focusParts(plan())) u.id].length, 2);
  });

  test('the time studied is what the reports say, or the length of the session without a report', () {
    final s1 = BookedSession(PlannedSession(now, 30, const [SessionItem(WorkKind.learn, unitId: 'a', minutes: 30)]), 'S', credited: true, report: const SessionReport(spent: 20, done: {0}));
    final s2 = session(now.add(const Duration(days: 1)), 'b', credited: true);
    expect(studiedMinutes(plan(sessions: [s1, s2])), 50);
  });

  group('readiness with evidence of what is known', () {
    const x = StudyUnit(id: 'x', noteId: 'nx', title: 'X', minutes: 30);
    const y = StudyUnit(id: 'y', noteId: 'ny', title: 'Y', minutes: 30);
    final exam = DateTime(2026, 12, 2);
    StudyPlanEntry two(Map<String, UnitProgress> progress) => StudyPlanEntry(id: 'p', name: 'P', exam: exam, units: const [x, y], progress: progress);
    const done = (learned: 1.0, reviewed: 1.0);
    MasteryIndex index(Map<String, double> scores) =>
        MasteryIndex.of(const [], [for (final e in scores.entries) MasteryEntry.now(e.key, e.value, at: now.subtract(const Duration(hours: 1)))]);

    test('without an index, or without evidence, readiness is what was covered', () {
      final plan = two({'x': done, 'y': done});
      final old = PlanProgress.of(plan, now);
      expect((old.readiness, old.covered), (1.0, 1.0));
      expect((old.recallAtExam, old.unknownShare), (null, 1.0));
      final none = PlanProgress.of(plan, now, index: MasteryIndex.empty);
      expect((none.readiness, none.recallAtExam, none.unknownShare), (1.0, null, 1.0));
    });

    test('a part with evidence counts its coverage times the recall on the day of the exam; one without keeps its coverage', () {
      final idx = index({'nx': 0.0});
      final rx = idx.forUnit(x, exam).recall!;
      expect(rx, lessThan(weakRecall));
      expect(idx.forUnit(y, exam).recall, isNull);
      final p = PlanProgress.of(two({'x': done, 'y': done}), now, index: idx);
      expect(p.covered, closeTo(1, 1e-9));
      expect(p.readiness, closeTo(0.5 * rx + 0.5, 1e-9), reason: 'x counts its recall, y (nothing tested) all of its coverage');
      expect(p.recallAtExam, closeTo(rx, 1e-9), reason: 'over the parts with evidence only');
      expect(p.unknownShare, closeTo(0.5, 1e-9));
      // what is remembered does not change the pace: that is about what the sessions did
      expect(p.pace, PlanProgress.of(two({'x': done, 'y': done}), now).pace);
    });

    test('the marker is scaled by the same recall as the ring, and the pace stays on coverage', () {
      final idx = index({'nx': 0.0});
      final rx = idx.forUnit(x, exam).recall!;
      final over = now.subtract(const Duration(days: 1));
      // x was promised and done in full; y nothing
      final sessions = [session(over, 'x', credited: true)];
      final plan = two({'x': (learned: 1.0, reviewed: 0.0)}).copyWith(sessions: sessions);
      final plain = PlanProgress.of(plan, now), scaled = PlanProgress.of(plan, now, index: idx);
      expect(scaled.planned, closeTo(plain.planned * rx, 1e-9), reason: 'only x was promised');
      expect(scaled.readiness, closeTo(scaled.planned, 1e-9), reason: 'done as promised: ring and marker agree');
      expect(scaled.pace, plain.pace);
      expect(scaled.pace, PlanPace.onTrack, reason: 'a poor recall alone is not behind');
    });

    test('the recall on the exam day is weighed by the minutes of the parts that have evidence', () {
      const big = StudyUnit(id: 'big', noteId: 'nb', title: 'B', minutes: 90);
      final plan = StudyPlanEntry(id: 'p', name: 'P', exam: exam, units: const [x, big]);
      final idx = index({'nx': 1.0, 'nb': 0.0});
      final p = PlanProgress.of(plan, now, index: idx);
      final rx = idx.forUnit(x, exam).recall!, rb = idx.forUnit(big, exam).recall!;
      expect(p.recallAtExam, closeTo((x.learnMinutes * rx + big.learnMinutes * rb) / (x.learnMinutes + big.learnMinutes), 1e-9));
      expect(p.unknownShare, closeTo(0, 1e-9));
      // x has one right answer of the three a part without pages needs; the wrong one covers nothing
      final share = x.learnMinutes / (x.learnMinutes + big.learnMinutes) / 3;
      expect(p.covered, closeTo(share, 1e-9));
      expect(p.readiness, closeTo(share * rx, 1e-9));
    });
  });

  group('what strong checked results cover', () {
    const pages = StudyUnit(id: 'x', noteId: 'n', title: 'X', fromPage: 0, toPage: 3, minutes: 30);
    const other = StudyUnit(id: 'y', noteId: 'm', title: 'Y', fromPage: 0, toPage: 3, minutes: 30);
    var minute = 0;
    MasteryEntry right(int? page, [double score = 1]) => MasteryEntry.now('n', score, page: page, at: now.subtract(const Duration(days: 1)).add(Duration(minutes: minute++)));
    MasteryIndex log(List<MasteryEntry> rows) => MasteryIndex.of(const [], rows);
    StudyPlanEntry of(List<StudyUnit> units, [Map<String, UnitProgress> progress = const {}]) =>
        StudyPlanEntry(id: 'p', name: 'P', exam: DateTime(2026, 12, 2), units: units, progress: progress);

    test('without a session, the pages with right answers are covered, and readiness is that times the recall', () {
      final idx = log([right(0), right(1)]);
      final p = PlanProgress.of(of(const [pages, other]), now, index: idx);
      expect(p.covered, closeTo(0.25, 1e-9), reason: 'two of four pages of one of two parts');
      expect(p.coveredByResults, closeTo(0.25, 1e-9));
      expect(p.readiness, closeTo(0.25 * idx.forUnit(pages, DateTime(2026, 12, 2)).recall!, 1e-9));
      expect(PlanProgress.of(of(const [pages, other]), now).covered, 0, reason: 'without the results it is what the sessions did');
    });

    test('a half right or wrong answer covers nothing, and a wrong one is made good by three right ones', () {
      expect(log([right(0, 0.5)]).provenShare(pages), 0);
      expect(log([right(0), right(0, 0)]).provenShare(pages), 0);
      expect(log([right(0, 0), right(0)]).provenShare(pages), 0);
      expect(log([right(0, 0), right(0), right(0), right(0)]).provenShare(pages), 0.25);
    });

    test('an answer about the whole note covers no page; a part without pages needs three for each part that shares the note', () {
      expect(log([right(null), right(null), right(null)]).provenShare(pages), 0);
      const s1 = StudyUnit(id: 's1', noteId: 'n', title: 'S1', minutes: 30), s2 = StudyUnit(id: 's2', noteId: 'n', title: 'S2', minutes: 30);
      final idx = log([right(null), right(null), right(null)]);
      expect(PlanProgress.resultShares(of(const [s1]), idx), {'s1': 1.0});
      expect(PlanProgress.resultShares(of(const [s1, s2]), idx), {'s1': 0.5, 's2': 0.5});
    });

    test('cards cover nothing', () {
      final card = ReviewCard(id: 'c', source: 'n', card: const Flashcard('Q', 'A', page: 0), schedule: const CardSchedule().review(Recall.easy, now.subtract(const Duration(days: 1))));
      final idx = MasteryIndex.of([card], const []);
      expect(idx.forUnit(pages, now).recall, isNotNull);
      expect(idx.provenShare(pages), 0);
    });

    test('sessions and results are not added up: the one that shows more counts', () {
      final idx = log([right(0), right(1)]);
      final more = PlanProgress.of(of(const [pages], const {'x': (learned: 1.0, reviewed: 1.0)}), now, index: idx);
      expect((more.covered, more.coveredByResults), (1.0, 0.0));
      final less = PlanProgress.of(of(const [pages], const {'x': (learned: 0.25, reviewed: 0.0)}), now, index: idx);
      expect(less.covered, closeTo(0.5, 1e-9));
      expect(less.coveredByResults, closeTo(0.5 - 0.6 * 0.25, 1e-9));
    });

    test('a part the results cover fully is done, and no longer one to focus on', () {
      final idx = log([for (var i = 0; i < 4; i++) right(i)]);
      final e = of(const [pages, other]);
      final at = PlanProgress.progressWithResults(e, idx);
      expect(partStanding(at['x']), PartStanding.done);
      expect([for (final u in focusParts(e, progress: at)) u.id], ['y']);
      expect(e.progress, isEmpty, reason: 'the plan itself is not changed');
    });
  });
}
