import 'dart:ui';

import 'package:notation_content/data/ink_look.dart';

import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/stroke_bounds.dart';
import 'ink_clusters.dart';

/// Which handwriting of a page is shown as text now (see [InkLook]).
///
/// Whether a look may be shown is never stored: it is worked out here from the strokes, so a text can never stand for writing that has
/// changed, and taking a change back (undo) brings it back with nothing to remember.

/// A look with the strokes of it that are on the page.
class PlacedLook {
  final InkLook look;
  final List<DrawingStroke> strokes;

  /// The box round [strokes]: where the text is set.
  final Rect bounds;

  const PlacedLook(this.look, this.strokes, this.bounds);

  /// The colour the text is set in: that of the writing.
  Color get color => strokes.first.color;
}

/// The looks of one page: those whose text is shown, those whose writing changed since (the ink is drawn, and marked), and the strokes
/// that are therefore not drawn.
class PageLooks {
  final List<PlacedLook> shown, changed;
  final Set<DrawingStroke> hidden;

  const PageLooks(this.shown, this.changed, this.hidden);

  static final none = PageLooks(const [], const [], Set.identity());

  bool get isEmpty => shown.isEmpty && changed.isEmpty;

  /// The look whose text lies at [at] (or next to it: a small one can be hit in a square of [least] units); null if none does.
  PlacedLook? at(Offset at, {double least = 0}) => shown.where((p) {
        final reach = p.bounds.inflate(8);
        return Rect.fromCenter(center: reach.center, width: reach.width < least ? least : reach.width, height: reach.height < least ? least : reach.height).contains(at);
      }).firstOrNull;

  /// The look that hides [stroke]; null if it is drawn.
  PlacedLook? of(DrawingStroke stroke) => hidden.contains(stroke) ? shown.where((p) => p.strokes.any((s) => identical(s, stroke))).firstOrNull : null;
}

/// How near other writing must come to a block shown as text for it to count as added to it (across a word's space, not a line's).
const _reachAcross = 32.0, _reachDown = 8.0;

/// How far the writing must have gone from where it was for it to have been moved.
const _moved = 0.5;

/// The handwriting (not in [ids]) that lies within reach of [bounds].
Iterable<DrawingStroke> _near(Rect bounds, Set<String> ids, Iterable<DrawingStroke> page) {
  final reach = Rect.fromLTRB(bounds.left - _reachAcross, bounds.top - _reachDown, bounds.right + _reachAcross, bounds.bottom + _reachDown);
  return page.where((s) => !ids.contains(s.id) && isInkStroke(s) && strokeBounds(s).overlaps(reach));
}

Rect _boundsOf(Iterable<DrawingStroke> strokes) => strokes.map(strokeBounds).reduce((a, b) => a.expandToInclude(b));

/// The [looks] of the note as they stand on a page with these strokes. [visible] says which strokes are on a shown layer; [skip] is the
/// line being drawn, which counts for nothing until it is finished; a look with one of the [open] strokes (those that are selected, or
/// that the person asked to see) is left alone for now: its ink is drawn and nothing is said about it. A look that was moved as a whole has where it now is written into
/// [looks] (with what lies beside it there): moving is not a change.
///
/// Where two looks cover the same stroke, the one chosen later has it (also when it was chosen to be ink).
PageLooks pageLooks(Map<String, InkLook> looks, Iterable<DrawingStroke> strokes, {bool Function(DrawingStroke)? visible, DrawingStroke? skip, Set<String> open = const {}}) {
  if (looks.isEmpty) return PageLooks.none;
  final page = <String, DrawingStroke>{for (final s in strokes) if (s.points.isNotEmpty && !identical(s, skip)) s.id: s};
  final order = [for (final l in looks.values) if (l.ids.any(page.containsKey)) l]
    ..sort((a, b) => a.at != b.at ? b.at.compareTo(a.at) : (a.shown != b.shown ? (a.shown ? -1 : 1) : a.id.compareTo(b.id)));
  if (order.isEmpty) return PageLooks.none;
  final claimed = <String>{};
  final shown = <PlacedLook>[], changed = <PlacedLook>[];
  final hidden = Set<DrawingStroke>.identity();
  for (var look in order) {
    if (look.ids.any(claimed.contains)) continue;
    claimed.addAll(look.ids);
    if (!look.shown) continue;
    final mine = [for (final id in look.ids) ?page[id]];
    if (visible != null && !mine.every(visible)) continue;
    final bounds = _boundsOf(mine);
    final ids = look.ids.toSet();
    var same = mine.length == look.ids.length && InkCluster.keyOf(mine) == look.print;
    if (same && (bounds.topLeft - look.origin).distance > _moved) {
      // (moved as it is: what lies beside it now was not added to it)
      look = looks[look.id] = look.copyWith(beside: [for (final s in _near(bounds, ids, page.values)) s.id], x: bounds.left, y: bounds.top);
    } else if (same) {
      same = _near(bounds, ids, page.values).every((s) => look.beside.contains(s.id));
    }
    if (open.isNotEmpty && look.ids.any(open.contains)) continue;
    final placed = PlacedLook(look, mine, bounds);
    if (same && look.text.trim().isNotEmpty) {
      shown.add(placed);
      hidden.addAll(mine);
    } else {
      changed.add(placed);
    }
  }
  return PageLooks(shown, changed, hidden);
}

/// A look over the [ink] strokes of a page (at least one) that says [text], chosen [at]; [page] are all the strokes of that page.
InkLook makeInkLook(List<DrawingStroke> ink, String text, Iterable<DrawingStroke> page, {required int at}) {
  final ids = {for (final s in ink) s.id};
  final bounds = _boundsOf(ink);
  return InkLook(ids: ids, print: InkCluster.keyOf(ink), text: text.trim(), at: at, beside: [for (final s in _near(bounds, ids, page)) s.id], x: bounds.left, y: bounds.top);
}

/// Puts [look] into [looks], and switches back to ink every look shown over some of the same strokes (as chosen at the same time).
void putInkLook(Map<String, InkLook> looks, InkLook look) {
  final ids = look.ids.toSet();
  for (final other in looks.values.toList()) {
    if (other.id != look.id && other.shown && other.ids.any(ids.contains)) looks[other.id] = other.copyWith(shown: false, at: look.at);
  }
  looks[look.id] = look;
}

/// The writing of a whole note as whatever draws its pages outside the editor has it (pictures, PDF, previews): the lines that are
/// drawn and the texts that stand where the others are. With no looks it is the strokes as they are, and nothing is worked out.
class ShownInk {
  /// All the lines, and those that are drawn (not those of handwriting shown as text), by page.
  final Map<int, List<DrawingStroke>> all, drawn;

  /// The texts of each page that has any.
  final Map<int, List<PlacedLook>> texts;

  const ShownInk._(this.all, this.drawn, this.texts);

  factory ShownInk(Map<int, List<DrawingStroke>> strokes, Map<String, InkLook> looks, {bool Function(DrawingStroke)? visible}) {
    if (looks.isEmpty) return ShownInk._(strokes, strokes, const {});
    final own = Map.of(looks); // (a block that was moved is written down as such by the editor, not by a picture of the note)
    final drawn = Map.of(strokes);
    final texts = <int, List<PlacedLook>>{};
    for (final e in strokes.entries) {
      final found = pageLooks(own, e.value, visible: visible);
      if (found.shown.isEmpty) continue;
      texts[e.key] = found.shown;
      drawn[e.key] = [for (final s in e.value) if (!found.hidden.contains(s)) s];
    }
    return ShownInk._(strokes, drawn, texts);
  }
}
