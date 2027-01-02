import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../editor/rich_text_controller.dart';
import 'package:notation_content/models/rich_text.dart';

/// What the assistant changed in the open note and the person has not yet kept or taken back: the marks on the page and the bar that
/// steps through them are drawn from this. It is of this session only: nothing of it is saved, synced, exported or read.

/// [added] is new text, [removed] text that went; [formatted] the same words looking otherwise.
enum AgentChangeKind { reworded, added, removed, formatted, title, page, box, drawing }

/// What came of taking a change back: [changed] the person changed it since (it stays as it is), [impossible] it cannot be taken back
/// on its own.
enum AgentUndo { done, changed, impossible }

/// One change that is open.
abstract class AgentChange {
  AgentChangeKind get kind;

  /// What the step that made it (the last one, where more than one did) was about to do, as the person was told it.
  String summary;

  /// Every step that had a part in it.
  final Set<String> steps = {};

  /// The requests of the person that had a part in it (see [AgentChanges.turn]), counted from 1.
  final Set<int> turns = {};

  AgentChange(this.summary) {
    steps.add(summary);
  }
}

/// A place in a text of the note. [start] and [end] go along with what is typed before, in and after it.
class AgentTextChange extends AgentChange {
  final RichInlineTextController text;
  int start, end;

  /// What was there before the assistant came, and what it left there.
  final String before, after;

  /// How this place was between the last request that had a part in it and the ones before, with the changes of those that were open in it
  /// (and where in it they were): what taking back only that last request leaves. Null when one request made all of it.
  ({String text, List<TextSpanAttribute> spans, List<(AgentTextChange, int, int)> open})? between;

  /// The formatting of [before] and of [after], counted from the start of each.
  final List<TextSpanAttribute> beforeSpans, afterSpans;

  @override
  final AgentChangeKind kind;

  AgentTextChange(super.summary, {required this.text, required this.start, required this.end, required this.before, required this.after, required this.beforeSpans, required this.afterSpans, required this.kind});

  bool _holds(String words, List<TextSpanAttribute> spans, int from, int to) =>
      from >= 0 && to <= text.text.length && from <= to && text.text.substring(from, to) == words && sameFormatting(spansWithin(text.attributes, from, to), spans);

  /// Whether what the assistant left is still there, unchanged.
  bool get intact => _holds(after, afterSpans, start, end);

  /// Whether what was there before is there again (the undo of the note did it).
  bool get takenBack => _holds(before, beforeSpans, start, end);
}

/// A change that is not a stretch of text: the title, the pages, a text box or picture, a drawing. What it takes to know whether it is
/// still there, and to take it back, is given by whoever made it.
class AgentOtherChange extends AgentChange {
  @override
  final AgentChangeKind kind;

  /// Whether the change is in the note as the assistant made it, and whether what was there before is there again.
  final bool Function() applied, reverted;

  /// Takes it back; null: it cannot be on its own.
  final void Function()? revert;

  /// It is taken back with the undo of the note, which only goes while nothing was done since.
  final bool byNoteUndo;

  /// The page it is on (-1: none, as the title).
  final int page;

  /// The thing itself, for whoever draws the mark (a text box, a picture, the strokes); null: none.
  final Object? target;

  /// What it is a change of: a later one of the same is one change with it, from what was there first; null: it stands alone.
  final Object? key;

  AgentOtherChange(super.summary, {required this.kind, required this.applied, required this.reverted, this.revert, this.byNoteUndo = false, this.page = -1, this.target, this.key});
}

class AgentChanges extends ChangeNotifier {
  /// How the open changes are put in order after a step (the order they are stepped through); null: as they came.
  int Function(AgentChange a, AgentChange b)? order;

  final List<AgentChange> _open = [];

  /// Places where a later request took out again what an earlier one had done: the note is there as it was at first, so there is nothing to
  /// show, but taking back that later request brings the earlier one's back (see [AgentTextChange.between]).
  final List<AgentTextChange> _hidden = [];

