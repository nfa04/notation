import 'package:flutter_test/flutter_test.dart';
import 'package:notes/models/canvas_models.dart';
import 'package:notes/screens/text_box_controller.dart';

void main() {
  test('three quick clicks in one place count, a far or slow one starts again', () {
    final c = TextBoxController();
    final t = DateTime(2026);
    expect(c.click(const Offset(10, 10), t), isFalse);
    expect(c.click(const Offset(12, 10), t.add(const Duration(milliseconds: 100))), isFalse);
    expect(c.click(const Offset(11, 10), t.add(const Duration(milliseconds: 200))), isTrue);
    // the count starts again after the third
    expect(c.click(const Offset(11, 10), t.add(const Duration(milliseconds: 300))), isFalse);
    // far away
    expect(c.click(const Offset(100, 10), t.add(const Duration(milliseconds: 350))), isFalse);
    expect(c.click(const Offset(100, 10), t.add(const Duration(milliseconds: 400))), isFalse);
    expect(c.click(const Offset(100, 10), t.add(const Duration(milliseconds: 450))), isTrue);
    // slow
    expect(c.click(const Offset(5, 5), t.add(const Duration(seconds: 5))), isFalse);
    expect(c.click(const Offset(5, 5), t.add(const Duration(seconds: 6))), isFalse);
    expect(c.click(const Offset(5, 5), t.add(const Duration(seconds: 7))), isFalse);
  });

  test('a box just made or grown is known for a moment; resized tells the listeners', () {
    final c = TextBoxController();
    expect(c.justMade, isFalse);
    expect(c.justGrew, isFalse);
    c.madeAt = DateTime.now();
    c.grewAt = DateTime.now();
    expect(c.justMade, isTrue);
    expect(c.justGrew, isTrue);
    c.grewAt = DateTime.now().subtract(const Duration(seconds: 2));
    expect(c.justGrew, isFalse);
    var told = 0;
    c.addListener(() => told++);
    c.resized();
    c.resized();
    expect(told, 2);
    expect(c.version, 2);
    // the active box is plain state: the editor builds when it changes, as it did
    c.active = TextBoxWidgetModel(id: 'a', position: Offset.zero);
    expect(told, 2);
    c.dispose();
  });
}
