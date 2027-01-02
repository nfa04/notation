import 'dart:async';
import 'dart:math' as math;


import 'package:flutter/foundation.dart';

import 'package:notation_content/models/canvas_models.dart';
import 'ink_clusters.dart';
import 'ink_recognizer.dart';
import 'math_service.dart';

/// What has been read of a cluster so far.
/// A line of a block that was read: the strokes it is made of, what it says, where it lies and the words of it that were unsure.
typedef InkLine = ({Set<String> ids, String text, double top, List<String> unsure});

class InkReading {
  /// The lines of a block of several lines, as they were when it was read (null: one line, or not known).
  List<InkLine>? lines;

  /// The cluster as text, once read.
  String? text;

  /// The cluster as LaTeX, once read (only for what looks like a formula, see [looksLikeMaths]).
  String? latex;

  /// The words of [text] the reader was unsure of (see [InkRecognizer.recognizeScored]).
  List<String> unsure = const [];

  /// Whether the formula reader was asked (and did not fail), so that it is not asked again for what it did not take.
  bool mathTried = false;

  /// Whether reading it failed (it is not tried again until the ink changes).
  bool failed = false;

  /// Whether the person corrected [text]: it is what the writing says until the strokes change, and no reading replaces it.
  bool corrected = false;

  /// The other readings of the formula (see [InkRecognizer.recognizeAgain]), once asked for; null until then. Empty after a correction
  /// by the person: what they wrote is what it says.
  List<String>? others;

  /// What the writing says as text: what the text reader made of it, except that when that is nothing but formulas (`$...$`) the
  /// formula reader's reading is put in their place. It reads handwritten maths far better (on 200 real formulas 8 % of the
  /// characters wrong against 29 %); a line with words and a formula in it stays as the text reader read it, since the strokes of
  /// the formula alone are not known.
  String? get bestText {
    final t = text, l = latex;
    if (corrected) return t; // (what the person says it says is not replaced by a formula)
    if (t == null || l == null || l.isEmpty || !onlyMaths(t)) return t;
    return '\$$l\$';
  }
}

/// Whether [text] is only formulas in dollar signs (with spaces and signs of punctuation between them), as the text reader writes
/// maths it takes for maths.
bool onlyMaths(String text) {
  final t = text.trim();
  if (!t.contains(r'$')) return false;
  final rest = t.replaceAll(RegExp(r'\$\$[^$]+\$\$|\$[^$]+\$'), '');
  return !rest.contains(RegExp(r'[\p{L}\p{N}$]', unicode: true));
}

/// What a conversion of a selection that is not a whole block read, and the strokes it was.
class _Picked {
  final Set<String> ids;
  String? text, latex;
  _Picked(this.ids);
}

/// Reads handwriting ahead of time. While the note is being worked on, the strokes that lie close together are
/// grouped ([clusterStrokes]) and, after things have been quiet for a moment, each group whose ink changed is read in
/// the background, one at a time, with the handwriting reader and, where it looks like a formula, the formula reader.
/// When the person then selects that writing and asks for it as text or as a formula, it is there at once
/// ([lookupText], [lookupMath]).
///
/// Nothing is read while the person is drawing ([canRun]), and the readers are used one job at a time: a conversion
/// that is asked for goes through [exclusive], after the piece in progress.
class InkPrefetcher extends ChangeNotifier {
  /// The strokes of each page as they are now.
  final Map<int, List<DrawingStroke>> Function() strokes;

  /// Whether it is a good moment to read (nothing being drawn, the app on screen).
  final bool Function() canRun;

  /// How long things have to be quiet before reading starts.
  final Duration idle;

  /// How many clusters are read in one go; the rest follows after another quiet moment.
  final int perBurst;

  /// Whether a block is worth reading now (null: all are). The editor reads what is on or beside the page in view only.
  final bool Function(InkCluster block)? wanted;

  /// A rest after each piece read, so that the screen keeps up while the models work.
  final Duration pause;

  /// Which blocks come first (lower first; null: in the order of the pages). The editor reads the page in view first.
  final int Function(InkCluster block)? order;

  InkPrefetcher({
    required this.strokes,
    bool Function()? canRun,
    this.idle = const Duration(milliseconds: 2500),
    this.perBurst = 12,
    this.wanted,
    this.pause = Duration.zero,
    this.order,
  }) : canRun = canRun ?? (() => true);

  InkRecognizer? _text;
  InkRecognizer? _math;

  /// Whether a block of several lines is read line by line (to check a worked solution step by step).
  bool _rows = false;
  final Map<String, InkReading> _cache = {};
  Timer? _timer;
  bool _disposed = false;
  bool _dirty = false;
  bool _running = false;
  Future<void> _lock = Future.value();