  void _add(AgentTextChange c) => (c.before == c.after && sameFormatting(c.beforeSpans, c.afterSpans) ? _hidden : _open).add(c);

  /// What the steps from now on belong to (the request of the person that is worked on); null: each step stands alone.
  Object? turn;
  Object? _turnSeen;
  int _turnNo = 0;

  /// The requests whose changes were taken back with [undoLast]: the next goes to the one before.
  final Set<int> _turnsUndone = {};

  /// Taken back by the undo of the note: the redo brings them back.
  final List<AgentChange> _gone = [];

  int _current = 0;

  /// Whether a text is still in the note (a box that was taken out is not); null: all are.
  bool Function(RichInlineTextController text)? there;

  List<AgentChange> get open => _open;
  bool get isEmpty => _open.isEmpty;
  int get current => _open.isEmpty ? -1 : _current.clamp(0, _open.length - 1);
  AgentChange? get now => _open.isEmpty ? null : _open[current];

  /// The texts that have a change (open or taken back): their positions are followed.
  final Map<RichInlineTextController, ({String text, VoidCallback listener})> _watched = {};

  Map<RichInlineTextController, ({String text, List<TextSpanAttribute> spans})>? _was;
  Map<AgentTextChange, (int, int)> _wasAt = {};
  List<AgentOtherChange> _wasApplied = const [];
  bool _reconcileDue = false;
  bool _disposed = false;

  /// Looks at the texts before a step of the assistant changes them.
  void begin(Iterable<RichInlineTextController> texts) {
    reconcile();
    _was = {
      for (final c in texts) c: (text: c.text, spans: [for (final a in c.attributes) a.copy()]),
    };
    _wasAt = {for (final c in [..._open.whereType<AgentTextChange>(), ..._hidden]) c: (c.start, c.end)};
    _wasApplied = [for (final c in _open.whereType<AgentOtherChange>()) if (c.applied()) c];
  }

  /// The step is done: what differs from [begin] is added to the open changes. [others] are what is not text.
  void record(String summary, Iterable<RichInlineTextController> texts, {List<AgentOtherChange> others = const []}) {
    final was = _was;
    _was = null;
    if (was == null) return;
    final request = turn == null || !identical(turn, _turnSeen) ? _turnNo + 1 : _turnNo;
    var last = <AgentChange>[];
    for (final c in texts) {
      final before = was[c];
      if (before == null) continue;
      last.addAll(_recordText(summary, c, before.text, before.spans, request));
    }
    for (var o in others) {
      final old = o.key == null ? null : _wasApplied.where((c) => c.key == o.key && _open.contains(c)).firstOrNull;
      if (old != null) {
        _open.remove(old);
        final later = o;
        o = AgentOtherChange(summary,
            kind: old.kind, applied: later.applied, reverted: old.reverted, revert: old.revert, page: later.page, target: later.target ?? old.target, key: later.key)
          ..steps.addAll(old.steps)
          ..turns.addAll(old.turns);
        if (o.reverted()) continue; // (the assistant took it back itself)
      }
      _open.add(o);
      last.add(o);
    }
    _wasAt = {};
    _wasApplied = const [];
    _watch();
    final order = this.order;
    if (order != null) _open.sort(order);
    if (last.isNotEmpty) {
      if (turn == null || !identical(turn, _turnSeen)) _turnNo++;
      _turnSeen = turn;
      for (final c in last) {
        c.turns.add(_turnNo);
      }
      // (the one furthest down of what was just done)
      _current = last.map(_open.indexOf).fold(0, math.max);
    }
    notifyListeners();
  }

