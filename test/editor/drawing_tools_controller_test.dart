import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/editor/drawing_tools_controller.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/connector.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notes/models/shapes.dart';

DrawingStroke _stroke(List<Offset> points, {String layer = baseLayerId}) => DrawingStroke(
      color: const Color(0xFF000000),
      width: 2,
      points: points,
      layer: layer,
    );

void main() {
  group('DrawingToolsController mutual exclusion', () {
    test('toggling eyedropper, bucket, gap, and tape turns the others off', () {
      final controller = DrawingToolsController();
      addTearDown(controller.dispose);

      expect(controller.toggleEyedropper(), isTrue);
      expect(controller.picking, isTrue);
      expect(controller.bucket, isFalse);
      expect(controller.gapTool, isFalse);
      expect(controller.tapeTool, isFalse);

      expect(controller.toggleBucket(), isTrue);
      expect(controller.picking, isFalse);
      expect(controller.bucket, isTrue);
      expect(controller.gapTool, isFalse);
      expect(controller.tapeTool, isFalse);

      expect(controller.toggleGapTool(), isTrue);
      expect(controller.picking, isFalse);
      expect(controller.bucket, isFalse);
      expect(controller.gapTool, isTrue);
      expect(controller.tapeTool, isFalse);

      expect(controller.toggleTapeTool(), isTrue);
      expect(controller.picking, isFalse);
      expect(controller.bucket, isFalse);
      expect(controller.gapTool, isFalse);
      expect(controller.tapeTool, isTrue);
      expect(controller.shape, ShapeTool.rectangle);

      expect(controller.toggleTapeTool(), isFalse);
      expect(controller.tapeTool, isFalse);
      expect(controller.shape, ShapeTool.freehand);

      // Turning eyedropper back on from off and off again.
      expect(controller.toggleEyedropper(), isTrue);
      expect(controller.toggleEyedropper(), isFalse);
      expect(controller.picking, isFalse);
    });

    test('notifies listeners on toggle and state reset helpers', () {
      final controller = DrawingToolsController();
      addTearDown(controller.dispose);

      var notifications = 0;
      controller.addListener(() => notifications++);

      controller.toggleEyedropper();
      expect(notifications, 1);
      controller.toggleBucket();
      expect(notifications, 2);
      controller.toggleGapTool();
      expect(notifications, 3);
      controller.toggleTapeTool();
      expect(notifications, 4);
      controller.toggleTapeTool();
      expect(notifications, 5);
    });
  });

  group('DrawingToolsController transient reset helpers', () {
    test('resetPick clears pointer and loupe state', () {
      final controller = DrawingToolsController();
      addTearDown(controller.dispose);

      controller.pickPointer = 7;
      controller.pickLoupe.value = (at: const Offset(12, 34), color: const Color(0xFF112233));

      controller.resetPick();

      expect(controller.pickPointer, -1);
      expect(controller.pickShot, isNull);
      expect(controller.pickShooting, isNull);
      expect(controller.pickLoupe.value, isNull);
    });

    test('clearGapDrag clears active drag and guide notifier', () {
      final controller = DrawingToolsController();
      addTearDown(controller.dispose);

      controller.gapDrag = GapDrag(
        0,
        50,
        50,
        const <({DrawingStroke stroke, List<Offset> points, StrokeLink? link})>[],
        const <({TextBoxWidgetModel box, Offset at})>[],
        const <({ImageItem image, Offset at})>[],
        0,
        100,
      );
      controller.gapGuide.value = (page: 0, y: 50, delta: 20, x: 100);

      controller.clearGapDrag();

      expect(controller.gapDrag, isNull);
      expect(controller.gapGuide.value, isNull);
    });

    test('dispose disposes child ValueNotifiers cleanly', () {
      final controller = DrawingToolsController();
      final loupe = controller.pickLoupe;
      final guide = controller.gapGuide;

      controller.dispose();

      expect(() => loupe.addListener(() {}), throwsFlutterError);
      expect(() => guide.addListener(() {}), throwsFlutterError);
    });
  });

  group('onionGhostsForPage', () {
    test('returns previous pages oldest-first then next page, skipping empty pages', () {
      final p0 = [_stroke(const [Offset(0, 0), Offset(10, 10)])];
      final p2 = [_stroke(const [Offset(20, 20), Offset(30, 30)])];
      final p4 = [_stroke(const [Offset(40, 40), Offset(50, 50)])];
      final pages = <int, List<DrawingStroke>>{
        0: p0,
        1: const [],
        2: p2,
        4: p4,
      };

      final ghosts = onionGhostsForPage(3, pages, back: 5, next: true);
      expect(ghosts, hasLength(3));
      expect(ghosts[0].strokes, p0);
      expect(ghosts[0].tint, onionBackColor);
      expect(ghosts[0].opacity, onionBackOpacities[2]);
      expect(ghosts[1].strokes, p2);
      expect(ghosts[1].tint, onionBackColor);
      expect(ghosts[1].opacity, onionBackOpacities[0]);
      expect(ghosts[2].strokes, p4);
      expect(ghosts[2].tint, onionNextColor);
      expect(ghosts[2].opacity, onionNextOpacity);
    });

    test('omits negative page indices and next page when disabled', () {
      final p1 = [_stroke(const [Offset(0, 0), Offset(5, 5)])];
      final ghosts = onionGhostsForPage(0, {1: p1}, back: 2, next: false);
      expect(ghosts, isEmpty);
    });
  });

  group('study tape helpers', () {
    test('isValidTapeArea enforces minimum width and height', () {
      expect(isValidTapeArea(const Rect.fromLTWH(0, 0, 12, 8)), isTrue);
      expect(isValidTapeArea(const Rect.fromLTWH(0, 0, 11.9, 8)), isFalse);
      expect(isValidTapeArea(const Rect.fromLTWH(0, 0, 12, 7.9)), isFalse);
    });

    test('hitTestStudyTape respects visibility and returns topmost hit', () {
      final bottom = newStudyTape(const Rect.fromLTWH(10, 10, 100, 40), layer: 'visible');
      final topHidden = newStudyTape(const Rect.fromLTWH(10, 10, 100, 40), layer: 'hidden');
      final strokes = [bottom, topHidden];

      expect(
        hitTestStudyTape(
          strokes,
          const Offset(50, 30),
          strokeVisible: (s) => s.layer == 'visible',
        ),
        same(bottom),
      );
      expect(
        hitTestStudyTape(
          strokes,
          const Offset(50, 30),
          strokeVisible: (_) => true,
        ),
        same(topHidden),
      );
      expect(
        hitTestStudyTape(
          strokes,
          const Offset(300, 300),
          strokeVisible: (_) => true,
        ),
        isNull,
      );
    });

    test('flipStudyTape toggles covered and peeled state', () {
      final tape = newStudyTape(const Rect.fromLTWH(10, 10, 60, 20));
      expect(tape.isPeeled, isFalse);

      flipStudyTape(tape);
      expect(tape.isPeeled, isTrue);

      flipStudyTape(tape);
      expect(tape.isPeeled, isFalse);
    });
  });
}
