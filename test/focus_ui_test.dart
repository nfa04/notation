import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/review/focus.dart';
import 'package:notes/screens/focus_widgets.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  testWidgets('the card says the minutes of today, starts the timer for its place, and the chip follows it', (tester) async {
    late FocusService service;
    var now = DateTime(2026, 12, 14, 9);
    await tester.runAsync(() async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      await db.delete('settings');
      final settings = SettingsRepository(db);
      service = FocusService(settings, timer: FocusTimer(clock: () => now));
      await service.log.add(FocusEntry(id: 'a', start: DateTime(2026, 12, 14, 8), minutes: 40, completed: true));
    });
    final started = <FocusPlace>[];
    service.timer.addListener(() {
      if (service.timer.running && started.isEmpty) started.add(service.timer.place);
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          FocusTodayCard(focus: service, place: const FocusPlace(folderId: 'course1'), clock: () => now),
          FocusChip(focus: service),
        ]),
      ),
    ));
    expect(find.text('Focus today: 40 min'), findsOneWidget);
    expect(find.byKey(const ValueKey('focus-chip')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('focus-begin')));
    await tester.pump();
    expect(started.single.folderId, 'course1');
    expect(find.byKey(const ValueKey('focus-chip')), findsOneWidget);
    expect(find.textContaining('25:00'), findsWidgets);
    // a tap on the chip opens the controls; pause and stop work from there
    await tester.tap(find.byKey(const ValueKey('focus-chip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('focus-pause')));
    await tester.pump();
    expect(service.timer.paused, isTrue);
    await tester.tap(find.byKey(const ValueKey('focus-pause')));
    await tester.pump();
    expect(service.timer.paused, isFalse);
    now = now.add(const Duration(minutes: 10));
    await tester.tap(find.byKey(const ValueKey('focus-stop')));
    await tester.pumpAndSettle();
    expect(service.timer.running, isFalse);
    expect(find.byKey(const ValueKey('focus-chip')), findsNothing);
    // (the stretch is written to the database first: a busy machine takes longer for that)
    for (var i = 0; i < 100 && find.text('Focus today: 50 min').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.text('Focus today: 50 min'), findsOneWidget, reason: 'the abandoned stretch counts too');
    service.dispose();
  });
}
