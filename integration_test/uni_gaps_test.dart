// The insert-space tool, the stacked split and the lecture-recording storage, tried in the real app on Linux (real window, real SQLite).
//   export PATH=$PATH:/home/noel/flutter/bin
//   DIR=$(mktemp -d); BUS=$DIR/bus; dbus-daemon --session --address=unix:path=$BUS --nofork --nopidfile &   # a private, empty session bus
//   XDG_DATA_HOME=$DIR/data SMOKE_DIR=$DIR SMOKE_REPO=$PWD DBUS_SESSION_BUS_ADDRESS=unix:path=$BUS [OLD73_DIR=<a database of version 73>] \
//     flutter test integration_test/uni_gaps_test.dart -d linux
// Like release_smoke_test.dart it refuses to run unless XDG_DATA_HOME is a folder inside SMOKE_DIR (the library of the person is never
// touched). OLD73_DIR is a folder with `notes.db` (schema version 73, with a note `oldnote1` that has a recording `old1`) and `audio/old1.wav`:
// it is copied in first, so that the app itself runs the step to version 74. Pictures go to SHOT_OUT (default: SMOKE_DIR/screens).
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:notation_content/audio/sound_marks.dart';
import 'package:notes/audio/wav.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/main.dart' as app;
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/models/canvas_view.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/models/page_format.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final _clock = Stopwatch()..start();
void say(String s) => debugPrint('GAPS [${(_clock.elapsedMilliseconds / 1000).toStringAsFixed(1)} s] $s');

final results = <String, String>{};

Future<void> settle(WidgetTester t, [int ms = 500]) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

Future<void> until(WidgetTester t, Finder f, {int seconds = 30, String? what}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 100));
    if (f.evaluate().isNotEmpty) return;
  }
  throw TestFailure('Did not find ${what ?? f.describeMatch(Plurality.many)} within $seconds s');
}

Future<void> tap(WidgetTester t, Finder f, {int wait = 500}) async {
  await t.ensureVisible(f.first);
  await t.tap(f.first, warnIfMissed: false);
  await settle(t, wait);
}

Future<void> shoot(WidgetTester t, String file) async {
  await settle(t, 600);
  final window = t.view.physicalSize / t.view.devicePixelRatio;
  RenderRepaintBoundary? best;
  var bestArea = 0.0;
  for (final e in find.byType(RepaintBoundary).evaluate()) {
    final r = e.renderObject;
    if (r is RenderRepaintBoundary && r.hasSize && r.size.width >= window.width * 0.95 && r.size.height >= window.height * 0.95) {
      best = r;
      break;
    }
    if (r is RenderRepaintBoundary && r.hasSize && r.size.width * r.size.height > bestArea) {
      best = r;
      bestArea = r.size.width * r.size.height;
    }
  }
  final target = best!;
  final image = (await t.runAsync(() => target.toImage(pixelRatio: t.view.devicePixelRatio)))!;
  final bytes = (await t.runAsync(() => image.toByteData(format: ui.ImageByteFormat.png)))!;
  await Directory(p.dirname(file)).create(recursive: true);
  await File(file).writeAsBytes(bytes.buffer.asUint8List());
  say('wrote $file (${image.width} x ${image.height})');
  image.dispose();
}

Future<Uint8List> demoPng(WidgetTester t) async {
  return (await t.runAsync(() async {
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.drawRect(const Rect.fromLTWH(0, 0, 200, 100), Paint()..color = const Color(0xFF3F7F9F));
    final img = await rec.endRecording().toImage(200, 100);
    final b = await img.toByteData(format: ui.ImageByteFormat.png);
    return b!.buffer.asUint8List();
  }))!;
}

