import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../markdown/code_highlight.dart';
import 'origin_spans.dart';
import 'package:notation_content/models/rich_text.dart';
import '../spelling/spell_service.dart';


/// A text controller that shows bold, italic and underlined spans, the spelling marks and the find marks in its text.
class RichInlineTextController extends TextEditingController implements TextBoxTextBinding {
  @override
  final List<TextSpanAttribute> attributes = [];

  @override
  List<int> get selectionRange {
    final sel = selection;
    return sel.isValid ? [sel.baseOffset, sel.extentOffset] : const [];
  }

  @override
  set selectionRange(List<int> value) {
    selection = value.length == 2 ? TextSelection(baseOffset: value[0], extentOffset: value[1]) : const TextSelection.collapsed(offset: -1);
  }

  @override
  void putText(String text, List<int> selection) {
    final TextSelection sel;
    if (selection.length == 2) {
      sel = TextSelection(baseOffset: selection[0].clamp(0, text.length), extentOffset: selection[1].clamp(0, text.length));
    } else {
      sel = const TextSelection.collapsed(offset: -1);
    }
    value = TextEditingValue(text: text, selection: sel);
  }

  RichInlineTextController() {
    addListener(_changed);
  }

  // ---- the formatting follows the text it is on

  /// Lets the mark of what the assistant made come along when such text is copied or moved within the open note; null: it does not.
  OriginMemory? originMemory;

  /// Set while the attributes are being moved by whoever changes the text (they are then not moved again here).
  bool _attributesMoved = false;

  /// Where the last change of the text was: from [of] to [now], the text before `start` and the last `tail` characters stayed.
  ({String of, String now, int start, int tail}) lastEdit = (of: '', now: '', start: 0, tail: 0);

  /// [v], from a change that is known to leave the first [same] characters of the text and the last [sameEnd] alone: nobody has to go
  /// through all of the text to find what changed.
  void setWithin(TextEditingValue v, {required int same, required int sameEnd}) {
    _sameFrom = same;
    _sameEnd = sameEnd;
    try {
      value = v;
    } finally {
      _sameFrom = _sameEnd = 0;
    }
  }

  int _sameFrom = 0, _sameEnd = 0;

  /// What [setWithin] said of the change being made now.
  int get sameFrom => _sameFrom;
  int get sameEnd => _sameEnd;

  /// [attributes] were changed directly: what shows them is told.
  void attributesChanged() => notifyListeners();

  /// Formatting picked with nothing selected: it goes on what is typed next at [_pendingAt].
  final Map<AttributeType, String?> _pending = {};
  int _pendingAt = -1;

  @override
  set value(TextEditingValue newValue) {
    final old = super.value.text;
    if (newValue.text != old && !_attributesMoved) _textChanged(old, newValue.text);
    if (newValue.text == old && _pending.isNotEmpty && !(newValue.selection.isCollapsed && newValue.selection.baseOffset == _pendingAt)) {
      _pending.clear();
    }
    super.value = newValue;
  }

