/// Which page of one state of a note is which page of another. Elements only say the number of their page, so a page that was put in
/// or taken out moves the numbers of all after it: without this, merging would see them all as changed and put one side's ink on the
/// wrong page.
library;

import '../data/note_data.dart';
import 'package:notation_content/ui_types.dart' show Rect;

/// Where the things of [note] are on each page.
Map<int, List<Rect>> rectsByPage(NoteData note) {
  final out = <int, List<Rect>>{};
  note.strokes.forEach((page, list) {
    for (final s in list) {
      if (s.points.isEmpty) continue;
      var l = s.points.first.dx, r = l, t = s.points.first.dy, b = t;
      for (final p in s.points) {
        if (p.dx < l) l = p.dx;
        if (p.dx > r) r = p.dx;
        if (p.dy < t) t = p.dy;
        if (p.dy > b) b = p.dy;
      }
      (out[page] ??= []).add(Rect.fromLTRB(l - s.width, t - s.width, r + s.width, b + s.width));
    }
  });
  note.textBoxes.forEach((page, list) {
    for (final b in list) {
      (out[page] ??= []).add(Rect.fromLTWH(b.position.dx, b.position.dy, b.size.width, b.size.height < 40 ? 40 : b.size.height));
    }
  });
  note.images.forEach((page, list) {
    for (final m in list) {
      (out[page] ??= []).add(Rect.fromLTWH(m.position.dx, m.position.dy, m.size.width, m.size.height));
    }
  });
  note.highlights.forEach((page, list) {
    for (final h in list) {
      (out[page] ??= []).add(h.rect);
    }
  });
  return out;
}

/// The page each element of a state is on, by `kind:id` (the elements that are on pages).
typedef ElementPages = Map<String, int>;

/// For each page of the base that could be found in the side: the page it is there.
Map<int, int> _follow(ElementPages base, ElementPages side, int baseCount, int sideCount) {
  final votes = <int, Map<int, int>>{};
  for (final e in base.entries) {
    final there = side[e.key];
    if (there == null) continue;
    final v = votes[e.value] ??= {};
    v[there] = (v[there] ?? 0) + 1;
  }
  final out = <int, int>{};
  final taken = <int, int>{}; // side page -> the votes it was taken with
  final found = <(int, int, int)>[];
  for (final e in votes.entries) {
    final total = e.value.values.fold(0, (a, b) => a + b);
    final best = e.value.entries.reduce((a, b) => b.value > a.value ? b : a);
    // (a few things moved to another page are not the page moving)
    if (best.value * 2 > total) found.add((e.key, best.key, best.value));
  }
  found.sort((a, b) => b.$3.compareTo(a.$3));
  for (final (b, s, n) in found) {
    if (taken.containsKey(s)) continue;
    taken[s] = n;
    out[b] = s;
  }
  // the pages that say nothing of themselves (empty, or all of theirs was erased) go with the one before them
  var shift = 0;
  for (var b = 0; b < baseCount; b++) {
    final s = out[b];
    if (s != null) {
      shift = s - b;
      continue;
    }
    final guess = b + shift;
    if (guess >= 0 && guess < sideCount && !taken.containsKey(guess)) {
      out[b] = guess;
      taken[guess] = 0;
    }
  }
  return out;
}

/// The number each page of the three states has in the merged note.
class PageMap {
  final Map<int, int> base, ours, theirs;
  const PageMap(this.base, this.ours, this.theirs);

  /// The pages stay as they are (a note from a PDF: its pages are the PDF's).
  const PageMap.same() : this(const {}, const {}, const {});

  static int of(Map<int, int> map, int page) => map[page] ?? page;

