/// Which slide of a corrected file is which slide of the file a note has: pure, from the words of the pages and, for pages with next to
/// none, a small picture of each.
///
/// The pages are first matched in order (the best chain of pairs that keeps the order of both files), with the pages before and after
/// telling repeated slides apart; what is left is then looked for elsewhere (slides that moved). A page no new page is like keeps none.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// What is known of one page.
class SlidePage {
  final String text;

  /// [slidePrint] of a small picture of the page; null: not taken (the page has words enough).
  final Uint8List? print;

  const SlidePage(this.text, [this.print]);
}

/// How sure a match is.
enum SlideSure {
  /// The same words (and picture).
  same,

  /// Plainly the same slide, changed.
  changed,

  /// To be looked at: the person should check it.
  unsure,
}

class SlideMatch {
  /// The new page the old one is now; null: no new page is like it.
  final int? to;
  final SlideSure sure;

  /// How alike the two are (0 to 1); 0 without [to].
  final double likeness;

  /// Another old page was matched to [to] first, and this one is like a step of the same slide (an animation saved page by page).
  /// What is on it goes there only when the person says so; else it stays as it is.
  final bool step;

  const SlideMatch(this.to, this.sure, [this.likeness = 0, this.step = false]);

  @override
  String toString() => 'SlideMatch($to, ${sure.name}, ${likeness.toStringAsFixed(2)}${step ? ', step' : ''})';
}

class SlideMatching {
  /// One for each old page.
  final List<SlideMatch> old;

  /// For each new page whether no old page is it.
  final List<bool> isNew;

  const SlideMatching(this.old, this.isNew);
}

/// A page with fewer words than this (after what every page says is left out) is told by its picture too.
const int thinSlideWords = 6;

/// Pairs less alike than this are never matched.
const double slideFloor = 0.35;

/// At least this alike: the same slide, only changed. Below it (but above [slideFloor]) the match is unsure.
const double slideChanged = 0.6;

/// At least this alike: the same.
const double slideSame = 0.97;

/// Two candidates this close to each other (the neighbours counted) cannot be told apart for sure.
const double slideMargin = 0.05;

/// The side of the grid of [slidePrint].
const int slidePrintSide = 16;

/// The size of the picture [slidePrint] is made from.
const int slidePrintWidth = slidePrintSide + 1, slidePrintHeight = slidePrintSide;

/// A difference hash of a page: [pixels] are a picture of it [slidePrintWidth] by [slidePrintHeight], four bytes a pixel. Each bit says
/// whether a point is darker than the one right of it.
Uint8List slidePrint(Uint8List pixels) {
  final out = Uint8List(slidePrintSide * slidePrintSide ~/ 8);
  int grey(int x, int y) {
    final at = (y * slidePrintWidth + x) * 4;
    return pixels[at] + pixels[at + 1] + pixels[at + 2];
  }

  for (var y = 0; y < slidePrintHeight; y++) {
    for (var x = 0; x < slidePrintSide; x++) {
      // (a little must be between them, or a white page would be noise)
      if (grey(x + 1, y) - grey(x, y) > 12) {
        final bit = y * slidePrintSide + x;
        out[bit >> 3] |= 1 << (bit & 7);
      }
    }
  }
  return out;
}

/// How alike two pictures are: 1 the same, 0 as unlike as two that have nothing to do with each other.
double _printLikeness(Uint8List a, Uint8List b) {
  var differ = 0, set = 0;
  for (var i = 0; i < a.length && i < b.length; i++) {
    var x = a[i] ^ b[i], y = a[i] | b[i];
    for (; x != 0; x &= x - 1) {
      differ++;
    }
    for (; y != 0; y &= y - 1) {
      set++;
    }
  }
  // (of the points where either has something: most of a slide is empty)
  return set == 0 ? 1 : math.max(0, 1 - differ / set);
}

final _space = RegExp(r'\s+');
final _digits = RegExp(r'\d+');
final _notWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// A line that is only a number, a date, or "page 3 of 20".
final _lone = RegExp(r'^(?:(?:page|slide|seite|folie|diapositive|diapositiva|pagina|página)\s*)?\d{1,4}(?:\s*(?:/|of|von|de|sur|di)\s*\d{1,4})?$|^\d{1,4}[./-]\d{1,2}[./-]\d{1,4}$');

/// The lines of each page without what says which page it is or stands on most pages (headers, footers, dates).
List<List<String>> _lines(List<SlidePage> pages) {
  final lines = [
    for (final p in pages) [for (final l in p.text.split('\n')) if (l.trim().isNotEmpty) l.trim().toLowerCase().replaceAll(_space, ' ')],
  ];
  String shape(String l) => l.replaceAll(_digits, '#');
  final on = <String, int>{};
  for (final page in lines) {
    for (final s in {for (final l in page) shape(l)}) {
      on[s] = (on[s] ?? 0) + 1;
    }
  }
  final most = pages.length < 5 ? pages.length + 1 : math.max(4, pages.length * 0.6);
  return [
    for (final page in lines) [for (final l in page) if (!_lone.hasMatch(l) && on[shape(l)]! < most) l],
  ];
}

/// The words of a page and the pairs of words next to each other, as numbers (good for this run only).
Set<int> _tokens(List<String> lines) {
  final out = <int>{};
  for (final line in lines) {
    String? before;
    for (final w in line.split(_notWord)) {
      if (w.isEmpty) continue;
      out.add(w.hashCode);
      if (before != null) out.add(Object.hash(before, w));
      before = w;
    }
  }
  return out;
}

