import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/devicesync/sync_library.dart' show syncedSetting;
import 'package:notes/review/study_calendar.dart';
import 'package:notes/review/study_edits.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/study_planner.dart';
import 'package:notes/review/study_schedule.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'fake_study_calendar.dart';
import 'support/temp_dir.dart';

/// One device: its own database (settings, to-dos, cards), calendars and planner.
class _Device {
  final Database db;
  final SettingsRepository settings;
  final TaskRepository tasks;
  final FakeStudyCalendar calendar;
  final StudyPlanner planner;

  _Device._(this.db, this.settings, this.tasks, this.calendar, this.planner);

  static Future<_Device> open(String path, FakeStudyCalendar calendar, DateTime Function() now) async {
    final db = await AppDatabase.open(path: path);
    final settings = SettingsRepository(db);
    final tasks = TaskRepository(db);
    final planner = StudyPlanner(settings, CardRepository(db), tasks, calendar: calendar, readNote: (id) async => _shape(id), now: now);
    await planner.load();
    return _Device._(db, settings, tasks, calendar, planner);
  }

  StudyPlanEntry get plan => planner.plans.single;

  /// The to-dos of study sessions here that are still to do, by id.
  Future<Map<String, Task>> openTasks() async => {for (final t in await tasks.listTasks()) if (!t.done) t.id: t};

  Future<void> close() async {
    planner.dispose();
    await db.close();
  }
}

final _words = List.filled(1200, 'word').join(' ');

NoteShape _shape(String id) => NoteShape(
      noteId: id,
      title: 'Biology',
      pdfPages: 40,
      pdfOutline: const [(title: 'Cells', level: 1, page: 0), (title: 'Genetics', level: 1, page: 10), (title: 'Evolution', level: 1, page: 25)],
      documentText: '# Summary\n$_words',
    );

