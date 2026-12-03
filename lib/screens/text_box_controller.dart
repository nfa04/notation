import 'package:flutter/widgets.dart';

import '../models/canvas_models.dart';

/// What the editor keeps about its text boxes besides the boxes themselves (those are the note's): which one is being edited, the
/// key of each box's drawing, a pull on a box's corner, the moment a box was made or grown, and the mouse clicks that count to the
/// third (which makes a box). The editor owns it.
///
/// A box that is pulled bigger calls [resized]: the boxes listen to it (see the box's body in the editor), so a pull builds the boxes
/// and not the whole editor. Typing in a box needs no controller to stay off the editor: the text is the box's own controller.
class TextBoxController extends ChangeNotifier {
  /// The box that is being edited (selected, with its tools above it); null when none is.
  TextBoxWidgetModel? active;

  /// The shape of each text box as it is drawn, to export it as big as it is here.
  final Map<String, GlobalKey> keys = {};

  /// Where a pull on the corner handle of a box started: its height then.
  double? resizeFrom;

  /// When a box was made, and when one was grown from a side (the tap that ends either must not let go of the box again).
  DateTime madeAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? grewAt;

  /// What was said about the clipboard last (not said again within half a minute).
  String? lastClipboardProblem;

  int _clicks = 0;
  DateTime _lastClickTime = DateTime.fromMillisecondsSinceEpoch(0);
  Offset _lastClickAt = Offset.zero;

  /// How many boxes were pulled and the like; the boxes show what they were at the version they last built.
  int version = 0;

  /// A box was resized (the pull is going on): the boxes are built again.
  void resized() {
    version++;
    notifyListeners();
  }

  /// Whether a box was made a moment ago.
  bool get justMade => DateTime.now().difference(madeAt) < const Duration(milliseconds: 600);

  /// Whether a box was grown from a side a moment ago.
  bool get justGrew => grewAt != null && DateTime.now().difference(grewAt!) < const Duration(seconds: 1);

  /// Counts a click of the mouse at [at] ([now]): true on the third quick one in about the same place.
  bool click(Offset at, DateTime now) {
    final near = (at - _lastClickAt).distance < 8;
    _clicks = near && now.difference(_lastClickTime) < const Duration(milliseconds: 500) ? _clicks + 1 : 1;
    _lastClickTime = now;
    _lastClickAt = at;
    if (_clicks < 3) return false;
    _clicks = 0;
    return true;
  }
}
