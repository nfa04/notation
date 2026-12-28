/// What a note's pages are after the slides of one of its PDFs were replaced: pure.
///
/// The new slides come in the order of the new file. Everything else of the note (pages of other files, notebook pages, old slides that
/// are kept) stays after the slide it followed.
library;

/// One page of the note after the replacing: slide [slide] of the new file, or page [page] of the note as it is now.
typedef ReplaceItem = ({int? slide, int? page});

class SlideReplacePlan {
  final List<ReplaceItem> items;

  /// Where page `i` of the note went; a page that is in no entry is gone.
  final Map<int, int> to;

  /// The pages of the note (numbered as before) that are old slides which stay.
  final List<int> keptOld;

  /// How many pages the note had.
  final int count;

  const SlideReplacePlan(this.items, this.to, this.keptOld, this.count);

  /// Where page [page] is now (null: gone); pages after the last move with the end.
  int? page(int page) => page < count ? to[page] : page + items.length - count;
}

/// [count]: the pages the note has. [slideOf]: for those that are pages of the file replaced, which page of it. [choice]: for each
/// page of that file, the page of the new file it is now (null: none). [stuff]: the pages of the note with something of the person's
/// on them. [slides]: how many pages the new file has.
SlideReplacePlan planReplacement({
  required int count,
  required Map<int, int> slideOf,
  required List<int?> choice,
  required Set<int> stuff,
  required int slides,
}) {
  int? now(int k) {
    final i = slideOf[k];
    return i == null || i >= choice.length ? null : choice[i];
  }

  // (a slide the person took out of the note stays out, in its new form too)
  final shown = {for (final i in slideOf.values) i};
  final here = <int>{for (var k = 0; k < count; k++) ?now(k)};
  final hidden = <int>{for (var i = 0; i < choice.length; i++) if (!shown.contains(i)) ?choice[i]}.difference(here);

  // what is not a new slide, by the new slide it follows (-1: first; [slides]: last)
  final after = <int, List<int>>{};
  final keptOld = <int>[];
  var lastSlidePage = -1;
  for (var k = 0; k < count; k++) {
    if (now(k) != null) lastSlidePage = k;
  }
  var anchor = -1;
  for (var k = 0; k < count; k++) {
    final j = now(k);
    if (j != null) {
      anchor = j;
      continue;
    }
    final old = slideOf.containsKey(k);
    if (old && !stuff.contains(k)) continue;
    if (old) keptOld.add(k);
    (after[!old && k > lastSlidePage && lastSlidePage >= 0 ? slides : anchor] ??= []).add(k);
  }

  final items = <ReplaceItem>[];
  final to = <int, int>{};
  void put(int at) {
    for (final k in after[at] ?? const <int>[]) {
      to[k] = items.length;
      items.add((slide: null, page: k));
    }
  }

  put(-1);
  final placed = <int, int>{};
  for (var j = 0; j < slides; j++) {
    if (!hidden.contains(j)) {
      placed[j] = items.length;
      items.add((slide: j, page: null));
    }
    put(j);
  }
  put(slides);
  for (var k = 0; k < count; k++) {
    final j = now(k);
    if (j != null && placed[j] != null) to[k] = placed[j]!;
  }
  return SlideReplacePlan(items, to, keptOld, count);
}
