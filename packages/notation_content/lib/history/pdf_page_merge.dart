/// Merging which pages a note from PDFs has: pages added, taken out, moved or edited on either side. No PDF is ever rewritten for it:
/// the result is a table of pages of the files the two sides have (see `NotePdfs`), so a page that only one side edited comes from
/// that side's file and every other page from the file it was in.
///
/// A page of one state is found in another by what is on it (its [PagePrint], and the drawings and boxes that are on it), never by its
/// number. Where that does not find it, it counts as taken out and another as added: ink is never moved to a page that may be another.
library;

import '../data/note_pdfs.dart';
import 'page_map.dart';

/// What a page of a PDF looks like: the same on a page that was moved or copied into another file, other on one that was edited.
class PagePrint {
  /// The page's size and everything that is drawn on it.
  final String hash;
  final String size;
  final Set<String> words;

  const PagePrint(this.hash, {this.size = '', this.words = const {}});

  static const blank = PagePrint('blank');

  /// Whether this can be [other] with its text edited: as big, and at least three quarters of the words the same. (Strict on purpose:
  /// two slides made from one template share much of their text, and a page taken for another would take its ink along.)
  bool similar(PagePrint other) {
    if (size != other.size || words.isEmpty || other.words.isEmpty) return false;
    final shared = words.intersection(other.words).length;
    return shared * 4 >= (words.length + other.words.length - shared) * 3;
  }
}

/// The pages one state of a note has.
class PageState {
  /// The files (their checksums) and, for every page of the note, what is on it.
  final List<String> files;
  final List<PdfPageRef> layout;

  /// One for every page in [layout].
  final List<PagePrint> prints;

  /// The things on each page, by `kind:id`, with what they are (without the number of the page).
  final Map<int, Map<String, String>> things;

  const PageState({required this.files, required this.layout, required this.prints, this.things = const {}});

  int get count => layout.length;
}

enum PageSource { ours, theirs }

class PageMergeResult {
  /// The files of the merged note: each is file number [file] of ours or theirs.
  final List<({PageSource from, int file})> files;

  /// The pages of the merged note, referring to [files].
  final List<PdfPageRef> layout;

  /// For every page of the merged note, the state it came from and the number it had there.
  final List<({PageSource from, int page})> sources;

  /// The numbers of the pages of the three states in the merged note; negative: the page is not in it.
  final PageMap map;

  /// The number each file of the three states has in [files], by its number there (for what names a file, such as a form field).
  final Map<int, int> baseFiles, oursFiles, theirsFiles;

  /// For a file in [files], the others that hold pages which took the place of pages of it (an edited page is in another file): what
  /// is filled into its form fields belongs to them too.
  final Map<int, Set<int>> siblingFiles;

  /// The pages of the base that one side took out and that stay, because the other side drew on them or edited them.
  final Set<int> oursGoneButKept, theirsGoneButKept;

  /// Both sides changed the pages in ways that cannot both be had: the order, or the same page edited differently.
  final bool conflict;

  /// What it does to our pages.
  final int added, removed, moved, edited;

  const PageMergeResult({
    required this.files,
    required this.layout,
    required this.sources,
    required this.map,
    required this.baseFiles,
    required this.oursFiles,
    required this.theirsFiles,
    this.siblingFiles = const {},
    this.oursGoneButKept = const {},
    this.theirsGoneButKept = const {},
    this.conflict = false,
    this.added = 0,
    this.removed = 0,
    this.moved = 0,
    this.edited = 0,
  });

  bool get changesOurs => added + removed + moved + edited > 0;
}

