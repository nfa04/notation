import 'dart:math' as math;

import 'package:flutter/services.dart';

import '../editor/rich_text_controller.dart';
import '../l10n/language.dart';
import '../markdown/markdown_formatting.dart';
import '../markdown/markdown_parser.dart';
import 'package:notation_content/models/rich_text.dart';
import 'extension_host.dart';

/// How a piece of a note is to look: what `note.format` asks for, read and checked. It says how things should end up, so that asking
/// twice does the same as asking once (the bar's buttons take a look away again when it is there).
class NoteFormat {
  /// `all`, `selection`, or text quoted from the note.
  final String target;

  /// Looks written as Markdown in the text, by their mark: on or off.
  final Map<String, bool> inline;

  /// Looks kept beside the text, without a value: on or off.
  final Map<AttributeType, bool> marks;

  /// Looks kept beside the text, with a value (null: takes it away).
  final Map<AttributeType, String?> values;

  /// Whether the lines get [block] (null then: ordinary paragraphs).
  final bool setsBlock;
  final LineStyle? block;

  final String? align;
  final int? indent;
  final double? spacing;

  /// Takes the formatting off first.
  final bool clear;

  /// Text of the note whose formatting is copied first (what else is asked for then changes that): everything the bar's format painter
  /// takes, font, size, colour, highlight, underline, bold and the rest, the kind of line it is and how its paragraph is laid out.
  final String? like;

  const NoteFormat({
    required this.target,
    this.inline = const {},
    this.marks = const {},
    this.values = const {},
    this.setsBlock = false,
    this.block,
    this.align,
    this.indent,
    this.spacing,
    this.clear = false,
    this.like,
  });

  static const _inlineKeys = {'bold': '**', 'italic': '*', 'strikethrough': '~~', 'code': '`'};
  static const _markKeys = {'underline': AttributeType.underline, 'superscript': AttributeType.superscript, 'subscript': AttributeType.subscript};
  static const _blocks = {
    'paragraph': null,
    'heading1': LineStyle.heading1,
    'heading2': LineStyle.heading2,
    'heading3': LineStyle.heading3,
    'heading4': LineStyle.heading4,
    'heading5': LineStyle.heading5,
    'heading6': LineStyle.heading6,
    'bullet': LineStyle.bullet,
    'numbered': LineStyle.numbered,
    'task': LineStyle.task,
    'quote': LineStyle.quote,
  };
  static const _colors = {
    'black': '#000000',
    'white': '#FFFFFF',
    'gray': '#808080',
    'grey': '#808080',
    'red': '#D32F2F',
    'orange': '#F57C00',
    'yellow': '#FFF176',
    'green': '#388E3C',
    'blue': '#1976D2',
    'purple': '#7B1FA2',
    'pink': '#EC407A',
  };

  static const _yellow = 'yellow';

  /// Everything `note.format` takes.
  static const fields = 'target, like, bold, italic, strikethrough, code, underline, superscript, subscript, block, align, indent, spacing, color, highlight, font, size, clear';

  static String? _color(String key, Object? v) {
    if (v == null || v == 'none') return null;
    final text = v is String ? v.trim().toLowerCase() : '';
    final named = _colors[text];
    if (named != null) return named;
    if (RegExp(r'^#[0-9a-f]{6}$').hasMatch(text)) return text.toUpperCase();
    if (RegExp(r'^#[0-9a-f]{3}$').hasMatch(text)) return '#${text.substring(1).split('').map((c) => '$c$c').join()}'.toUpperCase();
    throw ExtensionError('"$key" has to be a colour like #D32F2F, or "none".');
  }

  /// Reads what a script or the assistant asked for; what is not right is refused with a reason.
  factory NoteFormat.fromJson(Map<String, Object?> json) {
    final allowed = fields.split(', ').toSet();
    for (final key in json.keys) {
      if (!allowed.contains(key)) throw ExtensionError('Unknown formatting "$key". It can be: $fields.');
    }
    final target = json['target'] ?? 'selection';
    if (target is! String || target.trim().isEmpty) throw ExtensionError('"target" has to be "all", "selection" or text from the note.');
    bool flag(String key) {
      final v = json[key];
      if (v is! bool) throw ExtensionError('"$key" has to be true or false.');
      return v;
    }

    final inline = {for (final e in _inlineKeys.entries) if (json[e.key] != null) e.value: flag(e.key)};
    final marks = {for (final e in _markKeys.entries) if (json[e.key] != null) e.value: flag(e.key)};
    if (marks[AttributeType.superscript] == true && marks[AttributeType.subscript] == true) throw ExtensionError('Text cannot be raised and lowered at once.');

    final values = <AttributeType, String?>{};
    if (json.containsKey('color')) values[AttributeType.color] = _color('color', json['color']);
    if (json.containsKey('highlight')) {
      final h = json['highlight'];
      // (the usual yellow is written in Markdown, as the bar does: ==marked==)
      final yellow = h is String && (h.trim().toLowerCase() == 'yellow' || h.trim().toUpperCase() == '#FFFF00');
      values[AttributeType.highlight] = yellow ? _yellow : _color('highlight', h);
    }
    if (json.containsKey('font')) {
      final v = json['font'];
      final name = documentFonts.keys.where((f) => v is String && f.toLowerCase() == v.toLowerCase()).firstOrNull;
      if (name == null && v != null && v != 'none') throw ExtensionError('"font" has to be one of ${documentFonts.keys.join(', ')}, or "none".');
      values[AttributeType.font] = name;
    }
    if (json.containsKey('size')) {
      final v = json['size'];
      if (v == null || v == 'none') {
        values[AttributeType.size] = null;
      } else {
        if (v is! num || v < 6 || v > 96) throw ExtensionError('"size" has to be a number of points from 6 to 96, or "none".');
        values[AttributeType.size] = v == documentPointSize ? null : (v == v.roundToDouble() ? '${v.round()}' : '$v');
      }
    }

    final block = json['block'];
    if (block != null && (block is! String || !_blocks.containsKey(block))) throw ExtensionError('"block" has to be one of ${_blocks.keys.join(', ')}.');
    final align = json['align'];
    if (align != null && !ParagraphFormat.aligns.contains(align)) throw ExtensionError('"align" has to be one of ${ParagraphFormat.aligns.join(', ')}.');
    final indent = json['indent'];
    if (indent != null && (indent is! num || indent != indent.roundToDouble() || indent < 0 || indent > 8)) throw ExtensionError('"indent" has to be a whole number from 0 to 8.');
    final spacing = json['spacing'];
    if (spacing != null && (spacing is! num || spacing < 0.5 || spacing > 4)) throw ExtensionError('"spacing" has to be a number from 0.5 to 4.');
    final clear = json['clear'] != null && flag('clear');
    final like = json['like'];
    if (like != null && (like is! String || like.trim().isEmpty)) throw ExtensionError('"like" has to be text from the note, whose formatting is copied.');

    final format = NoteFormat(
      target: target.trim(),
      inline: inline,
      marks: marks,
      values: values,
      setsBlock: block != null,
      block: block == null ? null : _blocks[block],
      align: align as String?,
      indent: (indent as num?)?.toInt(),
      spacing: (spacing as num?)?.toDouble(),
      clear: clear,
      like: (like as String?)?.trim(),
    );
    if (format._looks.isEmpty) throw ExtensionError('Say what to change: $fields.');
    return format;
  }

  bool get _changesParagraphs => align != null || indent != null || spacing != null;

  /// This format with what [base] says for what this one does not say.
  NoteFormat over(NoteFormat base) => NoteFormat(
        target: target,
        inline: {...base.inline, ...inline},
        marks: {...base.marks, ...marks},
        values: {...base.values, ...values},
        setsBlock: setsBlock || base.setsBlock,
        block: setsBlock ? block : base.block,
        align: align ?? base.align,
        indent: indent ?? base.indent,
        spacing: spacing ?? base.spacing,
        clear: clear || base.clear,
      );

  /// What is asked for, in words of the app (to be translated).
  List<(String, Map<String, Object?>)> get _looks => [
        if (like != null) ('like "{text}"', {'text': like}),
        if (clear) ('no formatting', const {}),
        for (final e in _inlineKeys.entries)
          if (inline[e.value] != null) (inline[e.value]! ? e.key : 'not {what}', {'what': e.key}),
        for (final e in _markKeys.entries)
          if (marks[e.value] != null) (marks[e.value]! ? e.key : 'not {what}', {'what': e.key}),
        if (setsBlock) (_blocks.entries.firstWhere((e) => e.value == block).key, const {}),
        if (align != null) ('aligned {how}', {'how': align}),
        if (indent != null) ('indent {n}', {'n': indent}),
        if (spacing != null) ('line spacing {n}', {'n': spacing}),
        for (final e in values.entries)
          e.value == null ? ('no {what}', {'what': e.key.name}) : ('{what} {value}', {'what': e.key.name, 'value': e.value == _yellow ? 'yellow' : e.value}),
      ];

  /// What is asked for, for the person to read.
  String describe() => _looks.map((l) => tr(l.$1, l.$2)).join(', ');
}