  List<AgentChange> _recordText(String summary, RichInlineTextController c, String was, List<TextSpanAttribute> wasSpans, int request) {
    final now = c.text;
    final places = _placesChanged(was, now);
    // the same words looking otherwise, in the stretches between
    final formats = <_Hunk>[];
    var a = 0, b = 0;
    for (final h in [...places, _Hunk(was.length, was.length, now.length, now.length)]) {
      for (final r in _formatRuns(wasSpans, c.attributes, a, b, h.a0 - a)) {
        formats.add(_Hunk(a + r.$1, a + r.$2, b + r.$1, b + r.$2));
      }
      a = h.a1;
      b = h.b1;
    }
    final hunks = [...places, ...formats]..sort((x, y) => x.a0.compareTo(y.a0));
    final olds = <(AgentTextChange, int, int)>[];
    for (final e in _wasAt.entries) {
      if (!identical(e.key.text, c) || !(_open.contains(e.key) || _hidden.contains(e.key))) continue;
      final (s, t) = e.value;
      olds.add((e.key, s, t));
    }
    if (hunks.isEmpty) return const [];

    int shift(int upTo) => hunks.where((h) => h.a1 <= upTo).fold<int>(0, (n, h) => n + (h.b1 - h.b0) - (h.a1 - h.a0));

    // intervals of the old text that belong together: what was just changed, and what was open there already
    final items = <(int, int, _Hunk?, AgentTextChange?)>[
      for (final h in hunks) (h.a0, h.a1, h, null),
      for (final (o, s, t) in olds) (s, t, null, o),
    ]..sort((x, y) => x.$1 != y.$1 ? x.$1.compareTo(y.$1) : x.$2.compareTo(y.$2));
    final clusters = <({int from, int to, List<_Hunk> hunks, List<(AgentTextChange, int, int)> olds})>[];
    var from = 0, to = -1;
    var inHunks = <_Hunk>[];
    var inOlds = <(AgentTextChange, int, int)>[];
    void close() {
      if (to >= 0) clusters.add((from: from, to: to, hunks: inHunks, olds: inOlds));
    }

    for (final (s, t, h, o) in items) {
      final joins = to >= 0 && (s <= to || was.substring(to, s).replaceAll(' ', '').isEmpty);
      if (!joins) {
        close();
        from = s;
        to = t;
        inHunks = [];
        inOlds = [];
      } else {
        to = math.max(to, t);
      }
      if (h != null) inHunks.add(h);
      if (o != null) inOlds.add((o, s, t));
    }
    close();

    final made = <AgentChange>[];
    for (final k in clusters) {
      if (k.hunks.isEmpty) {
        // (nothing of this step is in it: it moved, no more)
        for (final (o, s, t) in k.olds) {
          o
            ..start = s + shift(s)
            ..end = t + shift(s);
        }
        continue;
      }
      // what the person changed since is no longer the assistant's to take back: the new change begins with their words
      final kept = [for (final (o, s, t) in k.olds) if (was.substring(s, t) == o.after && sameFormatting(spansWithin(wasSpans, s, t), o.afterSpans)) (o, s, t)];
      for (final (o, _, _) in k.olds) {
        _open.remove(o);
        _hidden.remove(o);
      }
      kept.sort((x, y) => x.$2.compareTo(y.$2));
      // what was there before any of it, or ([between]) before this request came to it
      ({String text, List<TextSpanAttribute> spans, List<(AgentTextChange, int, int)> open}) stretch({required bool between}) {
        final words = StringBuffer(), spans = <TextSpanAttribute>[], open = <(AgentTextChange, int, int)>[];
        void put(String text, Iterable<TextSpanAttribute> own) {
          for (final a in own) {
            spans.add(a.moved(a.start + words.length, a.end + words.length));
          }
          words.write(text);
        }

        var at = k.from;
        for (final (o, s, t) in kept) {
          if (s < at) continue;
          put(was.substring(at, s), spansWithin(wasSpans, at, s));
          final middle = between && o.turns.contains(request) ? o.between : null;
          if (between && !o.turns.contains(request)) {
            open.add((o, words.length, words.length + o.after.length));
            put(o.after, o.afterSpans);
          } else if (middle != null) {
            open.addAll([for (final (x, a, b) in middle.open) (x, words.length + a, words.length + b)]);
            put(middle.text, middle.spans);
          } else {
            put(o.before, o.beforeSpans);
          }
          at = t;
        }
        put(was.substring(at, k.to), spansWithin(wasSpans, at, k.to));
        return (text: words.toString(), spans: _merged(spans), open: open);
      }

      final first = stretch(between: false), middle = stretch(between: true);
      // (what was put in right at its start is part of it, not before it)
      final ahead = hunks.where((h) => h.a1 <= k.from && !k.hunks.contains(h)).fold<int>(0, (n, h) => n + (h.b1 - h.b0) - (h.a1 - h.a0));
      final b0 = k.from + ahead;
      final b1 = k.to + ahead + k.hunks.fold<int>(0, (n, h) => n + (h.b1 - h.b0) - (h.a1 - h.a0));
      final after = now.substring(b0, b1);
      final afterSpans = spansWithin(c.attributes, b0, b1);
      final old = first.text, merged = first.spans;
      if (old == after && sameFormatting(merged, afterSpans) && middle.open.isEmpty) continue;
      // (this request took out again what it had done here: what the ones before did is open as it was)
      if (middle.open.isNotEmpty && middle.text == after && sameFormatting(middle.spans, afterSpans)) {
        for (final (o, from, to) in middle.open) {
          _add(o
            ..start = b0 + from
            ..end = b0 + to);
        }
        continue;
      }
      final change = AgentTextChange(summary, text: c, start: b0, end: b1, before: old, after: after, beforeSpans: merged, afterSpans: afterSpans, kind: _kindOf(old, after));
      if (middle.open.isNotEmpty) change.between = middle;
      for (final (o, _, _) in kept) {
        change.steps.addAll(o.steps);
        change.turns.addAll(o.turns);
      }
      _add(change);
      made.add(change);
    }
    return made;
  }