  /// Moves the attributes with an edit of the text from [old] to [now]: what is typed takes the formatting of the character before
  /// it (at the start of a line, of the one after it); what is cut out takes its formatting with it.
  void _textChanged(String old, String now) {
    var p = _sameFrom;
    assert(old.substring(0, p) == now.substring(0, p));
    while (p < old.length && p < now.length && old.codeUnitAt(p) == now.codeUnitAt(p)) {
      p++;
    }
    // (what is known to stay at the end can overlap what was found to stay at the start: in a run of line breaks, say)
    var tail = math.min(_sameEnd, math.min(old.length, now.length) - p);
    assert(old.substring(old.length - tail) == now.substring(now.length - tail));
    while (tail < old.length - p && tail < now.length - p && old.codeUnitAt(old.length - 1 - tail) == now.codeUnitAt(now.length - 1 - tail)) {
      tail++;
    }
    lastEdit = (of: old, now: now, start: p, tail: tail);
    final q = old.length - tail; // old[p, q) was replaced by now[p, p + inserted)
    final inserted = now.length - tail - p;
    // text wrapped in Markdown marks (`three` -> `**three**`) or unwrapped: two small edits, so that the formatting stays on the text
    bool marksOnly(String s) => RegExp(r'^[*_~`=]*$').hasMatch(s);
    final removed = old.substring(p, q), put = now.substring(p, p + inserted);
    if (removed.isNotEmpty && put.length > removed.length) {
      final k = put.indexOf(removed);
      if (k >= 0 && marksOnly(put.substring(0, k)) && marksOnly(put.substring(k + removed.length))) {
        final mid = old.replaceRange(q, q, put.substring(k + removed.length));
        _textChanged(old, mid);
        _textChanged(mid, now);
        return;
      }
    } else if (put.isNotEmpty && removed.length > put.length) {
      final k = removed.indexOf(put);
      if (k >= 0 && marksOnly(removed.substring(0, k)) && marksOnly(removed.substring(k + put.length))) {
        final mid = old.replaceRange(p + k + put.length, q, '');
        _textChanged(old, mid);
        _textChanged(mid, now);
        return;
      }
    }
    final delta = inserted - (q - p);
    final lineStart = p == 0 || old[p - 1] == '\n';
    // (Markdown marks put around formatted text do not take its formatting)
    final marks = inserted > 0 && q == p && RegExp(r'^[*_~`=]+$').hasMatch(now.substring(p, p + inserted));
    final pendingHere = _pendingAt == p && q == p && inserted > 0;
    // (looked at before the spans move: what is in the texts now, and what is about to be cut out)
    final memory = originMemory;
    final fragments = memory != null && inserted >= OriginMemory.shortest ? memory.fragments() : const <({String text, String id})>[];
    if (memory != null && q > p) {
      for (final a in attributes) {
        if (a.type == AttributeType.origin && a.value != null && a.start < q && a.end > p) memory.remember(old.substring(math.max(a.start, p), math.min(a.end, q)), a.value!);
      }
    }
    if (attributes.isNotEmpty) {
      final moved = <TextSpanAttribute>[];
      for (final a in attributes) {
        int s, e;
        if (a.type == AttributeType.origin) {
          // what the assistant made does not grow at its edges: what is typed before or after it is the person's
          if (q == p) {
            s = a.start >= p ? a.start + delta : a.start;
            e = a.end > p ? a.end + delta : a.end;
          } else if (q <= a.start) {
            s = a.start + delta;
            e = a.end + delta;
          } else if (p >= a.end) {
            s = a.start;
            e = a.end;
          } else if (p <= a.start && q >= a.end) {
            continue; // all of it was replaced or taken out
          } else if (inserted > 0 && (math.min(q, a.end) - math.max(p, a.start)) * 2 > a.end - a.start && !_keepsWord(old, a, p, q)) {
            continue; // most of it was replaced, and what the old text and the new one happen to share is no word of it
          } else if (p >= a.start && q <= a.end) {
            s = a.start;
            e = a.end + delta;
          } else if (p < a.start) {
            s = p + inserted;
            e = a.end + delta;
          } else {
            s = a.start;
            e = p;
          }
        } else if (q == p) {
          // only typed: it joins the formatting it is typed into
          final grows = !marks && (lineStart ? a.start <= p && a.end > p : a.start < p && a.end >= p);
          s = a.start > p || (a.start == p && !grows) ? a.start + delta : a.start;
          e = a.end > p || grows ? a.end + delta : a.end;
        } else {
          s = a.start <= p ? a.start : (a.start >= q ? a.start + delta : p);
          e = a.end <= p ? a.end : (a.end >= q ? a.end + delta : p + inserted);
        }
        if (e > s) moved.add(a.moved(s, e));
      }
      attributes
        ..clear()
        ..addAll(moved);
    }
    if (fragments.isNotEmpty) {
      for (final m in OriginMemory.marksFor(now, p, inserted, fragments)) {
        if (!attributes.any((a) => a.type == AttributeType.origin && a.start <= m.start && a.end >= m.end)) attributes.add(m);
      }
    }
    if (pendingHere) {
      final pending = Map.of(_pending);
      _pending.clear();
      for (final e in pending.entries) {
        _setAttribute(e.key, e.value, p, p + inserted);
      }
    } else {
      _pending.clear();
    }
  }

  /// Whether a whole word of what [a] marks in [old] stays when [p] to [q] is replaced.
  static bool _keepsWord(String old, TextSpanAttribute a, int p, int q) =>
      RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(old.substring(a.start, math.min(a.end, old.length))).any((m) => m.end + a.start <= p || m.start + a.start >= q);