/// Lines nothing is done to: tables, fenced code, rules and the lines that are instructions to the document.
final _special = RegExp(r'^\s*(\|.*|-{3,}|\*{3,}|_{3,}|\\pagebreak|\[toc\]|\[header\]:.*|\[footer\]:.*|\[\^\d+\]:.*)\s*$');

class _Line {
  final int start, end;

  /// Empty, or one of the lines nothing is done to.
  final bool skipped;
  const _Line(this.start, this.end, this.skipped);
}

List<_Line> _linesOf(String text) {
  final lines = <_Line>[];
  var at = 0;
  var fenced = false;
  for (final line in text.split('\n')) {
    final body = withoutParagraphFormats(line);
    final fence = RegExp(r'^\s*(```|~~~)').hasMatch(body);
    lines.add(_Line(at, at + line.length, fenced || fence || body.trim().isEmpty || _special.hasMatch(body)));
    if (fence) fenced = !fenced;
    at += line.length + 1;
  }
  return lines;
}

/// [v] with the look of [marker] on or off, whichever it was before.
TextEditingValue _ensure(TextEditingValue v, String marker, bool on) {
  final next = toggleInline(v, marker);
  return (next.text.length > v.text.length) == on ? next : v;
}

/// Puts the lines of [next] in the place of those of [c] from [top] to [bottom], one at a time, so that the formatting stays on the
/// text of each.
void _replaceLines(RichInlineTextController c, String next, int top, int bottom) {
  final old = c.text.substring(top, bottom).split('\n');
  final now = next.substring(top, bottom + next.length - c.text.length).split('\n');
  var end = bottom;
  for (var i = old.length - 1; i >= 0; i--) {
    final start = end - old[i].length;
    if (old[i] != now[i]) {
      // (only what is in front of the text changes: formatting that begins at the line begins after it)
      var same = 0;
      while (same < old[i].length && same < now[i].length && old[i][old[i].length - 1 - same] == now[i][now[i].length - 1 - same]) {
        same++;
      }
      c.replaceRanges([(start: start, end: end - same, text: now[i].substring(0, now[i].length - same))]);
    }
    end = start - 1;
  }
}

void _apply(RichInlineTextController c, NoteFormat f, int start, int end) {
  void pick(int a, int b) => c.selection = TextSelection(baseOffset: a, extentOffset: b);

  pick(start, end);
  // Markdown where it can say it, as the bar writes it: raised and lowered text (not over spaces) and the usual yellow highlight
  final inline = {...f.inline};
  final marks = {...f.marks};
  final values = {...f.values};
  final spaced = c.text.substring(start, end).trim().contains(RegExp(r'\s'));
  for (final (type, mark, other) in [(AttributeType.superscript, '^', '~'), (AttributeType.subscript, '~', '^')]) {
    final on = marks[type];
    if (on == null) continue;
    if (on && !spaced) {
      marks.remove(type);
      inline[other] = false; // (first: the other mark is taken off, then this one put on)
      inline[mark] = true;
      marks[type == AttributeType.superscript ? AttributeType.subscript : AttributeType.superscript] = false;
    } else {
      inline[mark] = false;
      if (on) inline[other] = false;
    }
  }
  if (values.containsKey(AttributeType.highlight)) {
    final yellow = values[AttributeType.highlight] == NoteFormat._yellow;
    inline['=='] = yellow;
    if (yellow) values[AttributeType.highlight] = null;
  }
  if (f.clear) {
    c.clearAttributes();
    c.value = clearInlineMarkdown(c.value);
    start = c.selection.start;
    end = c.selection.end;
    pick(start, end);
  }
  for (final e in marks.entries) {
    if (!e.value) {
      c.setAttribute(e.key, null);
    } else {
      // (raised and lowered text exclude each other)
      if (e.key == AttributeType.superscript) c.setAttribute(AttributeType.subscript, null);
      if (e.key == AttributeType.subscript) c.setAttribute(AttributeType.superscript, null);
      if (!c.hasAttribute(e.key, start, end)) c.toggleAttribute(e.key);
    }
  }
  for (final e in values.entries) {
    c.setAttribute(e.key, e.value);
  }

  // from the end to the start: what is done to a line does not move those before it
  final touched = _linesOf(c.text).where((l) => l.start < end && l.end > start).toList().reversed;
  var run = <_Line>[];

  void flush() {
    if (run.isEmpty) return;
    var grown = 0;
    if (inline.isNotEmpty) {
      for (final l in run) {
        final a = math.max(l.start + lineMarkLength(c.text.substring(l.start, l.end)), start), b = math.min(l.end, end);
        if (a >= b) continue;
        pick(a, b);
        for (final e in inline.entries) {
          final before = c.text.length;
          c.value = _ensure(c.value, e.key, e.value);
          grown += c.text.length - before;
        }
      }
    }
    if (f.setsBlock || f._changesParagraphs) {
      final top = run.last.start, bottom = run.first.end + grown;
      var v = TextEditingValue(text: c.text, selection: TextSelection(baseOffset: top, extentOffset: bottom));
      if (f.setsBlock) v = setLineStyle(v, f.block);
      if (f._changesParagraphs) v = changeParagraphFormat(v, (p) => p.copyWith(align: f.align, indent: f.indent, spacing: f.spacing));
      _replaceLines(c, v.text, top, bottom);
    }
    run = [];
  }

  for (final l in touched) {
    if (l.skipped) {
      flush();
    } else {
      run.add(l);
    }
  }
  flush();
}

/// Where [quote] is in [text]: as it is written, else as it reads (without Markdown marks and layout, whatever the spaces and the
/// capitals). Null when it is not there.
TextRange? findInText(String text, String quote) {
  if (quote.trim().isEmpty) return null;
  final exact = _bestExact(text, quote);
  if (exact >= 0) return TextRange(start: exact, end: exact + quote.length);
  // (a quote of whole lines often has a line break around it that the text has not: at its end, say)
  final bare = quote.replaceAll(_outerBreaks, '');
  final plain = bare == quote ? -1 : text.indexOf(bare);
  if (plain >= 0) return TextRange(start: plain, end: plain + bare.length);
  final (hay, places) = _reads(text);
  final (needle, _) = _reads(quote);
  final at = needle.isEmpty ? -1 : hay.indexOf(needle);
  if (at < 0) return null;
  // (who quotes a line with its mark, "## Keys" or "- milk", means the mark too: without it, it would be left over)
  final start = places[at], top = _lineStart(text, start);
  final marked = lineMarkLength(bare.split('\n').first) > 0 && start == top + lineMarkLength(text.substring(top, _lineEnd(text, start)));
  return TextRange(start: marked ? top : start, end: places[at + needle.length - 1] + 1);
}

/// Where [quote] stands in [text] word for word, -1 when it does not. Where it is there more than once, a line that says just that comes
/// before one that has more ("n = " before "$n = \\frac{c}{v}$"), and whole words before parts of one ("5" is not in "15").
int _bestExact(String text, String quote) {
  final first = text.indexOf(quote), own = quote.trim();
  if (first < 0 || own.contains('\n') || text.indexOf(quote, first + 1) < 0) return first;
  final letter = RegExp(r'[\p{L}\p{N}]', unicode: true), digit = RegExp(r'\d'), point = RegExp(r'[.,]');
  // ("5" in "1.5")
  bool decimal(int mark, int beyond) => mark >= 0 && beyond >= 0 && mark < text.length && beyond < text.length && point.hasMatch(text[mark]) && digit.hasMatch(text[beyond]);
  var best = first, most = -1;
  for (var at = first; at >= 0; at = text.indexOf(quote, at + 1)) {
    final line = text.substring(_lineStart(text, at), _lineEnd(text, at)), start = at + quote.length - quote.trimLeft().length, end = start + own.length;
    final alone = line.trim() == own || line.substring(lineMarkLength(line)).trim() == own;
    final cut = start > 0 && letter.hasMatch(text[start - 1]) && letter.hasMatch(own[0]) || end < text.length && letter.hasMatch(text[end]) && letter.hasMatch(own[own.length - 1]) || digit.hasMatch(own[0]) && decimal(start - 1, start - 2) || digit.hasMatch(own[own.length - 1]) && decimal(end, end + 1);
    final worth = alone ? 2 : (cut ? 0 : 1);
    if (worth > most) {
      best = at;
      most = worth;
    }
    if (most == 2) break;
  }
  return best;
}

/// The empty lines before a text, and the line breaks after it.
final _outerBreaks = RegExp(r'^(?:[ \t]*\n)+|(?:\n[ \t]*)+$');

/// Quotation marks and dashes as a keyboard has them: who quotes a text often writes them another way than it does.
const _plain = {'\u2018': "'", '\u2019': "'", '\u201a': "'", '\u201c': '"', '\u201d': '"', '\u201e': '"', '\u00ab': '"', '\u00bb': '"', '\u2010': '-', '\u2011': '-', '\u2012': '-', '\u2013': '-', '\u2014': '-', '\u2212': '-'};

