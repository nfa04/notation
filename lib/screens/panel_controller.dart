import 'package:flutter/foundation.dart';

import 'lookup_panel.dart' show LookupSource;

/// The panels that can stand beside the pages.
enum SidePanel { layers, outline, audio, history, assistant, generated, stamps, lookup }

/// What panel is open beside the pages and how wide the panels are. One of [SidePanel] at a time and one width for all of them; the
/// search (find) is a panel too but its own switch (it and the others close each other in the editor, which also has to stop the search).
/// On a narrow screen the editor opens a dialog, a sheet or a page instead and does not ask this controller.
///
/// The editor owns it. The row that holds the panels listens to it for the width, so that dragging the width bar builds that row and not
/// the whole editor; the editor itself is built when a panel is opened or shut (its buttons show what is open), not when the width moves.
class PanelController extends ChangeNotifier {
  /// The room the screen needs before a panel stands beside the pages.
  static const double sidePanelFrom = 900.0;
  static const double minWidth = 280.0;
  static const double defaultWidth = 420.0;

  /// Whether a screen [screenWidth] wide has room for a panel beside the pages.
  static bool hasRoom(double screenWidth) => screenWidth >= sidePanelFrom;

  /// The widest a panel may be on a screen [screenWidth] wide.
  static double maxWidthFor(double screenWidth) => screenWidth * 0.7;

  SidePanel? _open;
  ({String term, LookupSource source, Uri? address})? _lookup;
  double _width = defaultWidth;
  bool _findOpen = false;

  /// The panel that is open, if one is.
  SidePanel? get open => _open;
  bool isOpen(SidePanel panel) => _open == panel;
  bool get anyOpen => _open != null;

  bool get layersOpen => isOpen(SidePanel.layers);
  bool get outlineOpen => isOpen(SidePanel.outline);
  bool get audioOpen => isOpen(SidePanel.audio);
  bool get historyOpen => isOpen(SidePanel.history);
  bool get assistantOpen => isOpen(SidePanel.assistant);
  bool get generatedOpen => isOpen(SidePanel.generated);
  bool get stampsOpen => isOpen(SidePanel.stamps);

  /// The search panel (or bar) is open.
  bool get findOpen => _findOpen;
  set findOpen(bool v) {
    if (_findOpen == v) return;
    _findOpen = v;
    notifyListeners();
  }

  /// What is looked up in the panel, if the look-up panel is open.
  ({String term, LookupSource source, Uri? address})? get lookup => _lookup;

  /// Shuts the panel [panel] (as its own close button does), if it is the one that is open.
  void close(SidePanel panel) {
    if (_open != panel) return;
    _set(null);
  }

  /// Shuts every panel beside the pages.
  void closeAll() => _set(null);

  /// Opens [panel] and shuts the other one, or shuts [panel] if it is open.
  void toggle(SidePanel panel) => _set(_open == panel ? null : panel);

  /// Opens [panel] (and shuts the other one).
  void show(SidePanel panel) => _set(panel);

  /// Opens the look-up panel for [lookup] (and shuts the other one).
  void showLookup(({String term, LookupSource source, Uri? address}) lookup) {
    _lookup = lookup;
    _open = SidePanel.lookup;
    notifyListeners();
  }

  void _set(SidePanel? panel) {
    final was = _open;
    _open = panel;
    if (panel != SidePanel.lookup) _lookup = null;
    if (was != panel) notifyListeners();
  }

  /// The width the panels are given on a screen [screenWidth] wide.
  double widthOn(double screenWidth) => _width.clamp(minWidth, maxWidthFor(screenWidth));

  /// What the width bar does when it is dragged by [dx] (to the left makes the panel wider).
  void drag(double dx, double screenWidth) {
    final next = (_width - dx).clamp(minWidth, maxWidthFor(screenWidth));
    if (next == _width) return;
    _width = next;
    notifyListeners();
  }

  /// What the editor shows of this besides the width: it is built again when this changes, not when only the width does.
  Object? get look => (_open, _lookup, _findOpen);
}
