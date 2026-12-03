import 'dart:ui';

/// One link of a PDF page: where it is on the page, and where it leads: a web address, or a page of the same file.
class PdfLinkSpot {
  /// The places that take the tap, in PDF points from the top left of the page (a link over two lines has two).
  final List<Rect> rects;

  /// The address a link to the web or an e-mail address leads to; null for a link to a page.
  final Uri? url;

  /// The page of the file (zero-based) a link to a page leads to; null for a link to the web.
  final int? page;

  const PdfLinkSpot({required this.rects, this.url, this.page});

  /// Whether the point [at] (in the units of [rects]) is on the link.
  bool contains(Offset at) {
    for (final r in rects) {
      if (r.contains(at)) return true;
    }
    return false;
  }

  /// The addresses that are opened from a page: a link of a PDF could lead to a file on the disk or to an app, which a tap must not start.
  static const openableSchemes = {'http', 'https', 'mailto'};

  /// Whether a tap on this link may open its address (a link to a page always may be followed).
  bool get opens => url == null ? page != null : openableSchemes.contains(url!.scheme.toLowerCase());
}

/// The links of a PDF page, read apart from its picture and words (see PageJobKind.links).
class PdfPageLinks {
  final double pageWidth;
  final double pageHeight;
  final List<PdfLinkSpot> links;

  const PdfPageLinks({required this.pageWidth, required this.pageHeight, required this.links});

  static const none = PdfPageLinks(pageWidth: 1, pageHeight: 1, links: []);

  bool get isEmpty => links.isEmpty;

  /// The link at [at] (in page points from the top left); the one drawn last wins, as in a viewer.
  PdfLinkSpot? at(Offset at) {
    for (var i = links.length - 1; i >= 0; i--) {
      if (links[i].contains(at)) return links[i];
    }
    return null;
  }
}

/// Whether two links are the same link: they lead to the same address or page and cover the same places (to within a point).
bool sameLink(PdfLinkSpot a, PdfLinkSpot b) {
  if (a.url != b.url || a.page != b.page || a.rects.length != b.rects.length) return false;
  for (var i = 0; i < a.rects.length; i++) {
    final x = a.rects[i], y = b.rects[i];
    if ((x.left - y.left).abs() > 1 || (x.top - y.top).abs() > 1 || (x.right - y.right).abs() > 1 || (x.bottom - y.bottom).abs() > 1) return false;
  }
  return true;
}

/// The links of [wanted] that [present] does not have.
List<PdfLinkSpot> linksMissing(List<PdfLinkSpot> wanted, List<PdfLinkSpot> present) => [
      for (final w in wanted)
        if (!present.any((p) => sameLink(w, p))) w,
    ];