  /// The attribute of [type] on the character at [offset] (for a caret: the one before it, at a line start the one after it).
  TextSpanAttribute? attributeAt(AttributeType type, int offset) {
    if (_pendingAt == offset && _pending.containsKey(type)) {
      final v = _pending[type];
      return v == null ? null : TextSpanAttribute(start: offset, end: offset, type: type, value: v);
    }
    final at = offset > 0 && offset <= text.length && text[offset - 1] != '\n' ? offset - 1 : offset;
    return attributes.where((a) => a.type == type && a.start <= at && a.end > at).lastOrNull;
  }

  /// Whether all of [start, end) has an attribute of [type].
  bool hasAttribute(AttributeType type, int start, int end) {
    if (start >= end) return attributeAt(type, start) != null;
    var at = start;
    final spans = attributes.where((a) => a.type == type && a.end > start && a.start < end).toList()..sort((a, b) => a.start.compareTo(b.start));
    for (final a in spans) {
      if (a.start > at) return false;
      if (a.end > at) at = a.end;
    }
    return at >= end;
  }

  /// Gives the selection the formatting [type] with [value] (null: takes it away). With nothing selected, it goes on what is typed
  /// next there.
  void setAttribute(AttributeType type, String? value) {
    final sel = selection;
    if (!sel.isValid) return;
    if (sel.isCollapsed) {
      if (_pendingAt != sel.baseOffset) _pending.clear();
      _pendingAt = sel.baseOffset;
      _pending[type] = value;
      notifyListeners();
      return;
    }
    _setAttribute(type, value, sel.start, sel.end);
    notifyListeners();
  }

  void _setAttribute(AttributeType type, String? value, int start, int end) {
    final kept = <TextSpanAttribute>[];
    for (final a in attributes) {
      if (a.type != type || a.end <= start || a.start >= end) {
        kept.add(a);
        continue;
      }
      if (a.start < start) kept.add(a.moved(a.start, start));
      if (a.end > end) kept.add(a.moved(end, a.end));
    }
    // (for a type without a value any value puts it on, and null takes it off)
    if (value != null) kept.add(TextSpanAttribute(start: start, end: end, type: type, value: type.index < AttributeType.font.index ? null : value));
    attributes
      ..clear()
      ..addAll(kept);
  }

  /// Takes [type] away from the selection, or puts it on all of it when some of it does not have it yet.
  void toggleAttribute(AttributeType type) {
    final sel = selection;
    if (!sel.isValid) return;
    final on = sel.isCollapsed ? attributeAt(type, sel.baseOffset) != null : hasAttribute(type, sel.start, sel.end);
    if (sel.isCollapsed) {
      if (_pendingAt != sel.baseOffset) _pending.clear();
      _pendingAt = sel.baseOffset;
      if (on) {
        _pending[type] = null;
      } else {
        _pending[type] = '';
      }
      notifyListeners();
      return;
    }
    final kept = <TextSpanAttribute>[];
    for (final a in attributes) {
      if (a.type != type || a.end <= sel.start || a.start >= sel.end) {
        kept.add(a);
        continue;
      }
      if (a.start < sel.start) kept.add(a.moved(a.start, sel.start));
      if (a.end > sel.end) kept.add(a.moved(sel.end, a.end));
    }
    if (!on) kept.add(TextSpanAttribute(start: sel.start, end: sel.end, type: type));
    attributes
      ..clear()
      ..addAll(kept);
    notifyListeners();
  }

  /// Takes all the formatting picked from the bar off the selection (the Markdown in the text stays).
  void clearAttributes() {
    final sel = selection;
    if (!sel.isValid) return;
    if (sel.isCollapsed) {
      _pending
        ..clear()
        ..addAll({for (final t in AttributeType.values) if (t != AttributeType.origin) t: null});
      _pendingAt = sel.baseOffset;
      notifyListeners();
      return;
    }
    final kept = <TextSpanAttribute>[];
    for (final a in attributes) {
      // (where the text came from is no formatting: it stays)
      if (a.end <= sel.start || a.start >= sel.end || a.type == AttributeType.origin) {
        kept.add(a);
        continue;
      }
      if (a.start < sel.start) kept.add(a.moved(a.start, sel.start));
      if (a.end > sel.end) kept.add(a.moved(sel.end, a.end));
    }
    attributes
      ..clear()
      ..addAll(kept);
    notifyListeners();
  }

  // ---- spelling ----