  /// How many clusters were read (text or formula) since this started.
  int reads = 0;

  /// Told how many clusters are still to be read, when a burst starts and after each piece (0 when all is read).
  void Function(int waiting)? onPending;

  /// Whether reading waits (what was read at an earlier time is being loaded, see [seed]); [release] lets it go on.
  bool holding = false;

  void release() {
    if (!holding) return;
    holding = false;
    changed();
  }

  /// The readers to use ([text]: handwriting, [math]: formulas), null for none. A reader that is not installed is not used.
  ///
  /// [rows]: read each line of a block of writing on its own, so that a worked solution can be checked step by step.
  void configure({InkRecognizer? text, InkRecognizer? math, bool? rows}) {
    if (!identical(_math, math)) {
      _math?.removeListener(_mathChanged);
      math?.addListener(_mathChanged);
    }
    if (!identical(_text, text)) {
      _text?.removeListener(_textChanged);
      text?.addListener(_textChanged);
    }
    _text = text;
    _math = math;
    _readBy ??= _mathModelName();
    if (rows != null) _rows = rows;
    changed();
  }

  /// The blocks of writing as they are now with what has been read of each (the formula, once read). Lines when
  /// reading by [rows].
  List<({InkCluster block, String? text, String? latex})> readings() => [
        for (final c in _clusters()) (block: c, text: _cache[c.key]?.bestText, latex: _cache[c.key]?.latex),
      ];

  bool get _hasText => _text != null && _text!.status == HandwritingStatus.installed;
  bool get _hasMath => _math != null && _math!.status == HandwritingStatus.installed;

  /// Whether anything is set up to read.
  bool get active => _hasText || _hasMath;

  /// How many clusters are waiting to be read.
  int get waiting => _todo(_clusters()).length;

  /// The ink changed (or may have): a look at what is left to read comes after things have been quiet for [idle].
  void changed() {
    if (_disposed) return;
    _stampsChecked.clear(); // (a stroke may have been moved or changed in place: the next grouping looks at the stamps)
    _dirty = true;
    _timer?.cancel();
    if (!active) return;
    _timer = Timer(idle, _burst);
  }

  /// Which formula model the formulas in [_cache] were read by (the readings of the one before are of no use once the person
  /// switches to another).
  String? _readBy;

  String _mathModelName() => switch (_math) { final MathService m => m.model.name, _ => '' };

  void _mathChanged() {
    if (_disposed) return;
    if (_readBy != null && _mathModelName() != _readBy) changed();
  }

  /// The tag of the handwriting reader the readings in [_cache] were made by (see [InkRecognizer.readerTag]); null until known.
  String? _readerTag;

  /// The tag the readings here are of (what a save puts with them); empty before the first look.
  String get readerTag => _readerTag ?? '';

  /// Taken from the reader's tag when the readings in memory are set up ([seed] brings only readings of the same one).
  void startedWith(String tag) => _readerTag ??= tag;

  bool _tagLooking = false;

  /// The handwriting reader told that it changed (a new adapter was trained or removed, a model was downloaded): when its tag is another
  /// one now, a look at what is to be read follows after the quiet moment, and [_burst] drops the readings of the old one.
  void _textChanged() {
    if (_disposed || _tagLooking || _readerTag == null) return;
    _tagLooking = true;
    _text?.readerTag().then((tag) {
      if (!_disposed && tag != _readerTag) changed();
    }, onError: (Object _) {}).whenComplete(() => _tagLooking = false);
  }

  /// Drops the readings of the text reader that another reader made, so that [_todo] has them read again (by [perBurst] and [pause]
  /// like any other). The person's corrections are theirs, not the reader's: they stay, as do the formulas (the formula reader's).
  void _forgetOtherReader() {
    for (final r in _cache.values) {
      if (r.corrected) continue;
      r.text = null;
      r.lines = null;
      r.unsure = const [];
      r.failed = false;
      r.others = null;
    }
    _kept.removeWhere((k, _) => !_fixed.containsKey(k));
    _keptUnsure.removeWhere((k, _) => !_fixed.containsKey(k));
    for (final p in _picked.values) {
      p.text = null;
    }
    if (!_disposed) notifyListeners();
  }

  List<InkCluster> _clusters() => _rows ? _rowClusters() : _blocks();

  /// The clusters of each page, grouped again only where a page changed.
  final _pages = PageClusters();

  /// The kinds of grouping (by block: false, by rows: true) whose strokes were checked to the stamp since the ink last [changed].
  final Set<bool> _stampsChecked = {};

  List<InkCluster> _grouped(bool rows) {
    final pages = strokes();
    _pages.keepOnly(pages.keys);
    final stamps = _stampsChecked.add(rows);
    return [
      for (final e in pages.entries) ..._pages.of(e.key, e.value, rows: rows, stamps: stamps),
    ];
  }