  static final _marks = RegExp(r'[*_~`=^#>]|^\s*(?:[-+]|\d+\.)\s|\s+', multiLine: true);

  static AgentChangeKind _kindOf(String before, String after) {
    if (before.trim().isEmpty && after.trim().isNotEmpty) return AgentChangeKind.added;
    if (after.trim().isEmpty && before.trim().isNotEmpty) return AgentChangeKind.removed;
    if (before == after || before.replaceAll(_marks, '') == after.replaceAll(_marks, '')) return AgentChangeKind.formatted;
    return AgentChangeKind.reworded;
  }

  // ---- what the person does

  /// The next one ([by] 1) or the one before (-1), round at the ends.
  void step(int by) {
    if (_open.isEmpty) return;
    _current = (current + by) % _open.length;
    notifyListeners();
  }

  void show(AgentChange change) {
    final at = _open.indexOf(change);
    if (at < 0 || at == _current) return;
    _current = at;
    notifyListeners();
  }

  void keep(AgentChange change) {
    final at = _open.indexOf(change);
    if (at < 0) return;
    _open.removeAt(at);
    _settled(at);
  }

  void keepAll() {
    _open.clear();
    _hidden.clear();
    _gone.clear();
    _current = 0;
    _watch();
    notifyListeners();
  }

  /// Puts [words] with their formatting [own] in the place of what is at [start, end) of [text].
  static void _putBack(RichInlineTextController text, int start, int end, String words, List<TextSpanAttribute> own) {
    final to = start + words.length;
    text.replaceRanges([(start: start, end: end, text: words)]);
    final spans = <TextSpanAttribute>[];
    for (final a in text.attributes) {
      if (a.end <= start || a.start >= to) {
        spans.add(a);
        continue;
      }
      if (a.start < start) spans.add(a.moved(a.start, start));
      if (a.end > to) spans.add(a.moved(to, a.end));
    }
    spans.addAll([for (final a in own) a.moved(a.start + start, a.end + start)]);
    final merged = _merged(spans);
    text.attributes
      ..clear()
      ..addAll(merged);
    text.attributesChanged();
  }

