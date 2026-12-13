import 'dart:convert';
import 'package:notation_content/ui_types.dart';

import 'stroke_bounds.dart';
import 'canvas_models.dart';

/// What a link on lassoed ink points at.
enum InkLinkKind {
  /// Another note, at a page of it when [InkLink.page] is given.
  note('n'),

  /// A web address.
  web('u'),

  /// A page of the note the ink is in.
  page('p');

  final String code;
  const InkLinkKind(this.code);
}

/// A link on a piece of ink (`DrawingStroke.inkLink`): every stroke of what was lassoed carries the same one. Saved as a short JSON text;
/// a text this app cannot read is no link (so a note from a newer version still opens, without it).
class InkLink {
  final InkLinkKind kind;

  /// The other note ([InkLinkKind.note]).
  final String? noteId;

  /// The page, from 0: of the other note (null: its first page, as it opens) or of this one ([InkLinkKind.page]).
  final int? page;

  /// The address ([InkLinkKind.web]).
  final String? url;

  const InkLink.note(String this.noteId, {this.page})
      : kind = InkLinkKind.note,
        url = null;
  const InkLink.web(String this.url)
      : kind = InkLinkKind.web,
        noteId = null,
        page = null;
  const InkLink.page(int this.page)
      : kind = InkLinkKind.page,
        noteId = null,
        url = null;

  String encode() => jsonEncode({'k': kind.code, if (noteId != null) 'n': noteId, if (page != null) 'p': page, if (url != null) 'u': url});

  static InkLink? decode(String? text) {
    if (text == null || text.isEmpty) return null;
    try {
      final j = jsonDecode(text);
      if (j is! Map) return null;
      final page = j['p'];
      final p = page is num ? page.toInt() : null;
      switch (j['k']) {
        case 'n':
          final id = j['n'];
          return id is String && id.isNotEmpty ? InkLink.note(id, page: p) : null;
        case 'u':
          final url = j['u'];
          return url is String && url.isNotEmpty ? InkLink.web(url) : null;
        case 'p':
          return p == null ? null : InkLink.page(p);
      }
    } catch (_) {}
    return null;
  }

  /// The address as a link, for a web link (null when it is not a web address that may be opened).
  Uri? get webAddress {
    final uri = Uri.tryParse(url ?? '');
    return uri != null && (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty ? uri : null;
  }

  @override
  bool operator ==(Object other) => other is InkLink && other.encode() == encode();

  @override
  int get hashCode => encode().hashCode;
}

/// The places on a page that links mark: the strokes with the same link, as the boxes round them (strokes that lie together make one
/// box, so that a lassoed word is marked once).
List<(Rect, InkLink)> inkLinkRects(Iterable<DrawingStroke> strokes, {double gap = 14}) {
  final byLink = <InkLink, List<Rect>>{};
  for (final s in strokes) {
    final link = s.inkLink;
    if (link == null || s.points.isEmpty) continue;
    byLink.putIfAbsent(link, () => []).add(strokeBounds(s));
  }
  final out = <(Rect, InkLink)>[];
  byLink.forEach((link, boxes) {
    final merged = <Rect>[];
    for (final b in boxes) {
      var box = b;
      // (joined with every box it comes near, which may bring others near)
      for (var again = true; again;) {
        again = false;
        for (var i = merged.length - 1; i >= 0; i--) {
          if (merged[i].inflate(gap).overlaps(box)) {
            box = box.expandToInclude(merged.removeAt(i));
            again = true;
          }
        }
      }
      merged.add(box);
    }
    for (final m in merged) {
      out.add((m, link));
    }
  });
  return out;
}

/// The link under [at] (within [radius] of the box round linked strokes), or null.
InkLink? inkLinkAt(List<DrawingStroke> strokes, Offset at, {double radius = 8}) {
  for (final (box, link) in inkLinkRects(strokes).toList().reversed) {
    if (box.inflate(radius).contains(at)) return link;
  }
  return null;
}