  List<InkCluster> _blocks() => _grouped(false);

  List<InkCluster> _rowClusters() => _grouped(true);

  /// The rows of [rows] that [block] is made of, top to bottom; null when they do not make it up exactly.
  static List<InkCluster>? _rowsOf(InkCluster block, List<InkCluster> rows) {
    final ids = block.ids;
    final parts = [for (final r in rows) if (r.page == block.page && ids.containsAll(r.ids)) r];
    if (parts.isEmpty || parts.fold(0, (n, r) => n + r.strokes.length) != block.strokes.length) return null;
    return parts..sort((a, b) => a.bounds.top.compareTo(b.bounds.top));
  }

  bool _needsText(InkReading? r) => _hasText && (r == null || (r.text == null && !r.failed));

  bool _needsMath(InkCluster c, InkReading? r) {
    if (!_hasMath) return false;
    if (r != null && (r.latex != null || r.mathTried || r.failed)) return false;
    // with a text reader, the text has to be read first to tell whether it looks like maths
    if (_hasText) return r?.text != null && (onlyMaths(r!.text!) || looksLikeMaths(c, text: r.text));
    return true;
  }

  List<InkCluster> _todo(List<InkCluster> clusters) {
    final todo = [
      for (final c in clusters)
        if ((wanted?.call(c) ?? true) && (_needsText(_cache[c.key]) || _needsMath(c, _cache[c.key]))) c,
    ];
    final by = order;
    // (what the person asked to have read now first, then the blocks whose text is not read, then the formulas of the ones that are:
    // the formula reader is the slower one and waits until the writing is all read; each by [order], top to bottom within a page)
    int tier(InkCluster c) => _front.contains(c.key) ? 0 : (_needsText(_cache[c.key]) || !mathAfterText ? 1 : 2);
    final rank = {for (final c in todo) c: (tier(c), by?.call(c) ?? 0)};
    mergeSort(todo, compare: (a, b) {
      final x = rank[a]!, y = rank[b]!;
      return x.$1 != y.$1 ? x.$1.compareTo(y.$1) : x.$2.compareTo(y.$2);
    }); // (stable)
    return todo;
  }

  /// Blocks that were asked to be read before all others (see [readFirst]), by key.
  final Set<String> _front = {};

  /// Whether the formula reader waits until the text of every block is read, and does not read a block's formula right after its
  /// text (set while the formulas are read on the side of the search and not for the person's own asking: it is the slow reader).
  bool mathAfterText = false;

  /// The blocks of writing that have no text yet, as the text reader would be asked for them: not read, not kept from before, not
  /// a flat dash that needs no reading. What "N handwritten parts not read yet" counts.
  List<InkCluster> unreadBlocks() => [
        for (final c in _blocks())
          if (!_nothingToRead(c) && _cache[c.key]?.text == null && !_kept.containsKey(c.key)) c,
      ];

  /// Puts the blocks [keys] in front of the queue and starts reading at once (as soon as it is a quiet moment).
  void readFirst(Iterable<String> keys) {
    if (_disposed) return;
    _front
      ..clear()
      ..addAll(keys);
    if (!active) return;
    _timer?.cancel();
    _timer = Timer(Duration.zero, _burst);
  }

  /// A lone stroke that is flat (a bar, a dash, a line under something) says nothing to a reader: it is taken as read, with no text,
  /// and no model is woken for it (2.7 s of the reader on a desktop for "---").
  static bool _nothingToRead(InkCluster c) => c.strokes.length == 1 && c.bounds.height < 0.25 * c.bounds.width && c.bounds.height < 12;