/// [text] as it reads, and for each of its characters where that is in [text].
(String, List<int>) _reads(String text) {
  final out = StringBuffer();
  final places = <int>[];
  var at = 0;
  var space = true;
  for (final line in text.split('\n')) {
    for (var i = at + lineMarkLength(line); i < at + line.length; i++) {
      final ch = text[i];
      if (ch == '*' || ch == '~' || ch == '`' || ch == '\u200b' || ch == '\u00ad') continue;
      if (ch.trim().isEmpty) {
        if (!space) {
          out.write(' ');
          places.add(i);
        }
        space = true;
        continue;
      }
      final low = _plain[ch] ?? ch.toLowerCase();
      out.write(low.length == 1 ? low : ch);
      places.add(i);
      space = false;
    }
    if (!space) {
      out.write(' ');
      places.add(at + line.length - 1);
    }
    space = true;
    at += line.length + 1;
  }
  var s = out.toString();
  if (s.endsWith(' ')) {
    s = s.substring(0, s.length - 1);
    places.removeLast();
  }
  return (s, places);
}

/// A copy of [c] to try a change on: its text, its formatting and its selection.
RichInlineTextController scratchCopy(RichInlineTextController c) {
  final copy = RichInlineTextController()..text = c.text;
  copy.attributes.addAll([for (final a in c.attributes) a.copy()]);
  copy.selection = c.selection;
  return copy;
}

String _state(RichInlineTextController c) => '${c.text}${c.attributes.map((a) => '${a.start},${a.end},${a.type.index},${a.value}').join(';')}';

/// Formats the text of the note that is in [texts] as [f] says, and says what came of it. What cannot be done fails with [ExtensionError].
String formatNoteText(List<RichInlineTextController> texts, NoteFormat f) {
  final filled = texts.where((c) => c.text.trim().isNotEmpty).toList();
  if (filled.isEmpty) throw ExtensionError('The note has no text to format.');
  final before = [for (final c in filled) _state(c)];
  if (f.like != null) f = f.over(_formatLike(filled, f.like!));
  switch (f.target.toLowerCase()) {
    case 'all':
      for (final c in filled) {
        _apply(c, f, 0, c.text.length);
      }
      return _outcome(filled, before, 'the whole note');
    case 'selection':
      final c = filled.where((c) => c.selection.isValid && !c.selection.isCollapsed).firstOrNull;
      if (c == null) throw ExtensionError('Nothing is selected.');
      _apply(c, f, c.selection.start, c.selection.end);
      return _outcome(filled, before, 'the selection');
    default:
      for (final c in filled) {
        final found = findInText(c.text, f.target);
        if (found == null) continue;
        _apply(c, f, found.start, found.end);
        return _outcome(filled, before, '"${f.target}"');
      }
      throw TextNotFound(f.target, texts);
  }
}

String _outcome(List<RichInlineTextController> texts, List<String> before, String what) {
  for (var i = 0; i < texts.length; i++) {
    if (_state(texts[i]) != before[i]) return 'Done: formatted $what.';
  }
  return 'Nothing changed: $what already looks like that.';
}

/// Takes [start] to [end] out of [c] when that is whole lines, with or without the line breaks around them. False: it is not, and
/// nothing was done.
bool _cutLines(RichInlineTextController c, int start, int end) {
  final t = c.text;
  while (start < end && t[start] == '\n') {
    start++;
  }
  while (end > start && t[end - 1] == '\n') {
    end--;
  }
  // (all the words of a line of a list: its mark goes with them)
  final top = _lineStart(t, start);
  if (start > top && start == top + lineMarkLength(t.substring(top, _lineEnd(t, start)))) start = top;
  if (start == end || _lineStart(t, start) != start || _lineEnd(t, end) != end) return false;
  _cut(c, start, end, lines: true);
  return true;
}

/// Replaces [find] in [texts] with [replacement], where it is first found (with [all]: everywhere it is written like that), and says
/// how many times. Fails with [ExtensionError] when it is not there. Numbered lists that gain or lose lines are numbered on
/// ([keepNumbers], see [_numbered]).
int replaceNoteText(List<RichInlineTextController> texts, String find, String replacement, {bool all = false, bool keepNumbers = false}) =>
    keepNumbers ? _numbered(texts, () => _replaceNoteText(texts, find, replacement, all: all), onlyWhenLinesChange: true) : _replaceNoteText(texts, find, replacement, all: all);

/// [found] with the mark of a list or a heading before it, when [replacement] has one of its own: the line would have two.
TextRange _withMark(String text, TextRange found, String replacement) {
  final mark = RegExp(r'^(?:[-*+] (?:\[[ xX]\] )?|\d+[.)] |#{1,6} )');
  if (!mark.hasMatch(replacement.trimLeft())) return found;
  final from = text.lastIndexOf('\n', math.max(found.start - 1, 0)) + 1;
  final before = found.start > from ? text.substring(from, found.start) : '';
  if (before.trimLeft().isEmpty || mark.firstMatch(before.trimLeft())?[0] != before.trimLeft()) return found;
  return TextRange(start: found.start - before.trimLeft().length, end: found.end);
}

/// [found] with the marks of the code block around it, when [find] was written with them and they were passed over in finding it: what
/// takes its place has them too, and they would be there twice.
TextRange _withFences(String text, TextRange found, String find) {
  var TextRange(:start, :end) = found;
  final at = text.substring(start, end).trim(), said = find.trim();
  if (said.startsWith('```') && !at.startsWith('```')) {
    if (RegExp(r'```[^\n`]*\s*$').firstMatch(text.substring(0, start)) case final m?) start = m.start;
  }
  if (said.length > 3 && said.endsWith('```') && !at.endsWith('```')) {
    if (RegExp(r'^\s*```[ \t]*(?=\n|$)').firstMatch(text.substring(end)) case final m?) end += m.end;
  }
  return TextRange(start: start, end: end);
}

/// [text] with a sign at both ends of the rows of its tables: some leave these out ("River | Km" over "--- | ---"), and the rows are no
/// table then.
String pipedTables(String text) {
  if (!text.contains('|') || text.contains('```')) return text;
  final lines = text.split('\n'), rule = RegExp(r'^\s*:?-{2,}:?\s*(?:\|\s*:?-{2,}:?\s*)+$');
  bool open(String l) => l.contains('|') && !l.trimLeft().startsWith('|');
  String closed(String l) => '| ${l.trim()}${l.trimRight().endsWith('|') ? '' : ' |'}';
  for (var i = 1; i < lines.length; i++) {
    if (!rule.hasMatch(lines[i]) || !open(lines[i - 1])) continue;
    lines[i - 1] = closed(lines[i - 1]);
    for (var j = i; j < lines.length && open(lines[j]); j++) {
      lines[j] = closed(lines[j]);
    }
  }
  return lines.join('\n');
}

/// [replacement] with a small first letter where [there] has one and [find], which was looked for, has a capital; and the other way round.
String likeCase(String there, String find, String replacement) {
  bool small(String t) => t.isNotEmpty && t[0] == t[0].toLowerCase() && t[0] != t[0].toUpperCase();
  bool capital(String t) => t.isNotEmpty && t[0] == t[0].toUpperCase() && t[0] != t[0].toLowerCase();
  if (small(there) && capital(find) && capital(replacement)) return replacement[0].toLowerCase() + replacement.substring(1);
  if (capital(there) && small(find) && small(replacement)) return replacement[0].toUpperCase() + replacement.substring(1);
  return replacement;
}

int _replaceNoteText(List<RichInlineTextController> texts, String find, String replacement, {bool all = false}) {
  if (find.isEmpty) throw ExtensionError('"find" is empty.');
  var count = 0;
  // ("n =" to "n = 1.5": the line that waits for it is filled in, and not every place that has it in it)
  final fills = RegExp(r'[=:]\s*$').hasMatch(find) && replacement.startsWith(find.trim());
  // ("Kids" everywhere, and the note only has "kids": each as it is written there. Never for a sign or a letter, which a formula tells apart)
  if (all && replacement.isNotEmpty && RegExp(r"^\p{L}[\p{L} '-]{2,}$", unicode: true).hasMatch(find) && !texts.any((c) => c.text.contains(find))) {
    final any = RegExp(RegExp.escape(find), caseSensitive: false, unicode: true);
    for (final v in {for (final c in texts) for (final m in any.allMatches(c.text)) m[0]!}) {
      count += _replaceNoteText(texts, v, likeCase(v, find, replacement), all: true);
    }
    if (count > 0) return count;
  }
  if (all && !(fills && texts.any((c) => c.text.split('\n').any((l) => l.trim() == find.trim())))) {
    // ("5" to "3.1" everywhere: not the 5 of 15 or of 1.5)
    final number = RegExp(r'^\d+(?:[.,]\d+)?$').hasMatch(find);
    bool within(String t, int at) => number && (RegExp(r'(?:\d|\d[.,])$').hasMatch(t.substring(math.max(0, at - 2), at)) || RegExp(r'^(?:\d|[.,]\d)').hasMatch(t.substring(at + find.length)));
    for (final c in texts) {
      var at = c.text.lastIndexOf(find);
      while (at >= 0) {
        if (within(c.text, at)) {
          at = at < 1 ? -1 : c.text.lastIndexOf(find, at - 1);
          continue;
        }
        if (replacement.isEmpty && _cutLines(c, at, at + find.length)) {
          count++;
          at = at < find.length ? -1 : c.text.lastIndexOf(find, at - find.length);
          continue;
        }
        c.value = TextEditingValue(text: c.text.replaceRange(at, at + find.length, replacement), selection: TextSelection.collapsed(offset: at + replacement.length));
        count++;
        at = at < find.length ? -1 : c.text.lastIndexOf(find, at - find.length);
      }
    }
    if (count > 0) return count;
  }
  for (final c in texts) {
    final match = findInText(c.text, find) ?? (replacement.isEmpty ? null : _grownTable(c.text, find));
    if (match == null) continue;
    final found = _withMark(c.text, _withFences(c.text, match, find), replacement);
    // (whole lines that are deleted leave no empty line behind, whether their line breaks were quoted with them or not)
    if (replacement.isEmpty && _cutLines(c, found.start, found.end)) return 1;
    final put = _tableApart(c.text, found, replacement);
    c.value = TextEditingValue(text: c.text.replaceRange(found.start, found.end, put), selection: TextSelection.collapsed(offset: found.start + put.length));
    return 1;
  }
  throw TextNotFound(find, texts);
}

