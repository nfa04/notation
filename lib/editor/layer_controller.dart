import 'package:flutter/widgets.dart';

import 'package:notation_content/models/canvas_models.dart' show baseLayerId;
import 'package:notation_content/models/layers.dart';

/// The layers of the note and the one that is drawn on. The editor owns it; the layers' panel and the page tiles listen to it, so that
/// dragging a layer's opacity builds those and not the whole editor.
///
/// What the editor itself shows of the layers (the layers button, the toolbars, what can be selected) is [look]: everything but the
/// opacities. A change that moves [look] is made inside the editor's own `setState`, as before; one that only moves opacities calls
/// [changed], which the panel and the tiles hear.
class LayerController extends ChangeNotifier {
  LayerStack stack = LayerStack.plain;
  String active = baseLayerId;

  /// Onion skin: how many pages before the one drawn show through (0 to 3), and whether the next one does.
  int onionBack = 0;
  bool onionNext = false;

  /// How many times [changed] was called.
  int version = 0;

  /// What the editor shows of the layers besides their opacity: a change here is a build of the editor, one in an opacity is not.
  String get look => '$active|${[for (final l in stack.layers) '${l.id}~${l.name}~${l.visible}~${l.locked}~${l.blend.name}~${l.clip}~${l.isGroup}~${l.group}~${l.collapsed}'].join('|')}';

  /// The layers or their opacities changed: the panel and the pages show them.
  void changed() {
    version++;
    notifyListeners();
  }
}