  Future<void> _burst() async {
    if (_disposed || _running || holding) return; // (holding: [release] starts it)
    if (!canRun()) {
      // not now (the person is drawing): look again in a moment
      _timer = Timer(const Duration(milliseconds: 1500), _burst);
      return;
    }
    _running = true;
    try {
      _dirty = false;
      if (_hasText) {
        String? tag;
        try {
          tag = await _text!.readerTag();
        } catch (_) {}
        if (tag != null) {
          if (_readerTag != null && tag != _readerTag) _forgetOtherReader();
          _readerTag = tag;
        }
      }
      final by = _mathModelName();
      if (by != _readBy) {
        _readBy = by;
        for (final r in _cache.values) {
          r.latex = null;
          r.mathTried = false;
          r.others = null;
        }
        _keptMath.clear(); // (read by the other model)
        _keptOthers.clear();
        for (final p in _picked.values) {
          p.latex = null;
        }
      }
      final clusters = _clusters();
      _inherit(clusters);
      // what is not on the page any more is forgotten
      final alive = {for (final c in clusters) c.key};
      _cache.removeWhere((k, _) => !alive.contains(k));
      _forgetPicked();
      _useKept(clusters);
      _noteMoves(clusters);
      var done = 0;
      final todo = _todo(clusters);
      onPending?.call(todo.length);
      for (final c in todo) {
        if (_disposed || _dirty || !canRun() || done >= (_rows ? math.min(perBurst, 4) : perBurst)) break;
        await exclusive(() => _read(c, withMath: !mathAfterText || !_needsText(_cache[c.key])));
        done++;
        if (!_disposed) onPending?.call(todo.length - done);
        if (pause > Duration.zero) await Future<void>.delayed(pause);
      }
    } finally {
      _running = false;
    }
    if (_disposed) return;
    // more to do (a burst has a limit, or the ink changed meanwhile): after another quiet moment
    _front.removeWhere((k) => _cache[k]?.text != null);
    if (_dirty || _todo(_clusters()).isNotEmpty) {
      _timer?.cancel();
      _timer = Timer(_dirty ? idle : const Duration(milliseconds: 400), _burst);
    }
  }

  /// A line taken out of a block, or put into another one, makes blocks that were not read as they are (their key is new), though the
  /// writing in them was read a moment ago as part of the old ones. The old reading knows its lines ([InkReading.lines], made when it
  /// was read: the strokes themselves have been moved in place by now); the lines that went into a new block are its text, which is
  /// not read again.
  void _inherit(List<InkCluster> clusters) {
    if (!_hasText) return;
    final now = {for (final c in clusters) c.key};
    final lines = <InkLine>[];
    for (final e in _cache.entries) {
      if (!now.contains(e.key) && e.value.lines != null) lines.addAll(e.value.lines!);
    }
    if (lines.isEmpty) return;
    for (final c in clusters) {
      if (_cache[c.key]?.text != null || _kept.containsKey(c.key)) continue;
      final ids = c.ids;
      final mine = [for (final l in lines) if (l.ids.every(ids.contains)) l];
      if (mine.isEmpty || mine.fold(0, (n, l) => n + l.ids.length) != ids.length) continue; // (it is made up of whole lines, or it is not)
      mine.sort((a, b) => a.top.compareTo(b.top));
      final text = mine.map((l) => l.text).join('\n');
      final r = _cache.putIfAbsent(c.key, InkReading.new);
      r.text = text;
      r.unsure = [for (final w in {for (final l in mine) ...l.unsure}) if (text.contains(w)) w];
      r.failed = false;
      r.lines = mine.length > 1 ? mine : null;
    }
  }

  /// Notes the lines of [c], read as [text], so that they can be used when the block is taken apart (see [_inherit]).
  static List<InkLine>? _linesOf(InkCluster c, String text, List<String> unsure) {
    final lines = text.split('\n');
    if (lines.length < 2) return null;
    final rows = rowsOf(c);
    if (rows.length != lines.length) return null;
    return [for (var i = 0; i < rows.length; i++) (ids: rows[i].ids, text: lines[i].trim(), top: rows[i].bounds.top, unsure: unsure)];
  }

  /// Where the blocks lay when the listeners were last told.
  String _layout = '';

  /// A block that was moved keeps its reading (its key does not depend on where it lies), so nothing is read and nothing would tell
  /// the ones who show or keep where the writing is (underlines, marks, the saved places): they are told now.
  void _noteMoves(List<InkCluster> clusters) {
    final layout = [for (final c in clusters) '${c.key}@${c.page},${c.bounds.left.round()},${c.bounds.top.round()}'].join(' ');
    if (layout == _layout) return;
    final first = _layout.isEmpty;
    _layout = layout;
    if (!first && !_disposed) notifyListeners();
  }

  Future<void> _read(InkCluster c, {bool withMath = true}) async {
    final r = _cache.putIfAbsent(c.key, InkReading.new);
    if (_nothingToRead(c)) {
      r.text ??= '';
      r.mathTried = true;
      if (!_disposed) notifyListeners();
      return;
    }
    try {
      if (_needsText(r)) {
        final got = await _text!.recognizeScored(c.strokes);
        if (!r.corrected) {
          // (the person may have corrected it while it was being read: their word stays)
          r.text = got.text.trim();
          r.unsure = got.unsure;
          r.lines = _linesOf(c, r.text!, r.unsure);
        }
        reads++;
      }
      if (withMath && _needsMath(c, r)) {
        r.latex = (await _math!.recognize(c.strokes)).trim();
        r.mathTried = true;
        reads++;
      }
    } catch (e) {
      r.failed = true; // (the model cannot read this; not again until it changes)
      debugPrint('[ink] could not read a block of writing ahead of time: $e');
    }
    if (!_disposed) notifyListeners();
  }