/// Where the rows [find] of a table stand in [text] when some of them got more cells since ("| Day | Km |" is "| Day | Km | Miles |" now).
/// Null when they do not, or stand there more than once.
TextRange? _grownTable(String text, String find) {
  final rows = [for (final l in find.trim().split('\n')) l.trim()], lines = text.split('\n');
  if (rows.length < 3 || rows.any((r) => !r.startsWith('|') || !r.endsWith('|') || r.length < 3)) return null;
  final starts = [
    for (var i = 0; i + rows.length <= lines.length; i++)
      if ([for (var k = 0; k < rows.length; k++) lines[i + k].trim().startsWith(rows[k])].every((same) => same)) i,
  ];
  if (starts.length != 1) return null;
  final at = starts.single, start = lines.take(at).fold(0, (n, l) => n + l.length + 1);
  return TextRange(start: start, end: start + lines.sublist(at, at + rows.length).join('\n').length);
}

/// How the text at [start, end) of [c] is formatted, as a format that gives other text the same: what the format painter copies.
NoteFormat _looksAt(RichInlineTextController c, int start, int end) {
  final text = c.text;
  var a = start;
  while (a < end - 1 && text[a].trim().isEmpty) {
    a++;
  }
  final inline = {'**': false, '*': false, '~~': false, '`': false};
  var yellow = false, raised = false, lowered = false;
  for (final b in parseMarkdown(text)) {
    for (final m in b.markup) {
      if ((m.kind != MdMarkupKind.pair && m.kind != MdMarkupKind.code) || m.innerStart > a || a >= m.innerEnd) continue;
      final mark = m.kind == MdMarkupKind.code ? '`' : text.substring(m.start, m.innerStart);
      switch (mark) {
        case '***':
          inline['**'] = inline['*'] = true;
        case '**':
          inline['**'] = true;
        case '*' || '_':
          inline['*'] = true;
        case '~~':
          inline['~~'] = true;
        case '`':
          inline['`'] = true;
        case '==':
          yellow = true;
        case '^':
          raised = true;
        case '~':
          lowered = true;
      }
    }
  }
  String? value(AttributeType t) => c.attributeAt(t, a + 1)?.value;
  bool has(AttributeType t) => c.attributeAt(t, a + 1) != null;
  final style = lineStyleAt(text, a);
  final layout = paragraphFormatAt(text, a);
  return NoteFormat(
    target: '',
    inline: inline,
    marks: {
      AttributeType.underline: has(AttributeType.underline),
      AttributeType.superscript: raised || has(AttributeType.superscript),
      AttributeType.subscript: lowered || has(AttributeType.subscript),
    },
    values: {
      AttributeType.color: value(AttributeType.color),
      AttributeType.font: value(AttributeType.font),
      AttributeType.size: value(AttributeType.size),
      AttributeType.highlight: yellow ? NoteFormat._yellow : value(AttributeType.highlight),
    },
    setsBlock: true,
    block: style,
    align: layout.align,
    indent: layout.indent,
    spacing: layout.spacing,
  );
}

NoteFormat _formatLike(List<RichInlineTextController> texts, String quote) {
  for (final c in texts) {
    final found = findInText(c.text, quote);
    if (found != null) return _looksAt(c, found.start, found.end);
  }
  throw ExtensionError('The text to copy the formatting from is not in the note: "$quote".');
}

/// What the formatting of [texts] (named by [labels]) is, in words for a model to read: each line as it is written (the Markdown
/// marks and the layout token at the start of a line are part of it), and under it the looks kept beside the text, which Markdown
/// cannot say (font, size, colour, underline...). [target] says what to look at: `all`, `selection` or text of the note.
String describeNoteFormatting(List<RichInlineTextController> texts, List<String> labels, {String target = 'all', int limit = 8000}) {
  final out = StringBuffer(
      'Lines are shown as they are written: **bold**, *italic*, ~~strike~~, ==highlight==, ^raised^, ~lowered~, `code`, # headings, - and 1. lists, > quotes, '
      'and a {align=.. indent=.. spacing=..} token at the start of a laid-out paragraph are part of the text. "Looks" are kept beside the text: '
      'font, size (points), color, highlight, underline.\n');
  var shown = 0;
  for (var i = 0; i < texts.length; i++) {
    final c = texts[i];
    final text = c.text;
    if (text.trim().isEmpty) continue;
    TextRange? range;
    switch (target.toLowerCase()) {
      case 'all':
        range = TextRange(start: 0, end: text.length);
      case 'selection':
        range = c.selection.isValid && !c.selection.isCollapsed ? TextRange(start: c.selection.start, end: c.selection.end) : null;
      default:
        range = findInText(text, target);
    }
    if (range == null) continue;
    shown++;
    out.writeln('\n== ${labels[i]} ==');
    var at = 0, n = 0;
    for (final line in text.split('\n')) {
      n++;
      final end = at + line.length;
      if (end >= range.start && (at < range.end || at == range.start)) out.writeln('$n| $line');
      at = end + 1;
    }
    final looks = [
      for (final a in c.attributes.toList()..sort((x, y) => x.start.compareTo(y.start)))
        if (a.end > range.start && a.start < range.end) a,
    ];
    if (looks.isNotEmpty) {
      out.writeln('Looks:');
      for (final a in looks) {
        final quoted = text.substring(a.start.clamp(0, text.length), a.end.clamp(0, text.length)).replaceAll('\n', ' ');
        final value = switch (a.type) {
          AttributeType.font => 'font=${a.value}',
          AttributeType.size => 'size=${a.value}',
          AttributeType.color => 'color=${a.value}',
          AttributeType.highlight => 'highlight=${a.value ?? 'yellow'}',
          _ => a.type.name,
        };
        out.writeln('- "${quoted.length > 40 ? '${quoted.substring(0, 40)}...' : quoted}": $value');
      }
    } else {
      out.writeln('Looks: none.');
    }
  }
  if (shown == 0) {
    throw ExtensionError(target.toLowerCase() == 'selection'
        ? 'Nothing is selected.'
        : (target.toLowerCase() == 'all' ? 'The note has no text.' : 'This text is not in the note: "$target".'));
  }
  final s = out.toString();
  return s.length > limit ? '${s.substring(0, limit)}\n... (cut: ask for one part by its text)' : s;
}

/// A text that was named is not in what can be changed. [lines] are lines that are there (all of them, or the headings and as many
/// others as there is room for), for who may read the note; the message does not have them.
class TextNotFound extends ExtensionError {
  final String quote;
  final List<String> lines;
  TextNotFound(this.quote, List<RichInlineTextController> texts)
      : lines = _linesOf(texts),
        super('This text is not in the note, or it is in a part that cannot be changed: "${quote.length > 120 ? '${quote.substring(0, 120)}...' : quote}".');

  static List<String> _linesOf(List<RichInlineTextController> texts, {int most = 40}) {
    final all = [
      for (final c in texts)
        for (final line in c.text.split('\n'))
          if (line.trim().isNotEmpty) line.trim(),
    ];
    var kept = all;
    if (all.length > most) {
      final headings = {for (final (i, l) in all.indexed) if (_headingLevel(l) > 0) i}.take(most - 5).toSet();
      final step = all.length / (most - headings.length);
      final places = {...headings, for (var i = 0; i < most - headings.length - 1; i++) (i * step).floor(), all.length - 1}.toList()..sort();
      kept = [for (final i in places) all[i]];
    }
    return [for (final l in kept) l.length > 70 ? l.substring(0, 70) : l];
  }
}

