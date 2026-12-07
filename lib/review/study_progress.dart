import 'dart:math' as math;

import 'mastery.dart';
import 'study_material.dart';
import 'study_planner.dart';
import 'study_schedule.dart';

/// How a plan stands against its own schedule.
enum PlanPace { onTrack, ahead, behind }

/// How far a plan is: how ready the person is for the exam, whether that is as far as the sessions that are over promised, and what
/// comes next. Worked out from the plan alone (its parts, what is done of them and its booked sessions).
class PlanProgress {
  /// How ready the material is (0..1): a part that was learnt but not gone over counts [learnShare], one that was gone over as well
  /// counts all of it; weighed by how long each part takes to learn. 0 for a plan without parts. A part with evidence of what is known
  /// of it (cards answered, quizzes graded) counts that much times the chance of remembering it on the day of the exam.
  final double readiness;

  /// How much is covered (0..1), counted like [readiness] but without what is remembered: what the sessions did.
  final double covered;

  /// The chance of remembering the parts on the day of the exam (0..1), weighed by how long each part takes to learn, over the parts that
  /// have evidence; null when none has (nothing was tested yet, or there is no mastery to ask).
  final double? recallAtExam;

  /// The share (0..1) of the parts' learning minutes that have no evidence of what is known.
  final double unknownShare;

  /// What the sessions that are over promised (0..1), counted the same way, and scaled by the same recall on the exam day per part as
  /// [readiness] (so the two are comparable). [pace] is not told from these two but from coverage alone ([covered] against what the
  /// sessions promised, unscaled), so that a poor recall does not by itself say "behind".
  final double planned;

  /// Whether the plan has parts to be ready in (a plan that goes by the flashcards only has none).
  final bool hasParts;

  final PlanPace pace;

  /// How many sessions that are over were not done (not counting ones that were taken out of the calendar or made again).
  final int missed;

  /// The days to the exam (0: today) and the minutes of the sessions to come.
  final int daysLeft;
  final int minutesLeft;

  /// The sessions done and all of them.
  final int sessionsDone, sessionsAll;

  /// The next session to do (the one being studied now counts), null when there is none.
  final BookedSession? next;

  const PlanProgress({
    required this.readiness,
    double? covered,
    this.recallAtExam,
    this.unknownShare = 1,
    required this.planned,
    required this.hasParts,
    required this.pace,
    required this.missed,
    required this.daysLeft,
    required this.minutesLeft,
    required this.sessionsDone,
    required this.sessionsAll,
    required this.next,
  }) : covered = covered ?? readiness;

  /// How much of a part counts once it was learnt (the going-over gives the rest).
  static const learnShare = 0.6;

  /// How far ahead or behind (in readiness) is still "on track".
  static const slack = 0.03;

  static double _ready(StudyPlanEntry e, Map<String, UnitProgress> progress, {Map<String, double?>? recall}) {
    final parts = e.units.where((u) => u.included).toList();
    final all = parts.fold<int>(0, (n, u) => n + u.learnMinutes);
    if (all == 0) return 0;
    var sum = 0.0;
    for (final u in parts) {
      final p = progress[u.id];
      if (p == null) continue;
      final learned = p.learned.clamp(0.0, 1.0);
      // going over what was not learnt yet does not make it known
      final reviewed = p.reviewed.clamp(0.0, learned);
      // (a part nothing was tested of keeps what the sessions covered)
      sum += u.learnMinutes * (learnShare * learned + (1 - learnShare) * reviewed) * (recall?[u.id] ?? 1);
    }
    return (sum / all).clamp(0.0, 1.0);
  }

  /// The chance of remembering each included part of [e] on the day of its exam (null: no evidence of that part).
  static Map<String, double?> recallsAtExam(StudyPlanEntry e, MasteryIndex index) {
    final day = DateTime(e.exam.year, e.exam.month, e.exam.day);
    return {for (final u in e.units) if (u.included) u.id: index.forUnit(u, day).recall};
  }

  /// A part's own readiness (0..1), the same way as for the plan.
  static double partReady(UnitProgress? p) {
    if (p == null) return 0;
    final learned = p.learned.clamp(0.0, 1.0);
    return learnShare * learned + (1 - learnShare) * p.reviewed.clamp(0.0, learned);
  }