  /// Runs [job] when the reader is free: after the piece being read now, and before the next one. For a conversion
  /// that was asked for.
  Future<T> exclusive<T>(Future<T> Function() job) {
    final done = Completer<T>();
    _lock = _lock.then((_) async {
      try {
        done.complete(await job());
      } catch (e, s) {
        done.completeError(e, s);
      }
    });
    return done.future;
  }

  /// The clusters that [selection] is exactly made of (every stroke of each, and no stroke outside them); null when it
  /// cuts a cluster, has strokes that are in none, or has none.
  List<InkCluster>? _clustersOf(Iterable<DrawingStroke> selection) {
    final chosen = {for (final s in selection) if (isInkStroke(s)) s.id};
    if (chosen.isEmpty) return null;
    final whole = <InkCluster>[];
    final covered = <String>{};
    for (final c in _clusters()) {
      final inside = c.ids.where(chosen.contains).length;
      if (inside == 0) continue;
      if (inside != c.strokes.length) return null; // part of a block: not what was read
      whole.add(c);
      covered.addAll(c.ids);
    }
    return covered.length == chosen.length ? whole : null;
  }

  /// The text of [selection] if it has been read ahead of time (or converted before), else null.
  String? lookupText(Iterable<DrawingStroke> selection) {
    final picked = _picked[_selectionKey(selection)]?.text;
    if (picked != null) return picked;
    final clusters = _clustersOf(selection);
    if (clusters == null) return null;
    final parts = <InkCluster, String>{};
    for (final c in clusters) {
      final t = _cache[c.key]?.bestText;
      if (t == null) return null;
      parts[c] = t;
    }
    // reading order: lines top to bottom, what is on a line left to right
    final lines = <List<InkCluster>>[];
    for (final c in parts.keys) {
      final line = lines.where((l) => onOneLine(l.first.bounds, c.bounds)).firstOrNull;
      line == null ? lines.add([c]) : line.add(c);
    }
    lines.sort((a, b) => a.first.bounds.top.compareTo(b.first.bounds.top));
    return [
      for (final line in lines) (line..sort((a, b) => a.bounds.left.compareTo(b.bounds.left))).map((c) => parts[c]).join(' '),
    ].join('\n');
  }

  /// The formula (LaTeX) of [selection] if it has been read ahead of time, else null. Only one block at a time.
  String? lookupMath(Iterable<DrawingStroke> selection) {
    final picked = _picked[_selectionKey(selection)]?.latex;
    if (picked != null) return picked;
    final clusters = _clustersOf(selection);
    if (clusters == null || clusters.length != 1) return null;
    return _cache[clusters.single.key]?.latex;
  }

  /// Whether the text ([math]: the formula) of [selection] is ready.
  bool isReady(Iterable<DrawingStroke> selection, {bool math = false}) => (math ? lookupMath(selection) : lookupText(selection)) != null;

  /// The words of the writing of the block (or row) [key] that the reader was unsure of, as they are written in [readings].
  Set<String> unsureOf(String key) => {...?_cache[key]?.unsure};

  /// Whether the reader tried the block (or row) [key] and could make nothing of it (it is tried again when its ink changes): the margin
  /// marks such writing as not read.
  bool couldNotRead(String key) {
    final r = _cache[key];
    return r != null && r.failed && r.text == null && r.latex == null;
  }

  /// The other readings of the block [key] that have been made (see [lookAgain]); empty when none have, or none differ.
  List<String> othersOf(String key) => _cache[key]?.others ?? const [];

  /// Whether the block [key] was looked at again (or is being).
  bool lookedAgain(String key) => _cache[key]?.others != null || _asking.contains(key);

  final Set<String> _asking = {};

  /// Reads the formula of the block [key] again, another way (a thinner and a thicker pen: see [InkRecognizer.recognizeAgain]), in the
  /// background, after the piece in progress and when it is not a bad moment (the person drawing). It is done once for a block; the
  /// listeners hear when the other readings are there. For a line that was marked wrong: the reading may be what is wrong.
  Future<void> lookAgain(String key) async {
    final math = _math;
    if (_disposed || math == null || !_hasMath || lookedAgain(key)) return;
    final r = _cache[key];
    final found = _clusters().where((c) => c.key == key);
    if (r == null || r.latex == null || found.isEmpty) return;
    if (!canRun()) {
      Timer(const Duration(milliseconds: 1500), () => lookAgain(key));
      return;
    }
    _asking.add(key);
    try {
      final others = await exclusive(() => math.recognizeAgain(found.first.strokes));
      // (the person may have corrected it, or the ink changed, while it was being read)
      if (!_disposed && identical(_cache[key], r) && r.others == null) r.others = others;
    } catch (e) {
      debugPrint('[ink] could not read a block of writing again: $e');
      if (identical(_cache[key], r) && r.others == null) r.others = const [];
    } finally {
      _asking.remove(key);
    }
    if (!_disposed) notifyListeners();
  }

