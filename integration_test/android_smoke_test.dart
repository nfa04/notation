// Android smoke test, run on an emulator by .github/workflows/android-smoke.yml (and by hand on a device or emulator):
//   flutter test integration_test/android_smoke_test.dart -d <emulator or device id>
// The real app starts with an empty library, a note is made, one stroke is drawn with a pen, the note is left and opened again from the
// dashboard, and the stroke has to be there (in the database and on the page). No model is downloaded and nothing is sent anywhere.
// Small on purpose: it answers "does the app start and keep what was written on Android", not "does every feature work".
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/main.dart' as app;

void say(String s) => debugPrint('ANDROID-SMOKE $s');

/// Pumps frames in real time until [finder] finds something (the app does real work in between: a test clock would not wait for it).
Future<void> until(WidgetTester t, Finder finder, {Duration timeout = const Duration(seconds: 60), String? what}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 100));
    if (finder.evaluate().isNotEmpty) return;
  }
  throw TestFailure('Did not find ${what ?? finder.describeMatch(Plurality.many)} within $timeout');
}

Future<void> settle(WidgetTester t, [int ms = 400]) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

Future<void> tap(WidgetTester t, Finder f, {int wait = 400}) async {
  await t.ensureVisible(f.first);
  await t.tap(f.first, warnIfMissed: false);
  await settle(t, wait);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a note is made, drawn on, left and opened again with its stroke', (t) async {
    final binderOnError = FlutterError.onError;
    final binderBuilder = ErrorWidget.builder;
    app.main(); // (void main() async: it is ready when the first screen is there)
    // the app puts its own error handler in place of the test's, a moment after it starts: wait for that, put the test's back, so an
    // error of the app is seen by the test and not only logged
    while (identical(FlutterError.onError, binderOnError)) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    FlutterError.onError = binderOnError;

    await until(t, find.byKey(const ValueKey('intro')), timeout: const Duration(seconds: 120), what: 'the intro (a first start)');
    final repo = NoteRepository(await AppDatabase.open());
    expect(await repo.listNotes(), isEmpty, reason: 'the emulator starts with an empty library');

    await tap(t, find.byKey(const ValueKey('intro-skip')), wait: 1500);
    await until(t, find.byKey(const ValueKey('new-note')), what: 'the dashboard');
    // (leaving the intro writes the welcome note, so the note of this test is the one that is added from here)
    final before = {for (final n in await repo.listNotes()) n.id};
    await tap(t, find.byKey(const ValueKey('new-note')), wait: 1500);
    await until(t, find.byKey(const ValueKey('page-0')), what: 'the first page of the new note');
    final id = (await repo.listNotes()).singleWhere((n) => !before.contains(n.id)).id;
    say('note $id made');

    // one stroke with a pen, across the upper part of the page
    await tap(t, find.text('Draw'));
    final page = find.byKey(const ValueKey('page-0'));
    final origin = t.getTopLeft(page);
    final width = t.getSize(page).width;
    final g = await t.startGesture(origin + Offset(width * 0.2, 150), kind: PointerDeviceKind.stylus);
    for (var i = 1; i <= 12; i++) {
      await g.moveTo(origin + Offset(width * 0.2 + i * width * 0.05, 150 + (i.isEven ? 8 : -8)));
      await t.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await t.pump(const Duration(milliseconds: 100));

    // a title, so that the note can be found again on the dashboard
    await t.enterText(find.descendant(of: find.byType(AppBar), matching: find.byType(TextField)).first, 'Smoke note');
    await settle(t, 2500);
    var note = (await repo.loadNote(id))!;
    expect(note.title, 'Smoke note');
    expect(note.strokes[0], hasLength(1), reason: 'the stroke was written');
    say('saved: ${note.strokes[0]!.length} stroke with ${note.strokes[0]!.first.points.length} points');

    // back to the dashboard: the tab's close button where there are tabs (wide screens), the back button otherwise
    final close = find.byKey(ValueKey('tab-close-$id'));
    if (close.evaluate().isNotEmpty) {
      await tap(t, close, wait: 1000);
    } else if (find.byType(BackButton).evaluate().isNotEmpty) {
      await tap(t, find.byType(BackButton), wait: 1000);
    } else {
      await t.pageBack();
      await settle(t, 1000);
    }
    await until(t, find.text('Smoke note'), what: 'the note on the dashboard');
    await tap(t, find.text('Smoke note').first, wait: 1500);
    await until(t, find.byKey(const ValueKey('page-0')), what: 'the page of the reopened note');

    note = (await repo.loadNote(id))!;
    expect(note.strokes[0], hasLength(1), reason: 'the stroke is still there after the note was left and opened again');
    final title = find.descendant(of: find.byType(AppBar), matching: find.byType(TextField)).first;
    expect(t.widget<TextField>(title).controller!.text, 'Smoke note');
    expect(t.takeException(), isNull);
    // (the app puts its own error picture in place of the test's; the test framework wants its own back at the end)
    ErrorWidget.builder = binderBuilder;
  }, timeout: const Timeout(Duration(minutes: 8)));
}