  /// Takes [change] back and leaves everything typed elsewhere alone; nothing is done when it was changed since.
  AgentUndo undo(AgentChange change) {
    final at = _open.indexOf(change);
    if (at < 0) return AgentUndo.done;
    switch (change) {
      case AgentTextChange c:
        if (!c.intact || !(there?.call(c.text) ?? true)) return AgentUndo.changed;
        _open.removeAt(at);
        _putBack(c.text, c.start, c.end, c.before, c.beforeSpans);
      case AgentOtherChange o:
        if (o.revert == null) return AgentUndo.impossible;
        if (!o.applied()) return o.byNoteUndo ? AgentUndo.impossible : AgentUndo.changed;
        _open.removeAt(at);
        o.revert!();
    }
    _settled(at);
    return AgentUndo.done;
  }

  /// Takes back all it can; says how many stay.
  int undoAll() {
    // (what the undo of the note takes back goes first, before there is another step after it)
    final changes = [..._open.reversed.where((c) => c is AgentOtherChange && c.byNoteUndo), ..._open.reversed.where((c) => !(c is AgentOtherChange && c.byNoteUndo))];
    var stay = 0;
    for (final c in changes) {
      if (undo(c) != AgentUndo.done) stay++;
    }
    return stay;
  }

  /// Takes back what the last request did to [c], where earlier ones had a part in it too: what those left is there again, and is open.
  AgentUndo _undoToBetween(AgentTextChange c) {
    final between = c.between;
    if (between == null || !c.intact || !(there?.call(c.text) ?? true)) return AgentUndo.changed;
    final at = _open.indexOf(c), s = c.start;
    if (at < 0) {
      _hidden.remove(c);
    } else {
      _open.removeAt(at);
    }
    _putBack(c.text, s, c.end, between.text, between.spans);
    for (final (o, a, b) in between.open) {
      _add(o
        ..start = s + a
        ..end = s + b);
    }
    final order = this.order;
    if (order != null) _open.sort(order);
    _settled(math.max(at, 0));
    return AgentUndo.done;
  }

  /// Takes back everything that is still open, whichever request did it, and says how much as [undoLast] does.
  ({int undone, int stay, int mixed}) undoEverything() {
    final open = _open.length, stay = undoAll();
    _hidden.clear();
    return (undone: open - stay, stay: stay, mixed: 0);
  }

  /// Forgets what [begin] looked at: the step that was started is not recorded.
  void abandon() {
    _was = null;
    _wasAt = {};
    _wasApplied = const [];
  }

  /// Takes back what the last request that changed something did, and says how much: [undone] places, [stay] that were changed since
  /// or cannot be taken back on their own, and [mixed] that an earlier request had a part in too, where what was there between is not known.
  ({int undone, int stay, int mixed}) undoLast() {
    var at = _turnNo;
    while (_turnsUndone.contains(at)) {
      at--;
    }
    final of = [for (final c in [..._open.reversed, ..._hidden.reversed]) if (c.turns.contains(at)) c];
    bool byNote(AgentChange c) => c is AgentOtherChange && c.byNoteUndo;
    var undone = 0, stay = 0, mixed = 0;
    for (final c in [...of.where(byNote), ...of.where((c) => !byNote(c))]) {
      if (c.turns.length > 1 && (c is! AgentTextChange || c.between == null)) {
        mixed++;
      } else if (c is AgentTextChange && c.turns.length > 1) {
        _undoToBetween(c) == AgentUndo.done ? undone++ : stay++;
      } else if (undo(c) == AgentUndo.done) {
        undone++;
      } else {
        stay++;
      }
    }
    if (undone > 0 && stay == 0 && mixed == 0) _turnsUndone.add(at);
    return (undone: undone, stay: stay, mixed: mixed);
  }

