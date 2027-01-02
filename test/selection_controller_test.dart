import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/models/guides.dart';
import 'package:notes/screens/selection_controller.dart';

DrawingStroke line(List<Offset> points) => DrawingStroke(color: const Color(0xFF000000), width: 2, points: points);

void main() {
  group('SelectionController', () {
    test('changed counts the change, remembers its page and tells the listeners', () {
      final c = SelectionController();
      var told = 0;
      c.addListener(() => told++);
      c.changed(3);
      expect((c.version, c.lastPage, told), (1, 3, 1));
      c.changed();
      expect((c.version, c.lastPage, told), (2, null, 2));
    });

    test('a selection is picked, toggled, joined and let go', () {
      final c = SelectionController();
      final a = line([Offset.zero, const Offset(10, 0)]), b = line([Offset.zero, const Offset(0, 10)]);
      expect(c.hasSelection, isFalse);
      c.toggle(stroke: a);
      c.toggle(stroke: b);
      expect(c.strokes, [a, b]);
      c.toggle(stroke: a);
      expect(c.strokes, [b]);
      expect(SelectionController.union([a], [a, b]), [a, b]);
      expect(c.hasSelection, isTrue);
      c.clear();
      expect(c.hasSelection, isFalse);
    });

    test('moveBy moves the drawings', () {
      final c = SelectionController();
      final a = line([const Offset(0, 0), const Offset(10, 0)]);
      c.strokes = [a];
      c.moveBy(const Offset(5, 7));
      expect(a.points, [const Offset(5, 7), const Offset(15, 7)]);
    });

    test('a resize keeps the opposite corner and the proportions, and can be taken back and done again', () {
      final c = SelectionController();
      final a = line([const Offset(100, 100), const Offset(200, 150)]);
      c.strokes = [a];
      c.page = 2;
      expect(c.beginResize(const Offset(200, 150), const Offset(100, 100)), isTrue);
      c.resizeBy(const Offset(50, 25), 1);
      expect(a.points.first, const Offset(100, 100));
      final grown = a.points.last;
      expect((grown.dx - 100) / (grown.dy - 100), closeTo(2, 1e-9));
      expect(grown.dx, greaterThan(200));
      final step = c.endResize()!;
      expect(c.resize, isNull);
      step.undo();
      expect(a.points.last, const Offset(200, 150));
      step.redo();
      expect(a.points.last, grown);
    });

    test('a resize with the page zoomed pulls by the page units, and Shift pulls width and height on their own', () {
      final c = SelectionController();
      final a = line([const Offset(100, 100), const Offset(200, 200)]);
      c.strokes = [a];
      c.beginResize(const Offset(200, 200), const Offset(100, 100));
      c.resizeBy(const Offset(100, 0), 2, free: true); // 100 on the screen at twice the size: 50 on the page
      expect(a.points.last, const Offset(250, 200));
    });

    test('a resize that changed nothing makes no step; nothing selected makes no resize', () {
      final c = SelectionController();
      expect(c.beginResize(Offset.zero, const Offset(1, 1)), isFalse);
      c.strokes = [line([const Offset(0, 0), const Offset(10, 10)])];
      c.beginResize(const Offset(10, 10), Offset.zero);
      expect(c.endResize(), isNull);
    });

    test('the guides: a vanishing point stays on the page, the ruler is pulled, turned and made longer', () {
      final c = SelectionController();
      const size = Size(800, 1000);
      c.vanishing = const [Offset(0.5, 0.5)];
      c.moveVanishing(0, const Offset(1600, -50), size);
      expect(c.vanishing.single, const Offset(1, 0));
      expect(c.vanishingOn(size).single, const Offset(800, 0));
      c.moveVanishing(5, Offset.zero, size); // (no such point: nothing happens)
      expect(c.guidesShown, isTrue);

      c.aid = const DrawingAid(AidKind.ruler, 0, Offset(100, 100));
      c.moveAid(const Offset(-20, 2000), size);
      expect(c.aid!.origin, const Offset(0, 1000));
      c.moveAid(const Offset(300, 300), size);
      c.turnAid(const Offset(300, 700));
      expect(c.aid!.angle, closeTo(1.5707963, 1e-6));
      expect(c.aid!.length, closeTo(400, 1e-9));
    });

    test('the symmetry centre is pulled inside the page, and two quick taps bring it back to the middle', () {
      final c = SelectionController();
      c.moveSymmetry(const Offset(2000, -5), 800, 1000);
      expect(c.symmetryAt, const Offset(1, 0));
      expect(c.symmetryCentre(800, 1000), const Offset(800, 0));
      final t = DateTime(2026);
      expect(c.tapSymmetryHandle(t), isFalse);
      expect(c.tapSymmetryHandle(t.add(const Duration(milliseconds: 100))), isTrue);
      expect(c.symmetryAt, const Offset(0.5, 0.5));
      expect(c.tapSymmetryHandle(t.add(const Duration(seconds: 5))), isFalse);
      expect(c.tapSymmetryHandle(t.add(const Duration(seconds: 6))), isFalse); // (too far apart)
    });
  });
}