/// For each page of [side] that is a page of [base]: which.
Map<int, int> matchPages(PageState base, PageState side) {
  final out = <int, int>{}; // side -> base
  final taken = <int>{};
  Set<String> ids(PageState s, int page) => s.things[page]?.keys.toSet() ?? const {};
  int shared(int b, int s) => ids(base, b).intersection(ids(side, s)).length;
  bool sameRef(int b, int s) {
    final x = base.layout[b], y = side.layout[s];
    return !x.isBlank && !y.isBlank && x.page == y.page && base.files[x.file] == side.files[y.file];
  }

  void greedy(bool Function(int b, int s) can) {
    final pairs = <(int, int, int, int)>[]; // shared, same ref, distance, base * n + side
    for (var b = 0; b < base.count; b++) {
      if (taken.contains(b)) continue;
      for (var s = 0; s < side.count; s++) {
        if (out.containsKey(s) || !can(b, s)) continue;
        pairs.add((shared(b, s), sameRef(b, s) ? 1 : 0, (b - s).abs(), b * side.count + s));
      }
    }
    pairs.sort((x, y) {
      if (x.$1 != y.$1) return y.$1 - x.$1;
      if (x.$2 != y.$2) return y.$2 - x.$2;
      if (x.$3 != y.$3) return x.$3 - y.$3;
      return x.$4 - y.$4;
    });
    for (final p in pairs) {
      final b = p.$4 ~/ side.count, s = p.$4 % side.count;
      if (out.containsKey(s) || taken.contains(b)) continue;
      out[s] = b;
      taken.add(b);
    }
  }

  // the same page; then one that was edited but still has things that were on it
  greedy((b, s) => base.prints[b].hash == side.prints[s].hash);
  greedy((b, s) => shared(b, s) > 0);
  // then one that was edited, between the same pages as before
  final found = {for (final e in out.entries) e.value: e.key};
  var after = -1; // the side page of the last base page found
  var run = <int>[];
  void gap(int until) {
    final free = [for (var s = after + 1; s < until; s++) if (!out.containsKey(s)) s];
    if (free.length == run.length) {
      for (var i = 0; i < run.length; i++) {
        if (base.prints[run[i]].similar(side.prints[free[i]])) {
          out[free[i]] = run[i];
          taken.add(run[i]);
        }
      }
    }
    run = [];
  }

  for (var b = 0; b < base.count; b++) {
    final s = found[b];
    if (s == null) {
      run.add(b);
    } else {
      if (s > after) gap(s);
      run = [];
      after = s;
    }
  }
  gap(side.count);
  return out;
}