/// What a sync does with the plans: the newer value of each plan's key replaces the other device's, which then takes it.
Future<void> _send(_Device from, _Device to) async {
  final values = await from.settings.allWhere(syncedSetting);
  for (final e in values.entries) {
    if (!e.key.startsWith(StudyPlanner.planPrefix)) continue;
    final there = (await to.settings.allWhere((k) => k == e.key))[e.key];
    if (there != null && (there.value == e.value.value || there.changedAt > e.value.changedAt)) continue;
    await to.settings.setFromSync(e.key, e.value.value, e.value.changedAt);
    await to.planner.takeSynced(e.key.substring(StudyPlanner.planPrefix.length));
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);
  late Directory dir;
  late FakeStudyCalendar server;
  late _Device a, b;
  var now = DateTime(2026, 6, 1, 8);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('study_sync');
    now = DateTime(2026, 6, 1, 8);
    server = FakeStudyCalendar();
    a = await _Device.open('${dir.path}/a.db', server, () => now);
    b = await _Device.open('${dir.path}/b.db', server, () => now);
  });
  tearDown(() async {
    await a.close();
    await b.close();
    await deleteTree(dir);
  });

  Future<StudyPlanEntry> approve(_Device d, StudyPlanEntry e) async => d.planner.approve(await d.planner.propose(e));

  Future<StudyPlanEntry> biology(_Device d, CalendarTarget target) async =>
      d.planner.draft(name: 'Biology', exam: DateTime(2026, 6, 12)).copyWith(units: await d.planner.unitsOf('n1'), cardSources: () => const {}, target: target);

  test('each plan syncs under its own key; what is only this device\'s does not', () {
    expect(syncedSetting('${StudyPlanner.planPrefix}123'), isTrue);
    for (final k in ['study_plans', 'study_session_running', 'study_tasks_here', 'study_device']) {
      expect(syncedSetting(k), isFalse, reason: k);
    }
  });

  test('a plan made on one device is on the other: the same to-dos there, and its events are not written twice', () async {
    await approve(a, await biology(a, const CalendarTarget.calendar('srv/study')));
    final written = server.written.length;
    expect(written, a.plan.sessions.length);
    await _send(a, b);
    expect(b.plan.toJson(), a.plan.toJson());
    // the to-dos are made there under the same ids (one to-do on a server the to-dos sync with)
    final mine = await a.openTasks(), theirs = await b.openTasks();
    expect(theirs.keys.toSet(), mine.keys.toSet());
    expect([for (final id in mine.keys) theirs[id]!.title], [for (final t in mine.values) t.title]);
    await b.planner.refresh(lookAtCalendar: true);
    expect(server.written.length, written, reason: 'the events are there already');
    expect(b.planner.attentionOf(b.plan.id).any, isFalse);
    expect(b.planner.writesCalendarOf(b.plan), isTrue, reason: 'a server calendar is reached from both');
  });

  test('what is done on either device counts on both, also when both happen at the same time', () async {
    await approve(a, await biology(a, const CalendarTarget.calendar('srv/study')));
    await _send(a, b);
    final first = a.plan.sessions[0], second = a.plan.sessions[1];
    // the first session's to-do is ticked off on b, and the second session is studied on a, before either has heard of the other
    await b.tasks.setDone(first.taskId!, true);
    await b.planner.refresh();
    expect(b.plan.sessions[0].credited, isTrue);
    await a.planner.begin(a.plan.id, second.key);
    await a.planner.finish(a.plan.id, second.key, SessionReport(spent: second.session.minutes, done: {for (var i = 0; i < second.session.items.length; i++) i}));
    // (a's version is newer: b's is not taken; b puts a's together with its own and sends that back)
    await _send(b, a);
    expect(a.plan.sessions[0].credited, isFalse);
    await _send(a, b);
    expect([b.plan.sessions[0].credited, b.plan.sessions[1].credited], [true, true], reason: 'b\'s tick and a\'s report');
    await _send(b, a);
    expect([a.plan.sessions[0].credited, a.plan.sessions[1].credited], [true, true]);
    expect(a.plan.sessions[1].report, isNotNull);
    expect((await a.tasks.listTasks()).firstWhere((t) => t.id == first.taskId).done, isTrue, reason: 'ticked off here too');
    expect(b.plan.toJson(), a.plan.toJson());
    expect((await b.tasks.listTasks()).firstWhere((t) => t.id == second.taskId).done, isTrue);
    final learned = a.plan.progress.values.fold<double>(0, (n, p) => n + p.learned);
    expect(learned, greaterThan(0));
    // nothing more to send: the two agree
    final kept = await a.settings.get('${StudyPlanner.planPrefix}${a.plan.id}');
    await _send(b, a);
    expect(await a.settings.get('${StudyPlanner.planPrefix}${a.plan.id}'), kept);
  });

  test('a phone calendar is only written and read on its phone; a plan changed on another device is put there by the phone', () async {
    final phoneB = FakeStudyCalendar();
    await b.close();
    b = await _Device.open('${dir.path}/b2.db', phoneB, () => now);
    await approve(a, await biology(a, const CalendarTarget.makeAt(CalendarPlace.phone)));
    expect(a.plan.target.key, 'phone:study');
    expect(a.plan.calendarDevice, isNotNull);
    await _send(a, b);
    expect(b.planner.writesCalendarOf(b.plan), isFalse);
    // b's own calendars do not have these events: that must not read as "deleted in the calendar app"
    await b.planner.refresh(lookAtCalendar: true);
    expect(b.plan.sessions.any((s) => s.gone), isFalse);
    // the hours are changed on b and the new plan approved there: nothing is written to b's calendars
    final old = {for (final s in a.plan.sessions) s.eventId!};
    final changed = await approve(b, b.plan.copyWith(windowStart: 17 * 60, windowEnd: 21 * 60));
    expect(phoneB.written, isEmpty);
    expect(changed.calendarDevice, a.plan.calendarDevice, reason: 'the calendar is still the one on a');
    final moved = [for (final s in changed.sessions) if (s.eventId == null) s];
    expect(moved, isNotEmpty);
    expect({for (final x in changed.strays) x.id}, containsAll(old.where((id) => !changed.sessions.any((s) => s.eventId == id))));
    // on a, the events of the old sessions go and those of the new ones are written
    await _send(b, a);
    await a.planner.refresh(lookAtCalendar: true);
    expect(a.plan.strays, isEmpty);
    expect(a.plan.sessions.where((s) => s.session.start.isAfter(now)).every((s) => s.eventId != null), isTrue);
    expect(server.written.keys.toSet(), {for (final s in a.plan.sessions) s.eventId!});
    expect(server.written.values.every((w) => w.$1 == 'phone:study'), isTrue);
    // and each device has a to-do for each session, nothing else
    final ids = {for (final s in a.plan.sessions) s.taskId!};
    expect((await a.openTasks()).keys.toSet(), ids);
    await _send(a, b);
    expect((await b.openTasks()).keys.toSet(), ids);
    expect(b.plan.sessions.every((s) => s.eventId != null), isTrue);
  });

  test('a plan deleted on one device is deleted on the other, with its to-dos, and its events by the phone they are on', () async {
    final phoneB = FakeStudyCalendar();
    await b.close();
    b = await _Device.open('${dir.path}/b2.db', phoneB, () => now);
    await approve(a, await biology(a, const CalendarTarget.makeAt(CalendarPlace.phone)));
    await _send(a, b);
    expect(await b.openTasks(), isNotEmpty);
    await b.planner.remove(b.plan.id);
    expect(await b.openTasks(), isEmpty);
    await _send(b, a);
    expect(a.planner.plans, isEmpty);
    expect(await a.openTasks(), isEmpty);
    await a.planner.refresh(lookAtCalendar: true);
    expect(server.written, isEmpty);
    // the plan stays deleted after a restart
    await a.close();
    a = await _Device.open('${dir.path}/a.db', server, () => now);
    expect(a.planner.plans, isEmpty);
  });

  test('approved on both devices at once: one approval stays, and the events and to-dos of the other go', () async {
    await approve(a, await biology(a, const CalendarTarget.calendar('srv/study')));
    await _send(a, b);
    await approve(a, a.plan.copyWith(windowStart: 17 * 60, windowEnd: 21 * 60));
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await approve(b, b.plan.copyWith(windowStart: 14 * 60, windowEnd: 18 * 60));
    await _send(b, a);
    await a.planner.refresh(lookAtCalendar: true);
    await _send(a, b);
    await b.planner.refresh(lookAtCalendar: true);
    expect(a.plan.toJson(), b.plan.toJson());
    expect(a.plan.windowStart, 14 * 60, reason: 'b approved last');
    expect(server.written.keys.toSet(), {for (final s in a.plan.sessions) if (s.eventId != null) s.eventId!}, reason: 'no event of a\'s approval is left');
    final ids = {for (final s in a.plan.sessions) s.taskId!};
    expect((await a.openTasks()).keys.toSet(), ids);
    expect((await b.openTasks()).keys.toSet(), ids);
  });

  for (final (name, win) in [('different hours', (14 * 60, 18 * 60)), ('the same hours', (17 * 60, 21 * 60))]) {
    test('approved on both devices at once with $name: no to-do or event is lost or doubled, whichever way the two meet', () async {
      await approve(a, await biology(a, const CalendarTarget.calendar('srv/study')));
      await _send(a, b);
      await approve(a, a.plan.copyWith(windowStart: 17 * 60, windowEnd: 21 * 60));
      await approve(b, b.plan.copyWith(windowStart: win.$1, windowEnd: win.$2));
      for (var i = 0; i < 2; i++) {
        await _send(a, b);
        await _send(b, a);
        await a.planner.refresh(lookAtCalendar: true);
        await b.planner.refresh(lookAtCalendar: true);
      }
      expect(a.plan.toJson(), b.plan.toJson());
      final future = [for (final s in a.plan.sessions) if (s.session.start.isAfter(now)) s];
      expect(future, isNotEmpty);
      // every session to come has exactly one to-do on each device and exactly one event in the calendar
      for (final d in [a, b]) {
        final open = await d.openTasks();
        expect(open.keys.toSet(), {for (final s in future) s.taskId!}, reason: 'to-dos of ${d == a ? 'a' : 'b'}');
        expect(open.length, future.length);
      }
      expect(future.every((s) => s.eventId != null), isTrue);
      expect(server.written.keys.toSet(), {for (final s in a.plan.sessions) if (s.eventId != null) s.eventId!});
      expect(server.written.length, future.length, reason: 'one event for each session');
    });
  }

  test('approved at once, one device with new hours and the other unchanged and later: the sessions the unchanged one kept still have their to-do and event', () async {
    await approve(a, await biology(a, const CalendarTarget.calendar('srv/study')));
    await _send(a, b);
    await approve(a, a.plan.copyWith(windowStart: 17 * 60, windowEnd: 21 * 60));
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await approve(b, b.plan);
    for (var i = 0; i < 2; i++) {
      await _send(b, a);
      await a.planner.refresh(lookAtCalendar: true);
      await _send(a, b);
      await b.planner.refresh(lookAtCalendar: true);
    }
    expect(a.plan.toJson(), b.plan.toJson());
    final future = [for (final s in a.plan.sessions) if (s.session.start.isAfter(now) && !s.skipped) s];
    expect(future, isNotEmpty);
    expect(a.plan.sessions.any((s) => s.gone), isFalse, reason: 'no session reads as deleted in the calendar app');
    for (final d in [a, b]) {
      expect((await d.openTasks()).keys.toSet(), {for (final s in future) s.taskId!}, reason: 'to-dos of ${d == a ? 'a' : 'b'}');
    }
    expect(server.written.keys.toSet(), {for (final s in future) s.eventId!});
  });

  test('plans kept before plans synced get a key each; their to-dos count as made here', () async {
    await approve(a, await biology(a, const CalendarTarget.makeAt(CalendarPlace.phone)));
    final id = a.plan.id;
    final json = (a.plan.toJson()..remove('calDevice'));
    await a.close();
    final db = await AppDatabase.open(path: '${dir.path}/a.db');
    await db.delete('settings', where: 'key LIKE ?', whereArgs: ['study_%']);
    await SettingsRepository(db).set('study_plans', jsonEncode([json]));
    await db.close();
    a = await _Device.open('${dir.path}/a.db', server, () => now);
    expect(a.plan.id, id);
    expect(await a.settings.get('study_plans'), isNull);
    expect(await a.settings.get('${StudyPlanner.planPrefix}$id'), isNotNull);
    expect(a.plan.calendarDevice, isNotNull, reason: 'its phone calendar is this device\'s');
    expect(a.planner.writesCalendarOf(a.plan), isTrue);
    // a to-do deleted here is not made again: the plan says it was dropped
    final gone = a.plan.sessions.first.taskId!;
    await a.tasks.deleteTask(gone);
    await a.planner.refresh();
    expect((await a.openTasks()).containsKey(gone), isFalse);
    expect(a.planner.attentionOf(id).dropped, 1);
  });
  test('parts changed on one device are not undone by a plan approved on the other without them', () async {
    await approve(a, await biology(a, const CalendarTarget.calendar('srv/study')));
    await _send(a, b);
    final first = a.plan.units.first, second = a.plan.units[1];
    var edited = applyEdit(a.plan, UnitEdit.set('e1', 1, first.id, title: 'The cell'));
    edited = applyEdit(edited, UnitEdit.add('e2', 2, const StudyUnit(id: 'manual#1', noteId: '', title: 'Lab report', minutes: 30, edited: true)));
    edited = applyEdit(edited, UnitEdit.split('e3', 3, second.id, 'n1#m1', page: second.fromPage! + 5));
    await approve(a, edited);
    // b has not heard of it, and its plan, made again there, is the newer one
    now = now.add(const Duration(minutes: 5));
    await approve(b, b.plan);
    await _send(b, a);
    expect(a.plan.unit(first.id)!.title, 'The cell');
    expect(a.plan.unit('manual#1'), isNotNull);
    expect(a.plan.unit('n1#m1'), isNotNull);
    await _send(a, b);
    expect(b.plan.unit(first.id)!.title, 'The cell');
    expect([for (final u in b.plan.units) u.id], [for (final u in a.plan.units) u.id]);
  });

  UnitEdit put(String key, int at, String id, DateTime start, StudyPlanEntry e, {BookedSession? was, List<SessionItem>? items, int minutes = 40}) {
    final session = PlannedSession(start, minutes, items ?? [const SessionItem(WorkKind.note, minutes: 40, note: 'Lab report')]);
    return UnitEdit.put(key, at, id, session, 'Biology: by hand', was: was);
  }

  Set<String> eventsOf(StudyPlanEntry e) => {for (final s in e.sessions) if (s.eventId != null) s.eventId!};

  test('a session added by hand is shown, written only on approval, and kept when the plan is made again', () async {
    await approve(a, await biology(a, const CalendarTarget.calendar('srv/study')));
    final written = server.written.length, tasks = (await a.openTasks()).length;
    final at = DateTime(2026, 6, 3, 9);
    final learn = [SessionItem(WorkKind.learn, unitId: a.plan.units.first.id, from: 0, to: 0.5, minutes: 40)];
    final proposal = await a.planner.propose(applyEdit(a.plan, put('s1', 1, 'hand1', at, a.plan, items: learn)));
    final shown = proposal.sessions.singleWhere((s) => s.pinned != null);
    expect([shown.session.start, shown.change], [at, SessionChange.added]);
    expect(server.written.length, written, reason: 'nothing before approval');
    expect((await a.openTasks()).length, tasks);

    await a.planner.approve(proposal);
    final mine = a.plan.sessions.singleWhere((s) => s.id == 'hand1');
    expect([mine.moved, mine.taskId != null, mine.eventId != null], [true, true, true]);
    expect((await a.openTasks())[mine.taskId]!.title, '09:00 Biology: by hand');
    expect(server.written.keys.toSet(), eventsOf(a.plan));

    // made again: it stays as it is, and its work is not planned a second time
    final again = await a.planner.propose(a.plan);
    expect(again.sessions.singleWhere((s) => s.pinned != null).change, SessionChange.same);
    expect(again.removed, isEmpty);
    final first = [for (final s in again.sessions) if (s.pinned == null) ...s.session.items.where((i) => i.kind == WorkKind.learn && i.unitId == a.plan.units.first.id)];
    expect(first.every((i) => i.from >= 0.5 - 1e-6), isTrue);
    await a.planner.approve(again);
    expect(a.plan.sessions.singleWhere((s) => s.id == 'hand1').taskId, mine.taskId, reason: 'left alone');

    // moved: the event and the to-do of the old time go
    final moved = applyEdit(a.plan, put('s2', 2, 'hand1', DateTime(2026, 6, 4, 9), a.plan, was: a.plan.sessions.singleWhere((s) => s.id == 'hand1'), items: learn));
    await approve(a, moved);
    final now_ = a.plan.sessions.singleWhere((s) => s.id == 'hand1');
    expect(now_.session.start, DateTime(2026, 6, 4, 9));
    expect((await a.openTasks()).containsKey(mine.taskId), isFalse);
    expect(server.written.keys.toSet(), eventsOf(a.plan));
    expect((await a.openTasks()).keys.toSet(), {for (final s in a.plan.sessions) s.taskId!});
  });

  test('a removed session does not come back, and its time can be freed again', () async {
    await approve(a, await biology(a, const CalendarTarget.calendar('srv/study')));
    await _send(a, b);
    final gone = a.plan.sessions[1];
    final dropped = applyEdit(a.plan, UnitEdit.drop('d1', 1, gone));
    final proposal = await a.planner.propose(dropped);
    expect(proposal.removed.map((s) => s.key), contains(gone.key));
    await a.planner.approve(proposal);
    expect(a.plan.sessions.any((s) => s.key == gone.key), isFalse);
    expect((await a.openTasks()).containsKey(gone.taskId), isFalse);
    expect(server.written.keys.toSet(), eventsOf(a.plan));
    await approve(a, a.plan);
    expect(a.plan.sessions.any((s) => s.key == gone.key), isFalse);

    await _send(a, b);
    expect(b.plan.blocked, hasLength(1));
    await approve(a, applyEdit(a.plan, UnitEdit.free('f1', 2, a.plan.blocked.single)));
    expect(a.plan.blocked, isEmpty);
    expect(a.plan.sessions.any((s) => s.key == gone.key), isTrue, reason: 'the time is used again');
    // b's blocked time does not bring it back
    now = now.add(const Duration(minutes: 5));
    await approve(b, b.plan.copyWith(windowStart: 17 * 60, windowEnd: 21 * 60));
    await _send(b, a);
    expect(a.plan.windowStart, 17 * 60);
    expect(a.plan.blocked, isEmpty);
  });

  test('sessions changed on one device are not undone by a plan approved on the other without them', () async {
    await approve(a, await biology(a, const CalendarTarget.calendar('srv/study')));
    await _send(a, b);
    final gone = a.plan.sessions[2];
    var edited = applyEdit(a.plan, put('s1', 1, 'hand1', DateTime(2026, 6, 3, 9), a.plan));
    edited = applyEdit(edited, UnitEdit.drop('d1', 2, gone));
    await approve(a, edited);
    final mine = a.plan.sessions.singleWhere((s) => s.id == 'hand1');
    now = now.add(const Duration(minutes: 5));
    await approve(b, b.plan.copyWith(windowStart: 17 * 60, windowEnd: 21 * 60));
    await _send(b, a);
    await a.planner.refresh(lookAtCalendar: true);
    await _send(a, b);
    await b.planner.refresh(lookAtCalendar: true);
    for (final d in [a, b]) {
      expect(d.plan.sessions.singleWhere((s) => s.id == 'hand1').taskId, mine.taskId);
      expect(d.plan.sessions.any((s) => s.key == gone.key), isFalse);
      expect((await d.openTasks()).keys.toSet(), {for (final s in d.plan.sessions) s.taskId!});
    }
    expect(a.plan.toJson(), b.plan.toJson());
    expect(server.written.keys.toSet(), eventsOf(a.plan));
  });

  test('sessions and plans kept before sessions could be set by hand load as before', () {
    final s = BookedSession.fromJson({'start': '2026-06-02T16:00:00', 'min': 45, 'items': [{'k': 'cards', 'm': 10}], 'title': 'x', 'task': 't', 'moved': true})!;
    expect([s.id, s.moved, s.session.items.single.note], [null, true, null]);
    expect(s.toJson().containsKey('id'), isFalse);
    final item = SessionItem.fromJson(const SessionItem(WorkKind.note, minutes: 5, note: 'n').toJson())!;
    expect(item.note, 'n');
  });
}