  void _settled(int at) {
    if (at < _current) _current--;
    _current = _open.isEmpty ? 0 : _current.clamp(0, _open.length - 1);
    _watch();
    notifyListeners();
  }

  /// Takes the marks away; the note stays as it is.
  void clear() {
    if (_open.isEmpty && _gone.isEmpty && _hidden.isEmpty && _was == null) return;
    _was = null;
    _wasAt = {};
    _wasApplied = const [];
    keepAll();
  }

  /// What the undo of the note took back loses its mark, what the redo brought back has it again.
  void reconcile() {
    final away = <AgentChange>[
      for (final c in _open)
        if (c is AgentTextChange ? !c.intact && c.takenBack : (c as AgentOtherChange).reverted()) c,
    ];
    final back = <AgentChange>[
      for (final c in _gone)
        if (c is AgentTextChange ? c.intact : (c as AgentOtherChange).applied()) c,
    ];
    if (away.isEmpty && back.isEmpty) return;
    _open.removeWhere(away.contains);
    _gone
      ..removeWhere(back.contains)
      ..addAll(away);
    _open.addAll(back);
    final order = this.order;
    if (order != null && back.isNotEmpty) _open.sort(order);
    _current = _open.isEmpty ? 0 : _current.clamp(0, _open.length - 1);
    notifyListeners();
  }

  // ---- following what is typed

  void _watch() {
    final wanted = {for (final c in [..._open, ..._gone, ..._hidden].whereType<AgentTextChange>()) c.text};
    for (final c in _watched.keys.toList()) {
      if (wanted.contains(c)) continue;
      c.removeListener(_watched.remove(c)!.listener);
    }
    for (final c in wanted) {
      final held = _watched[c];
      if (held != null) {
        _watched[c] = (text: c.text, listener: held.listener);
        continue;
      }
      void listener() => _typed(c);
      c.addListener(listener);
      _watched[c] = (text: c.text, listener: listener);
    }
  }

  void _typed(RichInlineTextController c) {
    final held = _watched[c];
    if (held == null) return;
    final old = held.text, now = c.text;
    if (!identical(old, now) && old != now) {
      _watched[c] = (text: now, listener: held.listener);
      final mine = [for (final x in [..._open, ..._gone, ..._hidden]) if (x is AgentTextChange && identical(x.text, c)) x];
      final edit = _editOf(old, now, mine);
      final (p, q, n) = edit;
      final delta = n - (q - p);
      for (final r in mine) {
        final s = r.start, e = r.end;
        if (s == e) {
          final put = now.substring(p, p + n);
          if (q == p && p == s && (put == r.before || put == r.after)) {
            r.end = s + n; // (the words that were there are put back)
          } else if (q <= s) {
            r.start = r.end = s + delta;
          } else if (p < s) {
            r.start = r.end = p;
          }
        } else if (q <= s) {
          r
            ..start = s + delta
            ..end = e + delta;
        } else if (p >= e) {
          continue;
        } else if (p >= s && q <= e) {
          r.end = e + delta;
        } else if (p <= s && q >= e) {
          r
            ..start = p
            ..end = p + n;
        } else if (p < s) {
          r
            ..start = p
            ..end = e + delta;
        } else {
          r.end = p + n;
        }
      }
    }
    // (a moment later: whoever changes the text may still be putting its formatting on it)
    if (_reconcileDue) return;
    _reconcileDue = true;
    scheduleMicrotask(() {
      _reconcileDue = false;
      // (in the middle of a step nothing is judged: [record] does that)
      if (!_disposed && _was == null) reconcile();
    });
  }