class _Page {
  final Set<int> tokens;
  final int words;
  final Uint8List? print;
  _Page(this.tokens, this.words, this.print);
  bool get thin => words < thinSlideWords;
}

List<_Page> _read(List<SlidePage> pages) {
  final lines = _lines(pages);
  return [
    for (final (i, p) in pages.indexed)
      _Page(_tokens(lines[i]), lines[i].fold(0, (n, l) => n + l.split(_notWord).where((w) => w.isNotEmpty).length), p.print),
  ];
}

/// How many tokens each old page shares with each new one, by way of which new pages hold each token (never page against page).
List<Int32List> _shared(List<_Page> a, List<_Page> b) {
  final where = <int, List<int>>{};
  for (var j = 0; j < b.length; j++) {
    for (final t in b[j].tokens) {
      (where[t] ??= []).add(j);
    }
  }
  return [
    for (final p in a)
      () {
        final out = Int32List(b.length);
        for (final t in p.tokens) {
          for (final j in where[t] ?? const <int>[]) {
            out[j]++;
          }
        }
        return out;
      }(),
  ];
}

double _likeness(_Page a, _Page b, int shared) {
  final total = a.tokens.length + b.tokens.length;
  final words = total == 0 ? null : 2 * shared / total;
  final x = a.print, y = b.print;
  if ((a.thin || b.thin) && x != null && y != null) {
    final looks = _printLikeness(x, y);
    if (words == null) return looks;
    return (words + looks) / 2;
  }
  // (two pages with nothing to tell them by)
  return words ?? 0.5;
}

/// Matches the pages [before] (the file the note has) with the pages [after] (the new one).
SlideMatching matchSlides(List<SlidePage> before, List<SlidePage> after) {
  final a = _read(before), b = _read(after);
  final n = a.length, m = b.length;
  final shared = _shared(a, b);
  final like = [for (var i = 0; i < n; i++) Float64List.fromList([for (var j = 0; j < m; j++) _likeness(a[i], b[j], shared[i][j])])];
  double at(int i, int j) => i < 0 || j < 0 || i >= n || j >= m ? 0 : like[i][j];
  // the neighbours tell repeated slides apart
  double near(int i, int j) => like[i][j] + 0.1 * (at(i - 1, j - 1) + at(i + 1, j + 1));

  // the best chain of pairs in the order of both
  final best = [for (var i = 0; i <= n; i++) Float64List(m + 1)];
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      var v = math.max(best[i + 1][j], best[i][j + 1]);
      if (like[i][j] >= slideFloor) v = math.max(v, best[i + 1][j + 1] + near(i, j) - 0.3);
      best[i][j] = v;
    }
  }
  final to = List<int?>.filled(n, null);
  final taken = List<bool>.filled(m, false);
  for (var i = 0, j = 0; i < n && j < m;) {
    if (like[i][j] >= slideFloor && best[i][j] == best[i + 1][j + 1] + near(i, j) - 0.3) {
      to[i] = j;
      taken[j] = true;
      i++;
      j++;
    } else if (best[i][j] == best[i + 1][j]) {
      i++;
    } else {
      j++;
    }
  }

  // slides that moved elsewhere, the most alike first
  final moved = <int>{};
  final left = [
    for (var i = 0; i < n; i++)
      if (to[i] == null)
        for (var j = 0; j < m; j++)
          if (!taken[j] && like[i][j] >= slideChanged) (i: i, j: j, score: near(i, j)),
  ]..sort((x, y) {
      final c = y.score.compareTo(x.score);
      return c != 0 ? c : (x.i - x.j).abs().compareTo((y.i - y.j).abs());
    });
  for (final c in left) {
    if (to[c.i] != null || taken[c.j]) continue;
    to[c.i] = c.j;
    taken[c.j] = true;
    moved.add(c.i);
  }

  // steps of one slide: an old page whose words are all but in the new page of the page beside it
  final steps = <int, int>{};
  void step(int i, int beside) {
    if (to[i] != null || steps[i] != null || a[i].tokens.isEmpty || beside < 0 || beside >= n) return;
    final j = to[beside] ?? steps[beside];
    if (j != null && shared[i][j] >= a[i].tokens.length * 0.8) steps[i] = j;
  }

  // (from the last step back, then forward: a slide of many steps is followed to the one that was matched)
  for (var i = n - 1; i >= 0; i--) {
    step(i, i + 1);
  }
  for (var i = 0; i < n; i++) {
    step(i, i - 1);
  }

  SlideMatch match(int i) {
    final j = to[i];
    if (j == null) {
      final step = steps[i];
      if (step != null) return SlideMatch(step, SlideSure.unsure, like[i][step], true);
      // (gone, unless something is near enough that it may be it after all)
      var near = 0.0;
      for (var k = 0; k < m; k++) {
        if (!taken[k]) near = math.max(near, like[i][k]);
      }
      return SlideMatch(null, near >= slideFloor ? SlideSure.unsure : SlideSure.changed);
    }
    final v = like[i][j];
    final mine = near(i, j);
    var rival = false;
    for (var k = 0; k < m && !rival; k++) {
      if (k != j && like[i][k] >= slideFloor && near(i, k) > mine - slideMargin) rival = true;
    }
    final sure = v < slideChanged || rival || moved.contains(i) && v < 0.8 ? SlideSure.unsure : (v >= slideSame ? SlideSure.same : SlideSure.changed);
    return SlideMatch(j, sure, v);
  }

  return SlideMatching([for (var i = 0; i < n; i++) match(i)], [for (var j = 0; j < m; j++) !taken[j]]);
}
