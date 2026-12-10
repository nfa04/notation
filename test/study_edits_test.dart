import 'package:flutter_test/flutter_test.dart';
import 'package:notes/review/study_edits.dart';
import 'package:notes/review/study_generate.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/review/study_schedule.dart';

const _a = StudyUnit(id: 'n#0', noteId: 'n', title: 'Cells', fromPage: 0, toPage: 9, minutes: 40);
const _b = StudyUnit(id: 'n#1', noteId: 'n', title: 'Genetics', fromPage: 10, toPage: 19, minutes: 20);
const _hand = StudyUnit(id: 'manual#1', noteId: '', title: 'Revise the lab', minutes: 30, edited: true);

StudyPlanEntry _plan({List<StudyUnit> units = const [_a, _b], Map<String, UnitProgress> progress = const {}, List<BookedSession> sessions = const []}) =>
    StudyPlanEntry(id: 'p', name: 'Biology', exam: DateTime(2026, 6, 20), units: units, progress: progress, sessions: sessions);

BookedSession _session(List<SessionItem> items, {SessionReport? report}) => BookedSession(PlannedSession(DateTime(2026, 6, 2, 16), 60, items), 'Biology', taskId: 't', report: report);

void main() {
  test('split: the first part keeps the id, what was done fills it first, and booked work and ticks follow', () {
    final plan = _plan(
      progress: {'n#0': (learned: 0.7, reviewed: 0.0)},
      sessions: [
        _session(const [
          SessionItem(WorkKind.learn, unitId: 'n#0', from: 0.2, to: 0.8, minutes: 24),
          SessionItem(WorkKind.learn, unitId: 'n#1', minutes: 20),
        ], report: const SessionReport(spent: 44, done: {0})),
      ],
    );
    final out = applyEdit(plan, UnitEdit.split('e1', 1, 'n#0', 'n#m1', page: 5));
    expect([for (final u in out.units) u.id], ['n#0', 'n#m1', 'n#1']);
    expect([out.units[0].toPage, out.units[1].fromPage, out.units[0].minutes, out.units[1].minutes], [4, 5, 20, 20]);
    expect(out.units[0].edited && out.units[1].edited, isTrue);
    expect(out.progress['n#0']!.learned, 1);
    expect(out.progress['n#m1']!.learned, closeTo(0.4, 1e-9));
    final items = out.sessions.single.session.items;
    expect([for (final i in items) i.unitId], ['n#0', 'n#m1', 'n#1']);
    expect([items[0].from, items[0].to, items[1].from, items[1].to], [closeTo(0.4, 1e-9), 1, 0, closeTo(0.6, 1e-9)]);
    expect(items[0].minutes + items[1].minutes, 24);
    expect(out.sessions.single.report!.done, {0, 1});
    expect(tickedAfter(plan.sessions.single.session.items, items, {0}), {0, 1});
    expect(tickedAfter(plan.sessions.single.session.items, items, {1}), {2});
  });

  test('merge: one id stays, what was done is weighed by minutes, items map to their share of the whole', () {
    final plan = _plan(
      progress: {'n#0': (learned: 1.0, reviewed: 0.0)},
      sessions: [_session(const [SessionItem(WorkKind.learn, unitId: 'n#1', from: 0, to: 0.5, minutes: 10)])],
    ).copyWith(material: {'n#0': const UnitMaterial(points: ['one'], cards: 2), 'n#1': const UnitMaterial(points: ['two'], cards: 1)});
    final out = applyEdit(plan, UnitEdit.merge('e1', 1, 'n#0', 'n#1'));
    final u = out.units.single;
    expect([u.id, u.title, u.fromPage, u.toPage, u.minutes], ['n#0', 'Cells, Genetics', 0, 19, 60]);
    expect(out.progress['n#0']!.learned, closeTo(2 / 3, 1e-9));
    final i = out.sessions.single.session.items.single;
    expect([i.unitId, i.from, i.to], ['n#0', closeTo(2 / 3, 1e-9), closeTo(5 / 6, 1e-9)]);
    expect(out.material['n#0']!.points, ['one', 'two']);
    expect(out.material['n#0']!.cards, 3);
    // parts that do not touch, or of different notes, are not put together
    expect(canMergeUnits(_a, const StudyUnit(id: 'n#9', noteId: 'n', title: 'x', fromPage: 15, toPage: 19, minutes: 5)), isFalse);
    expect(canMergeUnits(_a, _hand), isFalse);
  });

  test('the sessions follow the order of the parts, a part written by hand among them', () {
    var plan = applyEdit(_plan(), UnitEdit.add('e1', 1, _hand));
    plan = applyEdit(plan, UnitEdit.order('e2', 2, ['manual#1', 'n#1', 'n#0']));
    final schedule = scheduleStudy(now: DateTime(2026, 6, 1, 8), exam: plan.exam, units: plan.units, time: plan.time);
    final learnt = <String>{for (final s in schedule.sessions) for (final i in s.items) if (i.kind == WorkKind.learn) i.unitId!};
    expect(learnt.toList(), ['manual#1', 'n#1', 'n#0']);
  });

  test('marked as done, nothing of it is planned; taken back, it is again', () {
    var plan = applyEdit(_plan(units: [_hand]), UnitEdit.done('e1', 1, 'manual#1', true));
    expect(scheduleStudy(now: DateTime(2026, 6, 1, 8), exam: plan.exam, units: plan.units, progress: plan.progress, time: plan.time, lastLook: false).sessions, isEmpty);
    plan = applyEdit(plan, UnitEdit.done('e2', 2, 'manual#1', false));
    expect(plan.progress, isEmpty);
  });

  test('a part written by hand and the changes are kept; a plan from before them is read', () {
    var plan = applyEdit(_plan(units: [_a]), UnitEdit.add('e1', 1, _hand));
    plan = applyEdit(plan, UnitEdit.set('e2', 2, 'n#0', title: 'The cell', minutes: 55));
    final back = StudyPlanEntry.fromJson(plan.toJson())!;
    expect(back.toJson(), plan.toJson());
    expect([for (final u in back.units) (u.title, u.edited, u.manual)], [('The cell', true, false), ('Revise the lab', true, true)]);
    expect(back.edits.length, 2);
    // as an older version wrote it
    final old = StudyPlanEntry.fromJson({
      'v': 2,
      'id': 'p',
      'name': 'Biology',
      'exam': '2026-06-20',
      'units': [
        {'id': 'n#0', 'note': 'n', 'title': 'Cells', 'min': 40, 'diff': 'medium'},
      ],
    })!;
    expect([old.units.single.edited, old.units.single.manual, old.edits.length], [false, false, 0]);
    // (and an older version reads a part written by hand: its note is a text)
    expect(StudyUnit.fromJson({'id': 'manual#1', 'note': '', 'title': 'x', 'min': 5})!.manual, isTrue);
  });

  test('a renamed section of a document is still read under its heading', () {
    const s = StudyUnit(id: 'n#2', noteId: 'n', title: 'Osmosis', minutes: 10);
    final out = applyEdit(_plan(units: [s]), UnitEdit.set('e1', 1, 'n#2', title: 'Water'));
    expect(out.units.single.sections, ['Osmosis']);
  });

  test('reading the note again keeps what was changed by hand and the parts written by hand', () {
    var plan = applyEdit(_plan(units: [_a, _b, _hand]), UnitEdit.set('e1', 1, 'n#0', title: 'The cell'));
    plan = applyEdit(plan, UnitEdit.set('e2', 2, 'n#1', difficulty: Difficulty.hard, included: false));
    const fresh = [
      StudyUnit(id: 'n#0', noteId: 'n', title: 'Cells', fromPage: 0, toPage: 9, minutes: 40),
      StudyUnit(id: 'n#1', noteId: 'n', title: 'Genetics', fromPage: 10, toPage: 19, minutes: 20),
      StudyUnit(id: 'n#2', noteId: 'n', title: 'Evolution', fromPage: 20, toPage: 29, minutes: 40),
    ];
    final out = rereadUnits(plan.units, 'n', fresh, () => 'new');
    expect([for (final u in out) u.title], ['The cell', 'Genetics', 'Evolution', 'Revise the lab']);
    expect([out[1].difficulty, out[1].included], [Difficulty.hard, false]);
    // pages a changed part covers are not given a second part: only the rest of a longer chapter is
    final longer = rereadUnits(plan.units, 'n', const [StudyUnit(id: 'n#0', noteId: 'n', title: 'Cells', fromPage: 0, toPage: 14, minutes: 60)], () => 'new');
    expect([for (final u in longer) (u.id, u.fromPage, u.toPage)], [('n#0', 0, 9), ('new', 10, 14), ('manual#1', null, null)]);
  });

  test('changes of two devices are put together, the later one of the same thing staying', () {
    final base = _plan(progress: {'n#0': (learned: 0.5, reviewed: 0.0)});
    var mine = applyEdit(base, UnitEdit.set('m1', 10, 'n#0', title: 'Mine', difficulty: Difficulty.hard));
    mine = applyEdit(mine, UnitEdit.split('m2', 11, 'n#1', 'n#mm', page: 15));
    var theirs = applyEdit(base, UnitEdit.set('t1', 20, 'n#0', title: 'Theirs'));
    theirs = applyEdit(theirs, UnitEdit.split('t2', 21, 'n#1', 'n#tt', page: 12));
    final out = replayEdits(theirs, mine);
    expect([for (final u in out.units) u.id], ['n#0', 'n#1', 'n#tt'], reason: 'a part is not cut twice');
    expect([out.units.first.title, out.units.first.difficulty], ['Theirs', Difficulty.hard]);
    expect(replayEdits(out, mine).toJson(), out.toJson());
  });
}