DrawingStroke line(List<Offset> pts) => DrawingStroke(color: const Color(0xFF000000), width: 3, points: pts);
List<Offset> hline(double y, double x0, double x1) => [for (var i = 0; i <= 10; i++) Offset(x0 + (x1 - x0) * i / 10, y)];
double top(DrawingStroke s) => s.points.map((p) => p.dy).reduce((a, b) => a < b ? a : b);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('uni gaps in the real app', (t) async {
    final root = Platform.environment['SMOKE_DIR'] ?? '';
    final xdg = Platform.environment['XDG_DATA_HOME'] ?? '';
    if (root.isEmpty || !xdg.startsWith(root)) throw StateError('Refusing to run: XDG_DATA_HOME ($xdg) must be inside SMOKE_DIR ($root).');
    final data = await getApplicationSupportDirectory();
    if (!p.isWithin(root, data.path)) throw StateError('Refusing to run: the data directory ${data.path} is not inside $root.');
    if (File(p.join(data.path, 'notes.db')).existsSync()) throw StateError('The directory is not empty; delete it first.');
    final shots = Platform.environment['SHOT_OUT'] ?? p.join(root, 'screens');
    say('data directory ${data.path}');

    final old73 = Platform.environment['OLD73_DIR'] ?? '';
    if (old73.isNotEmpty) {
      await Directory(data.path).create(recursive: true);
      await File(p.join(old73, 'notes.db')).copy(p.join(data.path, 'notes.db'));
      await Directory(p.join(data.path, 'audio')).create(recursive: true);
      await File(p.join(old73, 'audio', 'old1.wav')).copy(p.join(data.path, 'audio', 'old1.wav'));
    }

    Future<void> step(String name, Future<void> Function() body) async {
      say('--- $name');
      try {
        await body();
        results[name] = 'PASS';
        final x = t.takeException();
        if (x != null) say('EXCEPTION after $name: $x');
      } catch (e, s) {
        results[name] = 'FAIL: $e';
        say('FAILED $name: $e\n${s.toString().split('\n').take(12).join('\n')}');
      }
      say('--- $name: ${results[name]}');
    }

    final binderOnError = FlutterError.onError;
    final binderBuilder = ErrorWidget.builder;
    app.main();
    while (identical(FlutterError.onError, binderOnError)) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    FlutterError.onError = (d) {
      say('FLUTTERERROR: ${d.exceptionAsString()}\n${d.stack.toString().split('\n').take(8).join('\n')}');
      binderOnError?.call(d);
    };
    t.view.physicalSize = const Size(1600, 1000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);

    await until(t, find.byKey(const ValueKey('intro')), seconds: 90, what: 'the intro');
    final db = await AppDatabase.open();
    final repo = NoteRepository(db);
    final audio = AudioRepository(db, root: () async => Directory(p.join(data.path, 'audio')));
    final files = NoteFileService(repo)..audio = audio;
    await tap(t, find.byKey(const ValueKey('intro-skip')), wait: 1500);
    await until(t, find.byKey(const ValueKey('new-note')));

    // ---- schema 73 -> 74, run by the app
    if (old73.isNotEmpty) {
      await step('migration 73 to 74 (made by the app)', () async {
        expect(File(p.join(data.path, 'notes.db.before-upgrade')).existsSync(), isTrue, reason: 'the copy from before the upgrade');
        expect((await db.rawQuery('PRAGMA user_version')).first.values.first, greaterThanOrEqualTo(74));
        final cols = [for (final r in await db.rawQuery('PRAGMA table_info(note_audio)')) r['name']];
        expect(cols, containsAll(['hlc', 'marks_hlc']));
        final list = await audio.list('oldnote1');
        expect(list.single.title, 'Week 1');
        expect(list.single.hlc, greaterThan(0), reason: 'a row without a version reads as the time it was made');
        expect(await audio.bytesOf(list.single), isNotNull);
        expect((await audio.marksOf('oldnote1')).keys, ['e1']);
        say('old recording survived: ${list.single.title} hlc ${list.single.hlc} marks ${(await audio.marksOf('oldnote1')).length}');
      });
    }

    // ---- the library the steps use
    final png = await demoPng(t);
    final imgDir = await Directory(p.join(data.path, 'images')).create(recursive: true);
    final imgFile = File(p.join(imgDir.path, 'demo.png'))..writeAsBytesSync(png);
    Future<String> seed(String title, PageFormat format, {Offset at = Offset.zero}) async {
      final id = await repo.createNote(title: title);
      final n = (await repo.loadNote(id))!;
      n.pageFormat = format;
      n.strokes[0] = [line(hline(100, 100, 300).map((q) => q + at).toList()), line(hline(300, 100, 300).map((q) => q + at).toList()), line(hline(500, 100, 300).map((q) => q + at).toList())];
      n.textBoxes[0] = [TextBoxWidgetModel(id: 'tb-$id', position: const Offset(400, 450) + at, initialText: 'Text box below the line')];
      n.images[0] = [ImageItem(id: 'im-$id', path: imgFile.path, position: const Offset(400, 600) + at, size: const Size(200, 100))];
      await repo.saveNote(n);
      return id;
    }

    final fixedId = await seed('Gap fixed', PageFormat.a4);
    final infId = await seed('Gap infinite', PageFormat.infinite, at: canvasOrigin);
    final otherId = await seed('Other note', PageFormat.a4);

    // the pen: a stylus that goes down at [from] and is drawn to [to]; returns the held gesture when [hold]
    Future<TestGesture> pen(Offset from, Offset to, {bool hold = false}) async {
      final g = await t.startGesture(from, kind: PointerDeviceKind.stylus, pointer: 700 + _clock.elapsedMilliseconds % 1000);
      for (var i = 1; i <= 15; i++) {
        await g.moveTo(Offset.lerp(from, to, i / 15)!);
        await t.pump(const Duration(milliseconds: 16));
      }
      if (!hold) {
        await g.up();
        await t.pump(const Duration(milliseconds: 100));
      }
      return g;
    }

    Future<void> openNote(String title, String id) async {
      if (find.text(title).evaluate().isEmpty) await tap(t, find.byKey(const ValueKey('nav-0')), wait: 1200);
      await until(t, find.text(title), what: title);
      await tap(t, find.text(title).first, wait: 1500);
      await until(t, find.text('Draw'), what: 'the editor');
      await settle(t, 800);
    }

    Future<void> closeNote(String id) async {
      await tap(t, find.byKey(ValueKey('tab-close-$id')), wait: 1000);
      await until(t, find.byKey(const ValueKey('new-note')));
    }

    Future<void> closeAll() async {
      for (var i = 0; i < 6; i++) {
        final tabs = find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith('tab-close-'));
        if (tabs.evaluate().isEmpty) break;
        await tap(t, tabs.first, wait: 800);
      }
      await settle(t, 500);
    }

    Future<List<DrawingStroke>> saved(String id, [int page = 0]) async => (await repo.loadNote(id))!.strokes[page]!..sort((a, b) => top(a).compareTo(top(b)));

    Offset onPage(Offset q) {
      final tl = t.getTopLeft(find.byKey(const ValueKey('page-0')));
      final scale = t.getSize(find.byKey(const ValueKey('page-0'))).width / 800;
      return tl + q * scale;
    }

    double scale() => t.getSize(find.byKey(const ValueKey('page-0'))).width / 800;

    await step('1 insert space on a page of fixed size: button, J, drag down, undo, save, reopen', () async {
      await closeAll();
      await openNote('Gap fixed', fixedId);
      say('page-0 rect ${t.getRect(find.byKey(const ValueKey('page-0')))} scale ${scale()}');
      await tap(t, find.text('Draw'));
      final button = find.byKey(const ValueKey('insert-space-button'));
      await until(t, button, what: 'the insert space button');
      bool selected() => t.widget<IconButton>(button).isSelected ?? false;
      expect(selected(), isFalse);
      await tap(t, button);
      expect(selected(), isTrue, reason: 'the button switches the tool on');
      await tap(t, button);
      expect(selected(), isFalse, reason: 'and off');
      await t.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await settle(t, 300);
      expect(selected(), isTrue, reason: 'J switches it on');
      // down by 100 page units from y = 250 (below the line: the second and third strokes, the text box and the picture)
      final s = scale();
      final g = await pen(onPage(const Offset(700, 250)), onPage(const Offset(700, 250)) + Offset(0, 100 * s), hold: true);
      expect(find.byKey(const ValueKey('gap-guide')), findsOneWidget);
      await shoot(t, p.join(shots, '1-insert-space-mid-drag.png'));
      await g.up();
      await settle(t, 3000);
      var st = await saved(fixedId);
      say('after drag tops: ${[for (final x in st) top(x).toStringAsFixed(1)]}');
      expect([for (final x in st) top(x).round()], [100, 400, 600]);
      var n = (await repo.loadNote(fixedId))!;
      expect(n.textBoxes[0]!.single.position.dy.round(), 550);
      expect(n.images[0]!.single.position.dy.round(), 700);
      // up by 40: the space is taken out again, partly
      await pen(onPage(const Offset(700, 250)), onPage(const Offset(700, 250)) - Offset(0, 40 * s));
      await settle(t, 3000);
      st = await saved(fixedId);
      expect([for (final x in st) top(x).round()], [100, 360, 560]);
      // undo twice
      Future<void> undo() async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await settle(t, 500);
      }

      await undo();
      await settle(t, 2500);
      st = await saved(fixedId);
      expect([for (final x in st) top(x).round()], [100, 400, 600], reason: 'one undo takes the drag up back');
      await undo();
      await settle(t, 2500);
      st = await saved(fixedId);
      expect([for (final x in st) top(x).round()], [100, 300, 500], reason: 'the second takes the drag down back');
      n = (await repo.loadNote(fixedId))!;
      expect(n.textBoxes[0]!.single.position.dy.round(), 450);
      expect(n.images[0]!.single.position.dy.round(), 600);
      // drag down far: stops at the page bottom
      await pen(onPage(const Offset(700, 250)), onPage(const Offset(700, 250)) + Offset(0, 3000 * s));
      await settle(t, 3000);
      n = (await repo.loadNote(fixedId))!;
      final pageH = t.getSize(find.byKey(const ValueKey('page-0'))).height / s;
      final lowest = [for (final x in n.strokes[0]!) ...x.points.map((q) => q.dy), n.images[0]!.single.position.dy + 100].reduce((a, b) => a > b ? a : b);
      final boxBottom = t.getRect(find.text('Text box below the line')).bottom - t.getTopLeft(find.byKey(const ValueKey('page-0'))).dy;
      say('page height $pageH, lowest stroke/picture after a far drag $lowest, text bottom ${boxBottom / s}');
      expect(lowest, lessThanOrEqualTo(pageH + 0.5), reason: 'nothing is pushed off the page');
      expect(boxBottom / s, lessThanOrEqualTo(pageH + 12), reason: 'the text box is not pushed off either');
      expect(math.max(lowest, boxBottom / s - 12), greaterThan(pageH - 40), reason: 'and the drag went as far as it could');
      await undo();
      // a normal drag again, then close and reopen from the database
      await pen(onPage(const Offset(700, 250)), onPage(const Offset(700, 250)) + Offset(0, 80 * s));
      await settle(t, 3000);
      await closeNote(fixedId);
      await openNote('Gap fixed', fixedId);
      st = await saved(fixedId);
      expect([for (final x in st) top(x).round()], [100, 380, 580]);
      // and what is on screen after the reopen is where the database has it
      final box = find.text('Text box below the line');
      await until(t, box);
      final y = t.getTopLeft(box).dy - t.getTopLeft(find.byKey(const ValueKey('page-0'))).dy;
      say('text box on screen at ${(y / scale()).toStringAsFixed(1)} page units (+ padding)');
      expect(y / scale(), closeTo(530 + 8, 25));
      await shoot(t, p.join(shots, '1-fixed-after-reopen.png'));
      await closeNote(fixedId);
    });

    await step('2 insert space on an infinite canvas', () async {
      await closeAll();
      await openNote('Gap infinite', infId);
      await tap(t, find.text('Draw'));
      await t.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await settle(t, 300);
      final box = find.text('Text box below the line');
      await until(t, box);
      // (the canvas shows at a scale of one at first: the text box is the ruler for where things are on screen)
      final anchor = t.getTopLeft(box) - const Offset(0, 8);
      final boxAt = canvasOrigin + const Offset(400, 450);
      Offset at(double x, double y) => anchor + (canvasOrigin + Offset(x, y) - boxAt);
      await shoot(t, p.join(shots, '2-infinite-before.png'));
      await pen(at(700, 250), at(700, 250) + const Offset(0, 300));
      await settle(t, 3000);
      List<int> tops(List<DrawingStroke> st) => [for (final x in st) (top(x) - canvasOrigin.dy).round()];
      var st = await saved(infId);
      say('infinite tops: ${tops(st)}');
      expect(tops(st), [100, 600, 800]);
      await shoot(t, p.join(shots, '2-infinite-after-drag.png'));
      await closeNote(infId);
      await openNote('Gap infinite', infId);
      st = await saved(infId);
      expect(tops(st), [100, 600, 800]);
      await closeNote(infId);
    });

    await step('3 a UI-made note: stylus strokes with pressure, insert space, reopen', () async {
      await closeAll();
      await tap(t, find.byKey(const ValueKey('new-note')), wait: 1500);
      await until(t, find.byKey(const ValueKey('page-0')));
      final id = (await repo.listNotes()).firstWhere((n) => n.title.isEmpty).id;
      await tap(t, find.text('Draw'));
      for (var i = 0; i < 3; i++) {
        final from = onPage(Offset(100, 100.0 + i * 150));
        final g = await t.startGesture(from, kind: PointerDeviceKind.stylus, pointer: 500 + i);
        var last = from;
        for (var k = 1; k <= 20; k++) {
          final to = from + Offset(k * 8.0, (k.isEven ? 6 : -6));
          await g.updateWithCustomEvent(PointerMoveEvent(
              timeStamp: Duration(milliseconds: k * 8), pointer: 500 + i, kind: PointerDeviceKind.stylus, position: to, delta: to - last, pressure: 0.3 + 0.03 * k, pressureMin: 0, pressureMax: 1));
          last = to;
          await t.pump(const Duration(milliseconds: 8));
        }
        await g.up();
        await t.pump(const Duration(milliseconds: 100));
      }
      await settle(t, 2500);
      var st = await saved(id);
      expect(st, hasLength(3));
      final before = [for (final x in st) top(x)];
      await t.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await settle(t, 300);
      final s = scale();
      await pen(onPage(const Offset(500, 200)), onPage(const Offset(500, 200)) + Offset(0, 120 * s));
      await settle(t, 3000);
      st = await saved(id);
      say('before $before after ${[for (final x in st) top(x)]} pressure kept: ${st.first.pressures?.length}');
      expect(top(st[0]), closeTo(before[0], 0.5));
      expect(top(st[1]), closeTo(before[1] + 120, 1.5), reason: 'the second line is below y = 200 too');
      expect(top(st[2]), closeTo(before[2] + 120, 1.5));
      await closeNote(id);
    });

    // ---- the stacked split
    await step('4 stacked split at 820x1180 and back', () async {
      await closeAll();
      t.view.physicalSize = const Size(820, 1180);
      await settle(t, 1000);
      await openNote('Gap fixed', fixedId);
      final beside = find.byKey(const ValueKey('open-beside'));
      await until(t, beside, what: 'the open-beside button');
      final r = t.getRect(beside);
      say('open-beside at $r tooltip ${t.widget<IconButton>(beside).tooltip}');
      expect(const Rect.fromLTWH(0, 0, 820, 1180).contains(r.center), isTrue);
      await shoot(t, p.join(shots, '4-single-820x1180.png'));
      await tap(t, beside, wait: 800);
      await tap(t, find.byKey(ValueKey('pick-note-$otherId')), wait: 2000);
      await until(t, find.byKey(const ValueKey('split-divider')), what: 'the divider');
      final a = t.getRect(find.byKey(ValueKey('pane-$fixedId'))), b = t.getRect(find.byKey(ValueKey('pane-$otherId')));
      say('panes: $a / $b');
      expect(b.top, greaterThanOrEqualTo(a.bottom - 1));
      expect(b.left, a.left);
      expect(a.height, greaterThan(400));
      expect(b.height, greaterThan(400));
      await shoot(t, p.join(shots, '4-stacked-820x1180.png'));
      final h0 = t.getSize(find.byKey(ValueKey('pane-$fixedId'))).height;
      await t.drag(find.byKey(const ValueKey('split-divider')), const Offset(0, 150), warnIfMissed: false);
      await settle(t, 600);
      final h1 = t.getSize(find.byKey(ValueKey('pane-$fixedId'))).height;
      say('divider drag: top pane $h0 -> $h1');
      expect(h1, greaterThan(h0 + 100));
      await shoot(t, p.join(shots, '4-stacked-after-divider.png'));
      // draw in the lower pane with insert space (the pen works in a pane, positions are of that pane's page)
      t.view.physicalSize = const Size(1180, 820);
      await settle(t, 1500);
      final l = t.getRect(find.byKey(ValueKey('pane-$fixedId'))), rr = t.getRect(find.byKey(ValueKey('pane-$otherId')));
      say('landscape panes: $l / $rr');
      expect(rr.left, greaterThan(l.left));
      expect(rr.top, l.top);
      await shoot(t, p.join(shots, '4-side-by-side-1180x820.png'));
      t.view.physicalSize = const Size(820, 1180);
      await settle(t, 1500);
      expect(find.byKey(const ValueKey('split-divider')), findsOneWidget);
      expect(t.getRect(find.byKey(ValueKey('pane-$otherId'))).top, greaterThan(t.getRect(find.byKey(ValueKey('pane-$fixedId'))).top));
      await shoot(t, p.join(shots, '4-stacked-again.png'));
      t.view.physicalSize = const Size(1600, 1000);
      await settle(t, 1500);
    });

    await step('5 insert space in a stacked pane (the lower one)', () async {
      t.view.physicalSize = const Size(820, 1180);
      await settle(t, 1500);
      final pane = find.byKey(ValueKey('pane-$otherId'));
      if (pane.evaluate().isEmpty) throw StateError('the split is not there');
      final page = find.descendant(of: pane, matching: find.byKey(const ValueKey('page-0')));
      await tap(t, find.descendant(of: pane, matching: find.text('Draw')));
      await t.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await settle(t, 300);
      final s = t.getSize(page).width / 800;
      final tl = t.getTopLeft(page);
      say('lower pane page at ${t.getRect(page)} scale $s');
      Offset at(double x, double y) => tl + Offset(x, y) * s;
      final visibleBottom = t.getRect(pane).bottom;
      if (at(700, 250).dy + 60 * s < visibleBottom) {
        await pen(at(700, 250), at(700, 250) + Offset(0, 60 * s));
        await settle(t, 3000);
        final st = await saved(otherId);
        say('lower pane tops ${[for (final x in st) top(x).round()]}');
        expect([for (final x in st) top(x).round()], [100, 360, 560]);
      } else {
        say('the lower pane is too short to drag in: $visibleBottom');
      }
      await shoot(t, p.join(shots, '5-lower-pane-after-drag.png'));
      t.view.physicalSize = const Size(1600, 1000);
      await settle(t, 1500);
      await closeAll();
    });

    // ---- the recording
    await step('6 a note with a recording: panel, export to .notation, deliberate import', () async {
      final wav = wavFromMuLaw(Uint8List.fromList(List.filled(24000, 0xFF)), 8000);
      final a = await audio.add(fixedId, wav, title: 'Lecture 1', duration: const Duration(seconds: 3));
      await audio.saveMarks(fixedId, a.id, [SoundMark('tb-$fixedId', 0, 1000)]);
      final bytes = (await files.exportBytes(fixedId))!;
      say('note file ${bytes.length} bytes');
      final imp = await files.importBytes(bytes);
      final got = await audio.list(imp.noteId);
      expect(got, hasLength(1));
      expect(got.single.title, 'Lecture 1');
      expect(got.single.duration, const Duration(seconds: 3));
      expect(await audio.bytesOf(got.single), wav);
      say('marks of the imported note: ${(await audio.marksOf(imp.noteId)).length} (a note file does not carry them)');
      // a sync's file leaves the recordings out
      final slim = (await files.exportBytes(fixedId, recordings: false))!;
      expect(slim.length, lessThan(bytes.length));
      // the note with the recording, opened in the real editor
      await closeAll();
      await openNote('Gap fixed', fixedId);
      // ("skip" in the intro leaves the tools of the basics on: the sounds are a switch away, as the lecture button is)
      t.widget<FixedPageNoteEditor>(find.byType(FixedPageNoteEditor)).features!.showAll();
      final headphones = find.byKey(const ValueKey('sound-button'));
      await settle(t, 1500);
      await shoot(t, p.join(shots, '6-note-with-recording.png'));
      await until(t, headphones, seconds: 5, what: 'the sound button');
      await tap(t, headphones, wait: 1000);
      await tap(t, find.byKey(const ValueKey('sound-mode-sounds')), wait: 1000);
      await until(t, find.byKey(const ValueKey('audio-panel')), what: 'the follow-along panel');
      expect(find.text('Lecture 1'), findsWidgets);
      await shoot(t, p.join(shots, '6-recording-panel.png'));
      await closeAll();
    });

    ErrorWidget.builder = binderBuilder;
    say('RESULTS');
    for (final e in results.entries) {
      say('${e.value.startsWith('PASS') ? 'PASS' : 'FAIL'}  ${e.key}${e.value.startsWith('PASS') ? '' : '  -> ${e.value}'}');
    }
    expect(results.values.where((v) => v != 'PASS'), isEmpty, reason: results.toString());
  });
}