  /// The person corrected what was read for the block [key] (the formula of a line the model misread): this is what it
  /// says from now on, until its strokes change.
  void correct(String key, String latex) {
    final r = _cache.putIfAbsent(key, InkReading.new);
    r.latex = latex.trim();
    r.mathTried = true;
    r.failed = false;
    r.others = const []; // (what they wrote is what it says)
    if (!_disposed) notifyListeners();
  }

  /// The corrections of text the person made (or that came from another device) by the key of the block, with the ids of its strokes
  /// (sorted, comma-separated): the text of the block is theirs until its strokes change (then the key is another one and this is dropped).
  /// Kept beside [_cache] since a block of writing has no entry there while the maths check reads by rows.
  final Map<String, ({String text, String ids})> _fixed = {};

  /// The block of writing that [key] is, or the one that holds the row [key] (the maths check reads by rows); null if it is not there.
  InkCluster? _blockOf(String key) {
    final blocks = _blocks();
    for (final b in blocks) {
      if (b.key == key) return b;
    }
    if (!_rows) return null;
    for (final r in _rowClusters()) {
      if (r.key != key) continue;
      for (final b in blocks) {
        if (b.page == r.page && b.ids.containsAll(r.ids)) return b;
      }
    }
    return null;
  }

  /// What the block holding [key] (a block, or a row of one) says as text now, with the key of that block: the person's correction, else
  /// what was read (the rows of it, a line to a row, when it is read by rows). Null when it is not read yet or not there. This is what
  /// the field of a correction starts with.
  ({String key, String text})? textOfBlock(String key) {
    final block = _blockOf(key);
    if (block == null) return null;
    final fixed = _fixed[block.key];
    if (fixed != null) return (key: block.key, text: fixed.text);
    String? text;
    if (!_rows) {
      text = _cache[block.key]?.text;
    } else {
      final parts = _rowsOf(block, _rowClusters());
      final read = parts == null ? null : [for (final r in parts) _cache[r.key]?.text];
      text = read != null && !read.contains(null) ? read.map((t) => t!.replaceAll('\n', ' ')).join('\n') : _kept[block.key];
    }
    return text == null ? null : (key: block.key, text: text);
  }

  /// The key to correct the reading of [selection] by ([textOfBlock], [correctText]): when the selection is exactly written blocks (or the
  /// rows of them) and what they say has been read; null otherwise.
  String? correctableKey(Iterable<DrawingStroke> selection) {
    final clusters = _clustersOf(selection);
    if (clusters == null || clusters.isEmpty) return null;
    final key = clusters.first.key;
    return textOfBlock(key) == null ? null : key;
  }

  /// Whether the text of the block holding [key] is a correction by the person.
  bool isCorrectedText(String key) {
    final block = _blockOf(key);
    return block != null && _fixed.containsKey(block.key);
  }

  /// The person corrected what was read of the writing for the block [key] (or the row of it): [text] is what it says from now on, until
  /// its strokes change, whatever a reader makes of it again, here or on another device. An empty [text] says it is no writing. False
  /// when the block is not there (it changed meanwhile).
  bool correctText(String key, String text) {
    final block = _blockOf(key);
    if (block == null) return false;
    final t = text.trim();
    final ids = (block.ids.toList()..sort()).join(',');
    _fixed[block.key] = (text: t, ids: ids);
    _kept[block.key] = t;
    _keptUnsure.remove(block.key);
    if (!_rows) {
      final r = _cache.putIfAbsent(block.key, InkReading.new);
      r.text = t;
      r.corrected = true;
      r.unsure = const [];
      r.failed = false;
      r.lines = _linesOf(block, t, const []);
    } else {
      // (its rows say the lines of it, when they are as many: what the maths check and the underlines go by)
      final parts = _rowsOf(block, _rowClusters());
      final lines = t.split('\n');
      if (parts != null && parts.length == lines.length) {
        for (var i = 0; i < parts.length; i++) {
          final r = _cache.putIfAbsent(parts[i].key, InkReading.new);
          r.text = lines[i].trim();
          r.corrected = true;
          r.unsure = const [];
          r.failed = false;
        }
      }
    }
    if (!_disposed) notifyListeners();
    return true;
  }

  // ---- what was read at an earlier time, and what is kept of it ----

