import 'package:flutter/widgets.dart';

/// Holds written-document layout, margins, pagination breaks, and pure
/// sheet/scroll-stop mapping helpers.
class DocumentLayoutController extends ChangeNotifier {
  static const double defaultMargin = 56.0;

  DocumentLayoutController({
    this.marginLeft = defaultMargin,
    this.marginRight = defaultMargin,
    this.marginTop = defaultMargin,
    this.marginBottom = defaultMargin,
  });

  double marginLeft;
  double marginRight;
  double marginTop;
  double marginBottom;
  final GlobalKey measureKey = GlobalKey();
  double contentHeight = 0;
  List<double> breaks = const [];
  List<double> pieceTops = const [];
  int writtenSheets = 1;
  final ValueNotifier<(int, int)> sheetsNear = ValueNotifier((0, 8));
  final Map<InlineSpan, List<double>> docLines = Map.identity();
  double docLinesWidth = 0;
  final ValueNotifier<bool> documentThere = ValueNotifier(false);
  final ValueNotifier<bool> documentHeld = ValueNotifier(false);

  /// Maps scrollbar [stop] to `(page, sheet)` where `sheet` is non-null only
  /// when [stop] lands on a sheet of the written document at [documentAt].
  (int, int?) stopAt(int stop, {required int? documentAt, required int sheets}) {
    if (documentAt == null || sheets <= 1 || stop < documentAt) return (stop, null);
    if (stop < documentAt + sheets) return (documentAt, stop - documentAt);
    return (stop - sheets + 1, null);
  }

  /// Maps [page] and [sheet] (for the written document) to its scrollbar stop.
  int stopOf(int page, int sheet, {required int? documentAt, required int sheets}) {
    if (documentAt == null || page < documentAt) return page;
    if (page == documentAt) return documentAt + (sheets <= 1 ? 0 : sheet.clamp(0, sheets - 1));
    return page + sheets - 1;
  }

  /// Converts text offset [y] down the written document into its vertical
  /// coordinate across laid-out sheets.
  double documentY(double y, {required double basePageHeight, required double sheetGap}) {
    if (breaks.isEmpty) return y;
    var k = 0;
    while (k < breaks.length && y >= breaks[k]) {
      k++;
    }
    return k * (basePageHeight + sheetGap) + marginTop + y - (k == 0 ? 0.0 : breaks[k - 1]);
  }

  /// Updates [contentHeight], [breaks], and [pieceTops] if any changed beyond
  /// layout tolerance; returns `true` when updated.
  bool updateMeasurement({
    required double height,
    required List<double> breaks,
    required List<double> pieceTops,
  }) {
    bool same(List<double> a, List<double> b) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if ((a[i] - b[i]).abs() > 0.5) return false;
      }
      return true;
    }

    if ((height - contentHeight).abs() <= 1 && same(breaks, this.breaks) && same(pieceTops, this.pieceTops)) {
      return false;
    }
    contentHeight = height;
    this.breaks = breaks;
    this.pieceTops = pieceTops;
    return true;
  }

  /// Resets cached pagination and height when the written document is cleared.
  void resetEmpty() {
    breaks = const [];
    pieceTops = const [];
    contentHeight = 0;
    writtenSheets = 1;
  }

  @override
  void dispose() {
    sheetsNear.dispose();
    documentThere.dispose();
    documentHeld.dispose();
    super.dispose();
  }
}
