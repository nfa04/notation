import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/ink/fast_ink.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/layers.dart';
import 'package:notes/painters/canvas_painters.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/stylus_settings_card.dart';
import 'package:notes/screens/zoom_box_controller.dart';
import 'package:notes/style/stylus_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// The fast ink of Android (lib/ink/fast_ink.dart) with a fake native side: what Flutter asks of it and what it shows itself.
void main() {
  setUpAll(AppDatabase.initFfi);

  late List<MethodCall> calls;
  late bool nativeAvailable, nativeDraws;

  setUp(() {
    calls = [];
    nativeAvailable = true;
    nativeDraws = true;
    FastInk.reset();
    FastInk.rastered = () async {};
  });

  void fakeNative(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(FastInk.channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'available' => nativeAvailable,
        'begin' => nativeDraws,
        _ => null,
      };
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(FastInk.channel, null));
  }

  Future<(NoteRepository, String)> note(WidgetTester tester) async {
    late NoteRepository repo;
    late String id;
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
    });
    return (repo, id);
  }

  Future<void> openInDraw(WidgetTester tester, NoteRepository repo, String id, StylusSettings stylus) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, stylus: stylus)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Draw'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));
  }

  int pointer = 500;

  /// A stylus line that is begun, moved along and (when [lift]) lifted; [midway] runs while the pen is still down.
  Future<void> write(WidgetTester tester, Offset from, {bool lift = true, Future<void> Function()? midway, PointerDeviceKind kind = PointerDeviceKind.stylus}) async {
    final p = pointer++;
    await tester.sendEventToBinding(PointerDownEvent(pointer: p, position: from, kind: kind, buttons: kPrimaryButton, pressure: 0.4, pressureMin: 0, pressureMax: 1));
    await tester.pump();
    for (var i = 1; i < 6; i++) {
      await tester.sendEventToBinding(PointerMoveEvent(pointer: p, position: from + Offset(i * 12.0, (i % 3) * 7.0), kind: kind, buttons: kPrimaryButton, pressure: 0.4 + i * 0.1, pressureMin: 0, pressureMax: 1));
      await tester.pump();
    }
    await midway?.call();
    if (lift) {
      await tester.sendEventToBinding(PointerUpEvent(pointer: p, position: from + const Offset(72, 0), kind: kind, pressure: 0.5, pressureMin: 0, pressureMax: 1));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// What the painter of the line being drawn would paint now.
  List<DrawingStroke?> liveStrokes(WidgetTester tester) => [
        for (final w in tester.widgetList<CustomPaint>(find.byType(CustomPaint)))
          if (w.painter is ActiveInkPainter) (w.painter! as ActiveInkPainter).stroke(),
      ];

  Future<List<DrawingStroke>> saved(WidgetTester tester, NoteRepository repo, String id) async {
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1500)));
    return (await tester.runAsync(() => repo.loadNote(id)))!.strokes[0]!;
  }

  /// A test that runs as on Android (the platform is put back before the test ends: the framework checks it then).
  void onAndroid(String name, Future<void> Function(WidgetTester tester) body) {
    testWidgets(name, (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await body(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  Offset pageOrigin(WidgetTester tester) => tester.getTopLeft(find.byKey(const ValueKey('page-0'))) + const Offset(150, 200);

  onAndroid('the setting is off at first, and a pen that writes with it off makes no call to native at all', (tester) async {
    expect(StylusSettings.inMemory().fastInk, isFalse);
    fakeNative(tester);
    final (repo, id) = await note(tester);
    await openInDraw(tester, repo, id, StylusSettings.inMemory());
    await write(tester, pageOrigin(tester), midway: () async => expect(liveStrokes(tester).whereType<DrawingStroke>(), isNotEmpty));
    expect(calls, isEmpty);
    await saved(tester, repo, id); // (lets the save timer run)
  });

  onAndroid('on, with the plain pen: Flutter does not paint the line being written, native gets begin and end, and the saved line is the same', (tester) async {
    fakeNative(tester);
    await tester.runAsync(FastInk.check); // (the answer is kept after the first ask)
    final (repo, id) = await note(tester);
    final stylus = StylusSettings.inMemory(fastInk: true, predict: false);
    await openInDraw(tester, repo, id, stylus);
    calls.clear();

    await write(tester, pageOrigin(tester), midway: () async {
      expect(liveStrokes(tester).whereType<DrawingStroke>(), isEmpty, reason: 'native draws it');
      expect(calls.map((c) => c.method), ['begin']);
      final a = calls.single.arguments as Map;
      expect(a['color'], Colors.black.toARGB32());
      expect(a['width'], isA<double>());
      expect(a['scale'], greaterThan(0));
      expect(a['pixelRatio'], 1.0);
      expect(a['sensitivity'], stylus.effectiveSensitivity);
      expect(a['curve'], stylus.curve);
      expect(a['tilt'], stylus.tilt);
    });
    await tester.pump();
    expect(calls.map((c) => c.method), ['begin', 'end']);
    final withNative = await saved(tester, repo, id);

    // the same writing with native off: Flutter paints the line while it is written, and the saved line is the same
    final (repo2, id2) = await note(tester);
    await openInDraw(tester, repo2, id2, StylusSettings.inMemory(predict: false));
    calls.clear();
    await write(tester, pageOrigin(tester), midway: () async => expect(liveStrokes(tester).whereType<DrawingStroke>(), isNotEmpty));
    expect(calls, isEmpty);
    final plain = await saved(tester, repo2, id2);

    expect(withNative.length, 1);
    expect(plain.length, 1);
    expect(withNative.single.points, plain.single.points);
    expect(withNative.single.pressures, plain.single.pressures);
    expect(withNative.single.width, plain.single.width);
    expect(withNative.single.color, plain.single.color);
    expect(withNative.single.brush, plain.single.brush);
  });

  onAndroid('native is told that a line is over only when Flutter has drawn its frame, and which line it is', (tester) async {
    fakeNative(tester);
    await tester.runAsync(FastInk.check);
    final (repo, id) = await note(tester);
    await openInDraw(tester, repo, id, StylusSettings.inMemory(fastInk: true, predict: false));
    calls.clear();
    final frames = <Completer<void>>[];
    FastInk.rastered = () {
      frames.add(Completer<void>());
      return frames.last.future;
    };

    // the second line is begun (and written) while the first is not on the screen yet
    await write(tester, pageOrigin(tester));
    await write(tester, pageOrigin(tester) + const Offset(0, 60));
    expect(calls.map((c) => c.method), ['begin', 'begin'], reason: 'neither frame is drawn');
    final lines = [for (final c in calls) (c.arguments as Map)['line'] as int];
    expect(lines.toSet().length, 2);

    calls.clear();
    for (final f in frames) {
      f.complete();
      await tester.pump();
    }
    expect(calls.map((c) => c.method), ['end', 'end']);
    expect([for (final c in calls) (c.arguments as Map)['line']], lines);
    await saved(tester, repo, id); // (lets the save timer run)
  });

  onAndroid('a finger, or the highlighter, is the Flutter path', (tester) async {
    fakeNative(tester);
    await tester.runAsync(FastInk.check);
    final (repo, id) = await note(tester);
    await openInDraw(tester, repo, id, StylusSettings.inMemory(fastInk: true, predict: false));
    calls.clear();

    await write(tester, pageOrigin(tester), kind: PointerDeviceKind.touch, midway: () async => expect(liveStrokes(tester).whereType<DrawingStroke>(), isNotEmpty));
    expect(calls, isEmpty);

    // the highlighter (its button is in the draw bar)
    final highlighter = find.byTooltip('Highlighter');
    if (highlighter.evaluate().isNotEmpty) {
      await tester.tap(highlighter.first);
      await tester.pumpAndSettle();
      await write(tester, pageOrigin(tester) + const Offset(0, 100), midway: () async => expect(liveStrokes(tester).whereType<DrawingStroke>(), isNotEmpty));
      expect(calls, isEmpty);
    }
  });

  onAndroid('native that is not available (or that says it cannot draw) leaves the Flutter path as it was', (tester) async {
    nativeAvailable = false;
    fakeNative(tester);
    await tester.runAsync(FastInk.check);
    expect(FastInk.available, isFalse);
    final (repo, id) = await note(tester);
    await openInDraw(tester, repo, id, StylusSettings.inMemory(fastInk: true, predict: false));
    calls.clear();
    await write(tester, pageOrigin(tester), midway: () async => expect(liveStrokes(tester).whereType<DrawingStroke>(), isNotEmpty));
    expect(calls.where((c) => c.method == 'begin' || c.method == 'end'), isEmpty);
    expect((await saved(tester, repo, id)).length, 1);
  });

  onAndroid('native that answers begin with no: the line is shown by Flutter again', (tester) async {
    nativeDraws = false;
    fakeNative(tester);
    await tester.runAsync(FastInk.check);
    final (repo, id) = await note(tester);
    await openInDraw(tester, repo, id, StylusSettings.inMemory(fastInk: true, predict: false));
    await write(tester, pageOrigin(tester), midway: () async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      expect(liveStrokes(tester).whereType<DrawingStroke>(), isNotEmpty);
    });
    expect((await saved(tester, repo, id)).length, 1);
  });

  testWidgets('not Android: the setting does nothing', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    fakeNative(tester);
    final (repo, id) = await note(tester);
    await openInDraw(tester, repo, id, StylusSettings.inMemory(fastInk: true, predict: false));
    await write(tester, pageOrigin(tester), midway: () async => expect(liveStrokes(tester).whereType<DrawingStroke>(), isNotEmpty));
    expect(calls, isEmpty);
    await saved(tester, repo, id);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the settings card has the switch on Android and iOS only, off at first', (tester) async {
    final settings = StylusSettings.inMemory();
    Future<void> show() => tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: StylusSettingsCard(settings: settings)))));
    await show();
    expect(find.byKey(const ValueKey('stylus-fast-ink')), findsOneWidget); // (the test platform is Android)
    expect(find.text('Fast ink on Android (test)'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byKey(const ValueKey('stylus-fast-ink'))).value, isFalse);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await show();
    await tester.pump();
    expect(find.byKey(const ValueKey('stylus-fast-ink')), findsOneWidget);
    expect(find.text('Fast ink on iOS (test)'), findsOneWidget);
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await show();
    await tester.pump();
    expect(find.byKey(const ValueKey('stylus-fast-ink')), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('FastInk.cancel invokes cancel on notation/fastink', (tester) async {
    fakeNative(tester);
    await FastInk.cancel();
    expect(calls.map((c) => c.method), ['cancel']);
  });

  testWidgets('FastInk.cancel swallows platform errors', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(FastInk.channel, (_) async {
      throw PlatformException(code: 'ERR');
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(FastInk.channel, null));
    await expectLater(FastInk.cancel(), completes);
  });

  onAndroid('on Android, cancel is sent when stroke is cancelled', (tester) async {
    fakeNative(tester);
    await tester.runAsync(FastInk.check);
    final (repo, id) = await note(tester);
    await openInDraw(tester, repo, id, StylusSettings.inMemory(fastInk: true, predict: false));
    calls.clear();

    final p = pointer++;
    final from = pageOrigin(tester);
    await tester.sendEventToBinding(PointerDownEvent(pointer: p, position: from, kind: PointerDeviceKind.stylus, buttons: kPrimaryButton, pressure: 0.5, pressureMin: 0, pressureMax: 1));
    await tester.pump();
    await tester.sendEventToBinding(PointerMoveEvent(pointer: p, position: from + const Offset(16, 4), kind: PointerDeviceKind.stylus, buttons: kPrimaryButton, pressure: 0.6, pressureMin: 0, pressureMax: 1));
    await tester.pump();
    expect(calls.map((c) => c.method), ['begin']);

    await tester.sendEventToBinding(PointerCancelEvent(pointer: p, position: from + const Offset(16, 4), kind: PointerDeviceKind.stylus));
    await tester.pump();
    expect(calls.map((c) => c.method), ['begin', 'cancel']);
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
  });

  onAndroid('skips FastInk when the drawing layer opacity is below 1.0', (tester) async {
    fakeNative(tester);
    await tester.runAsync(FastInk.check);
    final (repo, id) = await note(tester);
    await tester.runAsync(() async {
      final data = (await repo.loadNote(id))!;
      data.layers = LayerStack([const NoteLayer(baseLayerId, 'Layer 1', opacity: 0.5)]);
      await repo.saveNote(data);
    });
    await openInDraw(tester, repo, id, StylusSettings.inMemory(fastInk: true, predict: false));
    calls.clear();

    await write(tester, pageOrigin(tester), midway: () async {
      expect(liveStrokes(tester).whereType<DrawingStroke>(), isNotEmpty);
      expect(calls, isEmpty);
    });
    await saved(tester, repo, id);
  });

  onAndroid('skips FastInk when a higher visible layer has content above the active ink layer', (tester) async {
    fakeNative(tester);
    await tester.runAsync(FastInk.check);
    final (repo, id) = await note(tester);
    await tester.runAsync(() async {
      final data = (await repo.loadNote(id))!;
      data.layers = LayerStack([const NoteLayer(baseLayerId, 'Layer 1'), const NoteLayer('top', 'Top')]);
      data.strokes[0] = [
        DrawingStroke(color: Colors.red, width: 2, points: const [Offset(10, 10), Offset(40, 40)], layer: 'top'),
      ];
      await repo.saveNote(data);
    });
    await openInDraw(tester, repo, id, StylusSettings.inMemory(fastInk: true, predict: false));
    calls.clear();

    await write(tester, pageOrigin(tester), midway: () async {
      expect(liveStrokes(tester).whereType<DrawingStroke>(), isNotEmpty);
      expect(calls, isEmpty);
    });
    await saved(tester, repo, id);
  });

  testWidgets('on iOS, FastInk is enabled and cancel is sent when stroke is cancelled', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      fakeNative(tester);
      await tester.runAsync(FastInk.check);
      final (repo, id) = await note(tester);
      final stylus = StylusSettings.inMemory(fastInk: true, predict: false);
      await openInDraw(tester, repo, id, stylus);
      calls.clear();

      final p = pointer++;
      final from = pageOrigin(tester);
      await tester.sendEventToBinding(PointerDownEvent(pointer: p, position: from, kind: PointerDeviceKind.stylus, buttons: kPrimaryButton, pressure: 0.5, pressureMin: 0, pressureMax: 1));
      await tester.pump();
      await tester.sendEventToBinding(PointerMoveEvent(pointer: p, position: from + const Offset(16, 4), kind: PointerDeviceKind.stylus, buttons: kPrimaryButton, pressure: 0.6, pressureMin: 0, pressureMax: 1));
      await tester.pump();
      expect(calls.map((c) => c.method), ['begin']);

      // Cancel event clears active fast-ink line immediately.
      await tester.sendEventToBinding(PointerCancelEvent(pointer: p, position: from + const Offset(16, 4), kind: PointerDeviceKind.stylus));
      await tester.pump();
      expect(calls.map((c) => c.method), ['begin', 'cancel']);
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('ZoomBoxController.sending defaults to false', () {
    final controller = ZoomBoxController();
    addTearDown(controller.dispose);
    expect(controller.feeding, isFalse);
    expect(controller.sending, isFalse);
  });
}