  static const int _incrementalThreshold = 4000;
  static const int _chunkSize = 4000;

  SpellService? _spell;
  Timer? _spellTimer;
  String _checkedText = '';
  int _spellGen = 0;
  bool _fullChecked = false;
  int? _dirtyStart;
  int? _dirtyEnd;
  bool _disposed = false;

  /// Where words are spelled wrong (drawn with a wavy red line), as of the last look.
  List<TextRange> misspelled = const [];

  static bool _sameRanges(List<TextRange> a, List<TextRange> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Starts (or, with null, stops) checking the spelling of this text, a moment after it changes.
  void useSpelling(SpellService? service) {
    if (identical(service, _spell)) return;
    _spell?.removeListener(recheckSpelling);
    _spell = service;
    _spellGen++;
    _fullChecked = false;
    _dirtyStart = null;
    _dirtyEnd = null;
    service?.addListener(recheckSpelling);
    scheduleMicrotask(recheckSpelling); // (not now: this is called while building)
  }

  /// Looks at the text again now.
  void recheckSpelling() {
    _spellTimer?.cancel();
    final gen = ++_spellGen;
    if (_disposed) return;
    final checker = _spell?.checker;
    _checkedText = text;
    if (checker == null || !checker.active) {
      _fullChecked = false;
      _dirtyStart = null;
      _dirtyEnd = null;
      if (misspelled.isNotEmpty) {
        misspelled = const [];
        notifyListeners();
      }
      return;
    }

    final ds = _dirtyStart;
    final de = _dirtyEnd;
    if (_fullChecked && text.length > _incrementalThreshold && ds != null && de != null) {
      final safeStart = ds.clamp(0, text.length);
      final safeEnd = de.clamp(safeStart, text.length);
      final prevNl = safeStart > 0 ? text.lastIndexOf('\n', safeStart - 1) : -1;
      final paraStart = prevNl < 0 ? 0 : prevNl + 1;
      final nextNl = safeEnd < text.length ? text.indexOf('\n', safeEnd) : -1;
      final paraEnd = nextNl < 0 ? text.length : nextNl;
      _dirtyStart = null;
      _dirtyEnd = null;

      if (paraEnd - paraStart <= _chunkSize * 2) {
        final cursor = selection.isValid && selection.isCollapsed ? selection.baseOffset : -1;
        final sub = text.substring(paraStart, paraEnd);
        final inPara = <TextRange>[
          for (final r in checker.misspellings(sub))
            if (!(cursor > paraStart + r.start && cursor <= paraStart + r.end))
              TextRange(start: paraStart + r.start, end: paraStart + r.end),
        ];
        final updated = <TextRange>[
          for (final r in misspelled)
            if (r.end <= paraStart) r,
          ...inPara,
          for (final r in misspelled)
            if (r.start >= paraEnd) r,
        ];
        final same = _sameRanges(updated, misspelled);
        misspelled = updated;
        if (!same) notifyListeners();
        return;
      }
    }

    _dirtyStart = null;
    _dirtyEnd = null;

    if (text.length <= _incrementalThreshold) {
      final cursor = selection.isValid && selection.isCollapsed ? selection.baseOffset : -1;
      // the word being typed is not marked until it is finished
      final found = [
        for (final r in checker.misspellings(text))
          if (!(cursor > r.start && cursor <= r.end)) r,
      ];
      _fullChecked = true;
      final same = _sameRanges(found, misspelled);
      misspelled = found;
      if (!same) notifyListeners();
      return;
    }

    _fullChecked = false;
    unawaited(_checkChunked(gen, text));
  }

  Future<void> _checkChunked(int gen, String snapshotText) async {
    final found = <TextRange>[];
    var start = 0;
    while (start < snapshotText.length) {
      if (_disposed || _spellGen != gen || text != snapshotText) return;
      final checker = _spell?.checker;
      if (checker == null || !checker.active) return;

      var end = math.min(snapshotText.length, start + _chunkSize);
      if (end < snapshotText.length) {
        final nl = snapshotText.indexOf('\n', end);
        end = nl >= 0 ? nl + 1 : snapshotText.length;
      }

      final chunk = snapshotText.substring(start, end);
      for (final r in checker.misspellings(chunk)) {
        found.add(TextRange(start: start + r.start, end: start + r.end));
      }

      start = end;
      if (start < snapshotText.length) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    if (_disposed || _spellGen != gen || text != snapshotText) return;
    final cursor = selection.isValid && selection.isCollapsed ? selection.baseOffset : -1;
    final filtered = [
      for (final r in found)
        if (!(cursor > r.start && cursor <= r.end)) r,
    ];
    _fullChecked = true;
    final same = _sameRanges(filtered, misspelled);
    misspelled = filtered;
    if (!same) notifyListeners();
  }

  void _changed() {
    if (_disposed || _spell == null || text == _checkedText) return;
    _spellGen++;
    final old = _checkedText;
    final int start;
    final int tail;
    if (identical(lastEdit.of, old) && identical(lastEdit.now, text)) {
      start = lastEdit.start;
      tail = lastEdit.tail;
    } else {
      var s = 0;
      while (s < old.length && s < text.length && old.codeUnitAt(s) == text.codeUnitAt(s)) {
        s++;
      }
      var t = 0;
      while (t < old.length - s && t < text.length - s && old.codeUnitAt(old.length - 1 - t) == text.codeUnitAt(text.length - 1 - t)) {
        t++;
      }
      start = s;
      tail = t;
    }
    final oldEditEnd = old.length - tail;
    final newEditEnd = text.length - tail;
    final delta = text.length - old.length;

    // marks that are before the change stay, those after it move with the text, those it touches go
    if (misspelled.isNotEmpty) {
      misspelled = [
        for (final r in misspelled)
          if (r.end <= start) r else if (r.start >= oldEditEnd) TextRange(start: r.start + delta, end: r.end + delta),
      ];
    }

    if (_fullChecked) {
      final prevStart = _dirtyStart;
      final prevEnd = _dirtyEnd;
      if (prevStart == null || prevEnd == null) {
        _dirtyStart = start;
        _dirtyEnd = newEditEnd;
      } else {
        final mappedStart = prevStart <= start ? prevStart : (prevStart >= oldEditEnd ? prevStart + delta : start);
        final mappedEnd = prevEnd <= start ? prevEnd : (prevEnd >= oldEditEnd ? prevEnd + delta : newEditEnd);
        _dirtyStart = math.min(mappedStart, start);
        _dirtyEnd = math.max(mappedEnd, newEditEnd);
      }
    }

    _checkedText = text;
    _spellTimer?.cancel();
    _spellTimer = Timer(const Duration(milliseconds: 600), recheckSpelling);
  }

  @override
  void dispose() {
    _disposed = true;
    _spellGen++;
    _fullChecked = false;
    _dirtyStart = null;
    _dirtyEnd = null;
    _spellTimer?.cancel();
    _spell?.removeListener(recheckSpelling);
    super.dispose();
  }

  void toggleAttributeForSelection(AttributeType type) {
    if (selection.isCollapsed || selection.start < 0) return;

    final start = selection.start;
    final end = selection.end;

    final existingIndex = attributes.indexWhere(
      (attr) => attr.type == type && attr.start <= start && attr.end >= end,
    );

    if (existingIndex >= 0) {
      attributes.removeAt(existingIndex);
    } else {
      attributes.add(TextSpanAttribute(start: start, end: end, type: type));
    }
    notifyListeners();
  }

  /// Replaces stretches of the text ([edits]: in order, not overlapping). The bold, italic and underlined spans stay with their words;
  /// the caret goes behind the last replacement.
  void replaceRanges(List<({int start, int end, String text})> edits) {
    if (edits.isEmpty) return;
    final out = StringBuffer();
    var at = 0;
    for (final e in edits) {
      out.write(text.substring(at, e.start));
      out.write(e.text);
      at = e.end;
    }
    out.write(text.substring(at));
    // where a place of the old text is in the new one (inside a replaced stretch: its start, or its end if [end])
    int moved(int p, {required bool end}) {
      var delta = 0;
      for (final e in edits) {
        if (e.end <= p) {
          delta += e.text.length - (e.end - e.start);
        } else if (e.start < p) {
          return e.start + delta + (end ? e.text.length : 0);
        }
      }
      return p + delta;
    }

    final spans = [
      for (final a in attributes)
        a.moved(moved(a.start, end: false), moved(a.end, end: true)),
    ]..removeWhere((a) => a.end <= a.start);
    attributes
      ..clear()
      ..addAll(spans);
    final last = edits.last;
    final caret = moved(last.end, end: true).clamp(0, out.length);
    _attributesMoved = true;
    try {
      value = TextEditingValue(text: out.toString(), selection: TextSelection.collapsed(offset: caret));
    } finally {
      _attributesMoved = false;
    }
  }

  /// The places a search found in the text, and which of them is the one being looked at (-1: none).
  List<({int start, int end})> found = const [];
  int foundNow = -1;

  /// Marks [ranges] as found (the [now]th in a stronger colour); an empty list takes the marks away.
  void showFound(List<({int start, int end})> ranges, [int now = -1]) {
    if (found.isEmpty && ranges.isEmpty) return;
    found = ranges;
    foundNow = now;
    notifyListeners();
  }

  // the blocks of code in the text, with a colour for each character of them (ARGB; 0: none), worked out once for a text
  String? _codeFor;
  bool _codeDark = false;
  List<CodeBlockSpan> _codeBlocks = const [];
  List<int> _codeColors = const [];

  /// Finds the blocks of code in the text and the colour of each character in them (by the language named at the fence), so that
  /// code is coloured while it is typed, in the raw text too.
  void _findCode(bool dark) {
    if (_codeFor == text && _codeDark == dark) return;
    _codeFor = text;
    _codeDark = dark;
    _codeBlocks = codeBlockSpans(text);
    _codeColors = _codeBlocks.isEmpty ? const [] : List<int>.filled(text.length, 0);
    for (final b in _codeBlocks) {
      // the fences: dim
      final dim = dark ? 0xFF8B949E : 0xFF6E7781;
      for (var i = b.start; i < b.bodyStart && i < text.length; i++) {
        _codeColors[i] = dim;
      }
      for (var i = b.bodyEnd; i < b.end && i < text.length; i++) {
        _codeColors[i] = dim;
      }
      var at = b.bodyStart;
      for (final t in highlightCode(text.substring(b.bodyStart, b.bodyEnd), b.lang)) {
        final c = codeColor(t.kind, dark: dark) ?? 0;
        for (var k = 0; k < t.text.length && at + k < text.length; k++) {
          _codeColors[at + k] = c;
        }
        at += t.text.length;
      }
    }
  }

  bool _inCode(int i) {
    for (final b in _codeBlocks) {
      if (i >= b.start && i < b.end) return true;
    }
    return false;
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (text.isEmpty) {
      return TextSpan(text: '', style: style);
    }

    final wrong = List<bool>.filled(text.length, false);
    for (final r in misspelled) {
      for (var i = r.start; i < r.end && i < text.length; i++) {
        wrong[i] = true;
      }
    }
    final mark = List<int>.filled(text.length, 0);
    for (var k = 0; k < found.length; k++) {
      for (var i = found[k].start; i < found[k].end && i < text.length; i++) {
        mark[i] = k == foundNow ? 2 : 1;
      }
    }
    _findCode((style?.color ?? Colors.black).computeLuminance() > 0.5);
    final children = <InlineSpan>[];
    for (int i = 0; i < text.length; i++) {
      final char = text[i];
      bool isBold = false;
      bool isItalic = false;
      bool isUnderline = false;

      for (var attr in attributes) {
        if (i >= attr.start && i < attr.end) {
          if (attr.type == AttributeType.bold) isBold = true;
          if (attr.type == AttributeType.italic) isItalic = true;
          if (attr.type == AttributeType.underline) isUnderline = true;
        }
      }

      children.add(
        TextSpan(
          text: char,
          style: style?.copyWith(
            fontFamily: _codeBlocks.isNotEmpty && _inCode(i) ? 'monospace' : null,
            color: _codeBlocks.isNotEmpty && _codeColors[i] != 0 ? Color(_codeColors[i]) : null,
            fontWeight: isBold ? FontWeight.bold : FontWeight.normal,
            fontStyle: isItalic ? FontStyle.italic : FontStyle.normal,
            decoration: wrong[i] || isUnderline ? TextDecoration.underline : TextDecoration.none,
            decorationStyle: wrong[i] ? TextDecorationStyle.wavy : null,
            decorationColor: wrong[i] ? Colors.red : null,
            backgroundColor: mark[i] == 0 ? null : (mark[i] == 2 ? const Color(0xAAFF9800) : const Color(0x66FFEB3B)),
          ),
        ),
      );
    }

    return TextSpan(children: children, style: style);
  }
}