final _heading = RegExp(r'^(#{1,6}) ');
int _headingLevel(String line) => _heading.firstMatch(line.substring(paragraphFormatOf(line)?.$1 ?? 0))?.group(1)?.length ?? 0;

/// Which of [texts] has the place that [quote] names, and where in it. Only a place to put something next to is looked for, so a quote
/// that was shortened ("..."), goes over several lines or has a word wrong is taken too, when one line is clearly meant. The numbers
/// in it have to be right: "Exercise 3" is never "Exercise 4". Of several lines the last is taken, or with [first] the first.
(RichInlineTextController, TextRange)? _placeOf(List<RichInlineTextController> texts, String quote, {bool first = false}) {
  (RichInlineTextController, TextRange)? find(String q) {
    for (final c in texts) {
      final found = findInText(c.text, q);
      if (found != null) return (c, found);
    }
    return null;
  }

  final whole = find(quote);
  if (whole != null) return whole;
  final pieces = [
    for (final piece in quote.split(RegExp(r'\n|\.{3}|\u2026')))
      if (piece.replaceAll(RegExp(r'^[\s"\u201c\u201d\u201e\u00ab\u00bb]+|[\s"\u201c\u201d\u201e\u00ab\u00bb]+$'), '') case final p when _words(p).length > 1 || (p.length > 3 && !quote.trim().contains('\n'))) p,
  ];
  for (final piece in first ? pieces : pieces.reversed) {
    final found = find(piece);
    if (found != null) return found;
  }
  // the line with the most words in common
  final wanted = _words(quote);
  if (wanted.length < 3) return null;
  final numbers = wanted.where(_isNumber).toSet();
  (RichInlineTextController, TextRange)? best;
  var most = 0.0, second = 0.0;
  for (final c in texts) {
    var at = 0;
    for (final line in c.text.split('\n')) {
      final words = _words(line);
      final both = words.intersection(wanted).length;
      final alike = words.isEmpty ? 0.0 : 2 * both / (words.length + wanted.length);
      if (alike > second && words.where(_isNumber).toSet().containsAll(numbers)) {
        if (alike > most) {
          second = most;
          most = alike;
          best = (c, TextRange(start: at, end: at + line.length));
        } else {
          second = alike;
        }
      }
      at += line.length + 1;
    }
  }
  return most >= 0.7 && most - second >= 0.1 ? best : null;
}

Set<String> _words(String s) => {for (final m in RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(s.toLowerCase())) m.group(0)!};
bool _isNumber(String word) => RegExp(r'^\p{N}+$', unicode: true).hasMatch(word);

/// Where [text] goes after the line that ends at [end]: right there, but a section of its own goes after the whole section of a
/// heading (not between the heading and its text), and nothing goes into the middle of a table.
int _endOfPlace(String t, int end, String text) {
  final lineStart = end == 0 ? 0 : t.lastIndexOf('\n', end - 1) + 1;
  final line = t.substring(lineStart, end);
  final level = _headingLevel(line), own = _headingLevel(text.trimLeft().split('\n').first);
  bool table(String l) => l.trimLeft().startsWith('|');
  final bool Function(String) goesOn;
  if (level > 0 && own > 0 && own <= level) {
    goesOn = (l) => _headingLevel(l) == 0 || _headingLevel(l) > level;
  } else if (level > 0 && own > level) {
    // (a section below the title goes after the lines that belong to the title itself, or it would take them for its own)
    goesOn = (l) => _headingLevel(l) == 0;
  } else if (table(line) && !table(text)) {
    goesOn = table;
  } else {
    return end;
  }
  var at = end;
  while (at < t.length) {
    final nl = t.indexOf('\n', at + 1);
    final next = nl < 0 ? t.length : nl;
    if (!goesOn(t.substring(at + 1, next))) break;
    at = next;
  }
  // (the empty lines before what follows stay there)
  while (at > end && t.substring(t.lastIndexOf('\n', at - 1) + 1, at).trim().isEmpty) {
    at = t.lastIndexOf('\n', at - 1);
  }
  return at;
}

/// Where in [texts] something goes that starts with the words of [text]: at the end of a line ([after]) or at the start of one.
({RichInlineTextController c, int at, bool after}) _gapFor(List<RichInlineTextController> texts, String text, {String? after, String? before}) {
  final quote = after ?? before;
  if (quote == null) throw ExtensionError('Say where: "after", "before" or "at".');
  final place = _placeOf(texts, quote, first: after == null);
  if (place == null) throw TextNotFound(quote, texts);
  final (c, found) = place;
  final t = c.text;
  if (after == null) return (c: c, at: _lineStart(t, found.start), after: false);
  return (c: c, at: _endOfPlace(t, _lineEnd(t, found.end), text), after: true);
}

int _lineStart(String t, int at) => at == 0 ? 0 : t.lastIndexOf('\n', at - 1) + 1;
int _lineEnd(String t, int at) {
  final nl = t.indexOf('\n', at);
  return nl < 0 ? t.length : nl;
}

/// What goes between the text [now] and [text] that is added at its end: an empty line, or none when [text] goes on with the list that is
/// there (bullets, numbers, tasks, or short lines right below each other, such as words to learn).
String gapAtEnd(String now, String text) {
  if (now.trim().isEmpty) return '';
  final lines = now.trimRight().split('\n'), first = text.trimLeft().split('\n').first;
  final apart = now.endsWith('\n\n') || now.endsWith('\n ');
  // ("la porte = ?" is a word to learn too)
  bool short(String l) => l.trim().isNotEmpty && l.length <= 60 && !RegExp(r'^\s*(?:[#|>$`{\[]|---)|[.!:;|`$]\s*$|(?<![=:\u2013-]\s?)\?\s*$').hasMatch(l);
  final mark = _listKind(lines.last);
  // (another row of the table)
  if (_isRow(lines.last) && _isRow(first) && !RegExp(r'^[\s|:\-]+$').hasMatch(text.trimLeft().split('\n').skip(1).firstOrNull ?? 'x') && !apart) return now.endsWith('\n') ? '' : '\n';
  final goesOn = mark != null ? mark == _listKind(first) : lines.length > 2 && !text.trim().contains('\n') && _listKind(first) == null && short(first) && lines.sublist(lines.length - 3).every(short);
  if (goesOn && !apart) return now.endsWith('\n') ? '' : '\n';
  return now.endsWith('\n\n') ? '' : (now.endsWith('\n') ? '\n' : '\n\n');
}

final _fence = RegExp(r'^\s*(?:```|~~~)', multiLine: true);

/// Where a text with a block of code of its own goes that was to go to [at] of [t]: not into the block that is there, and not between
/// a line that announces it ("A loop:") and the block.
int _outsideCode(String t, int at, {required bool after}) {
  int? open;
  var start = 0;
  for (final line in t.split('\n')) {
    final end = start + line.length;
    if (_fence.hasMatch(line)) {
      if (open == null) {
        open = start;
      } else {
        final announced = open > 0 && at == open - 1 && t.substring(_lineStart(t, at), at).trimRight().endsWith(':');
        if (after && (announced || at > open && at < end)) return end;
        if (!after && at > open && at <= start) return open;
        open = null;
      }
    }
    start = end + 1;
  }
  return at;
}

/// Whether [text] is whole sentences, as no line of code is: a remark in the code has a mark before it, or stands further in.
bool _aboutCode(String text) => !text.startsWith(RegExp(r'\s')) && text.split('\n').where((l) => l.trim().isNotEmpty).every((l) => _plainLine(l) && RegExp(r'^[*"\u201c(]*\p{Lu}', unicode: true).hasMatch(l) && l.trim().contains(' ') && !l.contains(RegExp(r'^\s*(?://|--|/\*)')));

bool _isRow(String line) => line.trim().length > 2 && line.trim().startsWith('|') && line.trim().endsWith('|');

/// [text] with the line under its first row that makes a table of rows, when that was left out.
String _withTableRule(String text) {
  final lines = text.split('\n'), first = lines.indexWhere(_isRow);
  if (first < 0 || first + 1 >= lines.length || !_isRow(lines[first + 1]) || RegExp(r'^[\s|:\-]+$').hasMatch(lines[first + 1])) return text;
  final cells = RegExp(r'(?<!\\)\|').allMatches(lines[first].trim()).length - 1;
  return (lines..insert(first + 1, '|${' --- |' * cells}')).join('\n');
}

/// [replacement] as it goes in the place of [found] in [t]: a table that takes the place of running text needs lines of its own.
String _tableApart(String t, TextRange found, String replacement) {
  if (!_isRow(replacement.trim().split('\n').first) || t.substring(_lineStart(t, found.start), _lineEnd(t, found.end)).contains('|')) return replacement;
  final above = t.substring(_lineStart(t, found.start), found.start), below = t.substring(found.end, _lineEnd(t, found.end));
  final beside = found.start > 0 && above.isEmpty && _isRow(t.substring(_lineStart(t, found.start - 1), found.start - 1));
  final table = beside ? replacement : _withTableRule(replacement);
  return '${above.trim().isEmpty ? '' : '\n\n'}$table${below.trim().isEmpty ? '' : '\n\n'}';
}

