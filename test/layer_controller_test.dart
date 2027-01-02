import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/models/layers.dart';
import 'package:notes/editor/layer_controller.dart';

void main() {
  test('look ignores the opacities and nothing else', () {
    final c = LayerController();
    c.stack = LayerStack([const NoteLayer('', 'Base'), const NoteLayer('a', 'Ink')]);
    final look = c.look;
    // an opacity moves: not part of what the editor shows
    c.stack = c.stack.replaced(c.stack.byId('a').copyWith(opacity: 0.3));
    expect(c.look, look);
    // hiding, locking, naming, blending, clipping, ordering and the active layer all are
    c.stack = c.stack.replaced(c.stack.byId('a').copyWith(visible: false));
    expect(c.look, isNot(look));
    c.stack = c.stack.replaced(c.stack.byId('a').copyWith(visible: true));
    expect(c.look, look);
    for (final changed in [
      c.stack.byId('a').copyWith(locked: true),
      c.stack.byId('a').copyWith(name: 'Other'),
      c.stack.byId('a').copyWith(blend: LayerBlend.multiply),
      c.stack.byId('a').copyWith(clip: true),
    ]) {
      expect(LayerController()..stack = c.stack.replaced(changed), isNot(predicate<LayerController>((o) => o.look == look)));
    }
    c.active = 'a';
    expect(c.look, isNot(look));
  });

  test('changed tells the listeners and counts', () {
    final c = LayerController();
    var told = 0;
    c.addListener(() => told++);
    c.changed();
    c.changed();
    expect(told, 2);
    expect(c.version, 2);
    // plain state: setting the layers alone is not told (the editor decides what to do about it)
    c.stack = LayerStack([const NoteLayer('', 'Base', opacity: 0.5)]);
    expect(told, 2);
    c.dispose();
  });
}
