// iOS smoke test, run on an iPad (and iPhone) simulator by .github/workflows/ios_smoke.yml (and by hand with a simulator or a device):
//   flutter test integration_test/ios_smoke_test.dart -d <simulator id>
// Like android_smoke_test.dart: the real app starts with an empty library, a note is made, one stroke is drawn with a stylus, the note is
// left and opened again, and the stroke has to be there. On top of that it takes pictures (dashboard, the open note with its ink and the
// draw bar, settings) in portrait and in landscape and writes them as PNG files to $SHOTS_DIR (default /tmp/notation-ios-shots; a
// simulator app can write to the host's file system). The pictures are of the Flutter view only (RepaintBoundary), not of the
// simulator's chrome. No model is downloaded and nothing is sent anywhere. A picture that cannot be taken is logged and does not fail
// the test.
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/main.dart' as app;

void say(String s) => debugPrint('IOS-SMOKE $s');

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

/// Writes a picture of the whole Flutter view to the shots folder as `name.png`; never throws.
Future<void> shoot(WidgetTester t, String name) async {
  try {
    await settle(t, 700);
    final dir = Directory(Platform.environment['SHOTS_DIR'] ?? '/tmp/notation-ios-shots')..createSync(recursive: true);
    final window = t.view.physicalSize / t.view.devicePixelRatio;
    RenderRepaintBoundary? best;
    var bestArea = 0.0;
    for (final e in find.byType(RepaintBoundary).evaluate()) {
      final r = e.renderObject;
      if (r is! RenderRepaintBoundary || !r.hasSize) continue;
      if (r.size.width >= window.width * 0.95 && r.size.height >= window.height * 0.95) {
        best = r;
        break;
      }
      if (r.size.width * r.size.height > bestArea) {
        best = r;
        bestArea = r.size.width * r.size.height;
      }
    }
    final boundary = best;
    if (boundary == null) {
      say('no picture of $name: no repaint boundary');
      return;
    }
    final bytes = await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: t.view.devicePixelRatio);
      return image.toByteData(format: ui.ImageByteFormat.png);
    });
    File('${dir.path}/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    say('picture $name (${window.width.round()}x${window.height.round()} points)');
  } catch (e) {
    say('no picture of $name: $e');
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a note is made, drawn on, left and opened again with its stroke (iOS)', (t) async {
    final binderOnError = FlutterError.onError;
    final binderBuilder = ErrorWidget.builder;
    app.main(); // (void main() async: it is ready when the first screen is there)
    // the app puts its own error handler in place of the test's, a moment after it starts: wait for that, put the test's back
    while (identical(FlutterError.onError, binderOnError)) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    FlutterError.onError = binderOnError;

    await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    await until(t, find.byKey(const ValueKey('intro')), timeout: const Duration(seconds: 180), what: 'the intro (a first start)');
    final repo = NoteRepository(await AppDatabase.open());
    expect(await repo.listNotes(), isEmpty, reason: 'the simulator starts with an empty library');
    await shoot(t, 'intro');

    await tap(t, find.byKey(const ValueKey('intro-skip')), wait: 1500);
    await until(t, find.byKey(const ValueKey('new-note')), what: 'the dashboard');
    final before = {for (final n in await repo.listNotes()) n.id};
    await tap(t, find.byKey(const ValueKey('new-note')), wait: 1500);
    await until(t, find.byKey(const ValueKey('page-0')), what: 'the first page of the new note');
    final id = (await repo.listNotes()).singleWhere((n) => !before.contains(n.id)).id;
    say('note $id made');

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

    await t.enterText(find.descendant(of: find.byType(AppBar), matching: find.byType(TextField)).first, 'Smoke note');
    await settle(t, 2500);
    var note = (await repo.loadNote(id))!;
    expect(note.title, 'Smoke note');
    expect(note.strokes[0], hasLength(1), reason: 'the stroke was written');
    say('saved: ${note.strokes[0]!.length} stroke with ${note.strokes[0]!.first.points.length} points');

    // the open note (its ink and the draw bar are in the same picture), in both orientations
    await shoot(t, 'portrait-note');
    await SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft]);
    await settle(t, 2500);
    await shoot(t, 'landscape-note');
    await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    await settle(t, 2500);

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

    Future<void> goTo(int navId) async {
      // (a phone has no sidebar: its menu button opens the drawer that holds the same entries)
      if (find.byKey(ValueKey('nav-$navId')).evaluate().isEmpty && find.byKey(const ValueKey('phone-menu')).evaluate().isNotEmpty) {
        await tap(t, find.byKey(const ValueKey('phone-menu')), wait: 800);
      }
      if (find.byKey(ValueKey('nav-$navId')).evaluate().isEmpty) {
        say('nav-$navId is not there');
        return;
      }
      await tap(t, find.byKey(ValueKey('nav-$navId')), wait: 1200);
    }

    Future<void> screens(String look) async {
      await shoot(t, '$look-dashboard');
      await goTo(5);
      await shoot(t, '$look-settings');
      await goTo(0);
    }

    await screens('portrait');
    await SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft]);
    await settle(t, 2500);
    await screens('landscape');
    await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    await settle(t, 2000);

    await until(t, find.text('Smoke note'), what: 'the note on the dashboard (again)');
    await tap(t, find.text('Smoke note').first, wait: 1500);
    await until(t, find.byKey(const ValueKey('page-0')), what: 'the page of the reopened note');
    note = (await repo.loadNote(id))!;
    expect(note.strokes[0], hasLength(1), reason: 'the stroke is still there after the note was left and opened again');
    expect(t.takeException(), isNull);
    ErrorWidget.builder = binderBuilder;
  }, timeout: const Timeout(Duration(minutes: 15)));
}