/// The pages of [ours] with what [theirs] did to those of [base]. [take]: whose way where both cannot be had. Without [apply] the pages
/// stay ours, and the result only says where the pages of [theirs] are in them.
PageMergeResult mergePages(PageState base, PageState ours, PageState theirs, {PageSource take = PageSource.ours, bool apply = true}) {
  final inOurs = matchPages(base, ours), inTheirs = matchPages(base, theirs);
  final oursOf = {for (final e in inOurs.entries) e.value: e.key}, theirsOf = {for (final e in inTheirs.entries) e.value: e.key};
  var conflict = false;

  bool edited(PageState side, int? s, int b) => s != null && side.prints[s].hash != base.prints[b].hash;
  bool touched(PageState side, int? s, int b) {
    if (s == null) return false;
    if (edited(side, s, b)) return true;
    final was = base.things[b] ?? const <String, String>{};
    return (side.things[s] ?? const <String, String>{}).entries.any((e) => was[e.key] != e.value);
  }

  // which pages of the base stay, and from whose file
  final from = <int, PageSource>{};
  final oursGone = <int>{}, theirsGone = <int>{};
  for (var b = 0; b < base.count; b++) {
    final o = oursOf[b], t = theirsOf[b];
    if (o == null && t == null) continue;
    if (o == null) {
      if (!touched(theirs, t, b)) continue;
      oursGone.add(b);
      from[b] = PageSource.theirs;
    } else if (t == null) {
      if (!touched(ours, o, b)) continue;
      theirsGone.add(b);
      from[b] = PageSource.ours;
    } else {
      final mine = edited(ours, o, b), other = edited(theirs, t, b);
      if (mine && other && ours.prints[o].hash != theirs.prints[t].hash) {
        conflict = true;
        from[b] = take;
      } else {
        from[b] = other && !mine ? PageSource.theirs : PageSource.ours;
      }
    }
  }

  // a note has a page: where every one was taken out by one side or the other, those of the side whose way is taken stay
  if (from.isEmpty && inOurs.length == ours.count && inTheirs.length == theirs.count) {
    conflict = true;
    final there = take == PageSource.ours ? oursOf : theirsOf;
    for (final b in there.keys) {
      from[b] = take;
      (take == PageSource.ours ? theirsGone : oursGone).add(b);
    }
  }

  // their order, where only they moved pages
  List<int> order(Map<int, int> of) => (from.keys.where(of.containsKey).toList()..sort((a, b) => of[a]!.compareTo(of[b]!)));
  bool reordered(List<int> list) {
    for (var i = 1; i < list.length; i++) {
      if (list[i] < list[i - 1]) return true;
    }
    return false;
  }

  final ourOrder = order(oursOf), theirOrder = order(theirsOf);
  var lead = PageSource.ours;
  if (reordered(theirOrder)) {
    if (!reordered(ourOrder)) {
      lead = PageSource.theirs;
    } else {
      final common = ourOrder.toSet().intersection(theirOrder.toSet());
      if (ourOrder.where(common.contains).join(',') != theirOrder.where(common.contains).join(',')) {
        conflict = true;
        lead = take;
      }
    }
  }
  final kept = [...lead == PageSource.ours ? ourOrder : theirOrder];
  for (final b in (from.keys.where((b) => !kept.contains(b)).toList()..sort())) {
    var at = 0;
    for (var i = 0; i < kept.length; i++) {
      if (kept[i] < b) at = i + 1;
    }
    kept.insert(at, b);
  }

  // the new pages of each side, by the page they come after (-1: before all)
  Map<int, List<int>> added(PageState side, Map<int, int> matched) {
    final out = <int, List<int>>{};
    var after = -1;
    for (var s = 0; s < side.count; s++) {
      final b = matched[s];
      if (b == null) {
        (out[after] ??= []).add(s);
      } else if (from.containsKey(b)) {
        after = b;
      }
    }
    return out;
  }

  final newOurs = added(ours, inOurs), newTheirs = added(theirs, inTheirs);
  // pages both added are one: they have the same things on them, or look the same with nothing on either
  final twin = <int, int>{}; // theirs -> ours
  final used = <int>{};
  Set<String> ids(PageState s, int page) => s.things[page]?.keys.toSet() ?? const {};
  for (final e in newTheirs.entries) {
    for (final t in e.value) {
      for (var o = 0; o < ours.count; o++) {
        if (inOurs.containsKey(o) || used.contains(o)) continue;
        final here = newOurs[e.key]?.contains(o) ?? false;
        final both = ids(ours, o).intersection(ids(theirs, t)).isNotEmpty;
        final alike = here && ours.prints[o].hash == theirs.prints[t].hash && (ids(ours, o).isEmpty || ids(theirs, t).isEmpty);
        if (both || alike) {
          twin[t] = o;
          used.add(o);
          break;
        }
      }
    }
  }

  final sources = <({PageSource from, int page})>[];
  final mapBase = <int, int>{}, mapOurs = <int, int>{}, mapTheirs = <int, int>{};
  void add(PageSource source, int page) => sources.add((from: source, page: page));
  void addNew(int anchor) {
    for (final o in newOurs.remove(anchor) ?? const <int>[]) {
      mapOurs[o] = sources.length;
      add(PageSource.ours, o);
    }
    for (final t in newTheirs.remove(anchor) ?? const <int>[]) {
      if (twin.containsKey(t)) continue;
      mapTheirs[t] = sources.length;
      add(PageSource.theirs, t);
    }
  }

  addNew(-1);
  for (final b in kept) {
    final o = oursOf[b], t = theirsOf[b];
    mapBase[b] = sources.length;
    if (o != null) mapOurs[o] = sources.length;
    if (t != null) mapTheirs[t] = sources.length;
    final source = from[b] == PageSource.theirs && t != null ? PageSource.theirs : (o != null ? PageSource.ours : PageSource.theirs);
    add(source, source == PageSource.ours ? o! : t!);
    addNew(b);
  }
  for (final e in twin.entries) {
    mapTheirs[e.key] = mapOurs[e.value]!;
  }

  // where theirs has every page that would come from our file, theirs is taken for them all: a page added or edited there is then
  // no reason for the note to hold two copies of the whole PDF
  if (apply && sources.any((s) => s.from == PageSource.theirs)) {
    final alike = <int, int>{}; // our page -> the same page of theirs
    for (final e in inOurs.entries) {
      final t = theirsOf[e.value];
      if (t != null && theirs.prints[t].hash == ours.prints[e.key].hash) alike[e.key] = t;
    }
    for (final e in twin.entries) {
      if (theirs.prints[e.key].hash == ours.prints[e.value].hash) alike[e.value] = e.key;
    }
    if (sources.every((s) => s.from == PageSource.theirs || alike.containsKey(s.page))) {
      for (var i = 0; i < sources.length; i++) {
        if (sources[i].from == PageSource.ours) sources[i] = (from: PageSource.theirs, page: alike[sources[i].page]!);
      }
    }
  }

  if (!apply) {
    // the pages stay as they are: where each of theirs is in ours
    sources
      ..clear()
      ..addAll([for (var o = 0; o < ours.count; o++) (from: PageSource.ours, page: o)]);
    mapOurs
      ..clear()
      ..addAll({for (var o = 0; o < ours.count; o++) o: o});
    mapBase
      ..clear()
      ..addAll({for (var b = 0; b < base.count; b++) if (oursOf[b] != null) b: oursOf[b]!});
    mapTheirs
      ..clear()
      ..addAll({
        for (var t = 0; t < theirs.count; t++)
          if (inTheirs[t] != null && oursOf[inTheirs[t]!] != null) t: oursOf[inTheirs[t]!]!,
        ...twin,
      });
    // (what is on a page they took out and we have is still there: they did not erase it, as far as the pages stay ours)
    oursGone.clear();
    theirsGone
      ..clear()
      ..addAll([for (final b in oursOf.keys) if (!theirsOf.containsKey(b)) b]);
  }

  // a page that is not in the result has a number no page has, the same for every side that had it
  for (var b = 0; b < base.count; b++) {
    final gone = -(1 + b);
    mapBase.putIfAbsent(b, () => gone);
  }
  for (var o = 0; o < ours.count; o++) {
    mapOurs.putIfAbsent(o, () => inOurs[o] == null ? -(100000 + o) : -(1 + inOurs[o]!));
  }
  for (var t = 0; t < theirs.count; t++) {
    mapTheirs.putIfAbsent(t, () => inTheirs[t] == null ? -(200000 + t) : -(1 + inTheirs[t]!));
  }

  // the files, ours first
  PageState of(PageSource s) => s == PageSource.ours ? ours : theirs;
  final files = <({PageSource from, int file})>[];
  final sums = <String>[];
  int fileOf(PageSource source, int file) {
    final sum = of(source).files[file];
    final i = sums.indexOf(sum);
    if (i >= 0) return i;
    sums.add(sum);
    files.add((from: source, file: file));
    return sums.length - 1;
  }

  final needed = {
    for (final s in sources)
      if (!of(s.from).layout[s.page].isBlank) (s.from, of(s.from).layout[s.page].file),
  };
  for (final side in PageSource.values) {
    for (var f = 0; f < of(side).files.length; f++) {
      if (needed.contains((side, f))) fileOf(side, f);
    }
  }
  final layout = <PdfPageRef>[];
  final seen = <PdfPageRef>{};
  for (final s in sources) {
    final ref = of(s.from).layout[s.page];
    var next = ref.isBlank ? const PdfPageRef.blank() : PdfPageRef(fileOf(s.from, ref.file), ref.page);
    // (a table holds no page of a file twice: two that are the same file's same page are kept in two copies of it)
    if (!next.isBlank && !seen.add(next)) {
      sums.add('${sums[next.file]}#${sums.length}');
      files.add((from: s.from, file: ref.file));
      next = PdfPageRef(files.length - 1, ref.page);
      seen.add(next);
    }
    layout.add(next);
  }

  // where the files of each state went: the file most of its pages are in now, else the same file
  final siblings = <int, Set<int>>{};
  Map<int, int> followed(PageState side, Map<int, int> pages) {
    final out = <int, int>{};
    for (var f = 0; f < side.files.length; f++) {
      final same = sums.indexOf(side.files[f]);
      final votes = <int, int>{};
      for (var p = 0; p < side.count; p++) {
        if (side.layout[p].file != f) continue;
        final at = pages[p] ?? -1;
        if (at >= 0 && !layout[at].isBlank) votes[layout[at].file] = (votes[layout[at].file] ?? 0) + 1;
      }
      if (votes.isEmpty) {
        if (same >= 0) out[f] = same;
        continue;
      }
      var best = votes.entries.first;
      for (final v in votes.entries) {
        if (v.value > best.value || (v.value == best.value && v.key == same)) best = v;
      }
      out[f] = best.key;
      (siblings[best.key] ??= {}).addAll(votes.keys.where((k) => k != best.key));
    }
    return out;
  }

  // what it does to our pages
  var newPages = 0, contents = 0;
  final places = <int>[];
  for (var i = 0; i < sources.length; i++) {
    final s = sources[i];
    final mine = s.from == PageSource.ours ? s.page : null;
    final there = mine ?? [for (final e in mapOurs.entries) if (e.value == i) e.key].firstOrNull;
    if (there == null) {
      newPages++;
    } else {
      places.add(there);
      if (of(s.from).prints[s.page].hash != ours.prints[there].hash) contents++;
    }
  }
  return PageMergeResult(
    files: files,
    layout: layout,
    sources: sources,
    map: PageMap(mapBase, mapOurs, mapTheirs),
    baseFiles: followed(base, mapBase),
    oursFiles: followed(ours, mapOurs),
    theirsFiles: followed(theirs, mapTheirs),
    siblingFiles: siblings,
    oursGoneButKept: oursGone,
    theirsGoneButKept: theirsGone,
    conflict: apply && conflict,
    added: newPages,
    removed: ours.count - places.length,
    moved: places.length - _longestRising(places),
    edited: contents,
  );
}

/// How many of [list] can stay where they are while the others are moved around them.
int _longestRising(List<int> list) {
  final ends = <int>[];
  for (final x in list) {
    var i = 0;
    while (i < ends.length && ends[i] < x) {
      i++;
    }
    if (i == ends.length) {
      ends.add(x);
    } else {
      ends[i] = x;
    }
  }
  return ends.length;
}
