import '../ui_types.dart' show Size;

/// Which pages a PDF has after pages were moved, added or deleted: [order] is the new list, each the number of the page it was (zero-based,
/// at most once; the pages left out are gone), or null for a new blank page of [blank] points. [from] is how many pages the PDF had
/// before, to know it is the same PDF it is done on.
class PageArrangement {
  final List<int?> order;
  final int from;
  final Size blank;

  const PageArrangement(this.order, this.from, this.blank);

  Map<String, Object?> toJson() => {'o': [for (final i in order) i ?? -1], 'from': from, 'w': blank.width, 'h': blank.height};

  /// The most pages an arrangement may have, and the biggest side a new page may have (PDF allows 200 inches): what a peer sends beyond
  /// that is not an arrangement.
  static const maxPages = 100000;
  static const maxSide = 14400.0;

  /// The arrangement [json] says, or null when it is not one that can be done to a PDF of the pages it says: every number a whole one,
  /// each page there is used at most once, and at least one page left.
  static PageArrangement? fromJson(Object? json) {
    if (json is! Map) return null;
    final order = json['o'], from = json['from'], w = json['w'], h = json['h'];
    if (order is! List || from is! int || w is! num || h is! num) return null;
    if (order.isEmpty || order.length > maxPages || from < 1 || from > maxPages) return null;
    if (!(w > 0 && w <= maxSide && h > 0 && h <= maxSide)) return null; // (NaN fails both)
    final list = <int?>[];
    final seen = <int>{};
    for (final i in order) {
      if (i is! int) return null;
      if (i < 0) {
        list.add(null);
        continue;
      }
      if (i >= from || !seen.add(i)) return null;
      list.add(i);
    }
    return PageArrangement(list, from, Size(w.toDouble(), h.toDouble()));
  }
}
