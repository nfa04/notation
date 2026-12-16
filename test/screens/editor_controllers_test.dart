import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/pdf/pdf_content_editor.dart';
import 'package:notes/screens/document_layout_controller.dart';
import 'package:notes/screens/editor_save_controller.dart';
import 'package:notes/screens/pdf_edit_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DocumentLayoutController', () {
    test('stopAt maps stops across regular pages and document sheets', () {
      final ctrl = DocumentLayoutController();
      addTearDown(ctrl.dispose);

      // No document or single-sheet document: 1:1 stop-to-page mapping.
      expect(ctrl.stopAt(0, documentAt: null, sheets: 3), (0, null));
      expect(ctrl.stopAt(2, documentAt: null, sheets: 3), (2, null));
      expect(ctrl.stopAt(1, documentAt: 1, sheets: 1), (1, null));
      expect(ctrl.stopAt(3, documentAt: 1, sheets: 1), (3, null));

      // Multi-sheet document on page 2 with 3 sheets (stops 2, 3, 4).
      expect(ctrl.stopAt(0, documentAt: 2, sheets: 3), (0, null));
      expect(ctrl.stopAt(1, documentAt: 2, sheets: 3), (1, null));
      expect(ctrl.stopAt(2, documentAt: 2, sheets: 3), (2, 0));
      expect(ctrl.stopAt(3, documentAt: 2, sheets: 3), (2, 1));
      expect(ctrl.stopAt(4, documentAt: 2, sheets: 3), (2, 2));
      expect(ctrl.stopAt(5, documentAt: 2, sheets: 3), (3, null));
    });

    test('stopOf maps pages and document sheets to scrollbar stops', () {
      final ctrl = DocumentLayoutController();
      addTearDown(ctrl.dispose);

      expect(ctrl.stopOf(2, 1, documentAt: null, sheets: 3), 2);
      expect(ctrl.stopOf(0, 0, documentAt: 2, sheets: 3), 0);
      expect(ctrl.stopOf(1, 2, documentAt: 2, sheets: 3), 1);
      expect(ctrl.stopOf(2, 0, documentAt: 2, sheets: 3), 2);
      expect(ctrl.stopOf(2, 2, documentAt: 2, sheets: 3), 4);
      // Clamps out-of-range sheet index and handles single-sheet documents.
      expect(ctrl.stopOf(2, 9, documentAt: 2, sheets: 3), 4);
      expect(ctrl.stopOf(2, -1, documentAt: 2, sheets: 3), 2);
      expect(ctrl.stopOf(2, 3, documentAt: 2, sheets: 1), 2);
      // Pages after the document shift by (sheets - 1).
      expect(ctrl.stopOf(3, 0, documentAt: 2, sheets: 3), 5);
    });

    test('documentY maps text offsets across laid-out sheets', () {
      final ctrl = DocumentLayoutController(marginTop: 40);
      addTearDown(ctrl.dispose);

      // Single-sheet document returns y directly.
      expect(ctrl.documentY(120, basePageHeight: 1000, sheetGap: 24), 120);

      // Multi-sheet document with breaks at 800 and 1600.
      ctrl.breaks = const [800, 1600];
      expect(ctrl.documentY(150, basePageHeight: 1000, sheetGap: 24), 40 + 150);
      expect(ctrl.documentY(800, basePageHeight: 1000, sheetGap: 24), 1024 + 40 + 0);
      expect(ctrl.documentY(920, basePageHeight: 1000, sheetGap: 24), 1024 + 40 + 120);
      expect(ctrl.documentY(1700, basePageHeight: 1000, sheetGap: 24), 2 * 1024 + 40 + 100);
    });

    test('updateMeasurement respects tolerances and updates only when changed', () {
      final ctrl = DocumentLayoutController();
      addTearDown(ctrl.dispose);

      expect(
        ctrl.updateMeasurement(height: 500, breaks: [400], pieceTops: [0, 200]),
        isTrue,
      );
      expect(ctrl.contentHeight, 500);
      expect(ctrl.breaks, [400]);
      expect(ctrl.pieceTops, [0, 200]);

      // Within tolerance (height diff <= 1.0, break/pieceTop diff <= 0.5).
      final sameBreaks = [400.4];
      final sameTops = [0.5, 199.6];
      expect(
        ctrl.updateMeasurement(height: 500.9, breaks: sameBreaks, pieceTops: sameTops),
        isFalse,
      );
      expect(ctrl.contentHeight, 500);
      expect(ctrl.breaks, [400]);

      // Height diff > 1.0 triggers update.
      expect(
        ctrl.updateMeasurement(height: 501.5, breaks: [400], pieceTops: [0, 200]),
        isTrue,
      );
      expect(ctrl.contentHeight, 501.5);

      // Break value diff > 0.5 triggers update.
      expect(
        ctrl.updateMeasurement(height: 501.5, breaks: [400.6], pieceTops: [0, 200]),
        isTrue,
      );
      expect(ctrl.breaks, [400.6]);

      // PieceTops length change triggers update.
      expect(
        ctrl.updateMeasurement(height: 501.5, breaks: [400.6], pieceTops: [0, 200, 350]),
        isTrue,
      );
      expect(ctrl.pieceTops, [0, 200, 350]);
    });

    test('resetEmpty clears pagination state', () {
      final ctrl = DocumentLayoutController();
      addTearDown(ctrl.dispose);

      ctrl.contentHeight = 900;
      ctrl.breaks = [450];
      ctrl.pieceTops = [0, 300];
      ctrl.writtenSheets = 4;

      ctrl.resetEmpty();

      expect(ctrl.breaks, isEmpty);
      expect(ctrl.pieceTops, isEmpty);
      expect(ctrl.contentHeight, 0);
      expect(ctrl.writtenSheets, 1);
    });

    test('dispose disposes owned ValueNotifiers', () {
      final ctrl = DocumentLayoutController();
      ctrl.dispose();

      expect(() => ctrl.sheetsNear.addListener(() {}), throwsFlutterError);
      expect(() => ctrl.documentThere.addListener(() {}), throwsFlutterError);
      expect(() => ctrl.documentHeld.addListener(() {}), throwsFlutterError);
    });
  });

  group('EditorSaveController', () {
    testWidgets('scheduleDebounce coalesces rapid calls to the latest callback', (tester) async {
      final ctrl = EditorSaveController();
      final fired = <String>[];

      ctrl.scheduleDebounce(const Duration(milliseconds: 800), () => fired.add('first'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(fired, isEmpty);

      ctrl.scheduleDebounce(const Duration(milliseconds: 800), () => fired.add('second'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(fired, isEmpty);

      await tester.pump(const Duration(milliseconds: 300));
      expect(fired, ['second']);
      ctrl.dispose();
    });

    test('enqueue serializes work in order and continues after a prior failure', () async {
      final ctrl = EditorSaveController();
      addTearDown(ctrl.dispose);

      final events = <String>[];
      final gate1 = Completer<void>();
      final gate2 = Completer<void>();

      final f1 = ctrl.enqueue(() async {
        events.add('start-1');
        await gate1.future;
        events.add('end-1');
      });
      final f2 = ctrl.enqueue(() async {
        events.add('start-2');
        await gate2.future;
        events.add('fail-2');
        throw StateError('disk full');
      });
      final f3 = ctrl.enqueue(() async {
        events.add('run-3');
      });

      await Future<void>.delayed(Duration.zero);
      expect(events, ['start-1']);

      gate1.complete();
      await f1;
      await Future<void>.delayed(Duration.zero);
      expect(events, ['start-1', 'end-1', 'start-2']);

      gate2.complete();
      await expectLater(f2, throwsStateError);
      await f3;
      expect(events, ['start-1', 'end-1', 'start-2', 'fail-2', 'run-3']);
    });

    test('recordSuccess and recordFailure update failures and lastSavedSignature', () {
      final ctrl = EditorSaveController();
      addTearDown(ctrl.dispose);

      ctrl.failures = 3;
      ctrl.recordSuccess(12345);
      expect(ctrl.failures, 0);
      expect(ctrl.lastSavedSignature, 12345);

      ctrl.recordFailure();
      expect(ctrl.lastSavedSignature, isNull);
    });

    testWidgets('scheduleRetry uses 3s, 10s, 30s backoff schedule', (tester) async {
      final ctrl = EditorSaveController();
      final fires = <int>[];

      ctrl.scheduleRetry(() => fires.add(1));
      expect(ctrl.failures, 1);
      await tester.pump(const Duration(milliseconds: 2999));
      expect(fires, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(fires, [1]);

      ctrl.scheduleRetry(() => fires.add(2));
      expect(ctrl.failures, 2);
      await tester.pump(const Duration(seconds: 9));
      expect(fires, [1]);
      await tester.pump(const Duration(seconds: 1));
      expect(fires, [1, 2]);

      ctrl.scheduleRetry(() => fires.add(3));
      expect(ctrl.failures, 3);
      await tester.pump(const Duration(seconds: 29));
      expect(fires, [1, 2]);
      await tester.pump(const Duration(seconds: 1));
      expect(fires, [1, 2, 3]);

      // Subsequent retries cap at 30s.
      ctrl.scheduleRetry(() => fires.add(4));
      expect(ctrl.failures, 4);
      await tester.pump(const Duration(seconds: 29));
      expect(fires, [1, 2, 3]);
      await tester.pump(const Duration(seconds: 1));
      expect(fires, [1, 2, 3, 4]);

      ctrl.dispose();
    });

    testWidgets('cancelTimers and dispose prevent pending timers from firing', (tester) async {
      final ctrl = EditorSaveController();
      var fired = 0;

      ctrl.scheduleDebounce(const Duration(milliseconds: 500), () => fired++);
      expect(ctrl.timer, isNotNull);
      ctrl.cancelTimers();
      expect(ctrl.timer, isNull);
      await tester.pump(const Duration(seconds: 1));
      expect(fired, 0);

      ctrl.scheduleRetry(() => fired++);
      expect(ctrl.timer, isNotNull);
      ctrl.dispose();
      expect(ctrl.timer, isNull);
      await tester.pump(const Duration(seconds: 5));
      expect(fired, 0);
    });
  });

  group('PdfEditController', () {
    test('clearPageState clears objects, loading, selection, box, and turn', () {
      final ctrl = PdfEditController();
      addTearDown(ctrl.dispose);

      final obj = PdfEditObject(
        index: 0,
        kind: PdfObjectKind.text,
        rect: const Rect.fromLTWH(10, 20, 100, 16),
        text: 'Hello',
      );
      ctrl.objects[0] = [obj];
      ctrl.loading.add(0);
      ctrl.selected = (0, obj);
      ctrl.box.value = const Rect.fromLTWH(10, 20, 100, 16);
      ctrl.turn.value = 15.0;

      ctrl.clearPageState();

      expect(ctrl.objects, isEmpty);
      expect(ctrl.loading, isEmpty);
      expect(ctrl.selected, isNull);
      expect(ctrl.box.value, isNull);
      expect(ctrl.turn.value, isNull);
    });

    test('dispose disposes box, turn, and active inline TextEditingController and FocusNode', () {
      final ctrl = PdfEditController();
      final textCtrl = TextEditingController(text: 'inline');
      final focus = FocusNode();
      final obj = PdfEditObject(
        index: 1,
        kind: PdfObjectKind.text,
        rect: const Rect.fromLTWH(0, 0, 50, 12),
        text: 'inline',
      );
      ctrl.inline = (0, obj, textCtrl, focus);
      ctrl.inlineFit = (family: 'sans', factor: 1.0, style: const TextStyle());

      ctrl.dispose();

      expect(ctrl.inline, isNull);
      expect(ctrl.inlineFit, isNull);
      expect(() => ctrl.box.addListener(() {}), throwsFlutterError);
      expect(() => ctrl.turn.addListener(() {}), throwsFlutterError);
      expect(() => textCtrl.addListener(() {}), throwsFlutterError);
      expect(() => focus.addListener(() {}), throwsFlutterError);
    });
  });
}
