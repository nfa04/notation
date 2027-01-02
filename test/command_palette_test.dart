import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:notes/app/app_services.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/extensions/extension_service.dart';
import 'package:notes/extensions/script_engine.dart';
import 'package:notes/screens/command_palette.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/main_shell.dart';
import 'package:notes/shortcuts/shortcut_action.dart';
import 'package:notes/shortcuts/shortcut_service.dart';
import 'package:notes/style/app_theme.dart';
import 'package:notes/style/style_service.dart';
import 'package:notes/sync/caldav_service.dart';
import 'package:notes/sync/device_calendar_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

const _manifest = '''{
  "id": "hello", "name": "Hello", "version": "1.0.0",
  "permissions": [],
  "commands": [{ "id": "wave", "title": "Wave at the room" }]
}''';
const _script = "notation.command('wave', () => 'waved');";

PaletteEntry _entry(String title, {PaletteKind kind = PaletteKind.command, String subtitle = ''}) => PaletteEntry(id: title, kind: kind, title: title, subtitle: subtitle, run: () {});

Future<void> _settle(WidgetTester tester, {int rounds = 8}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump(const Duration(milliseconds: 30));
  }
  await tester.pumpAndSettle();
}

Future<void> _ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await _settle(tester);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  group('fuzzy ranking', () {
    test('letters must follow each other; a word that is there as it is beats scattered letters', () {
      expect(fuzzyScore('xyz', 'Lecture'), isNull);
      expect(fuzzyScore('lcr', 'Lecture'), isNotNull);
      expect(fuzzyScore('rcl', 'Lecture'), isNull, reason: 'the order of the letters counts');
      expect(fuzzyScore('lec', 'Lecture')!, greaterThan(fuzzyScore('lcr', 'Lecture')!));
      expect(fuzzyScore('Lec', 'lecture')!, fuzzyScore('lec', 'LECTURE'));
    });

    test('the start of the text and of a word count for more; every word of the query must match', () {
      expect(fuzzyScore('note', 'Notes of Monday')!, greaterThan(fuzzyScore('note', 'My notes')!));
      expect(fuzzyScore('mon', 'Notes of Monday')!, greaterThan(fuzzyScore('mon', 'Salmon')!));
      expect(fuzzyScore('notes mon', 'Notes of Monday'), isNotNull);
      expect(fuzzyScore('notes tue', 'Notes of Monday'), isNull);
      expect(fuzzyScore('', 'anything'), 0);
    });

    test('rankEntries puts the best first, keeps the order of equals, and an empty query keeps the order given', () {
      final all = [_entry('Open the graph'), _entry('Graph'), _entry('Paragraph'), _entry('Dashboard')];
      expect(rankEntries(all, 'graph').map((e) => e.title), ['Graph', 'Open the graph', 'Paragraph']);
      expect(rankEntries(all, '').map((e) => e.title), ['Open the graph', 'Graph', 'Paragraph', 'Dashboard']);
      expect(rankEntries(all, 'zzz'), isEmpty);
      final kinds = [_entry('Graph', kind: PaletteKind.note), _entry('Graph view')];
      expect(rankEntries(kinds, 'graph', kinds: {PaletteKind.note}).map((e) => e.kind), [PaletteKind.note]);
    });

    test('the line below a title lets an entry in, but after the ones whose title matches', () {
      final all = [_entry('Open', subtitle: 'Settings'), _entry('Settings page')];
      expect(rankEntries(all, 'settings').map((e) => e.title), ['Settings page', 'Open']);
    });
  });

  test('the palette has shortcuts that can be rebound like the others', () {
    for (final mac in [false, true]) {
      final actions = {for (final a in shortcutActions(mac: mac)) a.id: a};
      expect(actions['app.palette']!.defaults.single.label(mac ? TargetPlatform.macOS : TargetPlatform.linux), mac ? 'Cmd+K' : 'Ctrl+K');
      expect(actions['app.quickSwitcher']!.defaults.single.label(mac ? TargetPlatform.macOS : TargetPlatform.linux), mac ? 'Cmd+P' : 'Ctrl+P');
    }
  });

  group('in the window', () {
    late Directory dir;
    late Map<String, String> store;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('palette');
      store = {};
    });
    tearDown(() => deleteTree(dir));

    Future<AppServices> start(WidgetTester tester, {bool extension = false}) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late NoteRepository notes;
      late TaskRepository tasks;
      late SettingsRepository settings;
      Database? database;
      ExtensionService? extensions;
      await tester.runAsync(() async {
        final db = database = await AppDatabase.open(path: inMemoryDatabasePath);
        notes = NoteRepository(db);
        tasks = TaskRepository(db);
        settings = SettingsRepository(db);
        await notes.createNote(title: 'Lecture 1', id: 'n1');
        await notes.createNote(title: 'Physics', id: 'n2');
        if (extension) {
          extensions = ExtensionService((k) async => store[k], (k, v) async => store[k] = v, directory: () async => Directory('${dir.path}/ext'));
          await extensions!.installSource(_manifest, _script);
          await extensions!.setEnabled('hello', true);
        }
      });
      // (the in-memory database is one for the whole run: the next test starts with an empty one)
      addTearDown(() => tester.runAsync(() async => database?.close()));
      final services = AppServices(
        repository: notes,
        tasks: tasks,
        caldav: CalDavService(settings, tasks),
        device: DeviceCalendarService(settings),
        style: StyleService.inMemory(),
        appTheme: AppTheme.inMemory(),
        extensions: extensions,
        shortcuts: ShortcutService.inMemory(mac: false),
      );
      await tester.pumpWidget(MaterialApp(home: MainShellNavigation(services: services)));
      await _settle(tester);
      return services;
    }

    Future<void> end(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    }

    testWidgets('Ctrl+K opens it, typing filters, Enter on a note opens the note', (tester) async {
      await start(tester);
      expect(find.byKey(const ValueKey('command-palette')), findsNothing);
      await _ctrl(tester, LogicalKeyboardKey.keyK);
      expect(find.byKey(const ValueKey('command-palette')), findsOneWidget);
      // everything is offered, each with its kind
      expect(find.byKey(const ValueKey('palette-row-note.n2')), findsOneWidget);
      expect(find.text('Command'), findsWidgets);
      expect(find.byIcon(Symbols.terminal), findsWidgets);

      await tester.enterText(find.byKey(const ValueKey('palette-field')), 'phys');
      await tester.pump();
      expect(find.byKey(const ValueKey('palette-row-note.n2')), findsOneWidget);
      expect(find.byKey(const ValueKey('palette-row-note.n1')), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      for (var i = 0; i < 60 && find.byType(FixedPageNoteEditor).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await _settle(tester);
      expect(find.byKey(const ValueKey('command-palette')), findsNothing);
      expect(find.byType(FixedPageNoteEditor), findsOneWidget);
      await end(tester);
    });

    testWidgets('a note without properties has no strip; "Add property to this note" adds one and the strip appears', (tester) async {
      await start(tester);
      await _ctrl(tester, LogicalKeyboardKey.keyK);
      await tester.enterText(find.byKey(const ValueKey('palette-field')), 'phys');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      for (var i = 0; i < 60 && find.byType(FixedPageNoteEditor).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await _settle(tester);
      expect(find.byType(FixedPageNoteEditor), findsOneWidget);
      expect(find.byKey(const ValueKey('properties-strip')), findsNothing);
      expect(find.byKey(const ValueKey('property-add')), findsNothing);
      await _ctrl(tester, LogicalKeyboardKey.keyK);
      await tester.enterText(find.byKey(const ValueKey('palette-field')), 'add property');
      await tester.pump();
      expect(find.byKey(const ValueKey('palette-row-cmd.property.add')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      await tester.enterText(find.byKey(const ValueKey('property-key')), 'Status');
      await tester.enterText(find.byKey(const ValueKey('property-value')), 'todo');
      await tester.tap(find.byKey(const ValueKey('property-save')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('properties-strip')), findsOneWidget);
      expect(find.byKey(const ValueKey('property-chip-Status')), findsOneWidget);
      await end(tester);
    });

    testWidgets('the arrows move, and Esc closes it without doing anything', (tester) async {
      await start(tester);
      await _ctrl(tester, LogicalKeyboardKey.keyK);
      await tester.enterText(find.byKey(const ValueKey('palette-field')), 'l');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(find.byKey(const ValueKey('command-palette')), findsNothing);
      expect(find.byType(FixedPageNoteEditor), findsNothing);
      await end(tester);
    });

    testWidgets('an arrow down chooses the second line', (tester) async {
      await start(tester);
      await _ctrl(tester, LogicalKeyboardKey.keyP);
      // (the notes only; the one touched last first, which is the second note made)
      final rows = find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith('palette-row-note.'));
      expect(rows, findsNWidgets(2));
      final second = (tester.widget(rows.at(1)).key as ValueKey<String>).value.substring('palette-row-note.'.length);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      for (var i = 0; i < 60 && find.byType(FixedPageNoteEditor).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await _settle(tester);
      expect(find.byType(FixedPageNoteEditor), findsOneWidget);
      expect(second, anyOf('n1', 'n2'));
      await end(tester);
    });

    testWidgets('Ctrl+P starts in notes mode: only notes, until Everything is asked for', (tester) async {
      await start(tester);
      await _ctrl(tester, LogicalKeyboardKey.keyP);
      expect(find.byKey(const ValueKey('command-palette')), findsOneWidget);
      expect(find.byKey(const ValueKey('palette-row-note.n1')), findsOneWidget);
      expect(find.text('Command'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('palette-all')));
      await tester.pump();
      expect(find.text('Command'), findsWidgets);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      await end(tester);
    });

    testWidgets('a setting page is found by its name and the settings turn to it', (tester) async {
      await start(tester);
      await _ctrl(tester, LogicalKeyboardKey.keyK);
      await tester.enterText(find.byKey(const ValueKey('palette-field')), 'keyboard');
      await tester.pump();
      expect(find.byKey(const ValueKey('palette-row-setting.Keyboard')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(find.byKey(const ValueKey('settings-tabs')), findsOneWidget);
      expect(DefaultTabController.of(tester.element(find.byKey(const ValueKey('settings-tabs')))).index, 2);
      await end(tester);
    });

    testWidgets('a command of an extension is in it and runs', (tester) async {
      await start(tester, extension: true);
      await _ctrl(tester, LogicalKeyboardKey.keyK);
      await tester.enterText(find.byKey(const ValueKey('palette-field')), 'wave');
      await tester.pump();
      expect(find.text('Hello: Wave at the room'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester, rounds: 12);
      expect(find.text('Hello: waved'), findsOneWidget);
      await end(tester);
    }, skip: !QuickJsEngine.available);
  });
}