  /// Where [old] became [now]: `old[p, q)` was replaced by `n` characters. Where it cannot be told (a line put in between two like
  /// it), the edges of the marked places are taken.
  static (int, int, int) _editOf(String old, String now, List<AgentTextChange> marked) {
    final short = math.min(old.length, now.length);
    var p = 0;
    while (p < short && old.codeUnitAt(p) == now.codeUnitAt(p)) {
      p++;
    }
    var tail = 0;
    while (tail < short && old.codeUnitAt(old.length - 1 - tail) == now.codeUnitAt(now.length - 1 - tail)) {
      tail++;
    }
    if (p + tail >= short && old.length != now.length) {
      // only put in, or only taken out: anywhere from lo to hi gives the same text
      final n = (now.length - old.length).abs();
      final put = now.length > old.length;
      final lo = math.max(0, short - tail), hi = math.max(lo, math.min(p, short));
      var at = hi;
      for (final r in marked) {
        final edges = put ? [r.end, r.start] : [r.start, r.end - n];
        final fit = edges.where((e) => e >= lo && e <= hi).firstOrNull;
        if (fit != null) {
          at = fit;
          break;
        }
      }
      return put ? (at, at, n) : (at, at + n, 0);
    }
    tail = math.min(tail, short - p);
    final q = old.length - tail;
    return (p, q, now.length - tail - p);
  }

  @override
  void dispose() {
    _disposed = true;
    for (final e in _watched.entries) {
      e.key.removeListener(e.value.listener);
    }
    _watched.clear();
    super.dispose();
  }
}

/// The formatting of [from] to [to], counted from [from]. Where the text came from is kept too.
List<TextSpanAttribute> spansWithin(List<TextSpanAttribute> spans, int from, int to) => [
      for (final a in spans)
        if (a.end > from && a.start < to) a.moved(math.max(a.start, from) - from, math.min(a.end, to) - from),
    ];

/// Spans of the same formatting that touch or overlap made one.
List<TextSpanAttribute> _merged(List<TextSpanAttribute> spans) {
  final sorted = [...spans]..sort((a, b) => a.start.compareTo(b.start));
  final out = <TextSpanAttribute>[];
  for (final a in sorted) {
    final i = out.lastIndexWhere((x) => x.type == a.type && x.value == a.value);
    if (i >= 0 && out[i].end >= a.start) {
      if (a.end > out[i].end) out[i] = out[i].moved(out[i].start, a.end);
    } else {
      out.add(a.copy());
    }
  }
  return out;
}

/// Whether two sets of spans look the same (where the text came from does not show).
bool sameFormatting(List<TextSpanAttribute> a, List<TextSpanAttribute> b) {
  List<String> look(List<TextSpanAttribute> s) =>
      [for (final x in _merged(s)) if (x.type != AttributeType.origin) '${x.type.index}:${x.value}:${x.start}:${x.end}']..sort();
  return listEquals(look(a), look(b));
}

/// The stretches of [length] characters (from [a] in the old text, [b] in the new) whose formatting differs; two with little between
/// them are one.
List<(int, int)> _formatRuns(List<TextSpanAttribute> was, List<TextSpanAttribute> now, int a, int b, int length) {
  if (length <= 0) return const [];
  final x = spansWithin(was, a, a + length), y = spansWithin(now, b, b + length);
  if (sameFormatting(x, y)) return const [];
  List<String> perChar(List<TextSpanAttribute> spans) {
    final out = List.generate(length, (_) => <String>{});
    for (final s in spans) {
      if (s.type == AttributeType.origin) continue;
      for (var i = s.start; i < s.end; i++) {
        out[i].add('${s.type.index}:${s.value}');
      }
    }
    return [for (final set in out) (set.toList()..sort()).join(',')];
  }

  final p = perChar(x), q = perChar(y);
  final runs = <(int, int)>[];
  for (var i = 0; i < length; i++) {
    if (p[i] == q[i]) continue;
    if (runs.isNotEmpty && i - runs.last.$2 <= 2) {
      runs.last = (runs.last.$1, i + 1);
    } else {
      runs.add((i, i + 1));
    }
  }
  return runs;
}