/// Gives the line under the head of each table of [c] as many columns as the head has: a table that got a column more, row by row, is no
/// table any more without it.
void _fitTableRules(RichInlineTextController c) {
  final lines = c.text.split('\n'), rule = RegExp(r'^\s*\|(?:\s*:?-+:?\s*\|)+\s*$');
  int cells(String l) => RegExp(r'(?<!\\)\|').allMatches(l.trim()).length - 1;
  final edits = <({int start, int end, String text})>[];
  var at = 0;
  for (final (i, line) in lines.indexed) {
    if (i > 0 && rule.hasMatch(line) && _isRow(lines[i - 1]) && !rule.hasMatch(lines[i - 1]) && (i < 2 || !_isRow(lines[i - 2]))) {
      final has = cells(line), wants = cells(lines[i - 1]);
      if (wants > has) {
        edits.add((start: at + line.trimRight().length, end: at + line.trimRight().length, text: '---|' * (wants - has)));
      } else if (wants < has && wants > 0) {
        final bars = RegExp(r'\|').allMatches(line).toList();
        edits.add((start: at + bars[wants].end, end: at + line.length, text: ''));
      }
    }
    at += line.length + 1;
  }
  c.replaceRanges(edits);
}

typedef _Numbers = ({List<({int start, int end, int number, String text})> items, bool runsOn});

/// The numbered lists of [t]: their items one below the other, with what is indented under them; and whether each number follows the last.
List<_Numbers> _numberedLists(String t) {
  final lists = <_Numbers>[];
  var items = <({int start, int end, int number, String text})>[];
  int? indent;
  var fenced = false;
  void close() {
    if (items.length > 1) lists.add((items: items, runsOn: [for (var i = 1; i < items.length; i++) items[i].number == items[i - 1].number + 1].every((ok) => ok)));
    items = [];
    indent = null;
  }

  var at = 0;
  for (final line in t.split('\n')) {
    if (_fence.hasMatch(line)) fenced = !fenced;
    final m = fenced ? null : RegExp(r'^([ \t]*)(\d{1,4})[.)] ').firstMatch(line), depth = line.length - line.trimLeft().length;
    if (m != null && (indent == null || depth == indent)) {
      indent = depth;
      items.add((start: at + m[1]!.length, end: at + m[1]!.length + m[2]!.length, number: int.parse(m[2]!), text: line.substring(m[1]!.length + m[2]!.length).trim()));
    } else if (indent == null || line.trim().isEmpty || depth <= indent!) {
      close();
    }
    at += line.length + 1;
  }
  close();
  return lists;
}

/// Does [change] and numbers on the lists it added to, took from or put in another order: only those whose numbers ran on before.
T _numbered<T>(List<RichInlineTextController> texts, T Function() change, {bool onlyWhenLinesChange = false}) {
  final before = [for (final c in texts) c.text];
  final result = change();
  for (final (i, c) in texts.indexed) {
    if (c.text != before[i]) _fitTableRules(c);
  }
  final ran = [for (final t in before) ..._numberedLists(t).where((l) => l.runsOn)];
  if (ran.isEmpty) return result;
  for (final (i, c) in texts.indexed) {
    if (c.text == before[i] || onlyWhenLinesChange && '\n'.allMatches(c.text).length == '\n'.allMatches(before[i]).length) continue;
    final edits = <({int start, int end, String text})>[];
    for (final list in _numberedLists(c.text)) {
      final now = {for (final item in list.items) item.text};
      final was = ran.where((l) => l.items.where((item) => now.contains(item.text)).length * 2 >= math.min(l.items.length, now.length)).firstOrNull;
      if (was == null) continue;
      // (the second half of a list that was parted goes on from the first; one whose first item is gone begins with its number)
      final first = was.items.first, headless = list.items.first.number > first.number && !c.text.contains(first.text);
      // ("0. Dracula" before the first of a list that begins with 1)
      if (list.runsOn && !headless && !(list.items.first.number == 0 && first.number > 0)) continue;
      for (final (n, item) in list.items.indexed) {
        if (item.number != first.number + n) edits.add((start: item.start, end: item.end, text: '${first.number + n}'));
      }
    }
    c.replaceRanges(edits);
  }
  return result;
}

String? _listKind(String line) {
  final m = RegExp(r'^\s*(?:([-*+]) (\[[ xX]\] )?|(\d+)[.)] )').firstMatch(line);
  return m == null ? null : (m[3] != null ? 'number' : (m[2] != null ? 'task' : 'bullet'));
}

/// [text], the items of a list that are to go right after the line of [t] that ends at [at], as deep as the items under that line: between
/// an item and its points there is only room for one more of the points.
String _asChildren(String text, String t, int at) {
  final item = RegExp(r'^(\s*)(?:[-*+]|\d+[.)]) ');
  final own = item.firstMatch(t.substring(_lineStart(t, at), _lineEnd(t, at)));
  final rest = at >= t.length ? '' : t.substring(math.min(_lineEnd(t, at) + 1, t.length)).split('\n').first;
  final child = item.firstMatch(rest);
  final lines = text.split('\n');
  if (own == null || child == null || child[1]!.length <= own[1]!.length || !lines.every((l) => l.trim().isEmpty || item.hasMatch(l))) return text;
  if ((item.firstMatch(lines.first)?[1]!.length ?? 0) > own[1]!.length) return text;
  return [for (final l in lines) l.trim().isEmpty ? l : '${child[1]}$l'].join('\n');
}

/// [text], the items of a list that are to go right before the item [below], as deep as that one when it is deeper.
String _asDeepAs(String text, String below) {
  final item = RegExp(r'^(\s*)(?:[-*+]|\d+[.)]) '), lines = text.split('\n');
  final deep = item.firstMatch(below)?[1] ?? '', own = item.firstMatch(lines.first)?[1];
  if (own == null || deep.length <= own.length || !lines.every((l) => l.trim().isEmpty || item.hasMatch(l))) return text;
  return [for (final l in lines) l.trim().isEmpty ? l : '$deep$l'].join('\n');
}

/// [text] as rows of the table that the row [next] beside it is of, when it is written as such but for the bars around it ("60 | 4,8").
String _asRows(String text, {required String next}) {
  int cells(String l) => RegExp(r'(?<!\\)\|').allMatches(l.trim().replaceAll(RegExp(r'^\||(?<!\\)\|$'), '')).length + 1;
  final lines = text.split('\n');
  final row = next.trim();
  if (!row.startsWith('|') || cells(row) < 2 || lines.any((l) => !l.contains('|') || cells(l) != cells(row))) return text;
  return [for (final l in lines) '| ${l.trim().replaceAll(RegExp(r'^\||(?<!\\)\|$'), '').trim()} |'].join('\n');
}

/// Whether [line] is running text, whole sentences: no heading, list, quote, table, rule or formula, and no word on a line of its own.
bool _plainLine(String line) => RegExp(r'[.!?\u2026][*"\u201c\u201d\u00bb)]*\s*$').hasMatch(line) && lineMarkLength(line) == 0 && _headingLevel(line) == 0 && !RegExp(r'^\s*(?:[|>`$\[{\\]|---)').hasMatch(line);

/// Whether the line of [t] that ends ([after]) or starts at [at] is a paragraph with an empty line on both sides, in a text that has others.
bool _standsAlone(String t, int at, {required bool after}) {
  final start = after ? _lineStart(t, at) : at, end = _lineEnd(t, start);
  if (after && end != at || !_plainLine(t.substring(start, end)) || !t.trim().contains('\n\n')) return false;
  final above = t.substring(0, start), below = t.substring(end);
  return (above.trim().isEmpty || above.endsWith('\n\n')) && (below.trim().isEmpty || below.startsWith('\n\n'));
}

bool _headingAt(String t, int at) => _headingLevel(t.substring(at, _lineEnd(t, at))) > 0;

/// [text] as it is put on lines of its own: without the line breaks a model writes around it, and without a lone space before it.
String asOwnLines(String text) => text.trim().isEmpty ? text : _fencesApart(pipedTables(text).replaceAll(_outerBreaks, '').replaceFirst(RegExp(r'^ (?=[^\s\-*+>\d])'), ''));

/// [text] with the marks of its code blocks on lines of their own ("Example: ```sql" and what follows would be no code).
String _fencesApart(String text) => text.contains('\n') && text.contains('```')
    ? text.replaceAllMapped(RegExp(r'^([^`\n]*[^`\s])[ \t]*(```[\w+#-]*)[ \t]*$', multiLine: true), (m) => '${m[1]}\n${m[2]}')
    : text;

/// Puts [text] into the first of [texts] that has the line [after] or [before] is on (see [_placeOf]), on a line of its own after or
/// before that line; or at the start of the first text ([atStart]). Fails with [TextNotFound] when the line is not there.
void insertNoteText(List<RichInlineTextController> texts, String text, {String? after, String? before, bool atStart = false}) =>
    _numbered(texts, () => _insertNoteText(texts, text, after: after, before: before, atStart: atStart));

