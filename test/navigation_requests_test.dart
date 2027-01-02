import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/app/app_services.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/navigation/navigation_requests.dart';
import 'package:notes/reminders/reminder.dart';
import 'package:notes/screens/main_shell.dart';
import 'package:notes/style/app_theme.dart';
import 'package:notes/style/style_service.dart';
import 'package:notes/sync/caldav_service.dart';
import 'package:notes/sync/device_calendar_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('a request before anyone listens waits, and arrives in order to the first listener', () async {
    final nav = NavigationRequests();
    nav.publish(const OpenNoteRequest('a'));
    nav.publish(const ReminderTappedRequest(ReminderKind.task, null));
    expect(nav.queued, hasLength(2));
    final got = <NavigationRequest>[];
    final sub = nav.requests.listen(got.add);
    await Future<void>.delayed(Duration.zero);
    expect(got.map((r) => r is OpenNoteRequest ? r.noteId : 'task'), ['a', 'task']);
    expect(nav.queued, isEmpty);
    nav.publish(const OpenNoteRequest('b'));
    await Future<void>.delayed(Duration.zero);
    expect(got, hasLength(3));
    // the listener goes (the window closes): requests wait again for the next one
    await sub.cancel();
    nav.publish(const OpenNoteRequest('c'));
    expect(nav.queued, hasLength(1));
    final again = <NavigationRequest>[];
    nav.requests.listen(again.add);
    await Future<void>.delayed(Duration.zero);
    expect((again.single as OpenNoteRequest).noteId, 'c');
  });

  test('the queue is bounded: the oldest request goes first', () {
    final nav = NavigationRequests();
    for (var i = 0; i < NavigationRequests.maxQueued + 5; i++) {
      nav.publish(OpenNoteRequest('n$i'));
    }
    expect(nav.queued, hasLength(NavigationRequests.maxQueued));
    expect((nav.queued.first as OpenNoteRequest).noteId, 'n5');
  });

  test('without a shell the answers are none, and a newer shell is not detached by an older one', () {
    final nav = NavigationRequests();
    expect(nav.hasShell, isFalse);
    expect(nav.editorOf('x'), isNull);
    expect(nav.heldNotes(), isEmpty);
    expect(nav.context(), isNull);
    final old = Object(), fresh = Object();
    nav.attachShell(owner: old, editorOf: (_) => null, heldNotes: () => {'n'}, context: () => null);
    nav.attachShell(owner: fresh, editorOf: (_) => null, heldNotes: () => {'m'}, context: () => null);
    nav.detachShell(old);
    expect(nav.heldNotes(), {'m'});
    nav.detachShell(fresh);
    expect(nav.hasShell, isFalse);
  });

  testWidgets('a reminder tapped before the shell exists opens its note when the shell mounts', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository notes;
    late TaskRepository tasks;
    late SettingsRepository settings;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      notes = NoteRepository(db);
      tasks = TaskRepository(db);
      settings = SettingsRepository(db);
      await notes.createNote(title: 'Tapped note', id: 'tapped');
    });
    final services = AppServices(repository: notes, tasks: tasks, caldav: CalDavService(settings, tasks), device: DeviceCalendarService(settings), style: StyleService.inMemory(), appTheme: AppTheme.inMemory());
    // (a service asks for the note while the app is still starting)
    services.navigation.publish(const OpenNoteRequest('tapped'));
    await tester.pumpWidget(MaterialApp(home: AppScope(services: services, child: const MainShellNavigation())));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(services.navigation.hasShell, isTrue);
    expect(services.navigation.queued, isEmpty);
    expect(find.text('Tapped note'), findsWidgets);
    // a request with a place in the note: the shell shows the note and tells its editor where to go
    services.navigation.publish(const OpenNoteRequest('tapped', fragment: '^abc'));
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(services.navigation.pending<AtFragment>('tapped')?.fragment, '^abc');
    expect(services.navigation.activeNote()?.id, 'tapped');
    // the shell goes: what it answered goes with it
    await tester.pumpWidget(const SizedBox());
    expect(services.navigation.hasShell, isFalse);
  });

  test('dispose closes every broadcast controller', () async {
    final nav = NavigationRequests();
    var reqDone = false, destDone = false;
    nav.requests.listen((_) {}, onDone: () => reqDone = true);
    nav.destinations.listen((_) {}, onDone: () => destDone = true);
    nav.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(reqDone, isTrue);
    expect(destDone, isTrue);
  });

  test('a destination waits until an editor takes it: of each kind the latest for each note', () async {
    final nav = NavigationRequests();
    final told = <Destination>[];
    nav.destinations.listen(told.add);
    nav.go(const AtFragment('a', '^one'));
    nav.go(const AtFragment('a', '^two'));
    nav.go(const AtMoment('a', 'rec', 5));
    nav.go(const AtFragment('b', '^three'));
    expect(nav.pending<AtFragment>('a')!.fragment, '^two');
    expect(nav.pending<AtMoment>('a')!.ms, 5);
    expect(nav.pending<AtFragment>('b')!.fragment, '^three');
    expect(nav.pending<AtCoach>('a'), isNull);
    expect(nav.waiting<AtCoach>(), isFalse);
    nav.done(nav.pending<AtFragment>('a')!);
    expect(nav.pending<AtFragment>('a'), isNull);
    expect(nav.pending<AtMoment>('a'), isNotNull);
    expect(nav.waiting<AtFragment>(), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(told, hasLength(4));
    nav.dispose();
  });
}
