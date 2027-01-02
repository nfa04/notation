import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:notes/app/app_services.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/main.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/style/app_theme.dart';
import 'package:notes/style/style_service.dart';
import 'package:notes/sync/caldav_service.dart';
import 'package:notes/sync/device_calendar_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'close_editor.dart';

/// Opens "Alpha" in a window of [size], then (when the button is there) "Beta" beside it. Returns the ids and whether the button was there.
Future<({String a, String b, bool offered})> _open(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  late NoteRepository repo;
  late TaskRepository tasks;
  late CalDavService caldav;
  late DeviceCalendarService device;
  late String a, b;
  await tester.runAsync(() async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    await db.delete('settings', where: "key IN ('rail_hidden', 'workspace_tabs')");
    await db.delete('notes');
    repo = NoteRepository(db);
    tasks = TaskRepository(db);
    caldav = CalDavService(SettingsRepository(db), tasks);
    device = DeviceCalendarService.forPlatform(SettingsRepository(db));
    a = await repo.createNote(title: 'Alpha stack');
    b = await repo.createNote(title: 'Beta stack');
  });
  await tester.pumpWidget(NotationApp(services: AppServices(repository: repo, tasks: tasks, caldav: caldav, device: device, style: StyleService.inMemory(), appTheme: AppTheme.inMemory())));
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
  await tester.pumpAndSettle();
  Future<void> settle() async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  await tester.tap(find.text('Alpha stack').first);
  await settle();
  final offered = find.byKey(const ValueKey('open-beside')).evaluate().isNotEmpty;
  if (offered) {
    // (no scrolling: the button is in the title bar, which never scrolls)
    final r = tester.getRect(find.byKey(const ValueKey('open-beside')));
    expect(Rect.fromLTWH(0, 0, size.width, size.height).contains(r.center), isTrue, reason: 'on screen: $r');
    await tester.tap(find.byKey(const ValueKey('open-beside')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('pick-note-$b')));
    await settle();
  }
  return (a: a, b: b, offered: offered);
}