void _insertNoteText(List<RichInlineTextController> texts, String text, {String? after, String? before, bool atStart = false}) {
  // (it gets a line of its own here: line breaks written around it would tear a list apart)
  text = asOwnLines(text);
  if (atStart) {
    final c = texts.first;
    c.replaceRanges([(start: 0, end: 0, text: c.text.isEmpty ? text : '$text\n')]);
    return;
  }
  var gap = _gapFor(texts, text, after: after, before: before);
  // (a mark that was to close the code above, which is closed already, would open it again for all that follows)
  final own = text.split('\n');
  if (_fence.allMatches(text).length.isOdd && RegExp(r'^\s*(?:```|~~~)\s*$').hasMatch(own.first) && own.length > 1) text = asOwnLines(own.skip(1).join('\n'));
  // (a sentence about the code does not go into it either)
  if (_fence.hasMatch(text) || _aboutCode(text)) gap = (c: gap.c, at: _outsideCode(gap.c.text, gap.at, after: gap.after), after: gap.after);
  // (a new section has an empty line around it where the sections of the note have one)
  final t = gap.c.text;
  text = _asRows(text, next: t.substring(gap.after ? _lineStart(t, gap.at) : gap.at, _lineEnd(t, gap.after ? _lineStart(t, gap.at) : gap.at)));
  if (!t.substring(gap.after ? _lineStart(t, gap.at) : gap.at).trimLeft().startsWith('|')) text = _withTableRule(text);
  text = gap.after ? _asChildren(text, t, gap.at) : _asDeepAs(text, t.substring(gap.at, _lineEnd(t, gap.at)));
  // (rows named by what stands below or beside the table: they go on with it, or they would be no table)
  if (text.split('\n').every(_isRow) && !text.contains(RegExp(r'^[\s|:\-]+$', multiLine: true))) {
    final above = t.substring(0, gap.at).trimRight(), row = above.substring(_lineStart(above, above.length));
    int cells(String l) => RegExp(r'(?<!\\)\|').allMatches(l.trim()).length;
    if (_isRow(row) && cells(row) == cells(text.split('\n').first) && above.length < gap.at) {
      gap.c.replaceRanges([(start: above.length, end: above.length, text: '\n$text')]);
      return;
    }
  }
  // (a paragraph next to one that has empty lines around it gets one too)
  final apart = _standsAlone(t, gap.at, after: gap.after) && _plainLine(text.trimLeft().split('\n').first);
  final space = apart || (_headingLevel(text.trimLeft().split('\n').first) > 0 || !gap.after && _headingAt(t, gap.at)) && RegExp(r'\n\n#{1,6} ').hasMatch(t) ? '\n\n' : '\n';
  // ("# a remark" in code is no heading)
  final between = space.length > 1 && _fence.allMatches(t.substring(0, _lineStart(t, gap.at))).length.isOdd && !_fence.hasMatch(text) ? '\n' : space;
  gap.c.replaceRanges([(start: gap.at, end: gap.at, text: gap.after ? '$between$text' : '$text$between')]);
}

/// What of [t] is meant by the words at [found] when they are to be moved, and whether that is whole lines: a heading stands for its
/// whole section, whole sentences for themselves, and a few words for the line they are in.
({int start, int end, bool lines}) _passageAt(String t, TextRange found) {
  final top = _lineStart(t, found.start);
  final bottom = _lineEnd(t, math.max(found.start, found.end - 1));
  final line = t.substring(top, bottom);
  if (line.contains('\n')) return (start: top, end: bottom, lines: true);
  if (_headingLevel(line) > 0) return (start: top, end: _endOfPlace(t, bottom, line), lines: true);
  bool mark(int i) => '*~`='.contains(t[i]);
  var a = found.start, b = found.end;
  while (a > top && mark(a - 1)) {
    a--;
  }
  while (b < bottom && mark(b)) {
    b++;
  }
  final lead = t.substring(math.min(top + lineMarkLength(line), a), a).trimRight(), rest = t.substring(b, bottom).trim();
  final ends = RegExp(r'[.!?\u2026][*~`="\u201d\u00bb)]*$');
  final sentences = (lead.isEmpty || ends.hasMatch(lead)) && (rest.isEmpty || ends.hasMatch(t.substring(a, b).trimRight()));
  return sentences && (lead.isNotEmpty || rest.isNotEmpty) ? (start: a, end: b, lines: false) : (start: top, end: bottom, lines: true);
}

/// Takes [start] to [end] out of [c]: whole lines with their line break and, between two empty lines or at the end, the empty ones that would be left over.
void _cut(RichInlineTextController c, int start, int end, {required bool lines}) {
  final t = c.text;
  if (!lines) {
    if (end < t.length && t[end] == ' ') {
      end++;
    } else if (start > 0 && t[start - 1] == ' ') {
      start--;
    }
  } else {
    if (end < t.length) {
      end++;
    } else {
      while (start > 0 && t[start - 1] == '\n') {
        start--;
      }
    }
    if (start == 0 || start > 1 && t[start - 1] == '\n' && t[start - 2] == '\n') {
      while (end < t.length && t[end] == '\n') {
        end++;
      }
    }
  }
  c.replaceRanges([(start: start, end: end, text: '')]);
}

/// Moves the passage of [texts] that [what] names (see [_passageAt]) after or before the line that is named, or to the start or the end
/// of the text it is in, with its formatting. False when it stands there already. When something is not there it fails with an
/// [ExtensionError], and nothing has changed.
bool moveNoteText(List<RichInlineTextController> texts, String what, {String? after, String? before, bool atStart = false, bool atEnd = false}) =>
    _numbered(texts, () => _moveNoteText(texts, what, after: after, before: before, atStart: atStart, atEnd: atEnd));

bool _moveNoteText(List<RichInlineTextController> texts, String what, {String? after, String? before, bool atStart = false, bool atEnd = false}) {
  bool move(List<RichInlineTextController> texts) {
    var from = -1;
    TextRange? found;
    for (var i = 0; i < texts.length && found == null; i++) {
      found = findInText(texts[i].text, what);
      from = i;
    }
    if (found == null && !what.trim().contains('\n')) {
      final near = _placeOf(texts, what, first: true);
      if (near != null) {
        from = texts.indexOf(near.$1);
        found = near.$2;
      }
    }
    if (found == null) throw TextNotFound(what, texts);
    final source = texts[from], was = source.text;
    final p = _passageAt(was, found);
    final moved = was.substring(p.start, p.end);
    final looks = [
      for (final a in source.attributes)
        if (a.start < p.end && a.end > p.start) a.moved(math.max(a.start, p.start) - p.start, math.min(a.end, p.end) - p.start),
    ];
    _cut(source, p.start, p.end, lines: p.lines);
    final RichInlineTextController c;
    final int at;
    final bool below;
    if (atStart || atEnd) {
      c = source;
      // (the first section stands below the title of the note, not above it)
      final first = _lineEnd(c.text, 0), title = _headingLevel(c.text.substring(0, first));
      final under = atStart && title > 0 && _headingLevel(moved.split('\n').first) > title;
      at = under ? _endOfPlace(c.text, first, moved) : (atStart ? 0 : c.text.trimRight().length);
      below = !atStart || under;
    } else {
      try {
        final gap = _gapFor(texts, moved, after: after, before: before);
        c = gap.c;
        at = gap.at;
        below = gap.after;
      } on TextNotFound {
        if (findInText(moved, after ?? before!) != null) throw ExtensionError('The place you named is in the text that is to be moved: name a line outside of it.');
        rethrow;
      }
    }
    // (a section has an empty line between it and what it stands next to)
    final gap = c.text.isEmpty ? '' : (_headingLevel(moved.split('\n').first) > 0 || !below && _headingAt(c.text, at) ? '\n\n' : '\n');
    final added = below ? '$gap$moved' : '$moved$gap';
    c.replaceRanges([(start: at, end: at, text: added)]);
    final start = at + (below ? gap.length : 0);
    // (it keeps its own look: that of the text it now stands behind ends where that text does)
    final kept = [for (final a in c.attributes) a.start < at && a.end == at + added.length ? a.moved(a.start, at) : a];
    c.attributes
      ..clear()
      ..addAll(kept)
      ..addAll([for (final a in looks) a.moved(a.start + start, a.end + start)]);
    c.attributesChanged();
    return !identical(c, source) || c.text != was;
  }

  // (tried on copies first: a place that is not there must not cost the text)
  if (!move([for (final c in texts) scratchCopy(c)])) return false;
  return move(texts);
}

/// Puts the lines of the one of [texts] that has them in the order in which [wanted] has them, with the headings that [wanted] adds.
/// The lines stay those of the note, with their formatting: of [wanted] only the order, the headings and the empty lines are taken, and
/// the list mark or indentation of a line that had none. Every line between the first and the last one that is named has to be there, and
/// nothing but headings may be new: otherwise it fails with an [ArrangeError], and nothing has changed. Lines above and below that were
/// not named stay where they are, and are given back ([apart]).
({bool changed, List<String> apart}) arrangeNoteText(List<RichInlineTextController> texts, String wanted) => _numbered(texts, () => _arrangeNoteText(texts, wanted));

