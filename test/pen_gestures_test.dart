import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/style/stylus_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// The matrix of who may draw: pen, finger, palm, two fingers, the eraser end and the side button of the pen, each driven as raw pointer events.
void main() {
  setUpAll(AppDatabase.initFfi);

  late NoteRepository repo;
  late String id;
  late Offset origin;
  int pointer = 1;

  Future<void> open(WidgetTester tester, StylusSettings stylus) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
      id = await repo.createNote();
    });
    await tester.pumpWidget(MaterialApp(home: FixedPageNoteEditor(key: ValueKey(id), noteId: id, repository: repo, stylus: stylus)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Draw'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Draw'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));
    origin = tester.getTopLeft(find.byKey(const ValueKey('page-0')));
  }

  Future<void> down(WidgetTester tester, int p, Offset at, PointerDeviceKind kind, {int buttons = kPrimaryButton, double radius = 0}) async {
    await tester.sendEventToBinding(PointerDownEvent(pointer: p, position: origin + at, kind: kind, buttons: buttons, pressure: kind == PointerDeviceKind.stylus ? 0.5 : 0, pressureMin: 0, pressureMax: 1, radiusMajor: radius, radiusMinor: radius));
    await tester.pump();
  }

  Future<void> move(WidgetTester tester, int p, Offset at, PointerDeviceKind kind, {int buttons = kPrimaryButton, double radius = 0}) async {
    await tester.sendEventToBinding(PointerMoveEvent(pointer: p, position: origin + at, kind: kind, buttons: buttons, pressure: kind == PointerDeviceKind.stylus ? 0.5 : 0, pressureMin: 0, pressureMax: 1, radiusMajor: radius, radiusMinor: radius));
    await tester.pump();
  }

  Future<void> up(WidgetTester tester, int p, Offset at, PointerDeviceKind kind) async {
    await tester.sendEventToBinding(PointerUpEvent(pointer: p, position: origin + at, kind: kind));
    await tester.pump();
  }

  /// A line of [steps] segments from [from], going right.
  Future<void> line(WidgetTester tester, Offset from, PointerDeviceKind kind, {int buttons = kPrimaryButton, double radius = 0, int steps = 8}) async {
    final p = pointer++;
    await down(tester, p, from, kind, buttons: buttons, radius: radius);
    for (var i = 1; i <= steps; i++) {
      await move(tester, p, from + Offset(i * 15.0, 0), kind, buttons: buttons, radius: radius);
    }
    await up(tester, p, from + Offset(steps * 15.0, 0), kind);
  }

  /// How many lines the page has now, as the editor holds them (what is saved follows a moment later, see the save test).
  Future<int> saved(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 50));
    final state = tester.state<State>(find.byType(FixedPageNoteEditor)) as dynamic;
    return (state.debugStrokesPerPage[0] as List?)?.length ?? 0;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 900)));
  }

  testWidgets('a pen line is written whole while a palm rests on the page, and the palm adds nothing', (tester) async {
    for (final mode in [FingerMode.auto, FingerMode.draw, FingerMode.scroll]) {
      await open(tester, StylusSettings.inMemory(fingers: mode));
      final palm = pointer++, pen = pointer++;
      await down(tester, palm, const Offset(400, 500), PointerDeviceKind.touch, radius: 60);
      await down(tester, pen, const Offset(200, 200), PointerDeviceKind.stylus);
      for (var i = 1; i <= 8; i++) {
        await move(tester, pen, Offset(200 + i * 15.0, 200), PointerDeviceKind.stylus);
        await move(tester, palm, Offset(400 + i * 9.0, 500 + i * 9.0), PointerDeviceKind.touch, radius: 60); // the palm drifts as the hand moves
      }
      await up(tester, pen, const Offset(320, 200), PointerDeviceKind.stylus);
      await up(tester, palm, const Offset(480, 580), PointerDeviceKind.touch);
      expect(await saved(tester), 1, reason: 'finger mode $mode: one line, the pen\'s');
      await close(tester);
    }
  });

  testWidgets('a second palm touch while the pen writes starts no zoom, no scroll and no undo', (tester) async {
    await open(tester, StylusSettings.inMemory(fingers: FingerMode.draw));
    await line(tester, const Offset(200, 100), PointerDeviceKind.stylus);
    final pen = pointer++, a = pointer++, b = pointer++;
    await down(tester, pen, const Offset(200, 200), PointerDeviceKind.stylus);
    await move(tester, pen, const Offset(230, 200), PointerDeviceKind.stylus);
    await down(tester, a, const Offset(400, 500), PointerDeviceKind.touch, radius: 60);
    await down(tester, b, const Offset(480, 500), PointerDeviceKind.touch, radius: 60);
    await up(tester, a, const Offset(400, 500), PointerDeviceKind.touch);
    await up(tester, b, const Offset(480, 500), PointerDeviceKind.touch); // (a two-finger tap, but the pen is writing)
    await move(tester, pen, const Offset(260, 200), PointerDeviceKind.stylus);
    await up(tester, pen, const Offset(260, 200), PointerDeviceKind.stylus);
    expect(await saved(tester), 2, reason: 'the two-finger tap did not undo a line');
    await close(tester);
  });

  testWidgets('a big contact (a palm) never writes, in any finger mode, but a finger does where fingers write', (tester) async {
    await open(tester, StylusSettings.inMemory(fingers: FingerMode.draw));
    await line(tester, const Offset(200, 100), PointerDeviceKind.touch, radius: 70);
    expect(await saved(tester), 0, reason: 'a palm is not a finger');
    await line(tester, const Offset(200, 160), PointerDeviceKind.touch, radius: 12);
    expect(await saved(tester), 1, reason: 'a fingertip writes in "fingers write"');
    await close(tester);
  });

  testWidgets('before any pen was seen a palm does not write; the pen then does, and fingers scroll', (tester) async {
    await open(tester, StylusSettings.inMemory());
    await line(tester, const Offset(200, 100), PointerDeviceKind.touch, radius: 70);
    expect(await saved(tester), 0);
    await line(tester, const Offset(200, 160), PointerDeviceKind.touch, radius: 12);
    expect(await saved(tester), 1, reason: 'automatic: a finger writes until a pen is seen');
    await line(tester, const Offset(200, 220), PointerDeviceKind.stylus);
    expect(await saved(tester), 2);
    await line(tester, const Offset(200, 280), PointerDeviceKind.touch, radius: 12);
    expect(await saved(tester), 2, reason: 'after the pen a finger only scrolls');
    await close(tester);
  });

  testWidgets('pen only: a finger does not draw; two fingers tapped together undo the last line; one finger tapped does not', (tester) async {
    await open(tester, StylusSettings.inMemory(fingers: FingerMode.scroll));
    await line(tester, const Offset(200, 100), PointerDeviceKind.stylus);
    await line(tester, const Offset(200, 130), PointerDeviceKind.stylus);
    await line(tester, const Offset(200, 160), PointerDeviceKind.touch, radius: 12);
    expect(await saved(tester), 2, reason: 'the finger drew nothing');
    // one finger tapped
    final one = pointer++;
    await down(tester, one, const Offset(500, 400), PointerDeviceKind.touch, radius: 12);
    await up(tester, one, const Offset(500, 400), PointerDeviceKind.touch);
    expect(await saved(tester), 2);
    // two fingers tapped
    final a = pointer++, b = pointer++;
    await down(tester, a, const Offset(500, 400), PointerDeviceKind.touch, radius: 12);
    await down(tester, b, const Offset(560, 400), PointerDeviceKind.touch, radius: 12);
    await up(tester, a, const Offset(500, 400), PointerDeviceKind.touch);
    await up(tester, b, const Offset(560, 400), PointerDeviceKind.touch);
    expect(await saved(tester), 1, reason: 'a two-finger tap is undo');
    await close(tester);
  });

  testWidgets('two fingers that move apart (a pinch) are not an undo', (tester) async {
    await open(tester, StylusSettings.inMemory(fingers: FingerMode.scroll));
    await line(tester, const Offset(200, 100), PointerDeviceKind.stylus);
    final a = pointer++, b = pointer++;
    await down(tester, a, const Offset(500, 400), PointerDeviceKind.touch, radius: 12);
    await down(tester, b, const Offset(560, 400), PointerDeviceKind.touch, radius: 12);
    for (var i = 1; i <= 6; i++) {
      await move(tester, a, Offset(500 - i * 20.0, 400), PointerDeviceKind.touch, radius: 12);
      await move(tester, b, Offset(560 + i * 20.0, 400), PointerDeviceKind.touch, radius: 12);
    }
    await up(tester, a, const Offset(380, 400), PointerDeviceKind.touch);
    await up(tester, b, const Offset(680, 400), PointerDeviceKind.touch);
    expect(await saved(tester), 1);
    await close(tester);
  });

  testWidgets('the eraser end of the pen erases and writes nothing, in every finger mode', (tester) async {
    for (final mode in [FingerMode.auto, FingerMode.scroll]) {
      await open(tester, StylusSettings.inMemory(fingers: mode));
      await line(tester, const Offset(200, 100), PointerDeviceKind.stylus);
      await line(tester, const Offset(200, 140), PointerDeviceKind.stylus);
      expect(await saved(tester), 2);
      final p = pointer++;
      await down(tester, p, const Offset(240, 80), PointerDeviceKind.invertedStylus);
      for (var i = 1; i <= 10; i++) {
        await move(tester, p, Offset(240, 80 + i * 8.0), PointerDeviceKind.invertedStylus);
      }
      await up(tester, p, const Offset(240, 160), PointerDeviceKind.invertedStylus);
      expect(await saved(tester), 0, reason: 'the sweep took both lines and drew none ($mode)');
      await close(tester);
    }
  });

  testWidgets('the side button of the pen: set to erase it erases, set to lasso it writes nothing, and a plain pen still writes', (tester) async {
    await open(tester, StylusSettings.inMemory());
    await line(tester, const Offset(200, 100), PointerDeviceKind.stylus);
    expect(await saved(tester), 1);
    final p = pointer++;
    await down(tester, p, const Offset(240, 80), PointerDeviceKind.stylus, buttons: kPrimaryButton | kSecondaryStylusButton);
    for (var i = 1; i <= 6; i++) {
      await move(tester, p, Offset(240, 80 + i * 8.0), PointerDeviceKind.stylus, buttons: kPrimaryButton | kSecondaryStylusButton);
    }
    await up(tester, p, const Offset(240, 128), PointerDeviceKind.stylus);
    expect(await saved(tester), 0, reason: 'the side button erased the line and drew none');
    await close(tester);

    await open(tester, StylusSettings.inMemory(barrel: BarrelAction.lasso));
    await line(tester, const Offset(200, 100), PointerDeviceKind.stylus, buttons: kPrimaryButton | kSecondaryStylusButton);
    expect(await saved(tester), 0, reason: 'the side button set to select draws nothing');
    await line(tester, const Offset(200, 200), PointerDeviceKind.stylus);
    expect(await saved(tester), 1);
    await close(tester);
  });

  testWidgets('what the two-finger undo takes back is also taken back in the saved note', (tester) async {
    await open(tester, StylusSettings.inMemory(fingers: FingerMode.scroll));
    await line(tester, const Offset(200, 100), PointerDeviceKind.stylus);
    await line(tester, const Offset(200, 130), PointerDeviceKind.stylus);
    final a = pointer++, b = pointer++;
    await down(tester, a, const Offset(500, 400), PointerDeviceKind.touch, radius: 12);
    await down(tester, b, const Offset(560, 400), PointerDeviceKind.touch, radius: 12);
    await up(tester, a, const Offset(500, 400), PointerDeviceKind.touch);
    await up(tester, b, const Offset(560, 400), PointerDeviceKind.touch);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1500)));
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1500)));
    expect((await tester.runAsync(() => repo.loadNote(id)))!.strokes[0], hasLength(1));
    await close(tester);
  });
}
