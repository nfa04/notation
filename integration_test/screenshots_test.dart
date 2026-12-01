// Store screenshots: starts the real app on Linux with a small made-up demo library and saves PNGs of the key screens.
//   export PATH=$PATH:/home/noel/flutter/bin
//   DIR=$(mktemp -d); BUS=$DIR/bus; dbus-daemon --session --address=unix:path=$BUS --nofork --nopidfile &   # a private, empty session bus
//   XDG_DATA_HOME=$DIR/data SMOKE_DIR=$DIR SMOKE_REPO=$PWD DBUS_SESSION_BUS_ADDRESS=unix:path=$BUS \
//     flutter test integration_test/screenshots_test.dart -d linux          # (xvfb-run -a flutter test ... on a machine with no display)
// Like release_smoke_test.dart it refuses to run unless XDG_DATA_HOME is a folder inside SMOKE_DIR, so the library of the person is never
// touched and never shown. Everything on the pages is made up here: notes, handwriting (mouse strokes), cards and events. No model is downloaded.
// Output (SHOT_OUT, default is the repository folder SMOKE_REPO): fastlane/metadata/android/en-US/images/phoneScreenshots/N.png (phone-sized)
// and fastlane/metadata/desktop-screenshots/N.png (desktop-sized). A screen the build does not offer (the graph needs the AI features on) is skipped and logged.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/main.dart' as app;
import 'package:notes/screens/review_view.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

void say(String s) => debugPrint('SHOTS $s');

Future<void> settle(WidgetTester t, [int ms = 500]) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

Future<bool> until(WidgetTester t, Finder f, {int seconds = 20}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 100));
    if (f.evaluate().isNotEmpty) return true;
  }
  return false;
}

Future<bool> tap(WidgetTester t, Finder f, {int wait = 600}) async {
  if (f.evaluate().isEmpty) return false;
  await t.ensureVisible(f.first);
  await t.tap(f.first, warnIfMissed: false);
  await settle(t, wait);
  return true;
}

/// The picture of the whole window: the biggest repaint boundary of the app, drawn at the real pixel size.
Future<void> shoot(WidgetTester t, String file) async {
  await settle(t, 700);
  RenderRepaintBoundary? best;
  var bestArea = 0.0;
  for (final e in find.byType(RepaintBoundary).evaluate()) {
    final r = e.renderObject;
    // (the outermost boundary that covers the window; a page in an editor is a boundary of its own and can be bigger than the window)
    final window = t.view.physicalSize / t.view.devicePixelRatio;
    if (r is RenderRepaintBoundary && r.hasSize && r.size.width >= window.width * 0.95 && r.size.height >= window.height * 0.95) {
      best = r;
      break;
    }
    if (r is RenderRepaintBoundary && r.hasSize && r.size.width * r.size.height > bestArea) {
      best = r;
      bestArea = r.size.width * r.size.height;
    }
  }
  if (best == null) throw StateError('no repaint boundary to take a picture of');
  final target = best;
  final dpr = t.view.devicePixelRatio;
  final image = (await t.runAsync(() => target.toImage(pixelRatio: dpr)))!;
  final bytes = (await t.runAsync(() => image.toByteData(format: ui.ImageByteFormat.png)))!;
  await Directory(p.dirname(file)).create(recursive: true);
  await File(file).writeAsBytes(bytes.buffer.asUint8List());
  say('wrote $file (${image.width} x ${image.height})');
  image.dispose();
}

