/// Where what the study features keep by page number is now.
///
/// Cards, evidence, cited places, quiz questions and the parts of a study plan say a page by its number. Pages move; the rows mostly cannot
/// (evidence is never changed, and a changed card would travel to the other devices as a changed card). So every change of the pages of a note
/// is kept as a [PageMove], only ever added, and the page something is on *now* is worked out from the page it was written with and the moves
/// made after it. Everything that does that is here: pure, no database.
library;

/// One change of the pages of a note.
class PageMove {
  final String id;
  final String noteId;

  /// When it was made, in milliseconds. Everything written before it is older, everything written after it (on a device that has it) newer.
  final int at;

  /// Where the pages `0..n-1` went (null: the page is gone); empty for one that [undoes] another.
  final List<int?> to;

  /// By how much the pages after those moved.
  final int delta;

  /// The move this one takes back (undo, or redo of an undo): its map is that one's, turned round.
  final String? undoes;

  /// The move this one says never happened, for anything: the pages it gave did not survive a sync (see [PageMoves.lost]).
  final String? voids;

  /// Made because somebody changed the pages in a live session: when it is the same as one made on another of the person's devices at about
  /// the same time, it is that one.
  final bool live;

  const PageMove({required this.id, required this.noteId, required this.at, this.to = const [], this.delta = 0, this.undoes, this.voids, this.live = false});

  /// The move that gives page `i` of [count] pages the page `page(i)`.
  factory PageMove.of({required String id, required String noteId, required int at, required int count, required int? Function(int page) page, bool live = false}) {
    final to = [for (var i = 0; i < count; i++) page(i)];
    final next = page(count);
    return PageMove(id: id, noteId: noteId, at: at, to: to, delta: next != null ? next - count : to.whereType<int>().length - count, live: live);
  }

  /// Whether nothing moves.
  bool get isIdentity => undoes == null && voids == null && delta == 0 && [for (var i = 0; i < to.length; i++) to[i] == i].every((same) => same);

  int? forward(int page) => page < to.length ? to[page] : page + delta;

  int? backward(int page) {
    final i = to.indexOf(page);
    if (i >= 0) return i;
    return page >= to.length + delta && page - delta >= to.length ? page - delta : null;
  }

  Map<String, Object?> dataJson() => voids != null ? {'x': voids} : {if (undoes == null) 'to': to, if (undoes == null) 'd': delta, 'u': ?undoes, if (live) 'l': 1};

  /// Null: not a move.
  static PageMove? fromJson(String id, String noteId, int at, Object? data) {
    if (data is! Map) return null;
    final undoes = data['u'], to = data['to'], delta = data['d'], voids = data['x'];
    if (voids != null) return voids is String && voids.isNotEmpty ? PageMove(id: id, noteId: noteId, at: at, voids: voids) : null;
    if (undoes != null) return undoes is String && undoes.isNotEmpty ? PageMove(id: id, noteId: noteId, at: at, undoes: undoes, live: data['l'] == 1) : null;
    if (to is! List || delta is! int || delta < -to.length || delta > 100000) return null;
    if (to.any((p) => p != null && (p is! int || p < 0))) return null;
    return PageMove(id: id, noteId: noteId, at: at, to: [for (final p in to) p as int?], delta: delta, live: data['l'] == 1);
  }
}

/// How far apart two devices' records of the same change of a live session can be.
const Duration sameLiveMove = Duration(minutes: 10);

typedef _Step = ({int? Function(int page) forward, int? Function(int page) backward, int delta});

/// The moves of one note, in the order they were made.
class PageMoves {
  static const empty = PageMoves._([], {});

  final List<PageMove> _moves;
  final Map<String, PageMove> _byId;

  const PageMoves._(this._moves, this._byId);

