import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/automations/automation.dart';
import 'package:notes/automations/automation_service.dart';
import 'package:notes/bootstrap/deferred_start.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/events/event_bus.dart';
import 'package:notes/l10n/text.dart';
import 'package:notes/util/availability.dart';
import 'package:notes/util/startup_loads.dart';
import 'package:notes/widgets/when_loaded.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// The start of the app: what is loaded after the first frame, and what happens meanwhile.
void main() {
  setUpAll(AppDatabase.initFfi);

  StartStep step(List<String> log, String name, [Future<void>? until]) => () async {
        log.add('$name starts');
        await until;
        log.add('$name done');
      };

  test('the automations come after the files and the keystore, then the events held meanwhile', () async {
    final loads = StartupLoads(), log = <String>[];
    final file = Completer<void>(), key = Completer<void>();
    final run = runDeferredStart(
      loads: loads,
      editor: [step(log, 'reader', file.future)],
      local: [step(log, 'spelling')],
      keystore: [step(log, 'account', key.future)],
      automations: step(log, 'automations'),
      release: () => log.add('events'),
      later: [step(log, 'sync')],
    );
    await pumpEventQueue();
    expect(log, containsAll(['reader starts', 'spelling starts', 'account starts', 'sync done']));
    expect(log, isNot(contains('automations starts')));
    expect(loads.editor.isDone || loads.local.isDone, isFalse);
    file.complete();
    await pumpEventQueue();
    expect(loads.editor.isDone && loads.local.isDone, isTrue);
    expect(log, isNot(contains('automations starts')));
    key.complete();
    await run;
    expect(log.sublist(log.length - 3), ['automations starts', 'automations done', 'events']);
    expect(loads.keystore.isDone && loads.automations.isDone, isTrue);
  });

  test('a keystore that never answers holds up nothing else', () async {
    final loads = StartupLoads(), log = <String>[];
    unawaited(runDeferredStart(
      loads: loads,
      editor: [step(log, 'reader')],
      local: [],
      keystore: [step(log, 'account', Completer<void>().future)],
      automations: step(log, 'automations'),
      release: () => log.add('events'),
      later: [step(log, 'plans')],
      keystorePatience: const Duration(milliseconds: 20),
    ));
    await loads.automations.done;
    expect(log, containsAll(['reader done', 'plans done', 'automations done', 'events']));
    expect(loads.local.isDone, isTrue);
    expect(loads.keystore.isDone, isFalse);
  });

  test('a rule added before the rules are read leaves the stored ones', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    await db.delete('settings', where: "key LIKE 'automation%'");
    final notes = NoteRepository(db), tasks = TaskRepository(db);
    Automation rule(String id) => Automation(id: id, event: AutomationEvent.appStarted, action: AutomationAction.addTask, params: const {'title': 'x'});
    final before = AutomationService(notes, tasks);
    await before.load();
    await before.add(rule('1'));
    final service = AutomationService(notes, tasks);
    await service.add(rule('2'));
    await service.load();
    expect(service.all.map((a) => a.id), ['1', '2']);
    before.dispose();
    service.dispose();
  });

  test('closing a note does not wait for rules that are not listening yet, unless one reads from the editor', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    await db.delete('settings', where: "key LIKE 'automation%'");
    final bus = EventBus()..hold();
    final service = AutomationService(NoteRepository(db), TaskRepository(db), bus: bus);
    final got = <AppEvent>[];
    bus.listen(got.add);
    final editor = Object();
    unawaited(bus.emit(AppEvent('noteOpened', noteId: 'n', editor: editor)));
    await service.noteClosing(AppEvent('noteClosed', noteId: 'n', title: 'Cells', folderId: 'f', editor: editor)).timeout(const Duration(seconds: 2));
    bus.release();
    await pumpEventQueue();
    expect(got.map((e) => (e.type, e.editor)), [('noteOpened', null), ('noteClosed', null)]);
    expect((got.last.title, got.last.folderId), ('Cells', 'f'));

    await service.add(const Automation(id: '1', event: AutomationEvent.noteClosed, action: AutomationAction.sortIntoFolder));
    bus.hold();
    var closed = false;
    final closing = service.noteClosing(AppEvent('noteClosed', noteId: 'n', editor: editor)).then((_) => closed = true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(closed, isFalse);
    bus.release();
    await closing;
    expect(got.last.editor, same(editor));
    service.dispose();
  });

  testWidgets('a page waits for what it shows, and after a while says what is missing and opens all the same', (tester) async {
    final part = Loaded();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: WhenLoaded(parts: [part], builder: (_) => const TextField()))));
    expect(find.byType(TextField), findsNothing);
    await tester.pump(const Duration(seconds: 9));
    expect(find.textContaining('still loading'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'kept');
    part.complete();
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('still loading'), findsNothing);
    expect(find.text('kept'), findsOneWidget);
  });

  testWidgets('what is only not read yet is loading, not unavailable', (tester) async {
    final part = Loaded();
    var there = false;
    Widget line(Loaded? p) => MaterialApp(
        home: AvailabilityBuilder(
            part: p,
            ready: () => there,
            because: () => 'no key',
            builder: (_, a) => switch (a) { Ready() => const Text('ready'), Loading() => const Text('loading'), Unavailable(:final because) => Text(because) }));
    await tester.pumpWidget(line(part));
    expect(find.text('loading'), findsOneWidget);
    there = true;
    part.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('ready'), findsOneWidget);
    there = false;
    await tester.pumpWidget(line(null));
    expect(find.text('no key'), findsOneWidget);
    await tester.pumpWidget(line(Loaded()));
    expect(find.text('loading'), findsOneWidget);
    await tester.pump(const Duration(seconds: 9));
    expect(find.text('no key'), findsOneWidget);
  });
}