Future<void> scribble(WidgetTester t, Offset origin, List<List<Offset>> strokes) async {
  for (final s in strokes) {
    final g = await t.startGesture(origin + s.first, kind: PointerDeviceKind.mouse, buttons: kPrimaryMouseButton);
    for (final pt in s.skip(1)) {
      await g.moveTo(origin + pt);
      await t.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await t.pump(const Duration(milliseconds: 100));
  }
}

/// Wavy lines and an underline: handwriting-like strokes that need no font.
List<List<Offset>> demoInk(double w) {
  List<Offset> wave(double y, double amp, double len, double freq) => [for (var i = 0; i <= 60; i++) Offset(60 + len * i / 60, y + amp * (i.isEven ? 0.6 : -0.6) * (1 + (i * freq) % 1.0))];
  final len = w * 0.6;
  return [wave(140, 10, len, 0.37), wave(200, 12, len * 0.8, 0.51), wave(260, 9, len * 0.9, 0.23), wave(320, 11, len * 0.5, 0.41), [Offset(60, 400), Offset(60 + len, 404), Offset(60 + len + 10, 400)]];
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('store screenshots', (t) async {
    final root = Platform.environment['SMOKE_DIR'] ?? '';
    final repoDir = Platform.environment['SHOT_OUT'] ?? Platform.environment['SMOKE_REPO'] ?? Directory.current.path;
    final xdg = Platform.environment['XDG_DATA_HOME'] ?? '';
    if (root.isEmpty || !xdg.startsWith(root)) throw StateError('Refusing to run: XDG_DATA_HOME ($xdg) must be inside SMOKE_DIR ($root).');
    final data = await getApplicationSupportDirectory();
    if (!p.isWithin(root, data.path)) throw StateError('Refusing to run: the data directory ${data.path} is not inside $root.');
    if (File(p.join(data.path, 'notes.db')).existsSync()) throw StateError('The demo directory is not empty; delete it first.');
    final phoneDir = p.join(repoDir, 'fastlane', 'metadata', 'android', 'en-US', 'images', 'phoneScreenshots');
    final desktopDir = p.join(repoDir, 'fastlane', 'metadata', 'desktop-screenshots');

    final binderOnError = FlutterError.onError;
    app.main();
    while (identical(FlutterError.onError, binderOnError)) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    // (the app's own handler is replaced by one that logs: an error of the app is not an error of the test)
    FlutterError.onError = (d) => say('FLUTTERERROR ${d.exceptionAsString()}\n${d.stack.toString().split('\n').take(10).join('\n')}');
    t.view.physicalSize = const Size(1600, 1000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);

    expect(await until(t, find.byKey(const ValueKey('intro')), seconds: 90), isTrue, reason: 'the intro');
    final repo = NoteRepository(await AppDatabase.open());
    await tap(t, find.byKey(const ValueKey('intro-skip')), wait: 1500);
    expect(await until(t, find.byKey(const ValueKey('new-note'))), isTrue);

    // the demo library: a folder with notes, cards for the first note
    final folder = await repo.createFolder('Linear Algebra');
    final lecture = await repo.createNote(title: 'Lecture 3: Eigenvalues', folderId: folder);
    await repo.createNote(title: 'Lecture 2: Matrices', folderId: folder);
    await repo.createNote(title: 'Reading list', folderId: folder);
    final db = await AppDatabase.open();
    final cards = CardRepository(db, settings: repo.settings);
    await cards.addAll(lecture, [
      const Flashcard('What is an eigenvector?', 'A vector that a matrix only stretches: A v = lambda v.'),
      const Flashcard('How do you find eigenvalues?', 'Solve det(A - lambda I) = 0.'),
      Flashcard.cloze('The {{c1::determinant}} of a triangular matrix is the product of its {{c2::diagonal}}.', 1),
    ]);

    var phoneNumber = 0, desktopNumber = 0;
    Future<void> screen(String name, bool phone) async {
      final n = phone ? ++phoneNumber : ++desktopNumber;
      await shoot(t, p.join(phone ? phoneDir : desktopDir, '$n.png'));
      say('$name -> ${phone ? 'phone' : 'desktop'} $n');
    }

    Future<void> goTo(int id) async {
      // (a phone has no sidebar: its menu button opens the drawer that holds the same entries)
      if (find.byKey(ValueKey('nav-$id')).evaluate().isEmpty) await tap(t, find.byKey(const ValueKey('phone-menu')), wait: 800);
      if (!await tap(t, find.byKey(ValueKey('nav-$id')), wait: 1200)) say('nav-$id is not in the menu');
    }

    for (final phone in [false, true]) {
      if (phone) {
        t.view.physicalSize = const Size(1080, 2160);
        t.view.devicePixelRatio = 3.0;
        await settle(t, 1200);
      }
      await goTo(1); // (the dashboard was built before the demo notes were made; leaving it and coming back lists them)
      await goTo(0);
      await screen('dashboard', phone);
      // a note with ink (the notes made above hold none; this one gets strokes by mouse)
      try {
        say('opening the note');
        await tap(t, find.byKey(const ValueKey('new-note')), wait: 1500);
        if (await until(t, find.byKey(const ValueKey('page-0')), seconds: 15)) {
          say('note open');
          await tap(t, find.text('Draw'));
          final page = find.byKey(const ValueKey('page-0'));
          await scribble(t, t.getTopLeft(page), demoInk(t.getSize(page).width));
          await settle(t, 1500);
          await t.enterText(find.descendant(of: find.byType(AppBar), matching: find.byType(TextField)).first, phone ? 'Ideas' : 'Project ideas');
          await settle(t, 1500);
          await screen('note with ink', phone);
          final id = (await repo.listNotes()).firstWhere((n) => n.title == (phone ? 'Ideas' : 'Project ideas')).id;
          if (phone) {
            await t.binding.handlePopRoute(); // (the system back gesture closes the open note on a phone)
            await settle(t, 1000);
          } else {
            await tap(t, find.byKey(ValueKey('tab-close-$id')), wait: 1000);
          }
        } else {
          say('the note did not open: no note picture (phone: $phone)');
        }
      } catch (e, s) {
        say('the note picture failed: $e | ${s.toString().split('\n').take(6).join(' | ')}');
      }
      await goTo(2);
      if (!phone && await tap(t, find.byKey(const ValueKey('new-event')), wait: 800)) {
        await t.enterText(find.byKey(const ValueKey('event-title')), 'Study group');
        await tap(t, find.byKey(const ValueKey('event-save')), wait: 1200);
      }
      await screen('calendar', phone);
      // the flashcards: the review screen of the made-up cards, put on top of the app and taken away again
      await goTo(10);
      final nav = Navigator.of(t.element(find.byType(Scaffold).first));
      unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: cards, source: lecture))));
      if (await until(t, find.byKey(const ValueKey('flashcard-flip')), seconds: 15)) {
        await settle(t, 600);
        await screen('flashcard review', phone);
        // (on a phone the four rating buttons are squeezed into one-letter columns: an app layout fault, so no picture of the answer side there)
        if (!phone) {
          await tap(t, find.byKey(const ValueKey('flashcard-flip')), wait: 800);
          await screen('flashcard answer', phone);
        }
      } else {
        say('the review screen did not show a card (phone: $phone)');
      }
      nav.pop();
      await settle(t, 800);
      await goTo(5);
      await screen('settings', phone);
    }
    say('done: $phoneNumber phone and $desktopNumber desktop pictures');
  }, timeout: const Timeout(Duration(minutes: 5)));
}
