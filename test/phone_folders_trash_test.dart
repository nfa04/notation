import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/app/app_services.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/extensions/extension_service.dart';
import 'package:notes/screens/dashboard_view.dart';
import 'package:notes/screens/folder_view.dart';
import 'package:notes/screens/main_shell.dart';
import 'package:notes/style/app_theme.dart';
import 'package:notes/style/favourite_star.dart';
import 'package:notes/style/style_service.dart';
import 'package:notes/sync/caldav_service.dart';
import 'package:notes/sync/device_calendar_service.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

/// On a phone the folders are in sight without a click, a note is picked up with a long press and dropped on one, and a note can be thrown
/// away from the list; the menu has a place for extensions; a favourite's star is filled and yellow.
void main() {
  setUpAll(AppDatabase.initFfi);

  ThemeData phoneTheme([Brightness b = Brightness.light]) => ThemeData(platform: TargetPlatform.android, brightness: b, useMaterial3: true);

  Future<void> phone(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
  }

  late String maths;

  Future<NoteRepository> library(WidgetTester tester) async {
    late NoteRepository repo;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      for (final n in await repo.listNotes()) {
        await repo.deleteNote(n.id);
      }
      for (final n in await repo.listTrash()) {
        await repo.deleteNote(n.id);
      }
      for (final f in await repo.listFolders()) {
        await repo.deleteFolder(f.id);
      }
      maths = await repo.createFolder('Maths');
      await repo.createNote(title: 'Algebra', id: 'algebra');
    });
    return repo;
  }

  Future<void> dragTo(WidgetTester tester, Finder from, Finder to) async {
    final gesture = await tester.startGesture(tester.getCenter(from));
    await tester.pump(const Duration(milliseconds: 700)); // the long press
    await gesture.moveTo(tester.getCenter(to), timeStamp: const Duration(milliseconds: 800));
    await tester.pump();
    await gesture.moveBy(const Offset(1, 1));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('dashboard on a phone: folders are in a strip, a note is dragged onto one after a long press, with Undo', (tester) async {
    await phone(tester);
    final repo = await library(tester);
    await tester.pumpWidget(MaterialApp(theme: phoneTheme(), home: DashboardView(repository: repo, onOpenNote: (_) {})));
    await settle(tester);
    expect(find.byKey(const ValueKey('folder-strip')), findsOneWidget, reason: 'no click needed to see the folders');
    expect(find.byKey(ValueKey('folder-drop-$maths')), findsOneWidget);

    await dragTo(tester, find.text('Algebra'), find.byKey(ValueKey('folder-drop-$maths')));
    await settle(tester);
    expect((await tester.runAsync(repo.listNotes))!.single.folderId, maths);
    expect(find.textContaining('moved to Maths'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('undo-move')));
    await settle(tester);
    expect((await tester.runAsync(repo.listNotes))!.single.folderId, isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('dashboard on a phone: a note goes to the trash from its menu and comes back from the trash', (tester) async {
    await phone(tester);
    final repo = await library(tester);
    await tester.pumpWidget(MaterialApp(theme: phoneTheme(), home: DashboardView(repository: repo, onOpenNote: (_) {})));
    await settle(tester);
    await tester.tap(find.descendant(of: find.byType(Card), matching: find.byTooltip('Note actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move to trash'));
    await settle(tester);
    expect(await tester.runAsync(repo.listNotes), isEmpty);
    expect((await tester.runAsync(repo.listTrash))!.single.title, 'Algebra');
    await tester.tap(find.byKey(const ValueKey('undo-trash')));
    await settle(tester);
    expect((await tester.runAsync(repo.listNotes))!.single.title, 'Algebra');
    expect(await tester.runAsync(repo.listTrash), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('folder view on a phone: the folders are in sight, a dragged note lands in one, and one can be thrown away', (tester) async {
    await phone(tester);
    final repo = await library(tester);
    await tester.pumpWidget(MaterialApp(theme: phoneTheme(), home: FolderView(repository: repo, onOpenNote: (_) {})));
    await settle(tester);
    expect(find.byKey(ValueKey('folder-drop-$maths')), findsOneWidget, reason: 'the strip needs no button');

    await dragTo(tester, find.text('Algebra'), find.byKey(ValueKey('folder-drop-$maths')));
    await settle(tester);
    expect((await tester.runAsync(repo.listNotes))!.single.folderId, maths);
    await tester.tap(find.byKey(const ValueKey('undo-move')));
    await settle(tester);
    expect((await tester.runAsync(repo.listNotes))!.single.folderId, isNull);

    await tester.tap(find.byTooltip('Note actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move to trash'));
    await settle(tester);
    expect((await tester.runAsync(repo.listTrash))!.single.title, 'Algebra');
    await tester.pumpWidget(const SizedBox());
  });

  for (final dark in [false, true]) {
    testWidgets('a favourite on the dashboard has a filled yellow star (${dark ? 'dark' : 'light'})', (tester) async {
      await phone(tester);
      final repo = await library(tester);
      await tester.runAsync(() => repo.setFavorite('algebra', true));
      await tester.pumpWidget(MaterialApp(theme: phoneTheme(dark ? Brightness.dark : Brightness.light), home: DashboardView(repository: repo, onOpenNote: (_) {})));
      await settle(tester);
      final star = tester.widget<Icon>(find.descendant(of: find.byKey(const ValueKey('star-algebra')), matching: find.byType(Icon)));
      expect(star.icon, Symbols.star_rounded);
      expect(star.fill, 1, reason: 'filled, not an outline');
      final context = tester.element(find.byKey(const ValueKey('star-algebra')));
      expect(star.color, favouriteStarColor(context));
      expect(star.color, dark ? const Color(0xFFFFD54A) : const Color(0xFFE0A100));
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('the menu of the shell has Extensions, in the drawer of a phone too', (tester) async {
    await phone(tester);
    late NoteRepository notes;
    late TaskRepository tasks;
    late SettingsRepository settings;
    final dir = Directory.systemTemp.createTempSync('ext_nav');
    addTearDown(() => deleteTreeSync(dir));
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      notes = NoteRepository(db);
      tasks = TaskRepository(db);
      settings = SettingsRepository(db);
    });
    final saved = <String, String?>{};
    final services = AppServices(
      repository: notes,
      tasks: tasks,
      caldav: CalDavService(settings, tasks),
      device: DeviceCalendarService(settings),
      style: StyleService.inMemory(),
      appTheme: AppTheme.inMemory(),
      extensions: ExtensionService((k) async => saved[k], (k, v) async => saved[k] = v, directory: () async => Directory('${dir.path}/ext')),
    );
    await tester.pumpWidget(MaterialApp(theme: phoneTheme(), home: MainShellNavigation(services: services)));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('phone-menu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('nav-11')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('nav-11')));
    await settle(tester);
    expect(find.byKey(const ValueKey('extensions-page')), findsOneWidget);
    expect(find.byKey(const ValueKey('extension-install-file')), findsOneWidget);
    expect(kIsWeb, isFalse, reason: 'the entry is left out in the browser, where extensions do not run');

    // the Folders place: one menu button in the corner (its own drawer once put a second one under it), room for the title, the rest in a menu
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Folders')));
    // (the page starts to read the library when it is first drawn, and shows a turning circle until it is done: nothing settles before that)
    for (var i = 0; i < 100 && find.byKey(const ValueKey('folders-more')).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    }
    await settle(tester);
    final bar = find.ancestor(of: find.byKey(const ValueKey('folders-more')), matching: find.byType(AppBar));
    expect(bar, findsOneWidget);
    expect(find.byKey(const ValueKey('phone-menu')), findsOneWidget);
    expect(find.descendant(of: bar, matching: find.byType(DrawerButton)), findsNothing);
    final corner = tester.getRect(find.byKey(const ValueKey('phone-menu')));
    final title = find.descendant(of: bar, matching: find.text('Folders'));
    expect(tester.getRect(title).overlaps(corner), isFalse);
    expect(tester.getSize(title).width, greaterThan(100), reason: 'the title is not squeezed out by the buttons');
    await tester.tap(find.byKey(const ValueKey('folders-more')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-new-board')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('menu-select-notes')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('folders-more')), findsNothing, reason: 'the bar for selected notes is there instead');
    await tester.pumpWidget(const SizedBox());
  });
}