  /// The text of blocks (by their key) read at an earlier time: kept by block, as the search has it, also while the maths check
  /// reads by rows (a block's text is then given to its rows, line by line).
  final Map<String, String> _kept = {};

  /// The words of those texts that the reader was unsure of, by block (separated by spaces: a word has none).
  final Map<String, String> _keptUnsure = {};

  /// Formulas read at an earlier time, by the key of what was read (a block, or a row of the maths check).
  final Map<String, String> _keptMath = {};

  /// What conversions of selections that are not whole blocks read (by the key of the selected strokes).
  final Map<String, _Picked> _picked = {};

  /// The other readings of formulas that another device made (see [lookAgain]), by the key of what was read.
  final Map<String, List<String>> _keptOthers = {};

  /// The other readings that were made of each formula (see [lookAgain]), where there are any that differ.
  Map<String, List<String>> allOthers() => {
        for (final e in _cache.entries)
          if (e.value.others case final o? when o.isNotEmpty && e.value.latex != null) e.key: o,
      };

  /// Takes readings that were kept from an earlier time: [texts] of blocks ([corrected]: the ids of the strokes of those among them that
  /// the person corrected; those texts replace what was read here, a machine reading never replaces them), [formulas] of blocks or rows, [picked] conversions of
  /// selections (key to the ids of their strokes, the text and the formula). Each is named by the key of its strokes, which names
  /// them exactly: it is there at once, as if it had just been read, and is not read again. What was read here is not replaced.
  void seed({
    Map<String, String> texts = const {},
    Map<String, String> formulas = const {},
    Map<String, String> unsure = const {},
    Map<String, ({Set<String> ids, String? text, String? latex})> picked = const {},
    Map<String, List<String>> others = const {},
    Map<String, String> corrected = const {},
  }) {
    if (_disposed) return;
    for (final e in corrected.entries) {
      if (texts.containsKey(e.key)) _fixed[e.key] = (text: texts[e.key]!, ids: e.value);
    }
    _kept.addAll(texts);
    _keptUnsure.addAll(unsure);
    _keptMath.addAll(formulas);
    _keptOthers.addAll(others);
    for (final e in picked.entries) {
      final p = _picked.putIfAbsent(e.key, () => _Picked(e.value.ids));
      p.text ??= e.value.text;
      p.latex ??= e.value.latex;
    }
    if (_useKept(_clusters())) notifyListeners();
  }

  /// Gives [clusters] that have not been read what was kept of them; says whether any got something.
  bool _useKept(List<InkCluster> clusters) {
    if (_kept.isEmpty && _keptMath.isEmpty) return false;
    var any = false;
    for (final c in clusters) {
      final text = _kept[c.key], latex = _keptMath[c.key];
      if (text == null && latex == null) continue;
      final r = _cache.putIfAbsent(c.key, InkReading.new);
      final fix = _fixed[c.key];
      if (text != null && fix != null && (!r.corrected || r.text != fix.text)) {
        // (a correction, kept or from another device, is worth more than what was read here; a later one takes the place of an earlier)
        final text = fix.text;
        r.text = text;
        r.corrected = true;
        r.unsure = const [];
        r.lines = _linesOf(c, text, const []);
        r.failed = false;
        any = true;
      }
      // (the other readings belong to the formula they were made of: one read here, or another one, has none of them)
      final others = _keptOthers[c.key];
      if (others != null && r.others == null && latex != null && (r.latex == null || r.latex == latex)) {
        r.others = others;
        any = true;
      }
      if (r.text == null && text != null) {
        r.text = text;
        r.unsure = _unsureWords(_keptUnsure[c.key]);
        r.lines = _linesOf(c, text, r.unsure);
        r.failed = false;
        any = true;
      }
      if (r.latex == null && latex != null) {
        r.latex = latex;
        r.mathTried = true;
        any = true;
      }
    }
    if (!_rows || _kept.isEmpty || clusters.every((c) => _cache[c.key]?.text != null)) return any;
    // rows: a block's text, one line to a row, when the lines of the text are as many as its rows
    for (final block in _blocks()) {
      final text = _kept[block.key];
      if (text == null) continue;
      final rows = _rowsOf(block, clusters);
      final lines = text.split('\n');
      if (rows == null || rows.length != lines.length) continue;
      for (var i = 0; i < rows.length; i++) {
        final r = _cache.putIfAbsent(rows[i].key, InkReading.new);
        if (r.text != null) continue;
        r.text = lines[i].trim();
        r.unsure = _unsureWords(_keptUnsure[block.key]);
        any = true;
      }
    }
    return any;
  }

  static List<String> _unsureWords(String? kept) => kept == null || kept.isEmpty ? const [] : kept.split(' ');

