import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// How the pages are seen: the zoom (and its limits), whether the zoom is locked, whether two fingers are pinching, and the sums that
/// say how big the pages are on the screen and which of them are in view. The scrolling itself stays with the scroll controllers (they
/// tell their own listeners); what is here is what the page list and the zoom controls have to be built again for.
///
/// The editor owns it. The page list and the zoom buttons listen to it, so that a zoom (many steps a second while two fingers pinch)
/// builds those and not the whole editor, which would also save, tell a live session and restart the ink reader's wait for quiet.
/// The sums are plain static functions of what they are given, so that they can be tested without an editor.
class PageViewController extends ChangeNotifier {
  /// How far a page may be zoomed out and in (1 = as wide as fits), and a canvas, which has no page to fit.
  static const double minZoom = 0.5, maxZoom = 5.0;
  static const double minCanvasZoom = 0.05, maxCanvasZoom = 8.0;

  /// The height of the gap between two pages, in units of the page.
  static const double pageGap = 24.0;

  /// A page counts as the one in view when more than this many pixels of it are still on screen.
  static const double inViewPixels = 100.0;

  /// [zoom] kept between the limits (those of a canvas when [infinite]).
  static double clampZoom(double zoom, {bool infinite = false}) => infinite ? zoom.clamp(minCanvasZoom, maxCanvasZoom) : zoom.clamp(minZoom, maxZoom);

  double _zoom = 1.0;
  bool _zoomLocked = false;
  bool _pinching = false;

  /// Zoom of the pages, 1 = as wide as fits (at most as wide as the paper).
  double get zoom => _zoom;
  set zoom(double v) {
    if (_zoom == v) return;
    _zoom = v;
    notifyListeners();
  }

  /// Whether the zoom is locked: no gesture, wheel or button changes it.
  bool get zoomLocked => _zoomLocked;
  set zoomLocked(bool v) {
    if (_zoomLocked == v) return;
    _zoomLocked = v;
    notifyListeners();
  }

  /// Two fingers are pinching the pages: the lists stand still under them.
  bool get pinching => _pinching;
  set pinching(bool v) {
    if (_pinching == v) return;
    _pinching = v;
    notifyListeners();
  }

  /// Whether the zoom is away from the normal size (the button that goes back to it is shown).
  bool get zoomed => (_zoom - 1).abs() > 0.01;

  /// How wide the pages are at zoom 1: the paper, or what is left of the window beside the room kept for the comments.
  static double fitWidth({required double paperWidth, required double viewportWidth, double roomLeft = 0, double roomRight = 0}) =>
      math.min(paperWidth, viewportWidth - roomLeft - roomRight);

  /// Screen pixels per unit of a page. On an infinite canvas a zoom of 1 shows [basePageWidth] units across (or the window, if narrower).
  static double pageScale({
    required bool infinite,
    required double zoom,
    required double paperWidth,
    required double fitWidth,
    required double viewportWidth,
    required double basePageWidth,
  }) =>
      infinite ? math.min(basePageWidth, viewportWidth) / basePageWidth * zoom : fitWidth / paperWidth * zoom;

  /// The page that is mostly on screen when the list is scrolled to [offset], and how far down it the screen starts (in units of the
  /// page). Pages are [pageCount] of them, each [shownHeight] units high, with [rulerExtent] pixels above each and a gap below.
  static (int, double) visiblePage({
    required double offset,
    required double scale,
    required int pageCount,
    required double Function(int page) shownHeight,
    double bannerExtent = 0,
    double rulerExtent = 0,
  }) {
    var top = bannerExtent;
    for (var i = 0; i < pageCount; i++) {
      final h = shownHeight(i) * scale;
      if (top + rulerExtent + h > offset + inViewPixels || i == pageCount - 1) {
        return (i, math.max(0.0, (offset - top - rulerExtent) / scale));
      }
      top += rulerExtent + h + pageGap * scale;
    }
    return (0, 0);
  }

  /// The first and the last page that are at least partly on the screen when the list is scrolled to [offset] and [viewport] high.
  static (int, int) screenPages({
    required double offset,
    required double viewport,
    required double scale,
    required int pageCount,
    required double Function(int page) shownHeight,
    double bannerExtent = 0,
    double rulerExtent = 0,
  }) {
    if (pageCount == 0) return (0, 0);
    final to = offset + viewport;
    var top = bannerExtent;
    var first = -1, last = -1;
    for (var i = 0; i < pageCount; i++) {
      final extent = rulerExtent + (shownHeight(i) + pageGap) * scale;
      if (top >= to) break;
      if (top + extent > offset) {
        if (first < 0) first = i;
        last = i;
      }
      top += extent;
    }
    return first < 0 ? (0, 0) : (first, last);
  }
}