/// `a0` to `a1` of the old text became `b0` to `b1` of the new.
class _Hunk {
  final int a0, a1, b0, b1;
  const _Hunk(this.a0, this.a1, this.b0, this.b1);
}

bool _space(int c) => c == 32 || c == 10 || c == 9 || c == 13;

/// [text] cut into sentences (a line ends one too) and the white space between them.
List<String> _pieces(String text) {
  final out = <String>[];
  var i = 0;
  while (i < text.length) {
    var j = i;
    if (_space(text.codeUnitAt(i))) {
      while (j < text.length && _space(text.codeUnitAt(j))) {
        j++;
      }
    } else {
      while (j < text.length && text.codeUnitAt(j) != 10) {
        final c = text[j];
        j++;
        if ((c == '.' || c == '!' || c == '?') && (j == text.length || _space(text.codeUnitAt(j)))) break;
      }
      while (j > i && _space(text.codeUnitAt(j - 1))) {
        j--;
      }
    }
    out.add(text.substring(i, j));
    i = j;
  }
  return out;
}

/// The places where [was] and [now] differ, by sentence and line: neighbouring ones are one.
List<_Hunk> _placesChanged(String was, String now) {
  if (was == now) return const [];
  final a = _pieces(was), b = _pieces(now);
  var head = 0;
  while (head < a.length && head < b.length && a[head] == b[head]) {
    head++;
  }
  var tail = 0;
  while (tail < a.length - head && tail < b.length - head && a[a.length - 1 - tail] == b[b.length - 1 - tail]) {
    tail++;
  }
  final x = a.sublist(head, a.length - tail), y = b.sublist(head, b.length - tail);
  var at = a.take(head).fold(0, (n, p) => n + p.length), bt = at;
  final n = x.length, m = y.length;
  // (too much to match piece by piece: all of it is one change)
  final matched = <(int, int)>[];
  if (n * m <= 250000) {
    final common = List.generate(n + 1, (_) => List.filled(m + 1, 0));
    for (var i = n - 1; i >= 0; i--) {
      for (var j = m - 1; j >= 0; j--) {
        common[i][j] = x[i] == y[j] ? common[i + 1][j + 1] + x[i].length : math.max(common[i + 1][j], common[i][j + 1]);
      }
    }
    var i = 0, j = 0;
    while (i < n && j < m) {
      if (x[i] == y[j]) {
        matched.add((i++, j++));
      } else if (common[i + 1][j] >= common[i][j + 1]) {
        i++;
      } else {
        j++;
      }
    }
  }
  final hunks = <_Hunk>[];
  var i = 0, j = 0;
  for (final (mi, mj) in [...matched, (n, m)]) {
    final a0 = at, b0 = bt;
    while (i < mi) {
      at += x[i++].length;
    }
    while (j < mj) {
      bt += y[j++].length;
    }
    if (at > a0 || bt > b0) {
      final last = hunks.lastOrNull;
      // (only white space between two: one place)
      if (last != null && was.substring(last.a1, a0).trim().isEmpty) {
        hunks.last = _Hunk(last.a0, at, last.b0, bt);
      } else {
        hunks.add(_Hunk(a0, at, b0, bt));
      }
    }
    if (mi < n) {
      at += x[i++].length;
      bt += y[j++].length;
    }
  }
  return [
    for (final h in hunks)
      () {
        var a0 = h.a0, a1 = h.a1, b0 = h.b0, b1 = h.b1;
        // (white space both have at the edges is not part of the change)
        while (a0 < a1 && b0 < b1 && _space(was.codeUnitAt(a0)) && was.codeUnitAt(a0) == now.codeUnitAt(b0)) {
          a0++;
          b0++;
        }
        while (a1 > a0 && b1 > b0 && _space(was.codeUnitAt(a1 - 1)) && was.codeUnitAt(a1 - 1) == now.codeUnitAt(b1 - 1)) {
          a1--;
          b1--;
        }
        return _Hunk(a0, a1, b0, b1);
      }(),
  ];
}
