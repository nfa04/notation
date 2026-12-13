import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/ink/fast_ink.dart';
import 'package:notes/models/canvas_models.dart';
import 'package:notes/painters/canvas_painters.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/screens/stylus_settings_card.dart';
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

  testWidgets('the settings card has the switch on Android only, off at first', (tester) async {
    final settings = StylusSettings.inMemory();
    Future<void> show() => tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: StylusSettingsCard(settings: settings)))));
    await show();
    expect(find.byKey(const ValueKey('stylus-fast-ink')), findsOneWidget); // (the test platform is Android)
    expect(tester.widget<SwitchListTile>(find.byKey(const ValueKey('stylus-fast-ink'))).value, isFalse);
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await show();
    await tester.pump();
    expect(find.byKey(const ValueKey('stylus-fast-ink')), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });
}
