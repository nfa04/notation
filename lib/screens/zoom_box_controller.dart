import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// The zoom writing box: a magnified strip at the bottom of the editor shows a small part of a page, the target, and what is written in the
/// strip lands on the page inside it. The target moves on as you write: to the right by about half its width after a line that ended near
/// the strip's right end, to the next line at the end of a line, and to the next page at the bottom of one.
///
/// This holds where the target is and how the strip's pixels map to the page; the editor owns it, the strip, the outline on the page and the
/// buttons listen to it, so that moving the target builds those and not the editor.
class ZoomBoxController extends ChangeNotifier {
  /// How much the strip magnifies (compared to how the page is shown on the screen).
  static const zoomLevels = [2.0, 3.0, 4.0];

  /// The last part of the strip: a line that ends there makes the target move on after the pen is lifted.
  static const advanceFrom = 0.8;

  /// How far the target moves on, as a part of its width.
  static const stepOf = 0.5;

  bool _on = false;
  int _page = 0;
  double _zoom = 3;
  Offset _origin = Offset.zero;
  Size _strip = Size.zero;
  double _pageScale = 1;

  /// How many pages the note has, how tall one is, how wide, and where a line begins at the left (set by the editor).
  int Function() pageCount = () => 1;
  double Function(int page) pageHeight = (_) => 1000;
  double pageWidth = 800;
  double marginLeft = 56;

  /// How far a new line is below the one before, if the page has ruling (null: the height of the target).
  double? ruling;

  /// The strip is looking for what is under a point of the page (the outline and grip over the page then take no touch).
  bool feeding = false;

  /// A sharp picture of the part of the PDF page [backdropPage] round the target ([backdropRect], in page units), made at the strip's
  /// magnification; asked for when the target moves (see `_sharpenZoomTarget`). [backdropPixels] is how many pixels a unit of it has.
  ui.Image? backdropImage;
  Rect backdropRect = Rect.zero;
  int backdropPage = -1;
  double backdropPixels = 0;

  /// A picture is being made.
  bool backdropBusy = false;

  /// Whether the zoom was read from the settings yet.
  bool zoomRead = false;

  /// Keeps [image] as the sharp picture (what there was is let go of) and tells the strip.
  void setBackdrop(ui.Image image, Rect rect, int page, double pixels) {
    backdropImage?.dispose();
    backdropImage = image;
    backdropRect = rect;
    backdropPage = page;
    backdropPixels = pixels;
    notifyListeners();
  }

  /// Whether the sharp picture is of [page], covers [region] and is at least [pixels] sharp.
  bool backdropCovers(int page, Rect region, double pixels) =>
      backdropImage != null && backdropPage == page && backdropPixels >= pixels * 0.99 && backdropRect.inflate(0.5).contains(region.topLeft) && backdropRect.inflate(0.5).contains(region.bottomRight);

  @override
  void dispose() {
    backdropImage?.dispose();
    backdropImage = null;
    super.dispose();
  }

  bool get on => _on;
  int get page => _page;
  double get zoom => _zoom;

  /// The part of the page the strip shows, in page units.
  Rect get target => _origin & targetSize;

  /// How big the target is: the strip's size over the magnification.
  Size get targetSize => _strip.isEmpty ? const Size(200, 80) : Size(_strip.width * unitsPerPixel, _strip.height * unitsPerPixel);

  /// How many units of the page a pixel of the strip is.
  double get unitsPerPixel => 1 / (_zoom * _pageScale);

  /// Where a point of the strip (in its pixels) is on the page.
  Offset toPage(Offset local) => _origin + local * unitsPerPixel;

  /// Where a point of the page is in the strip.
  Offset toStrip(Offset page) => (page - _origin) / unitsPerPixel;

  /// Shows or hides the strip. Showing it puts the target at the start of [onPage] (under the margin) if given.
  void setOn(bool value, {int? onPage}) {
    if (value == _on && onPage == null) return;
    _on = value;
    if (value && onPage != null && onPage != _page) {
      _page = onPage;
      _origin = Offset(marginLeft, 16);
    }
    if (value && _origin == Offset.zero) _origin = Offset(marginLeft, 16);
    notifyListeners();
  }

  void toggle({int? onPage}) => setOn(!_on, onPage: onPage);

  /// The strip is [strip] big and the page is shown [pageScale] pixels to a unit. Does not notify (it is called while building);
  /// returns whether anything changed, so that the caller can tell the listeners after the frame.
  bool configure(Size strip, double pageScale) {
    final scale = pageScale <= 0 ? 1.0 : pageScale;
    if (strip == _strip && scale == _pageScale) return false;
    _strip = strip;
    _pageScale = scale;
    _origin = _clamped(_origin);
    return true;
  }

  /// Tells the listeners (for a change made with [configure]).
  void changed() => notifyListeners();

  void setZoom(double value) {
    final z = value.clamp(zoomLevels.first, zoomLevels.last).toDouble();
    if (z == _zoom) return;
    _zoom = z;
    _origin = _clamped(_origin);
    notifyListeners();
  }

  /// Puts the target at [at] (its top left), on [onPage] if given, inside the page.
  void moveTo(Offset at, {int? onPage}) {
    if (onPage != null) _page = onPage.clamp(0, math.max(0, pageCount() - 1));
    _origin = _clamped(at);
    notifyListeners();
  }

  /// Moves the target by [delta] page units (the arrows, a drag).
  void nudge(Offset delta) => moveTo(_origin + delta);

  Offset _clamped(Offset o) {
    final size = targetSize;
    final h = pageHeight(_page);
    return Offset(o.dx.clamp(0.0, math.max(0.0, pageWidth - size.width)).toDouble(), o.dy.clamp(0.0, math.max(0.0, h - size.height)).toDouble());
  }

  /// How far a new line is below the one before.
  double get lineStep => ruling ?? targetSize.height;

  /// To the start of the next line: at the margin, one line down; at the bottom of a page, the top of the next one (on the last page the
  /// target stays at the bottom).
  void newLine() {
    final nextTop = _origin.dy + lineStep;
    if (nextTop + targetSize.height <= pageHeight(_page) + 0.5) {
      _origin = _clamped(Offset(marginLeft, nextTop));
    } else if (_page + 1 < pageCount()) {
      _page++;
      _origin = _clamped(Offset(marginLeft, 16));
    } else {
      _origin = _clamped(Offset(marginLeft, nextTop));
    }
    notifyListeners();
  }

  /// A line was written and the pen was lifted at [lastX] (in the strip's pixels): the target moves on if that was near the right end -
  /// by half its width, or what is left of the line if that is less, and to the next line if hardly any is.
  /// Returns whether it did.
  bool advanceAfter(double lastX) {
    if (_strip.isEmpty || lastX < _strip.width * advanceFrom) return false;
    final size = targetSize;
    final step = size.width * stepOf;
    final room = pageWidth - (_origin.dx + size.width); // (what is left of the line)
    if (room >= step / 2) {
      _origin = _clamped(_origin + Offset(math.min(step, room), 0));
      notifyListeners();
    } else {
      newLine();
    }
    return true;
  }
}
