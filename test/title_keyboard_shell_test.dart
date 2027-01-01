import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/app/app_services.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/navigation/navigation_requests.dart';
import 'package:notes/screens/main_shell.dart';
import 'package:notes/style/app_theme.dart';
import 'package:notes/style/style_service.dart';
import 'package:notes/sync/caldav_service.dart';
import 'package:notes/sync/device_calendar_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  for (final (w, h, kb) in [(360.0, 720.0, 300.0), (720.0, 360.0, 200.0), (800.0, 1280.0, 380.0), (1280.0, 800.0, 380.0), (1100.0, 700.0, 330.0)]) {
  testWidgets('in the app at $w x $h the title of a note keeps the keyboard when it opens', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.physicalSize = Size(w, h) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    late NoteRepository notes;
    late TaskRepository tasks;
    late SettingsRepository settings;
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      notes = NoteRepository(db);
      tasks = TaskRepository(db);
      settings = SettingsRepository(db);
      await settings.set('index_handwriting', '0');
      await notes.createNote(title: 'Lecture 4', id: 'n-$w-$h');
    });
    final services = AppServices(repository: notes, tasks: tasks, caldav: CalDavService(settings, tasks), device: DeviceCalendarService(settings), style: StyleService.inMemory(), appTheme: AppTheme.inMemory());
    services.navigation.publish(OpenNoteRequest('n-$w-$h'));
    await tester.pumpWidget(MaterialApp(theme: ThemeData(platform: TargetPlatform.android), home: AppScope(services: services, child: const MainShellNavigation())));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump(const Duration(milliseconds: 200));
    }
    Finder title() => find.descendant(of: find.byType(AppBar), matching: find.byWidgetPredicate((w) => w is EditableText && w.controller.text.startsWith('Lecture')));
    expect(title(), findsOneWidget);
    await tester.tap(title());
    await tester.pump();
    final node = tester.widget<EditableText>(title()).focusNode;
    expect(node.hasFocus, isTrue, reason: 'the tap focuses the title');
    tester.view.viewInsets = FakeViewPadding(bottom: kb * 3);
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(title(), findsOneWidget, reason: 'the title field is still there');
    expect(identical(tester.widget<EditableText>(title()).focusNode, node), isTrue, reason: 'the same field: not made anew as the keyboard comes up');
    expect(tester.widget<EditableText>(title()).focusNode.hasFocus, isTrue, reason: 'the title keeps the focus when the keyboard is up');
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox());
  });
  }
}
