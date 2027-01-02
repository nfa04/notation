import 'dart:ui' show PictureRecorder;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/painters/canvas_painters.dart';
import 'package:notes/screens/fixed_page_note_editor.dart';
import 'package:notes/style/stylus_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  Future<(NoteRepository, String, Offset)> open(WidgetTester tester, StylusSettings stylus) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late NoteRepository repo;
    late String id;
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
    return (repo, id, tester.getTopLeft(find.byKey(const ValueKey('page-0'))) + const Offset(150, 200));
  }

  /// A fast straight move of the stylus, 8 ms between events (500 px a second); the points sent, in order.
  Future<List<Offset>> move(WidgetTester tester, Offset origin, int steps, void Function(int i) after, {int pointer = 7}) async {
    final sent = <Offset>[origin];
    await tester.sendEventToBinding(PointerDownEvent(pointer: pointer, position: origin, kind: PointerDeviceKind.stylus, buttons: kPrimaryButton, timeStamp: Duration.zero));
    await tester.pump();
    for (var i = 1; i <= steps; i++) {
      final at = origin + Offset(i * 4.0, 0);
      sent.add(at);
      await tester.sendEventToBinding(PointerMoveEvent(pointer: pointer, position: at, kind: PointerDeviceKind.stylus, buttons: kPrimaryButton, timeStamp: Duration(milliseconds: i * 8)));
      await tester.pump();
      after(i);
    }
    return sent;
  }

  testWidgets('a fast stroke is shown a little ahead of the pen, and what is saved holds only the points the pen sent', (tester) async {
    final (repo, id, origin) = await open(tester, StylusSettings.inMemory());
    final active = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is ActiveInkPainter);
    ActiveInkPainter painter() => tester.widget<CustomPaint>(active.first).painter! as ActiveInkPainter;
    // (the first line on a page brings an empty page after it: the line looked at is the second)
    final first = await move(tester, origin + const Offset(0, 300), 10, (_) {});
    await tester.sendEventToBinding(PointerUpEvent(pointer: 7, position: first.last, kind: PointerDeviceKind.stylus, timeStamp: const Duration(milliseconds: 100)));
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));

    var tailSeen = false;
    List<Offset>? lastTail;
    final sent = await move(tester, origin, 20, (i) {
      final p = painter();
      final stroke = p.stroke()!;
      final tail = p.tail?.call();
      if (i >= 4) {
        expect(tail, isNotNull, reason: 'move $i');
        expect(tail!.points.first.dx, greaterThan(stroke.points.last.dx));
        expect((tail.points.last - stroke.points.last).distance, lessThanOrEqualTo(20));
        tailSeen = true;
        lastTail = tail.points;
      }
      // the line itself holds what the pen sent, nothing else
      expect(stroke.points.length, i + 1);
      expect(stroke.points.last - stroke.points.first, Offset(i * 4.0, 0));
    });
    expect(tailSeen, isTrue);
    expect(lastTail, isNotEmpty);
    final strokeBefore = painter().stroke()!;
    final countBefore = strokeBefore.points.length;
    // painting adds nothing to the line
    final rec = PictureRecorder();
    painter().paint(Canvas(rec), const Size(2000, 2000));
    rec.endRecording();
    expect(strokeBefore.points.length, countBefore);

    await tester.sendEventToBinding(PointerUpEvent(pointer: 7, position: sent.last, kind: PointerDeviceKind.stylus, timeStamp: const Duration(milliseconds: 21 * 8)));
    await tester.pump();
    expect(painter().stroke(), isNull);
    expect(painter().tail?.call(), isNull);

    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1500)));
    final saved = (await tester.runAsync(() => repo.loadNote(id)))!.strokes[0]!.last;
    final farthest = saved.points.map((p) => p.dx).reduce((a, b) => a > b ? a : b);
    expect(farthest - saved.points.first.dx, closeTo(sent.last.dx - sent.first.dx, 0.01), reason: 'nothing predicted is saved');
    for (final p in saved.points) {
      // (a saved line is simplified, so its points need not be the ones sent: they lie on the way the pen went, none beyond where it lifted)
      expect(p.dy, closeTo(saved.points.first.dy, 0.01));
      expect(p.dx - saved.points.first.dx, inInclusiveRange(0, sent.last.dx - sent.first.dx + 0.01));
    }
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 900)));
  });

  testWidgets('with prediction off there is no tail', (tester) async {
    final (_, _, origin) = await open(tester, StylusSettings.inMemory(predict: false));
    final active = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is ActiveInkPainter);
    var tails = 0;
    await move(tester, origin, 12, (_) {
      if ((tester.widget<CustomPaint>(active.first).painter! as ActiveInkPainter).tail?.call() != null) tails++;
    });
    expect(tails, 0);
    await tester.sendEventToBinding(PointerUpEvent(pointer: 7, position: origin + const Offset(48, 0), kind: PointerDeviceKind.stylus, timeStamp: const Duration(milliseconds: 200)));
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 900)));
  });

  test('the painter draws the line with the tail on a copy', () {
    final stroke = DrawingStroke(color: Colors.black, width: 2, points: const [Offset(0, 0), Offset(5, 0)], pressures: [100, 120]);
    final copy = ActiveInkPainter.withTail(stroke, const [Offset(8, 0), Offset(10, 0)], null);
    expect(copy.points.length, 4);
    expect(copy.pressures, [100, 120, 120, 120]);
    expect(stroke.points.length, 2);
    expect(stroke.pressures, [100, 120]);
    expect(copy.id, stroke.id);
  });
}
