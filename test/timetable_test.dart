import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/app/app_services.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/devicesync/sync_library.dart' show syncedSetting;
import 'package:notes/navigation/navigation_requests.dart';
import 'package:notes/review/timetable.dart';
import 'package:notes/screens/calendar_view.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/timetable_screen.dart';
import 'package:notes/style/app_theme.dart';
import 'package:notes/style/style_service.dart';
import 'package:notes/sync/caldav_service.dart';
import 'package:notes/sync/device_calendar_service.dart';
import 'package:notes/shortcuts/shortcut_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'audio_ui_test.dart' show FakePlayer;
import 'lecture_test.dart' show FakeMic;
import 'support/temp_dir.dart';

// 2026-12-14 is a Monday.
TimetableSlot slot(String id, {int weekday = 1, int from = 10 * 60, int to = 12 * 60, SlotKind kind = SlotKind.lecture, DateTime? start, DateTime? until, List<DateTime> skipped = const [], String room = 'HG E 7'}) =>
    TimetableSlot(id: id, weekday: weekday, startMinutes: from, endMinutes: to, kind: kind, from: start, until: until, skipped: skipped, room: room);

void main() {
  setUpAll(AppDatabase.initFfi);

  group('a slot', () {
    test('takes place on its weekday only, inside the term, and not in a skipped week', () {
      final s = slot('a', start: DateTime(2026, 12, 14), until: DateTime(2027, 1, 18), skipped: [DateTime(2026, 12, 30)]); // (a Wednesday of the week of the 28th)
      expect(s.occursOn(DateTime(2026, 12, 14, 15)), isTrue);
      expect(s.occursOn(DateTime(2026, 12, 15)), isFalse, reason: 'a Tuesday');
      expect(s.occursOn(DateTime(2026, 12, 7)), isFalse, reason: 'before the term');
      expect(s.occursOn(DateTime(2026, 12, 21)), isTrue);
      expect(s.occursOn(DateTime(2026, 12, 28)), isFalse, reason: 'its week is skipped (any day of the week names it)');
      expect(s.occursOn(DateTime(2027, 1, 4)), isTrue);
      expect(s.occursOn(DateTime(2027, 1, 18)), isTrue, reason: 'the last day of the term counts');
      expect(s.occursOn(DateTime(2027, 1, 25)), isFalse, reason: 'after the term');
      expect(s.skipped, [DateTime(2026, 12, 28)], reason: 'kept as the Monday of the week');
    });

    test('goes to JSON and back, and a damaged line is left out', () {
      final s = slot('a', kind: SlotKind.lab, start: DateTime(2026, 9, 14), until: DateTime(2026, 12, 18), skipped: [DateTime(2026, 11, 3)]);
      final back = TimetableSlot.fromJson(s.toJson())!;
      expect([back.id, back.weekday, back.startMinutes, back.endMinutes, back.room, back.kind, back.from, back.until, back.skipped], ['a', 1, 600, 720, 'HG E 7', SlotKind.lab, DateTime(2026, 9, 14), DateTime(2026, 12, 18), [DateTime(2026, 11, 2)]]);
      expect(TimetableSlot.fromJson({'id': 'x', 'day': 9, 'from': 1, 'to': 2}), isNull);
      expect(TimetableSlot.fromJson('nonsense'), isNull);
      final t = Timetable.fromJson({'folder': 'f', 'slots': [s.toJson(), 'broken'], 'remind': 10, 'template': 't1'})!;
      expect((t.slots.length, t.remind, t.remindMinutes, t.templateId), (1, true, 10, 't1'));
      expect(Timetable.fromJson({'folder': 'f'})!.remind, isFalse);
    });
  });

  group('the weeks', () {
    final table = Timetable(folderId: 'f', slots: [slot('mon'), slot('wed', weekday: 3, from: 8 * 60, to: 9 * 60, kind: SlotKind.exercise)]);

    test('the slots of a day and of a stretch of days, in order', () {
      expect([for (final o in table.occurrencesOn(DateTime(2026, 12, 14))) o.slot.id], ['mon']);
      final week = table.occurrencesIn(DateTime(2026, 12, 14), DateTime(2026, 12, 21));
      expect([for (final o in week) o.slot.id], ['mon', 'wed']);
      expect(week.first.start, DateTime(2026, 12, 14, 10));
      expect(week.first.end, DateTime(2026, 12, 14, 12));
      expect(table.occurrencesIn(DateTime(2026, 12, 14), DateTime(2027, 1, 4)), hasLength(6));
    });

    test('today\'s lecture: the slot on now or about to begin, a lecture before an exercise that overlaps it', () async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      await db.delete('settings');
      final repo = TimetableRepository(SettingsRepository(db));
      await repo.save(Timetable(folderId: 'f', slots: [slot('lab', kind: SlotKind.lab, from: 10 * 60, to: 13 * 60), slot('lec', from: 11 * 60, to: 12 * 60)]));
      expect(repo.current(DateTime(2026, 12, 14, 9, 30)), isNull, reason: 'earlier than the quarter of an hour before');
      expect(repo.current(DateTime(2026, 12, 14, 9, 50))!.slot.id, 'lab', reason: 'about to begin');
      expect(repo.current(DateTime(2026, 12, 14, 11, 30))!.slot.id, 'lec', reason: 'the lecture comes first');
      expect(repo.current(DateTime(2026, 12, 14, 12, 30))!.slot.id, 'lab');
      expect(repo.current(DateTime(2026, 12, 14, 13)), isNull, reason: 'over');
      expect(repo.current(DateTime(2026, 12, 15, 11)), isNull, reason: 'another day');
    });

    test('a calendar gets one repeating event for each run of weeks; a skipped week splits it', () {
      final s = slot('a', start: DateTime(2026, 12, 14), until: DateTime(2027, 1, 25), skipped: [DateTime(2026, 12, 28), DateTime(2027, 1, 4)]);
      final runs = calendarRuns(s, DateTime(2026, 9, 1));
      expect([for (final r in runs) (r.first, r.last)], [(DateTime(2026, 12, 14), DateTime(2026, 12, 21)), (DateTime(2027, 1, 11), DateTime(2027, 1, 25))]);
      final open = calendarRuns(slot('b'), DateTime(2026, 12, 12));
      expect([for (final r in open) (r.first, r.last)], [(DateTime(2026, 12, 14), null)], reason: 'the first Monday on or after the start; no end');
      final t = Timetable(folderId: 'f', slots: [s], remind: true, remindMinutes: 10);
      final events = calendarEventsOf(t, 'Algebra', DateTime(2026, 9, 1));
      expect(events, hasLength(2));
      expect(events.first.title, 'Algebra · Lecture');
      expect(events.first.start, DateTime(2026, 12, 14, 10));
      expect(events.first.end, DateTime(2026, 12, 14, 12));
      expect(events.first.rrule, startsWith('FREQ=WEEKLY;UNTIL='));
      expect(events.first.alarms, [10]);
      expect(events.first.location, 'HG E 7');
      expect(events.first.uid, isNot(events.last.uid));
      expect(calendarEventsOf(Timetable(folderId: 'f', slots: [slot('b')]), 'Algebra', DateTime(2026, 12, 12)).single.rrule, 'FREQ=WEEKLY');
    });
  });

  group('kept in the settings', () {
    late Database db;
    late SettingsRepository settings;
    setUp(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      await db.delete('settings');
      settings = SettingsRepository(db);
    });

    test('saved, read back, removed; reminders only for the courses that asked', () async {
      final repo = TimetableRepository(settings, folderNames: () async => {'f1': 'Algebra', 'f2': 'Analysis'});
      await repo.save(Timetable(folderId: 'f1', slots: [slot('a')], remind: true, remindMinutes: 15));
      await repo.save(Timetable(folderId: 'f2', slots: [slot('b', weekday: 2)]));
      final again = TimetableRepository(settings, folderNames: () async => {'f1': 'Algebra', 'f2': 'Analysis'});
      await again.load();
      expect(again.tables.keys, unorderedEquals(['f1', 'f2']));
      expect(again.nameOf('f1'), 'Algebra');
      final alarms = again.alarms(DateTime(2026, 12, 14), DateTime(2026, 12, 22));
      expect([for (final a in alarms) a.at], [DateTime(2026, 12, 14, 9, 45), DateTime(2026, 12, 21, 9, 45)], reason: 'Analysis did not ask');
      expect(alarms.first.title, 'Algebra · Lecture');
      expect(alarms.first.key, isNot(alarms.last.key));
      await again.remove('f1');
      final third = TimetableRepository(settings);
      await third.load();
      expect(third.tables.keys, ['f2'], reason: 'a removed one stays out (and the line that says so is what the other devices hear)');
      await third.save(const Timetable(folderId: 'f2')); // no slots, no reminders: it is removed
      expect(third.of('f2'), isNull);
    });

    test('an older line that holds the reminder is moved to the personal key once', () async {
      await settings.set('timetable:f1', jsonEncode({'folder': 'f1', 'slots': [slot('a').toJson()], 'remind': 20}));
      final repo = TimetableRepository(settings);
      await repo.load();
      expect((repo.of('f1')!.remind, repo.of('f1')!.remindMinutes), (true, 20));
      expect(jsonDecode((await settings.get('timetable_alarm:f1'))!), {'on': true, 'minutes': 20});
      expect(syncedSetting('timetable_alarm:f1'), isTrue);
      await settings.set('timetable_alarm:f1', jsonEncode({'on': false, 'minutes': 20}));
      await repo.load();
      expect(repo.of('f1')!.remind, isFalse, reason: 'the personal key wins over the old flag');
      await repo.save(repo.of('f1')!.copyWith(remind: true, remindMinutes: 10));
      expect(jsonDecode((await settings.get('timetable:f1'))!), isNot(contains('remind')));
    });

    test('two devices end up with the same timetable', () async {
      expect(syncedSetting('timetable:f1'), isTrue);
      final dir = await Directory.systemTemp.createTemp('timetable_sync');
      addTearDown(() => deleteTree(dir));
      final a = await AppDatabase.open(path: '${dir.path}/a.db');
      final b = await AppDatabase.open(path: '${dir.path}/b.db');
      final sa = SettingsRepository(a), sb = SettingsRepository(b);
      final ra = TimetableRepository(sa), rb = TimetableRepository(sb);
      await ra.save(Timetable(folderId: 'f1', slots: [slot('a'), slot('b', weekday: 4)], templateId: 'tpl'));
      for (final e in (await sa.allWhere(syncedSetting)).entries) {
        if (e.key.startsWith('timetable:')) await sb.setFromSync(e.key, e.value.value, e.value.changedAt, hlc: e.value.hlc);
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(rb.of('f1')!.slots.map((s) => s.id), ['a', 'b']);
      expect(rb.of('f1')!.templateId, 'tpl');
      await a.close();
      await b.close();
    });
  });

  group('the note of a lecture', () {
    late NoteRepository repo;
    late String folder;
    setUp(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      for (final t in ['notes', 'folders']) {
        await db.delete(t);
      }
      repo = NoteRepository(db);
      folder = await repo.createFolder('Algebra');
    });

    test('is called "<course> – <date>", made in the course folder when there is none, and found again after', () async {
      expect(lectureNoteTitle('Algebra', DateTime(2026, 12, 14, 10)), 'Algebra – 2026-12-14');
      final first = await openOrCreateLectureNote(repo, folderId: folder, course: 'Algebra', day: DateTime(2026, 12, 14, 10));
      expect(first.created, isTrue);
      final info = (await repo.noteInfo(first.id))!;
      expect((info.title, info.folderId), ('Algebra – 2026-12-14', folder));
      final again = await openOrCreateLectureNote(repo, folderId: folder, course: 'Algebra', day: DateTime(2026, 12, 14, 18));
      expect((again.id, again.created), (first.id, false), reason: 'the same day: the same note');
      final next = await openOrCreateLectureNote(repo, folderId: folder, course: 'Algebra', day: DateTime(2026, 12, 21));
      expect((next.created, next.id == first.id), (true, false));
      // the same title in another folder is not the lecture note of this course
      final other = await repo.createFolder('Analysis');
      final elsewhere = await openOrCreateLectureNote(repo, folderId: other, course: 'Algebra', day: DateTime(2026, 12, 14));
      expect(elsewhere.created, isTrue);
      expect(elsewhere.id, isNot(first.id));
      // a template that cannot be used (none given here) gives a blank note, like every new note
      final blank = await openOrCreateLectureNote(repo, folderId: folder, course: 'Algebra', day: DateTime(2026, 12, 28), templateId: 'gone');
      expect(blank.created, isTrue);
    });

    test('opening it publishes the request and the offer to record; nothing is recorded', () async {
      final db = repo.database;
      final timetable = TimetableRepository(SettingsRepository(db), folderNames: () async => {folder: 'Algebra'});
      await timetable.save(Timetable(folderId: folder, slots: [slot('a')]));
      final nav = NavigationRequests();
      final queued = <NavigationRequest>[];
      nav.requests.listen(queued.add);
      final o = timetable.current(DateTime(2026, 12, 14, 10, 30))!;
      final id = await openLectureNote(repo, nav, timetable, o);
      await Future<void>.delayed(Duration.zero);
      expect(((queued.single) as OpenNoteRequest).noteId, id);
      expect(nav.pending<AtRecordingOffer>(id) != null, isTrue);
      expect((await repo.noteInfo(id))!.title, 'Algebra – 2026-12-14');
    });
  });

  group('the week view', () {
    testWidgets('lists the slots of the week, offers today\'s lecture note while one is on, and adds a slot', (tester) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late NoteRepository notes;
      late TimetableRepository timetable;
      late String folder;
      final nav = NavigationRequests();
      final asked = <NavigationRequest>[];
      nav.requests.listen(asked.add);
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        for (final t in ['settings', 'notes', 'folders']) {
          await db.delete(t);
        }
        notes = NoteRepository(db);
        folder = await notes.createFolder('Algebra');
        timetable = TimetableRepository(SettingsRepository(db), folderNames: () async => {folder: 'Algebra'});
        await timetable.save(Timetable(folderId: folder, slots: [slot('a'), slot('b', weekday: 3, from: 8 * 60, to: 9 * 60, kind: SlotKind.exercise)]));
        await timetable.load();
      });
      await tester.pumpWidget(MaterialApp(home: TimetableScreen(timetable: timetable, repository: notes, navigation: nav, clock: () => DateTime(2026, 12, 14, 10, 30))));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('timetable-slot-a')), findsOneWidget);
      expect(find.byKey(const ValueKey('timetable-slot-b')), findsOneWidget);
      expect(find.byKey(const ValueKey('lecture-now')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('lecture-now-open')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump();
      expect(asked.single, isA<OpenNoteRequest>());
      final id = (asked.single as OpenNoteRequest).noteId;
      expect(nav.pending<AtRecordingOffer>(id) != null, isTrue);
      expect((await tester.runAsync(() => notes.noteInfo(id)))!.title, 'Algebra – 2026-12-14');

      // a slot is added in the editor of the course
      await tester.tap(find.byKey(const ValueKey('timetable-slot-a')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('slot-add')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('slot-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('timetable-save')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();
      expect(timetable.of(folder)!.slots, hasLength(3));
    });
  });

  group('in the calendar', () {
    testWidgets('the slots are a read-only "Timetable" layer, and a tap offers the lecture note', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late AppServices app;
      late String folder;
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        for (final t in ['tasks', 'settings', 'notes', 'folders']) {
          await db.delete(t);
        }
        final settings = SettingsRepository(db);
        final notes = NoteRepository(db);
        final tasks = TaskRepository(db);
        folder = await notes.createFolder('Algebra');
        final timetable = TimetableRepository(settings, folderNames: () async => {folder: 'Algebra'});
        // a slot on every weekday, so that whatever day the test runs on the visible month has some
        await timetable.save(Timetable(folderId: folder, slots: [for (var d = 1; d <= 7; d++) slot('s$d', weekday: d)]));
        await timetable.load();
        app = AppServices(
          repository: notes,
          tasks: tasks,
          caldav: CalDavService(settings, tasks),
          device: DeviceCalendarService(settings),
          style: StyleService.inMemory(),
          appTheme: AppTheme.inMemory(),
          shortcuts: ShortcutService.inMemory(mac: false),
          timetable: timetable,
        );
      });
      await tester.pumpWidget(MaterialApp(home: CalendarView(repository: app.tasks, app: app)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('open-timetable')), findsOneWidget);
      expect(find.textContaining('Algebra · Lecture'), findsWidgets, reason: 'the slots are in the calendar');
      // (the day's list on the right shows today's slot)
      await tester.tap(find.text('Algebra · Lecture').last);
      await tester.pumpAndSettle();
      expect(find.text('Timetable'), findsWidgets, reason: 'the layer is named in the details');
      expect(find.byKey(const ValueKey('event-edit')), findsNothing, reason: 'read-only');
      expect(find.byKey(const ValueKey('event-delete')), findsNothing);
      expect(find.byKey(const ValueKey('event-lecture-note')), findsOneWidget);
    });

    testWidgets('the layer can be switched off, and stays off', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late AppServices app;
      late SettingsRepository settings;
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        for (final t in ['tasks', 'settings', 'notes', 'folders']) {
          await db.delete(t);
        }
        settings = SettingsRepository(db);
        final notes = NoteRepository(db);
        final tasks = TaskRepository(db);
        final folder = await notes.createFolder('Algebra');
        final timetable = TimetableRepository(settings, folderNames: () async => {folder: 'Algebra'});
        await timetable.save(Timetable(folderId: folder, slots: [for (var d = 1; d <= 7; d++) slot('s$d', weekday: d)]));
        await timetable.load();
        app = AppServices(
          repository: notes,
          tasks: tasks,
          caldav: CalDavService(settings, tasks),
          device: DeviceCalendarService(settings),
          style: StyleService.inMemory(),
          appTheme: AppTheme.inMemory(),
          shortcuts: ShortcutService.inMemory(mac: false),
          timetable: timetable,
        );
      });
      Future<void> open() async {
        await tester.pumpWidget(MaterialApp(home: CalendarView(repository: app.tasks, app: app)));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
        await tester.pumpAndSettle();
      }

      await open();
      expect(find.textContaining('Algebra · Lecture'), findsWidgets, reason: 'on by default');
      await tester.tap(find.byKey(const ValueKey('timetable-layer-toggle')));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pumpAndSettle();
      expect(find.textContaining('Algebra · Lecture'), findsNothing);
      expect(await tester.runAsync(() => settings.get(timetableLayerKey)), '0');
      await tester.pumpWidget(const SizedBox());
      await open();
      expect(find.textContaining('Algebra · Lecture'), findsNothing, reason: 'it stays off');
    });
  });

  group('in the editor', () {
    testWidgets('the offer to record shows a button; the microphone is only opened when it is pressed', (tester) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final mic = FakeMic();
      final nav = NavigationRequests();
      late NoteRepository repo;
      late AudioRepository audio;
      late Directory dir;
      late String id;
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        await db.delete('note_audio');
        repo = NoteRepository(db);
        dir = await Directory.systemTemp.createTemp('timetable_ui');
        audio = AudioRepository(db, root: () async => dir);
        id = await repo.createNote();
      });
      addTearDown(() => deleteTree(dir));
      nav.go(AtRecordingOffer(id)); // (asked before the editor exists, as when the note is opened for the first time)
      await tester.pumpWidget(MaterialApp(
        home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, audio: audio, soundPlayer: () => FakePlayer(), lectureMic: () => mic, navigation: nav),
      ));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('record-offer')), findsOneWidget);
      expect(find.text('Start recording'), findsOneWidget);
      expect(mic.recording, isFalse, reason: 'no automatic recording');
      expect(nav.pending<AtRecordingOffer>(id) != null, isFalse, reason: 'the offer is made once');
      await tester.tap(find.text('Start recording'));
      await tester.pumpAndSettle();
      expect(mic.recording, isTrue, reason: 'the tap starts it');
    });
  });
}