  /// [e] as it stands at [now]. With an [index] of what is known, the readiness counts the chance of remembering each part on the day of
  /// the exam; without it, only what was covered.
  factory PlanProgress.of(StudyPlanEntry e, DateTime now, {BookedSession? current, MasteryIndex? index}) {
    final today = DateTime(now.year, now.month, now.day);
    final days = DateTime(e.exam.year, e.exam.month, e.exam.day).difference(today).inDays;
    // what the sessions that are over promised: their work, but not that of sessions the person took out or that were made again
    final promised = <String, UnitProgress>{};
    var missed = 0;
    for (final s in e.sessions) {
      if (s.gone || s.skipped || s.session.end.isAfter(now)) continue;
      if (!s.credited) missed++;
      for (final i in s.session.items) {
        final id = i.unitId;
        if (id == null) continue;
        final p = promised[id] ?? (learned: 0.0, reviewed: 0.0);
        final share = i.to - i.from;
        promised[id] = switch (i.kind) {
          WorkKind.learn => (learned: (p.learned + share).clamp(0.0, 1.0), reviewed: p.reviewed),
          WorkKind.review => (learned: p.learned, reviewed: (p.reviewed + share).clamp(0.0, 1.0)),
          _ => p,
        };
      }
    }
    final recall = index == null ? null : recallsAtExam(e, index);
    final covered = _ready(e, e.progress);
    final readiness = recall == null ? covered : _ready(e, e.progress, recall: recall);
    // the marker is scaled by the same recall as the ring, so that a ring below it is behind by the same measure
    final planned = _ready(e, promised, recall: recall);
    // (the pace is about what the sessions did, not about what is remembered: it compares coverage with coverage)
    final gap = covered - _ready(e, promised);
    final parts = [for (final u in e.units) if (u.included) u];
    final minutes = parts.fold<int>(0, (n, u) => n + u.learnMinutes);
    final tested = [for (final u in parts) if (recall?[u.id] != null) u];
    final testedMinutes = tested.fold<int>(0, (n, u) => n + u.learnMinutes);
    final pace = gap > slack ? PlanPace.ahead : (gap < -slack ? PlanPace.behind : PlanPace.onTrack);
    final coming = [...e.sessions.where((s) => !s.credited && !s.gone && s.session.end.isAfter(now))]..sort((a, b) => a.session.start.compareTo(b.session.start));
    return PlanProgress(
      readiness: readiness,
      covered: covered,
      recallAtExam: testedMinutes == 0 ? null : tested.fold<double>(0, (n, u) => n + u.learnMinutes * recall![u.id]!) / testedMinutes,
      unknownShare: minutes == 0 ? 1 : 1 - testedMinutes / minutes,
      planned: planned,
      hasParts: e.units.any((u) => u.included),
      pace: pace,
      missed: missed,
      daysLeft: days < 0 ? 0 : days,
      minutesLeft: coming.fold<int>(0, (n, s) => n + s.session.minutes),
      sessionsDone: e.sessions.where((s) => s.credited).length,
      sessionsAll: e.sessions.where((s) => !s.gone).length,
      next: current ?? coming.firstOrNull,
    );
  }