/// The icon and the tooltip of the open-beside button, read before it is pressed.
(IconData, String?) _besideButton(WidgetTester tester) {
  final b = tester.widget<IconButton>(find.byKey(const ValueKey('open-beside')));
  return ((b.icon as Icon).icon!, b.tooltip);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  for (final c in const [(Size(820, 1180), true), (Size(1180, 820), false)]) {
    testWidgets('the open-beside button at ${c.$1.width.toInt()}x${c.$1.height.toInt()} says ${c.$2 ? 'below' : 'beside'} and needs no scrolling', (tester) async {
      tester.view.physicalSize = c.$1;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late NoteRepository repo;
      late TaskRepository tasks;
      late CalDavService caldav;
      late DeviceCalendarService device;
      await tester.runAsync(() async {
        final db = await AppDatabase.open(path: inMemoryDatabasePath);
        await db.delete('settings', where: "key IN ('rail_hidden', 'workspace_tabs')");
        await db.delete('notes');
        repo = NoteRepository(db);
        tasks = TaskRepository(db);
        caldav = CalDavService(SettingsRepository(db), tasks);
        device = DeviceCalendarService.forPlatform(SettingsRepository(db));
        await repo.createNote(title: 'Alpha stack');
      });
      await tester.pumpWidget(NotationApp(services: AppServices(repository: repo, tasks: tasks, caldav: caldav, device: device, style: StyleService.inMemory(), appTheme: AppTheme.inMemory())));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alpha stack').first);
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      final (icon, tip) = _besideButton(tester);
      expect(icon, c.$2 ? Symbols.horizontal_split : Symbols.vertical_split);
      expect(tip, c.$2 ? 'Open another note below this one' : 'Open another note beside this one');
      expect(Rect.fromLTWH(0, 0, c.$1.width, c.$1.height).contains(tester.getCenter(find.byKey(const ValueKey('open-beside')))), isTrue);
      expect(find.byKey(const ValueKey('open-beside')).hitTestable(), findsOneWidget);
      await closeEditor(tester);
    });
  }

  for (final size in const [Size(820, 1180), Size(800, 1280)]) {
    testWidgets('a portrait tablet ${size.width.toInt()}x${size.height.toInt()} stacks two notes, top and bottom, without overflow', (tester) async {
      final r = await _open(tester, size);
      expect(r.offered, isTrue);
      expect(find.byType(FixedPageNoteEditor), findsNWidgets(2));
      expect(find.byKey(const ValueKey('split-divider')), findsOneWidget);
      expect(find.byKey(ValueKey('close-split-${r.a}')), findsOneWidget);
      final top = tester.getRect(find.byKey(ValueKey('pane-${r.a}'))), bottom = tester.getRect(find.byKey(ValueKey('pane-${r.b}')));
      expect(bottom.top, greaterThan(top.bottom));
      expect(bottom.left, top.left);
      expect(bottom.width, top.width);
      // ignore: avoid_print
      print('pane heights at ${size.width.toInt()}x${size.height.toInt()}: top ${top.height}, bottom ${bottom.height}');
      expect(top.height, greaterThan(400));
      expect(bottom.height, greaterThan(400));
      expect(tester.takeException(), isNull);

      // the bar between them is dragged up and down
      final before = tester.getSize(find.byKey(ValueKey('pane-${r.a}'))).height;
      await tester.drag(find.byKey(const ValueKey('split-divider')), const Offset(0, 100));
      await tester.pump();
      expect(tester.getSize(find.byKey(ValueKey('pane-${r.a}'))).height, greaterThan(before + 50));
      expect(tester.takeException(), isNull);
      await closeEditor(tester);
    });
  }

  testWidgets('a landscape tablet 1180x820 keeps two notes side by side', (tester) async {
    final r = await _open(tester, const Size(1180, 820));
    expect(r.offered, isTrue);
    expect(find.byType(FixedPageNoteEditor), findsNWidgets(2));
    final left = tester.getRect(find.byKey(ValueKey('pane-${r.a}'))), right = tester.getRect(find.byKey(ValueKey('pane-${r.b}')));
    expect(right.left, greaterThan(left.left));
    expect(right.top, left.top);
    expect(tester.takeException(), isNull);
    await closeEditor(tester);
  });

  testWidgets('a phone 390x844 stays at one note: no open-beside', (tester) async {
    final r = await _open(tester, const Size(390, 844));
    expect(r.offered, isFalse);
    expect(find.byType(FixedPageNoteEditor), findsOneWidget);
    expect(find.byKey(const ValueKey('split-divider')), findsNothing);
    await closeEditor(tester);
  });

  testWidgets('turning the tablet keeps both notes open and only switches the axis', (tester) async {
    final r = await _open(tester, const Size(820, 1180));
    expect(r.offered, isTrue);
    Future<void> resize(Size s) async {
      tester.view.physicalSize = s;
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Rect pane(String id) => tester.getRect(find.byKey(ValueKey('pane-$id')));
    expect(pane(r.b).top, greaterThan(pane(r.a).top));
    await resize(const Size(1180, 820));
    expect(find.byType(FixedPageNoteEditor), findsNWidgets(2));
    expect(pane(r.b).left, greaterThan(pane(r.a).left));
    expect(pane(r.b).top, pane(r.a).top);
    await resize(const Size(820, 1180));
    expect(find.byType(FixedPageNoteEditor), findsNWidgets(2));
    expect(pane(r.b).top, greaterThan(pane(r.a).top));
    // neither fits (narrow and short): one pane, the other waits
    await resize(const Size(820, 700));
    expect(find.byType(FixedPageNoteEditor), findsOneWidget);
    await resize(const Size(820, 1180));
    expect(find.byType(FixedPageNoteEditor), findsNWidgets(2));
    expect(tester.takeException(), isNull);
    await closeEditor(tester);
  });
}