  /// [rects]: what is on each page of each side, to tell whether two new pages can be one. [changedOnBase]: the base pages on which
  /// a side added or changed something, which keeps a page the other side took out.
  static PageMap between({
    required ElementPages base,
    required ElementPages ours,
    required ElementPages theirs,
    required Map<int, List<Rect>> oursRects,
    required Map<int, List<Rect>> theirsRects,
    required Set<int> oursChanged,
    required Set<int> theirsChanged,
  }) {
    int count(ElementPages p) => p.values.fold(0, (n, v) => v + 1 > n ? v + 1 : n);
    final nb = count(base), no = count(ours), nt = count(theirs);
    final inOurs = _follow(base, ours, nb, no > nb ? no : nb), inTheirs = _follow(base, theirs, nb, nt > nb ? nt : nb);

    bool reordered(Map<int, int> m) {
      final keys = m.keys.toList()..sort();
      for (var i = 1; i < keys.length; i++) {
        if (m[keys[i]]! < m[keys[i - 1]]!) return true;
      }
      return false;
    }

    final lead = reordered(inOurs) ? inOurs : (reordered(inTheirs) ? inTheirs : null);
    final order = [for (var b = 0; b < nb; b++) b];
    if (lead != null) order.sort((a, b) => (lead[a] ?? a).compareTo(lead[b] ?? b));
    // a page one side took out goes, unless the other put something on it
    order.removeWhere((b) => (!inOurs.containsKey(b) && !theirsChanged.contains(b)) || (!inTheirs.containsKey(b) && !oursChanged.contains(b)));

    // the pages a side has that the base does not, by the base page they come after (-1: before all)
    Map<int, List<int>> added(Map<int, int> followed, int n) {
      final claimed = {for (final e in followed.entries) e.value: e.key};
      final out = <int, List<int>>{};
      var after = -1;
      for (var s = 0; s < n; s++) {
        final b = claimed[s];
        if (b != null) {
          after = b;
        } else {
          (out[after] ??= []).add(s);
        }
      }
      return out;
    }

    final newOurs = added(inOurs, no), newTheirs = added(inTheirs, nt);
    final mapBase = <int, int>{}, mapOurs = <int, int>{}, mapTheirs = <int, int>{};
    var at = 0;
    bool clear(List<Rect> a, List<Rect> b) => !a.any((x) => b.any(x.overlaps));
    // new pages of the two sides that hold some of the same things are one page: both sides have that change already (a version
    // was cherry-picked, or the same was merged before)
    Set<String> idsOn(ElementPages side, int page) => {for (final e in side.entries) if (e.value == page && !base.containsKey(e.key)) e.key};
    bool same(int mine, int other) => idsOn(ours, mine).intersection(idsOn(theirs, other)).isNotEmpty;
    void addNew(int anchor) {
      final mine = newOurs.remove(anchor) ?? const <int>[], other = newTheirs.remove(anchor) ?? const <int>[];
      var i = 0, j = 0;
      while (i < mine.length || j < other.length) {
        final both = i < mine.length && j < other.length;
        final one = both && same(mine[i], other[j]);
        final mineLater = !one && both && other.skip(j + 1).any((o) => same(mine[i], o));
        final otherLater = !one && both && mine.skip(i + 1).any((m) => same(m, other[j]));
        if (one || (both && !mineLater && !otherLater && clear(oursRects[mine[i]] ?? const [], theirsRects[other[j]] ?? const []))) {
          mapOurs[mine[i++]] = at;
          mapTheirs[other[j++]] = at;
        } else if (mineLater) {
          mapTheirs[other[j++]] = at;
        } else if (i < mine.length) {
          mapOurs[mine[i++]] = at;
        } else {
          mapTheirs[other[j++]] = at;
        }
        at++;
      }
    }

    addNew(-1);
    for (final b in order) {
      mapBase[b] = at;
      final o = inOurs[b], t = inTheirs[b];
      if (o != null) mapOurs[o] = at;
      if (t != null) mapTheirs[t] = at;
      at++;
      addNew(b);
    }
    // (new pages that came after a page that is gone go to the end)
    for (final anchor in {...newOurs.keys, ...newTheirs.keys}.toList()..sort()) {
      addNew(anchor);
    }
    return PageMap(mapBase, mapOurs, mapTheirs);
  }
}