  factory PageMoves(Iterable<PageMove> moves) {
    final given = moves.toList();
    final voided = {for (final m in given) ?m.voids};
    final all = [for (final m in given) if (m.voids == null && !voided.contains(m.id)) m]
      ..sort((a, b) {
        final c = a.at.compareTo(b.at);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
    if (all.isEmpty) return empty;
    final byId = {for (final m in all) m.id: m};
    final out = PageMoves._(all, byId);
    // (a change of a live session that another of the person's devices wrote down too counts once)
    final taken = <String>{};
    final twice = <String>{};
    for (final m in all.where((m) => m.live)) {
      final other = all.where((o) => !o.live && !taken.contains(o.id) && (o.at - m.at).abs() <= sameLiveMove.inMilliseconds && out._same(o, m)).firstOrNull;
      if (other == null) continue;
      taken.add(other.id);
      twice.add(m.id);
    }
    return twice.isEmpty ? out : PageMoves._([for (final m in all) if (!twice.contains(m.id)) m], byId);
  }

  bool get isEmpty => _moves.isEmpty;

  List<PageMove> get moves => List.unmodifiable(_moves);

  /// When the last one was made; 0: there is none.
  int get latest => _moves.isEmpty ? 0 : _moves.last.at;

  _Step _step(PageMove m, [int depth = 0]) {
    final undoes = m.undoes;
    if (undoes == null) return (forward: m.forward, backward: m.backward, delta: m.delta);
    final of = _byId[undoes];
    // (the one it takes back has not come from the other device: nothing is known to take back)
    if (of == null || depth > _byId.length) return (forward: _stay, backward: _stay, delta: 0);
    final s = _step(of, depth + 1);
    return (forward: s.backward, backward: s.forward, delta: -s.delta);
  }

  static int? _stay(int page) => page;

  bool _same(PageMove a, PageMove b) {
    final x = _step(a), y = _step(b);
    if (x.delta != y.delta) return false;
    final n = [a.to.length, b.to.length, _byId[a.undoes]?.to.length ?? 0, _byId[b.undoes]?.to.length ?? 0].reduce((m, v) => v > m ? v : m);
    for (var i = 0; i <= n; i++) {
      if (x.forward(i) != y.forward(i)) return false;
    }
    return true;
  }

  /// The page that was [page] at the time [since] is now; null: it is gone (and also for [page] null, which is the note as a whole).
  int? current(int? page, int since) {
    if (page == null || _moves.isEmpty) return page;
    int? now = page;
    // the move that took the page away, and where the page was then: taking that move back brings it back
    String? goneBy;
    var was = page;
    // (a move taken back again right away changed nothing: two pages that it made into one are two again, each where it was)
    final made = <PageMove>[];
    for (final m in _moves) {
      if (m.at <= since) continue;
      if (made.isNotEmpty && m.undoes == made.last.id) {
        made.removeLast();
      } else {
        made.add(m);
      }
    }
    for (final m in made) {
      if (goneBy != null) {
        if (m.undoes == goneBy) {
          now = was;
          goneBy = null;
        }
        continue;
      }
      final next = _step(m).forward(now!);
      if (next == null) {
        goneBy = m.id;
        was = now;
      }
      now = next;
    }
    return now;
  }

  /// Where the run of pages [from]..[to] (both included) of the time [since] is now: from the first to the last of its pages, so that a
  /// page put in among them is part of it. A page that was taken far away from the others is left out. Null: all of them are gone.
  (int, int)? range(int from, int to, int since) {
    final pages = <int>{for (var p = from; p <= to; p++) ?current(p, since)}.toList()..sort();
    if (pages.isEmpty) return null;
    var added = 0;
    for (final m in _moves) {
      if (m.at > since && _step(m).delta > 0) added += _step(m).delta;
    }
    if (pages.last - pages.first + 1 - pages.length <= added + 2) return (pages.first, pages.last);
    var best = (pages.first, pages.first), most = 0, start = 0;
    for (var i = 1; i <= pages.length; i++) {
      if (i < pages.length && pages[i] - pages[i - 1] <= 2) continue;
      if (i - start > most) {
        most = i - start;
        best = (pages[start], pages[i - 1]);
      }
      start = i;
    }
    return best;
  }

  /// The moves a note does not have any more, after a sync put other pages in place of the ones it had here: the last ones, as
  /// many as have to be taken back for what was on page `here[thing]` to be on the page `now[thing]` it is on now. [hereCount] and
  /// [nowCount] are the pages the note had and has. None when nothing speaks for taking any back.
  List<PageMove> lost({required Map<String, int> here, required Map<String, int> now, required int hereCount, required int nowCount}) {
    final made = inForceSince(0);
    var best = 0, most = -1;
    for (var k = 0; k <= made.length; k++) {
      final back = made.sublist(made.length - k).reversed.map(_step).toList();
      var score = 0;
      for (final e in here.entries) {
        final there = now[e.key];
        if (there == null) continue;
        int? page = e.value;
        for (final s in back) {
          if (page == null) break;
          page = s.backward(page);
        }
        if (page == there) score += 2;
      }
      if (hereCount - back.fold<int>(0, (n, s) => n + s.delta) == nowCount) score++;
      if (score > most) (best, most) = (k, score);
    }
    return made.sublist(made.length - best);
  }

  /// The moves made after [time] that are still in force (not taken back since), oldest first: taking them back, the last one first,
  /// gives the pages the order they had at [time].
  List<PageMove> inForceSince(int time) {
    final out = <PageMove>[];
    for (final m in _moves) {
      if (m.at <= time) continue;
      if (out.isNotEmpty && m.undoes == out.last.id) {
        out.removeLast();
      } else {
        out.add(m);
      }
    }
    return out;
  }
}

/// Where each page of [before] is in [after], for when only the two orders are known. A page is named by any value that is the same in
/// both; null is a blank page, and the blank pages are taken in their order.
int? Function(int page) pageMapBetween(List<Object?> before, List<Object?> after) {
  final used = <int>{};
  final to = <int?>[];
  for (final page in before) {
    int? found;
    for (var i = 0; i < after.length; i++) {
      if (after[i] == page && !used.contains(i)) {
        found = i;
        break;
      }
    }
    if (found != null) used.add(found);
    to.add(found);
  }
  return (i) => i < to.length ? to[i] : i + after.length - before.length;
}

/// Where each page went by a merge of history: [to] is the number each page that had something to it has in the result (negative: the
/// page is not in it). The pages after the last of those move with it.
int? Function(int page) pageMapOf(Map<int, int> to) {
  if (to.isEmpty) return (i) => i;
  var last = 0, shift = 0;
  for (final e in to.entries) {
    if (e.key >= last && e.value >= 0) (last, shift) = (e.key, e.value - e.key);
  }
  final end = to.keys.reduce((a, b) => a > b ? a : b);
  return (i) {
    final at = to[i];
    if (at != null) return at < 0 ? null : at;
    return i <= end ? null : i + shift;
  };
}