  /// What is to be kept of the readings now: the text of each block that has been read (by block, for the search; while the maths
  /// check reads by rows, a block whose rows are all read has their text, a line to a row) and the keys of all blocks; the
  /// formulas read and the conversions of selections whose strokes are all still there as they were.
  ({
    List<({InkCluster block, String text})> texts,
    Set<String> blocks,
    Map<String, String> formulas,
    Map<String, ({int page, double top, double left})> places,
    Map<String, String> unsure,
    Map<String, ({Set<String> ids, String? text, String? latex})> picked,
    Map<String, String> corrected,
  }) toKeep() {
    final blocks = _blocks();
    final List<({InkCluster block, String text})> texts;
    final unsure = <String, String>{};
    if (!_rows) {
      // (a block that is only a formula is kept as the formula reader read it: what the search, the assistant and the cards are given)
      texts = [for (final b in blocks) if (_cache[b.key]?.bestText case final t?) (block: b, text: t)];
      for (final b in blocks) {
        final u = _cache[b.key]?.unsure;
        if (u != null && u.isNotEmpty) unsure[b.key] = u.join(' ');
      }
    } else {
      final rows = _rowClusters();
      texts = [];
      for (final b in blocks) {
        final parts = _rowsOf(b, rows);
        final read = parts == null ? null : [for (final r in parts) _cache[r.key]?.text];
        final text = read != null && !read.contains(null) ? read.map((t) => t!.replaceAll('\n', ' ')).join('\n') : _kept[b.key];
        if (text != null) texts.add((block: b, text: text));
        final u = read != null && !read.contains(null) ? {for (final r in parts!) ..._cache[r.key]!.unsure} : _unsureWords(_keptUnsure[b.key]).toSet();
        if (u.isNotEmpty) unsure[b.key] = u.join(' ');
      }
    }
    _forgetPicked();
    // (what the person corrected is the text of the block, whatever the rows or the reader say; one whose strokes changed is gone)
    final alive = {for (final b in blocks) b.key};
    _fixed.removeWhere((k, _) => !alive.contains(k));
    if (_fixed.isNotEmpty) {
      for (final b in blocks) {
        final f = _fixed[b.key];
        if (f == null) continue;
        texts.removeWhere((t) => t.block.key == b.key);
        texts.add((block: b, text: f.text));
        unsure.remove(b.key);
      }
    }
    final read = _rows ? _rowClusters() : blocks;
    return (
      corrected: {for (final e in _fixed.entries) e.key: e.value.ids},
      texts: texts,
      blocks: {for (final b in blocks) b.key},
      formulas: {for (final c in read) c.key: ?_cache[c.key]?.latex},
      // (where each formula is: the assistant is given it on its page, in the order it was written)
      places: {for (final c in read) if (_cache[c.key]?.latex != null) c.key: (page: c.page, top: c.bounds.top, left: c.bounds.left)},
      unsure: unsure,
      picked: {
        for (final e in _picked.entries)
          if (e.value.text != null || e.value.latex != null) e.key: (ids: e.value.ids, text: e.value.text, latex: e.value.latex),
      },
    );
  }

  /// The key of the writing of [selection] (its strokes that can be handwriting).
  static String _selectionKey(Iterable<DrawingStroke> selection) => InkCluster.keyOf(selection.where(isInkStroke));

  /// Drops the conversions of selections whose strokes are gone or have changed.
  void _forgetPicked() {
    if (_picked.isEmpty) return;
    final now = {for (final e in strokes().entries) for (final s in e.value) s.id: s};
    _picked.removeWhere((key, p) => !p.ids.every(now.containsKey) || InkCluster.keyOf([for (final id in p.ids) now[id]!]) != key);
  }

  /// Keeps what a conversion that was asked for read: for the block when [selection] is exactly one, else for the selection itself
  /// (the same strokes selected again are not read again).
  void remember(Iterable<DrawingStroke> selection, String value, {bool math = false}) {
    if (value.trim().isEmpty) return;
    final clusters = _clustersOf(selection);
    if (clusters != null && clusters.length == 1) {
      final r = _cache.putIfAbsent(clusters.single.key, InkReading.new);
      if (math) {
        r.latex = value.trim();
        r.mathTried = true;
      } else if (!r.corrected) {
        r.text = value.trim();
        r.unsure = const []; // (it was not read now: what it was unsure of is not known)
      }
    } else {
      final ink = selection.where(isInkStroke).toList();
      if (ink.isEmpty) return;
      final p = _picked.putIfAbsent(InkCluster.keyOf(ink), () => _Picked({for (final s in ink) s.id}));
      math ? p.latex = value.trim() : p.text = value.trim();
    }
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _math?.removeListener(_mathChanged);
    _text?.removeListener(_textChanged);
    super.dispose();
  }
}