({bool changed, List<String> apart}) _arrangeNoteText(List<RichInlineTextController> texts, String wanted) {
  final lines = wanted.trim().split('\n').map((l) => l.trimRight()).toList();
  RichInlineTextController? c;
  var most = 0;
  var placed = <int, int>{};
  for (final t in texts) {
    final found = _placedLines(t.text.split('\n'), lines);
    if (found.length > most) (c, most, placed) = (t, found.length, found);
  }
  if (c == null) throw ArrangeError(missing: const [], added: [for (final l in lines) if (l.trim().isNotEmpty) l]);
  final t = c.text, old = t.split('\n');
  final first = placed.values.reduce(math.min), last = placed.values.reduce(math.max), named = placed.values.toSet();
  final missing = [for (var i = first; i <= last; i++) if (old[i].trim().isNotEmpty && !named.contains(i)) old[i].trim()];
  // (the title and the names of the parts, which only stand in what the model read)
  // (a part whose headings are all sent one level up, while the title above it stays: they keep theirs, and new ones go with them)
  final sent = [for (final e in placed.entries) if (_headingLevel(lines[e.key]) > 0 && _headingLevel(old[e.value]) > 0) _headingLevel(old[e.value]) - _headingLevel(lines[e.key])];
  final up = sent.isEmpty ? 0 : sent.reduce(math.min);
  if (up > 0 && old.take(first).any((l) => _headingLevel(l) == 1)) {
    for (final (i, l) in lines.indexed) {
      if (_headingLevel(l) > 0) lines[i] = '${'#' * math.min(up, 6 - _headingLevel(l))}$l';
    }
  }
  bool label(int i) => i == 0 && lines[i].startsWith('Title: ') || RegExp(r'^\[[^\]]+\]$').hasMatch(lines[i].trim());
  final added = [for (final (i, l) in lines.indexed) if (l.trim().isNotEmpty && !placed.containsKey(i) && _headingLevel(l) == 0 && !label(i)) l.trim()];
  if (missing.isNotEmpty || added.isNotEmpty) throw ArrangeError(missing: missing, added: added);

  final starts = <int>[0];
  for (final l in old) {
    starts.add(starts.last + l.length + 1);
  }
  final start = starts[first], end = starts[last] + old[last].length;
  final out = StringBuffer();
  final looks = [
    for (final a in c.attributes)
      if (a.start < start) a.moved(a.start, math.min(a.end, start)),
  ];
  var empty = true;
  for (final (i, l) in lines.indexed) {
    final from = placed[i];
    if (from == null && (l.trim().isEmpty ? empty : _headingLevel(l) == 0)) continue;
    empty = l.trim().isEmpty;
    if (out.isNotEmpty) out.write('\n');
    if (from == null) {
      out.write(l.trim());
      continue;
    }
    final was = old[from], level = _headingLevel(l), marks = lineMarkLength(was);
    final String mark;
    final int cut;
    if (level > 0 && level != _headingLevel(was)) {
      (mark, cut) = ('${'#' * level} ', marks);
    } else if (level == 0 && marks == 0 && was == was.trimLeft() && lineMarkLength(l) > 0) {
      (mark, cut) = (l.substring(0, lineMarkLength(l)), 0);
    } else {
      (mark, cut) = ('', 0);
    }
    final to = start + out.length + mark.length, own = starts[from] + cut, stop = starts[from] + was.length;
    out.write('$mark${was.substring(cut)}');
    for (final a in c.attributes) {
      if (a.start < stop && a.end > own) looks.add(a.moved(math.max(a.start, own) - own + to, math.min(a.end, stop) - own + to));
    }
  }
  final apart = [for (final (i, l) in old.indexed) if ((i < first || i > last) && l.trim().isNotEmpty) l.trim()];
  final now = out.toString().trimRight();
  if (now == t.substring(start, end)) return (changed: false, apart: apart);
  final shift = now.length - (end - start);
  looks.addAll([for (final a in c.attributes) if (a.end > end) a.moved(math.max(a.start, end) + shift, a.end + shift)]);
  c.replaceRanges([(start: start, end: end, text: now)]);
  c.attributes
    ..clear()
    ..addAll(looks);
  c.attributesChanged();
  return (changed: true, apart: apart);
}

/// Which line of [old] each line of [wanted] is: the same line, or one with the same words (a model writes marks differently). A heading
/// is looked for last: it may be new and have the words of a line that is there too.
Map<int, int> _placedLines(List<String> old, List<String> wanted) {
  String plain(String l) => RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(l.toLowerCase()).map((m) => m[0]).join(' ');
  final placed = <int, int>{}, taken = <int>{};
  void look(bool Function(String line) which, String Function(String line) key) {
    final open = <String, List<int>>{};
    for (final (i, l) in old.indexed) {
      if (l.trim().isNotEmpty && !taken.contains(i)) (open[key(l)] ??= []).add(i);
    }
    for (final (i, l) in wanted.indexed) {
      if (l.trim().isEmpty || placed.containsKey(i) || !which(l) || key(l).isEmpty) continue;
      final there = open[key(l)];
      if (there == null || there.isEmpty) continue;
      taken.add(placed[i] = there.removeAt(0));
    }
  }

  look((l) => true, (l) => l.trim());
  look((l) => _headingLevel(l) == 0, plain);
  // (a list in a new order is often sent with new numbers already)
  final number = RegExp(r'^\s*\d{1,3}[.)] ');
  look((l) => number.hasMatch(l), (l) => number.hasMatch(l) ? plain(l.replaceFirst(number, '')) : '');
  look((l) => _headingLevel(l) > 0, plain);
  return placed;
}

/// Lines that were lost or made up in a new order of the lines of a note (see [arrangeNoteText]).
class ArrangeError extends ExtensionError {
  final List<String> missing, added;
  ArrangeError({required this.missing, required this.added}) : super(tr('The new order does not have the same lines as the note.'));
}

/// The whole section of the heading [heading] of [texts], exactly as it stands there: the heading and all the lines under it. Null when
/// [heading] is no heading of them, or nothing is under it.
String? sectionOfNoteText(List<RichInlineTextController> texts, String heading) {
  if (heading.trim().contains('\n')) return null;
  for (final c in texts) {
    final found = findInText(c.text, heading.trim());
    if (found == null || !_headingAt(c.text, _lineStart(c.text, found.start))) continue;
    final p = _passageAt(c.text, found), section = c.text.substring(p.start, p.end).trimRight();
    return section.contains('\n') ? section : null;
  }
  return null;
}

const _underHeading = 15;

/// The last of [lines], or all of the code block that ends with it when that is short.
List<String> _codeAtEnd(List<String> lines) {
  if (!RegExp(r'^\s*(?:```|~~~)\s*$').hasMatch(lines.last)) return [lines.last];
  final from = lines.lastIndexWhere(_fence.hasMatch, lines.length - 2);
  return from < 0 || lines.length - from > 20 ? [lines.last] : lines.sublist(from);
}

/// The place in [texts] where [text] stands, for who put it there: its section, and the lines above and below it. Empty when it is
/// not found. Of a heading alone: all the lines that are under it now (the first [_underHeading]), as it may have caught lines that belong elsewhere.
String placeOfNoteText(List<RichInlineTextController> texts, String text) {
  String short(String l) => l.length > 90 ? '${l.substring(0, 90)}...' : l;
  for (final c in texts) {
    final t = c.text;
    final at = t.lastIndexOf(text.trim());
    if (text.trim().isEmpty || at < 0) continue;
    final own = t.substring(_lineStart(t, at), _lineEnd(t, at + text.trim().length)).split('\n').where((l) => l.trim().isNotEmpty).toList();
    final above = t.substring(0, _lineStart(t, at)).split('\n').where((l) => l.trim().isNotEmpty).toList();
    final below = t.substring(_lineEnd(t, at + text.trim().length)).split('\n').where((l) => l.trim().isNotEmpty).toList();
    final level = own.length == 1 ? _headingLevel(own.first) : 0;
    final under = level == 0 ? const <String>[] : below.takeWhile((l) => _headingLevel(l) == 0 || _headingLevel(l) > level).toList();
    final section = above.reversed.where((l) => _headingLevel(l) > 0).firstOrNull;
    return [
      if (section != null && section != above.last) '${short(section)}\n...',
      if (above.isEmpty) '(start)' else for (final l in _codeAtEnd(above)) short(l),
      // (code is shown whole: with lines left out it looks broken, and a model takes it out again)
      if (own.length <= 20 && own.any(_fence.hasMatch)) ...own.map(short) else ...[
        short(own.first),
        if (own.length > 2) '...',
        if (own.length > 1) short(own.last),
      ],
      for (final l in under.take(_underHeading)) short(l),
      if (under.length > _underHeading) '...' else if (under.length < below.length) short(below[under.length]) else '(end)',
    ].join('\n');
  }
  return '';
}