  /// How ready the plan is at the end of each day from its first session to the exam: what the sessions promise ([ProgressPoint.planned])
  /// and what was done ([ProgressPoint.actual], only up to [now]: null after it).
  static List<ProgressPoint> curve(StudyPlanEntry e, DateTime now) {
    final sessions = e.sessions.where((s) => !s.gone).toList();
    if (sessions.isEmpty || !e.units.any((u) => u.included)) return const [];
    DateTime day(DateTime t) => DateTime(t.year, t.month, t.day);
    final today = day(now);
    var first = sessions.map((s) => day(s.session.start)).reduce((a, b) => a.isBefore(b) ? a : b);
    if (first.isAfter(today)) first = today;
    var last = day(e.exam);
    if (last.isBefore(first)) last = first;
    final planned = <String, UnitProgress>{}, actual = <String, UnitProgress>{};
    void add(Map<String, UnitProgress> to, SessionItem i) {
      final id = i.unitId;
      if (id == null) return;
      final p = to[id] ?? (learned: 0.0, reviewed: 0.0);
      final share = i.to - i.from;
      to[id] = switch (i.kind) {
        WorkKind.learn => (learned: (p.learned + share).clamp(0.0, 1.0), reviewed: p.reviewed),
        WorkKind.review => (learned: p.learned, reviewed: (p.reviewed + share).clamp(0.0, 1.0)),
        _ => p,
      };
    }

    final out = <ProgressPoint>[];
    for (var d = first; !d.isAfter(last); d = DateTime(d.year, d.month, d.day + 1)) {
      for (final s in sessions.where((s) => day(s.session.start) == d)) {
        if (!s.skipped || s.credited) {
          for (final i in s.session.items) {
            add(planned, i);
          }
        }
        if (s.credited) {
          for (final (n, i) in s.session.items.indexed) {
            if (s.report == null || s.report!.done.contains(n)) add(actual, i);
          }
        }
      }
      out.add(ProgressPoint(d, _ready(e, planned), d.isAfter(today) ? null : (d == today ? math.max(_ready(e, actual), _ready(e, e.progress)) : _ready(e, actual))));
    }
    return out;
  }
}

/// Work on a part: what kind of work, and the share of the part.
typedef PartWork = ({StudyUnit? unit, WorkKind kind, double share});

/// The work on parts that lies between [day] and today: for a day to come, what the sessions from today up to the end of [day] still have
/// to do ([ahead] is true); for a day that is over, what was done in the sessions after [day] up to now. Work of the same part and kind
/// is added up.
({bool ahead, List<PartWork> work}) workAround(StudyPlanEntry e, DateTime now, DateTime day) {
  DateTime d0(DateTime t) => DateTime(t.year, t.month, t.day);
  final today = d0(now), target = d0(day);
  final ahead = !target.isBefore(today);
  final sums = <(String, WorkKind), double>{};
  for (final s in e.sessions) {
    if (s.gone) continue;
    final sd = d0(s.session.start);
    if (ahead) {
      if (s.credited || s.skipped || sd.isBefore(today) || sd.isAfter(target)) continue;
    } else {
      if (!s.credited || !sd.isAfter(target) || sd.isAfter(today)) continue;
    }
    for (final (n, i) in s.session.items.indexed) {
      if (i.unitId == null) continue;
      if (!ahead && s.report != null && !s.report!.done.contains(n)) continue;
      sums[(i.unitId!, i.kind)] = (sums[(i.unitId!, i.kind)] ?? 0) + (i.to - i.from);
    }
  }
  return (ahead: ahead, work: [for (final en in sums.entries) (unit: e.unit(en.key.$1), kind: en.key.$2, share: en.value.clamp(0.0, 1.0))]);
}

/// One day of the curve of a plan.
class ProgressPoint {
  final DateTime day;
  final double planned;
  final double? actual;

  const ProgressPoint(this.day, this.planned, this.actual);
}

/// Where a part stands.
enum PartStanding { notStarted, learning, toGoOver, done }

PartStanding partStanding(UnitProgress? p) {
  if (p == null || (p.learned <= 0.001 && p.reviewed <= 0.001)) return PartStanding.notStarted;
  if (p.learned < 0.99) return PartStanding.learning;
  if (p.reviewed < 0.99) return PartStanding.toGoOver;
  return PartStanding.done;
}

/// The parts of [e] that still need the most work (what is left of each, weighed by how long it takes to learn), most first, at most
/// [count]. Parts that are done are left out.
List<StudyUnit> focusParts(StudyPlanEntry e, {int count = 3}) {
  final open = [for (final u in e.units) if (u.included && partStanding(e.progress[u.id]) != PartStanding.done) u];
  double left(StudyUnit u) => (1 - PlanProgress.partReady(e.progress[u.id])) * u.learnMinutes;
  open.sort((a, b) => left(b).compareTo(left(a)));
  return open.take(count).toList();
}

/// The minutes the person said they studied in the sessions of [e].
int studiedMinutes(StudyPlanEntry e) => e.sessions.where((s) => s.credited && !s.gone).fold<int>(0, (n, s) => n + (s.report?.spent ?? s.session.minutes));
