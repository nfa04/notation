import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/devicesync/sync_library.dart' show syncedSetting;
import 'package:notes/review/focus.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  group('the timer', () {
    late DateTime now;
    late FocusTimer timer;
    late List<FocusEntry> logged;
    late List<FocusPhaseEnd> ends;

    void pass(int minutes, {int seconds = 0}) {
      now = now.add(Duration(minutes: minutes, seconds: seconds));
      timer.tick();
    }

    setUp(() {
      now = DateTime(2026, 12, 14, 9);
      logged = [];
      ends = [];
      timer = FocusTimer(clock: () => now)
        ..onLog = logged.add
        ..onPhaseEnd = ends.add;
    });

    test('focus, then a break, then nothing; the stretch is logged when it ends', () {
      timer.start(const FocusPlace(noteId: 'n1'));
      expect((timer.phase, timer.remaining), (FocusPhase.focus, const Duration(minutes: 25)));
      pass(24, seconds: 59);
      expect(timer.phase, FocusPhase.focus);
      pass(0, seconds: 1);
      expect(timer.phase, FocusPhase.shortBreak);
      expect(logged.single.minutes, 25);
      expect(logged.single.completed, isTrue);
      expect(logged.single.start, DateTime(2026, 12, 14, 9));
      expect(timer.remaining, const Duration(minutes: 5));
      pass(5);
      expect(timer.phase, FocusPhase.idle);
      expect([for (final e in ends) (e.ended, e.next)], [(FocusPhase.focus, FocusPhase.shortBreak), (FocusPhase.shortBreak, FocusPhase.idle)]);
      expect(logged, hasLength(1), reason: 'a break is not logged');
    });

    test('every fourth stretch is followed by a long break, then the count starts again', () {
      for (var round = 1; round <= 4; round++) {
        timer.start();
        pass(25);
        expect(timer.phase, round == 4 ? FocusPhase.longBreak : FocusPhase.shortBreak, reason: 'stretch $round');
        pass(round == 4 ? 15 : 5);
        expect(timer.phase, FocusPhase.idle);
      }
      expect(logged, hasLength(4));
      timer.start();
      pass(25);
      expect(timer.phase, FocusPhase.shortBreak, reason: 'the fifth is the first of a new round');
    });

    test('the count is forgotten after a long time without the timer', () {
      for (var i = 0; i < 3; i++) {
        timer.start();
        pass(25);
        pass(5);
      }
      expect(timer.completedInRound, 3);
      now = now.add(const Duration(hours: 3));
      timer.start();
      expect(timer.completedInRound, 0);
    });

    test('pause stops the clock, resume goes on with what was left', () {
      timer.start();
      pass(10);
      timer.pause();
      expect((timer.paused, timer.remaining), (true, const Duration(minutes: 15)));
      pass(60);
      expect(timer.phase, FocusPhase.focus, reason: 'a paused timer never ends');
      expect(logged, isEmpty);
      timer.resume();
      pass(14, seconds: 59);
      expect(timer.phase, FocusPhase.focus);
      pass(0, seconds: 1);
      expect(timer.phase, FocusPhase.shortBreak);
      expect(logged.single.minutes, 25);
    });

    test('abandoning a stretch keeps the whole minutes and marks it as not completed; under a minute keeps nothing', () {
      timer.start(const FocusPlace(noteId: 'n1', page: 3));
      pass(0, seconds: 50);
      timer.stop();
      expect(timer.phase, FocusPhase.idle);
      expect(logged, isEmpty);
      timer.start(const FocusPlace(noteId: 'n1', page: 3));
      pass(7, seconds: 40);
      timer.stop();
      expect(logged.single.minutes, 7);
      expect(logged.single.completed, isFalse);
      expect(logged.single.place.page, 3);
      expect(timer.completedInRound, 0, reason: 'an abandoned stretch does not count towards the long break');
    });

    test('skipping a break begins the next stretch for the same place; stopping a break logs nothing', () {
      timer.start(const FocusPlace(folderId: 'c1'));
      pass(25);
      timer.skipBreak();
      expect((timer.phase, timer.place.folderId, timer.remaining), (FocusPhase.focus, 'c1', const Duration(minutes: 25)));
      pass(25);
      timer.stop();
      expect(timer.phase, FocusPhase.idle);
      expect(logged, hasLength(2));
    });

    test('lengths come from the config', () {
      timer.config = const FocusConfig().copyWith(focusMinutes: 50, breakMinutes: 10, longEvery: 2);
      timer.start();
      pass(49);
      expect(timer.phase, FocusPhase.focus);
      pass(1);
      expect(timer.remaining, const Duration(minutes: 10));
      pass(10);
      timer.start();
      pass(50);
      expect(timer.phase, FocusPhase.longBreak);
    });
  });

  group('the log', () {
    late Database db;
    late SettingsRepository settings;
    late FocusRepository log;

    setUp(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      await db.delete('settings');
      settings = SettingsRepository(db);
      log = FocusRepository(settings);
    });

    FocusEntry entry(String id, DateTime start, int minutes, FocusPlace place, {bool completed = true}) => FocusEntry(id: id, start: start, minutes: minutes, place: place, completed: completed);

    test('stretches are logged against the place they were started for and found again after a restart', () async {
      await log.add(entry('a', DateTime(2026, 12, 14, 9), 25, const FocusPlace(noteId: 'n1', page: 2)));
      await log.add(entry('b', DateTime(2026, 12, 14, 10), 25, const FocusPlace(noteId: 'n1', page: 5), completed: false));
      await log.add(entry('c', DateTime(2026, 12, 13, 10), 20, const FocusPlace(noteId: 'n2', folderId: 'f1', planId: 'p1', unitId: 'u1', sessionKey: 'k1')));
      final again = FocusRepository(settings);
      await again.load();
      expect(again.entries.map((e) => e.id), ['b', 'a', 'c'], reason: 'the latest first');
      expect(again.minutesForNote('n1'), 50);
      expect(again.minutesForNote('n1', page: 2), 25);
      expect(again.minutesForNote('n2'), 20);
      expect(again.minutesForSession('p1', 'k1'), 20);
      expect(again.minutesForSession('p1', 'other'), 0);
      expect(again.minutesForUnit('p1', 'u1'), 20);
      expect(again.entries.firstWhere((e) => e.id == 'b').completed, isFalse);
      expect(again.entries.firstWhere((e) => e.id == 'c').place.folderId, 'f1');
    });

    test('the minutes of a day and the week strip', () async {
      await log.add(entry('a', DateTime(2026, 12, 14, 9), 25, const FocusPlace()));
      await log.add(entry('b', DateTime(2026, 12, 14, 23, 30), 10, const FocusPlace()));
      await log.add(entry('c', DateTime(2026, 12, 12, 8), 30, const FocusPlace()));
      expect(log.minutesOn(DateTime(2026, 12, 14, 12)), 35);
      expect(log.week(DateTime(2026, 12, 14)), [0, 0, 0, 0, 30, 0, 35]);
    });

    test('the timer service logs what the timer ends, and keeps its lengths', () async {
      var now = DateTime(2026, 12, 14, 9);
      final service = FocusService(settings, log: log, timer: FocusTimer(clock: () => now));
      await service.setConfig(service.config.copyWith(focusMinutes: 30));
      service.start(const FocusPlace(noteId: 'n9'));
      now = now.add(const Duration(minutes: 12));
      service.timer.stop();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(log.minutesForNote('n9'), 12);
      final other = FocusService(settings, log: FocusRepository(settings));
      await other.load();
      expect(other.config.focusMinutes, 30);
      expect(other.log.minutesForNote('n9'), 12);
      service.dispose();
      other.dispose();
    });
  });

  group('a running timer survives a restart', () {
    late Database db;
    late SettingsRepository settings;
    late DateTime now;
    setUp(() async {
      db = await AppDatabase.open(path: inMemoryDatabasePath);
      await db.delete('settings');
      settings = SettingsRepository(db);
      now = DateTime(2026, 12, 14, 9);
    });

    Future<FocusService> open() async {
      final s = FocusService(settings, timer: FocusTimer(clock: () => now));
      await s.load();
      return s;
    }

    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 50));

    test('mid-stretch', () async {
      final a = await open();
      a.start(const FocusPlace(noteId: 'n1'));
      now = now.add(const Duration(minutes: 10));
      await settle();
      final b = await open();
      expect((b.timer.phase, b.timer.paused, b.timer.remaining, b.timer.place.noteId), (FocusPhase.focus, false, const Duration(minutes: 15), 'n1'));
      expect(syncedSetting(FocusService.runningKey), isFalse);
      a.dispose();
      b.dispose();
    });

    test('after the end: logged as completed, moved on, no sound', () async {
      final a = await open();
      a.start(const FocusPlace(noteId: 'n1'));
      await settle();
      now = now.add(const Duration(minutes: 27));
      final ends = <FocusPhaseEnd>[];
      final b = FocusService(settings, timer: FocusTimer(clock: () => now))..announce = ends.add;
      await b.load();
      await settle();
      expect(ends, isEmpty);
      expect((b.timer.phase, b.timer.remaining), (FocusPhase.shortBreak, const Duration(minutes: 3)));
      expect(b.log.entries.single.minutes, 25);
      expect(b.log.entries.single.completed, isTrue);
      expect(b.log.entries.single.start, DateTime(2026, 12, 14, 9));
      expect(b.timer.completedInRound, 1);
      now = now.add(const Duration(hours: 1));
      final c = await open();
      expect(c.timer.running, isFalse, reason: 'the break is over too');
      a.dispose();
      b.dispose();
      c.dispose();
    });

    test('paused', () async {
      final a = await open();
      a.start();
      now = now.add(const Duration(minutes: 5));
      a.timer.pause();
      await settle();
      now = now.add(const Duration(hours: 3));
      final b = await open();
      expect((b.timer.phase, b.timer.paused, b.timer.remaining), (FocusPhase.focus, true, const Duration(minutes: 20)));
      expect(b.log.entries, isEmpty);
      a.dispose();
      b.dispose();
    });
  });

  test('the stretches and the lengths are synced settings; two devices end up with both devices\' stretches', () async {
    expect(syncedSetting('focus:abc'), isTrue);
    expect(syncedSetting(FocusConfig.key), isTrue);
    final dir = await Directory.systemTemp.createTemp('focus_sync');
    addTearDown(() => dir.delete(recursive: true));
    final a = await AppDatabase.open(path: '${dir.path}/a.db');
    final b = await AppDatabase.open(path: '${dir.path}/b.db');
    final sa = SettingsRepository(a), sb = SettingsRepository(b);
    final la = FocusRepository(sa), lb = FocusRepository(sb);
    await la.add(FocusEntry(id: 'x1', start: DateTime(2026, 12, 14, 9), minutes: 25, place: const FocusPlace(noteId: 'n1'), completed: true));
    await lb.add(FocusEntry(id: 'y1', start: DateTime(2026, 12, 14, 11), minutes: 15, place: const FocusPlace(noteId: 'n1'), completed: false));
    Future<void> send(SettingsRepository from, SettingsRepository to) async {
      for (final e in (await from.allWhere(syncedSetting)).entries) {
        if (!e.key.startsWith('focus:')) continue;
        await to.setFromSync(e.key, e.value.value, e.value.changedAt, hlc: e.value.hlc);
      }
    }

    await send(sa, sb);
    await send(sb, sa);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(la.minutesForNote('n1'), 40, reason: 'the sync told it');
    expect(lb.minutesForNote('n1'), 40);
    expect(lb.entries.map((e) => e.id).toSet(), {'x1', 'y1'});
    await a.close();
    await b.close();
  });
}
