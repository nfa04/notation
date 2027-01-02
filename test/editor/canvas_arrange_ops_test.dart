import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/editor/canvas_arrange_ops.dart';
import 'package:notes/models/arrange.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/connector.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notes/models/shape_ops.dart';

DrawingStroke _stroke(List<Offset> points, {String group = noGroup, bool closed = false, StrokeLink? link, Color color = const Color(0xFF000000), double width = 2}) =>
    DrawingStroke(
      color: color,
      width: width,
      points: points,
      group: group,
      fill: closed ? const Color(0x220000FF) : null,
      link: link,
    );

List<Offset> _rectPoints(double left, double top, double right, double bottom) => [
      Offset(left, top),
      Offset(right, top),
      Offset(right, bottom),
      Offset(left, bottom),
      Offset(left, top),
    ];

TextBoxWidgetModel _box(String id, Offset position, Size size, {String group = noGroup, String text = ''}) =>
    TextBoxWidgetModel(id: id, position: position, size: size, initialText: text, group: group);

ImageItem _image(String id, Offset position, Size size, {String group = noGroup}) =>
    ImageItem(id: id, path: '/nonexistent/$id.png', position: position, size: size, group: group);

Rect _boxRect(TextBoxWidgetModel box) => box.position & box.size;

void main() {
  group('buildArrangeUnits', () {
    test('excludes empty and connector strokes', () {
      final empty = _stroke(const []);
      final connector = _stroke(
        const [Offset(0, 0), Offset(50, 50)],
        link: const StrokeLink(from: LinkEnd.free(Offset(0, 0)), to: LinkEnd.free(Offset(50, 50))),
      );
      final normal = _stroke(const [Offset(10, 10), Offset(20, 20)]);

      final units = buildArrangeUnits(
        strokes: [empty, connector, normal],
        boxes: const [],
        images: const [],
        boxRect: _boxRect,
      );

      expect(units, hasLength(1));
      expect(units.single.strokes, [normal]);
      expect(units.single.bounds, const Rect.fromLTRB(10, 10, 20, 20));
    });

    test('merges overlapping strokes into a single unit', () {
      final a = _stroke(const [Offset(0, 0), Offset(30, 30)]);
      final b = _stroke(const [Offset(20, 20), Offset(50, 50)]);
      final c = _stroke(const [Offset(200, 200), Offset(220, 220)]);

      final units = buildArrangeUnits(
        strokes: [a, b, c],
        boxes: const [],
        images: const [],
        boxRect: _boxRect,
      );

      expect(units, hasLength(2));
      expect(units[0].strokes, containsAll([a, b]));
      expect(units[0].bounds, const Rect.fromLTRB(0, 0, 50, 50));
      expect(units[1].strokes, [c]);
    });

    test('merges distant members sharing a group id across element types', () {
      final stroke = _stroke(const [Offset(0, 0), Offset(10, 10)], group: 'g1');
      final box = _box('b1', const Offset(300, 100), const Size(50, 20), group: 'g1');
      final image = _image('i1', const Offset(150, 400), const Size(40, 40), group: 'g1');
      final separate = _box('b2', const Offset(500, 500), const Size(20, 20));

      final units = buildArrangeUnits(
        strokes: [stroke],
        boxes: [box, separate],
        images: [image],
        boxRect: _boxRect,
      );

      expect(units, hasLength(2));
      final grouped = units.firstWhere((u) => u.groups.contains('g1'));
      expect(grouped.strokes, [stroke]);
      expect(grouped.boxes, [box]);
      expect(grouped.images, [image]);
      expect(grouped.bounds, const Rect.fromLTRB(0, 0, 350, 440));
    });
  });

  group('planArrangeUnits', () {
    test('returns null when units are already aligned', () {
      final a = _box('a', const Offset(10, 0), const Size(40, 20));
      final b = _box('b', const Offset(10, 50), const Size(60, 20));
      final units = buildArrangeUnits(strokes: const [], boxes: [a, b], images: const [], boxRect: _boxRect);

      expect(planArrangeUnits(units, to: AlignTo.left), isNull);
    });

    test('computes align plan and supports apply + restore', () {
      final s = _stroke(const [Offset(50, 10), Offset(70, 30)]);
      final b = _box('b', const Offset(10, 60), const Size(40, 20));
      final m = _image('m', const Offset(90, 100), const Size(30, 30));
      final units = buildArrangeUnits(strokes: [s], boxes: [b], images: [m], boxRect: _boxRect);

      final plan = planArrangeUnits(units, to: AlignTo.left);
      expect(plan, isNotNull);

      applyArrangeDeltas(plan!.units, plan.deltas);
      expect(s.points.first.dx, 10);
      expect(b.position.dx, 10);
      expect(m.position.dx, 10);

      restoreArrangeSnapshot(plan.strokes, plan.boxes, plan.images, plan.before);
      expect(s.points.first.dx, 50);
      expect(b.position.dx, 10);
      expect(m.position.dx, 90);

      restoreArrangeSnapshot(plan.strokes, plan.boxes, plan.images, plan.after);
      expect(s.points.first.dx, 10);
      expect(b.position.dx, 10);
      expect(m.position.dx, 10);
    });

    test('computes horizontal distribute plan', () {
      final b1 = _box('1', const Offset(0, 0), const Size(20, 20));
      final b2 = _box('2', const Offset(30, 0), const Size(20, 20));
      final b3 = _box('3', const Offset(100, 0), const Size(20, 20));
      final units = buildArrangeUnits(strokes: const [], boxes: [b1, b2, b3], images: const [], boxRect: _boxRect);

      final plan = planArrangeUnits(units, horizontal: true);
      expect(plan, isNotNull);

      applyArrangeDeltas(plan!.units, plan.deltas);
      expect(b1.position.dx, 0);
      expect(b2.position.dx, closeTo(50, 0.001));
      expect(b3.position.dx, 100);
    });
  });

  group('planGroupChange', () {
    test('records before/after group ids and applies/reverts snapshots', () {
      final s = _stroke(const [Offset(0, 0), Offset(10, 10)], group: 'old');
      final b = _box('b', const Offset(20, 20), const Size(30, 10));
      final m = _image('m', const Offset(50, 50), const Size(20, 20), group: 'other');

      final plan = planGroupChange(strokes: [s], boxes: [b], images: [m], groupId: 'new-g');
      expect(plan.before.strokes, ['old']);
      expect(plan.before.boxes, [noGroup]);
      expect(plan.before.images, ['other']);
      expect(plan.after.strokes, ['new-g']);
      expect(plan.after.boxes, ['new-g']);
      expect(plan.after.images, ['new-g']);

      applyGroupSnapshot(plan.strokes, plan.boxes, plan.images, plan.after);
      expect(s.group, 'new-g');
      expect(b.group, 'new-g');
      expect(m.group, 'new-g');

      applyGroupSnapshot(plan.strokes, plan.boxes, plan.images, plan.before);
      expect(s.group, 'old');
      expect(b.group, noGroup);
      expect(m.group, 'other');
    });
  });

  group('duplicateShiftFor', () {
    const page = Size(200, 200);

    test('shifts down and right when inside page bounds', () {
      expect(duplicateShiftFor(const Rect.fromLTWH(20, 20, 40, 40), page), const Offset(24, 24));
    });

    test('flips left and up near bottom-right corner', () {
      expect(duplicateShiftFor(const Rect.fromLTWH(150, 150, 40, 40), page), const Offset(-24, -24));
    });

    test('uses zero shift on an axis when neither direction fits', () {
      expect(duplicateShiftFor(const Rect.fromLTWH(5, 5, 190, 190), page), Offset.zero);
    });
  });

  group('duplicateElements', () {
    test('shifts copies, remaps multi-member groups, and clears singleton groups', () {
      var seq = 0;
      String nextId() => 'id-${++seq}';
      final s1 = _stroke(const [Offset(10, 10), Offset(20, 20)], group: 'pair');
      final b1 = _box('orig-b1', const Offset(10, 30), const Size(40, 20), group: 'pair', text: 'hello');
      final b2 = _box('orig-b2', const Offset(10, 60), const Size(40, 20), group: 'solo', text: 'alone');
      final m1 = _image('orig-m1', const Offset(10, 90), const Size(20, 20), group: 'solo-img');

      final copy = duplicateElements(
        pageSize: const Size(400, 400),
        boxRect: _boxRect,
        strokes: [s1],
        boxes: [b1, b2],
        images: [m1],
        author: 'alice',
        imageIdFactory: () => 'img-copy-1',
        elementIdFactory: nextId,
      );

      expect(copy.strokes, hasLength(1));
      expect(copy.boxes, hasLength(2));
      expect(copy.images, hasLength(1));

      expect(copy.strokes.single.points.first, const Offset(34, 34));
      expect(copy.boxes[0].position, const Offset(34, 54));
      expect(copy.boxes[0].text, 'hello');
      expect(copy.images.single.id, 'img-copy-1');
      expect(copy.images.single.position, const Offset(34, 114));

      // Pair group remapped to a fresh shared id; singletons cleared.
      expect(copy.strokes.single.group, isNot('pair'));
      expect(copy.strokes.single.group, isNot(noGroup));
      expect(copy.boxes[0].group, copy.strokes.single.group);
      expect(copy.boxes[1].group, noGroup);
      expect(copy.images.single.group, noGroup);
    });
  });

  group('planCombineShapes', () {
    test('returns null when fewer than two closed shapes are selected', () {
      final s1 = _stroke(_rectPoints(0, 0, 50, 50), closed: true);
      final open = _stroke(const [Offset(0, 0), Offset(50, 50)]);
      expect(planCombineShapes(pageStrokes: [s1, open], selection: [s1, open], op: ShapeOp.union), isNull);
    });

    test('plans union of overlapping closed shapes and supports apply + undo', () {
      final a = _stroke(_rectPoints(0, 0, 50, 50), closed: true, color: const Color(0xFFFF0000), width: 3);
      final b = _stroke(_rectPoints(25, 0, 75, 50), closed: true, color: const Color(0xFF00FF00), width: 5);
      final other = _stroke(const [Offset(200, 200), Offset(220, 220)]);
      final page = [other, a, b];

      final plan = planCombineShapes(pageStrokes: page, selection: [b, a], op: ShapeOp.union, author: 'bob');
      expect(plan, isNotNull);
      expect(plan!.shapes, [a, b]); // lowest on page first
      expect(plan.made, isNotEmpty);
      expect(plan.made.first.color, const Color(0xFFFF0000));
      expect(plan.made.first.width, 3);
      expect(plan.made.first.author, 'bob');

      applyCombineShapes(page, plan);
      expect(page, contains(other));
      expect(page, isNot(contains(a)));
      expect(page, isNot(contains(b)));
      expect(page.indexOf(plan.made.first), plan.insertAt);

      undoCombineShapes(page, plan);
      expect(page, [other, a, b]);
    });
  });

  group('planNeatenStrokes', () {
    test('returns null when no eligible strokes are provided', () {
      final singlePoint = _stroke(const [Offset(10, 10)]);
      final connector = _stroke(
        const [Offset(0, 0), Offset(40, 40)],
        link: const StrokeLink(from: LinkEnd.free(Offset(0, 0)), to: LinkEnd.free(Offset(40, 40))),
      );
      expect(planNeatenStrokes([singlePoint, connector]), isNull);
    });

    test('plans neatening for slanted writing strokes and applies/restores points', () {
      final s1 = _stroke(const [Offset(0, 100), Offset(5, 114), Offset(10, 100)]);
      final s2 = _stroke(const [Offset(20, 103), Offset(25, 117), Offset(30, 103)]);
      final s3 = _stroke(const [Offset(40, 106), Offset(45, 120), Offset(50, 106)]);
      final originalFirst = s1.points.first;

      final plan = planNeatenStrokes([s1, s2, s3]);
      expect(plan, isNotNull);
      expect(plan!.strokes, isNotEmpty);

      applyNeatenPoints(plan.strokes, plan.after);
      expect(s1.points.first, isNot(originalFirst));
      applyNeatenPoints(plan.strokes, plan.before);
      expect(s1.points.first, originalFirst);
    });
  });
}
