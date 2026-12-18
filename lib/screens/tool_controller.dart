import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../models/brush.dart' show penBrushId;

/// What the pen is and does: its colour, the width of the pen and of the highlighter, the brush, and whether it highlights, erases or
/// selects with the lasso instead of drawing. The editor owns it; the draw bar and the ring at the pen listen to it, so that picking a
/// colour, a width or another tool builds those and not the whole editor.
///
/// What goes with a tool in the editor itself (the eyedropper, the bucket, a shape, the lasso's path) stays in the editor: it asks the
/// controller to change and clears those itself. A change that moves what the editor shows (the pen tool for curves is put down) is seen
/// by the editor, which builds then, and only then.
class ToolController extends ChangeNotifier {
  Color _penColor = const Color(0xFF000000);
  double _strokeWidth = 3.0;
  bool _highlighter = false;
  double _highlighterWidth = 18;
  String _brush = penBrushId;
  bool _erasing = false;
  double _eraserRadius = 10;
  bool _erasesPartly = false;
  bool _erasesOnlyHighlighter = false;
  bool _lassoing = false;

  int _batching = 0;
  bool _dirty = false;

  void _touch() {
    if (_batching > 0) {
      _dirty = true;
    } else {
      notifyListeners();
    }
  }

  /// Runs [change], which may set several things, and tells the listeners once afterwards (if something changed).
  void batch(VoidCallback change) {
    _batching++;
    try {
      change();
    } finally {
      _batching--;
      if (_batching == 0 && _dirty) {
        _dirty = false;
        notifyListeners();
      }
    }
  }

  /// The colour of the pen (and of the highlighter, which is the same colour see-through).
  Color get penColor => _penColor;
  set penColor(Color v) {
    if (_penColor.toARGB32() == v.toARGB32()) return;
    _penColor = v;
    _touch();
  }

  /// The width of the pen's line, and of the highlighter's.
  double get strokeWidth => _strokeWidth;
  set strokeWidth(double v) {
    if (_strokeWidth == v) return;
    _strokeWidth = v;
    _touch();
  }

  double get highlighterWidth => _highlighterWidth;
  set highlighterWidth(double v) {
    if (_highlighterWidth == v) return;
    _highlighterWidth = v;
    _touch();
  }

  /// The pen is a highlighter.
  bool get highlighter => _highlighter;
  set highlighter(bool v) {
    if (_highlighter == v) return;
    _highlighter = v;
    _touch();
  }

  /// The brush the pen draws with, by id.
  String get brush => _brush;
  set brush(String v) {
    if (_brush == v) return;
    _brush = v;
    _touch();
  }

  /// The pen erases the drawings it touches.
  bool get erasing => _erasing;
  set erasing(bool v) {
    if (_erasing == v) return;
    _erasing = v;
    _touch();
  }

  /// How far from its tip the eraser reaches, in points.
  double get eraserRadius => _eraserRadius;
  set eraserRadius(double v) {
    if (_eraserRadius == v) return;
    _eraserRadius = v;
    _touch();
  }

  /// The eraser takes out only the part of a line it passes over (the pixel eraser), not the whole line.
  bool get erasesPartly => _erasesPartly;
  set erasesPartly(bool v) {
    if (_erasesPartly == v) return;
    _erasesPartly = v;
    _touch();
  }

  /// The eraser leaves the pen's lines alone and takes only the highlighter's.
  bool get erasesOnlyHighlighter => _erasesOnlyHighlighter;
  set erasesOnlyHighlighter(bool v) {
    if (_erasesOnlyHighlighter == v) return;
    _erasesOnlyHighlighter = v;
    _touch();
  }

  /// The pen selects with the lasso.
  bool get lassoing => _lassoing;
  set lassoing(bool v) {
    if (_lassoing == v) return;
    _lassoing = v;
    _touch();
  }

  /// The pen draws (neither erases nor selects).
  bool get drawing => !_erasing && !_lassoing;

  /// The width of what the pen draws now: the highlighter's or the pen's (the eraser's reach, when it erases).
  double get widthInUse => _erasing ? _eraserRadius : _highlighter ? _highlighterWidth : _strokeWidth;
  set widthInUse(double v) {
    if (_erasing) {
      eraserRadius = v;
    } else if (_highlighter) {
      highlighterWidth = v;
    } else {
      strokeWidth = v;
    }
  }

  /// What the pen does: draws (no argument), erases, selects or highlights; the brush is the plain pen again.
  void choose({bool erase = false, bool lasso = false, bool highlighter = false}) => batch(() {
    _setAll(erasing: erase, lassoing: lasso, highlighter: highlighter, brush: penBrushId);
  });

  /// Draws in [color] from now on (and is not erasing or selecting).
  void useColor(Color color) => batch(() {
    penColor = color;
    erasing = false;
    lassoing = false;
  });

  /// Draws with the brush [id] (and is not highlighting, erasing or selecting).
  void useBrush(String id) => batch(() {
    _setAll(erasing: false, lassoing: false, highlighter: false, brush: id);
  });

  /// The highlighter goes on or off; the brush is the plain pen, and the pen is not erasing or selecting.
  void toggleHighlighter() => batch(() {
    _setAll(erasing: false, lassoing: false, highlighter: !_highlighter, brush: penBrushId);
  });

  void toggleEraser() => batch(() {
    _setAll(erasing: !_erasing, lassoing: false, highlighter: false, brush: penBrushId);
  });

  void toggleLasso() => batch(() {
    _setAll(erasing: false, lassoing: !_lassoing, highlighter: false, brush: penBrushId);
  });

  /// Back to drawing (not erasing, not selecting), whatever else is chosen.
  void stopErasingAndSelecting() => batch(() {
    erasing = false;
    lassoing = false;
  });

  void _setAll({required bool erasing, required bool lassoing, required bool highlighter, required String brush}) {
    this.erasing = erasing;
    this.lassoing = lassoing;
    this.highlighter = highlighter;
    this.brush = brush;
  }
}
