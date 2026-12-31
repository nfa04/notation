/// What a person highlighted, as quotes: the words under the marks, put together into passages, and what is checked of a passage that
/// something else claims to quote.
///
/// Pure: marks and the words of pages in, quotes out. Reading the note and the PDF is in quote_reader.dart.
library;

import 'dart:math' as math;
import 'dart:ui' show Rect;

import '../models/pdf_models.dart';

/// One mark over a page of a note: a highlight, or a line of the highlighter or marker that lies over words. [rect] is in page units,
/// [color] as ARGB (without the see-through part it is the same colour for a highlight and a pen), [comment] what was said about it.
class QuoteMark {
  /// The id of the highlight or line: the same after pages were moved, the file written again or the slides replaced.
  final String id;
  final int page;
  final Rect rect;
  final int color;
  final String comment;

  const QuoteMark({this.id = '', required this.page, required this.rect, required this.color, this.comment = ''});
}

/// The colour of [argb] as colours are told apart: without how see-through it is.
int quoteColor(int argb) => argb & 0xFFFFFF;

class Quote {
  final String noteId;

  /// The note's title, for the list of a course.
  final String noteTitle;

  /// The marks of the passage, in reading order.
  final List<QuoteMark> marks;

  /// The words; empty when they could not be read (a scan), until the person types them.
  final String text;

  /// The page number as it is printed (see [printedPage]).
  final String pageLabel;

  /// Names the passage by the id of its first mark.
  final String anchor;

  /// When the passage was read, after every move of the note's pages made before (see `PageMoves`).
  final int since;

  /// Whether the note has one PDF only.
  final bool onlyFile;

  /// The file the passage is in: what a source is asked for once.
  final String fileKey;
  final String fileName;

  const Quote({required this.noteId, this.noteTitle = '', required this.marks, required this.text, required this.pageLabel, required this.anchor, this.fileKey = '', this.fileName = '', this.since = 0, this.onlyFile = true});

  /// The page of the note the passage starts on.
  int get page => marks.first.page;
  int get color => quoteColor(marks.first.color);
  String get comment => {for (final m in marks) if (m.comment.isNotEmpty) m.comment}.join(' ');

  List<String> get markIds => [for (final m in marks) m.id];

  Quote withTitle(String title) => Quote(noteId: noteId, noteTitle: title, marks: marks, text: text, pageLabel: pageLabel, anchor: anchor, fileKey: fileKey, fileName: fileName, since: since, onlyFile: onlyFile);
}

/// The printed number of page [filePage] (zero-based) of a file: its page label where the PDF has one, else the page of the PDF.
String printedPage(List<String>? labels, int filePage) {
  final label = labels != null && filePage < labels.length ? labels[filePage].trim() : '';
  return label.isEmpty ? '${filePage + 1}' : label;
}

// ---- putting words together --------------------------------------------------

const _hyphens = ['-', '\u00AD', '\u2010', '\u0002', '\uFFFE'];

/// The words of [lines] as one text: a word cut at the end of a line is put together again.
String joinLines(Iterable<String> lines) {
  var out = '';
  for (final raw in lines) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (out.isEmpty) {
      out = line;
      continue;
    }
    final last = out[out.length - 1];
    if (_hyphens.contains(last) && out.length > 1 && RegExp(r'\p{L}', unicode: true).hasMatch(out[out.length - 2])) {
      // (a small letter goes on the word; a capital or a figure keeps the hyphen, as in "Anglo-Saxon")
      final goesOn = RegExp(r'^\p{Ll}', unicode: true).hasMatch(line);
      out = '${goesOn ? out.substring(0, out.length - 1) : out}$line';
    } else {
      out = '$out $line';
    }
  }
  return out.replaceAll(RegExp('[\u00AD\u0002\uFFFE]'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
}

typedef _Word = ({PdfTextWord word, int line});

class _Run {
  final int page;
  int from, to; // words of the page, both taken
  final List<QuoteMark> marks;
  _Run(this.page, this.from, this.to, this.marks);
}

/// A passage: its marks and its text ('' when there are no words under them).
typedef Passage = ({List<QuoteMark> marks, String text});

/// The passages of [marks]. [words] has the words of each marked page (and of the pages after them) with their boxes in the same page
/// units as the marks; a page that is not there has none. Words that follow each other under marks of one colour are one passage, over
/// lines and over a page break.
List<Passage> passagesOf(List<QuoteMark> marks, Map<int, PdfPageWords> words) {
  final flat = <int, List<_Word>>{
    for (final e in words.entries)
      e.key: [
        for (final (i, l) in e.value.lines.indexed)
          for (final w in l.words) (word: w, line: i),
      ],
  };
  final runs = <_Run>[];
  final bare = <QuoteMark>[];
  final pages = {for (final m in marks) m.page}.toList()..sort();
  for (final page in pages) {
    final all = flat[page] ?? const <_Word>[];
    final under = <int, QuoteMark>{};
    for (final m in marks.where((m) => m.page == page)) {
      var found = false;
      final box = m.rect.inflate(1);
      for (final (i, w) in all.indexed) {
        if (box.contains(Rect.fromLTRB(w.word.xMin, w.word.yMin, w.word.xMax, w.word.yMax).center)) {
          under[i] ??= m;
          found = true;
        }
      }
      if (!found) bare.add(m);
    }
    _Run? run;
    for (final i in under.keys.toList()..sort()) {
      final m = under[i]!;
      final same = run != null && i == run.to + 1 && quoteColor(run.marks.last.color) == quoteColor(m.color);
      if (same) {
        run.to = i;
        if (!run.marks.contains(m)) run.marks.add(m);
      } else {
        runs.add(run = _Run(page, i, i, [m]));
      }
    }
  }

  // (a passage that goes on over the page: it ends the text of one page and starts that of the next; a page number or a running head
  // may stand between)
  bool onlyFurniture(int page, int from, int to) {
    final lines = words[page]!.lines;
    final skipped = {for (var i = from; i < to; i++) flat[page]![i].line};
    if (skipped.length > 2) return false;
    final widths = [for (final l in lines) l.xMax - l.xMin]..sort();
    final usual = widths.isEmpty ? 0.0 : widths[widths.length ~/ 2];
    return skipped.every((i) => RegExp(r'^\W*[\divxlc]+\W*$', caseSensitive: false).hasMatch(lines[i].text.trim()) || lines[i].xMax - lines[i].xMin < usual * 0.6);
  }

  final joined = <List<_Run>>[];
  for (final run in runs) {
    final before = joined.lastOrNull?.last;
    if (before != null &&
        run.page == before.page + 1 &&
        quoteColor(before.marks.last.color) == quoteColor(run.marks.first.color) &&
        onlyFurniture(before.page, before.to + 1, flat[before.page]!.length) &&
        onlyFurniture(run.page, 0, run.from)) {
      joined.last.add(run);
    } else {
      joined.add([run]);
    }
  }

  String textOf(_Run r) {
    final byLine = <int, List<String>>{};
    for (var i = r.from; i <= r.to; i++) {
      (byLine[flat[r.page]![i].line] ??= []).add(flat[r.page]![i].word.text.trim());
    }
    return joinLines([for (final l in byLine.values) l.join(' ')]);
  }

  final out = <Passage>[for (final group in joined) (marks: [for (final r in group) ...r.marks], text: joinLines([for (final r in group) textOf(r)]))];

  // marks over no words (a scan): those of one colour that lie on following lines are one passage
  bare.sort((a, b) => a.page != b.page ? a.page.compareTo(b.page) : (a.rect.top != b.rect.top ? a.rect.top.compareTo(b.rect.top) : a.rect.left.compareTo(b.rect.left)));
  final blocks = <List<QuoteMark>>[];
  for (final m in bare) {
    final block = blocks.where((b) => b.last.page == m.page && quoteColor(b.last.color) == quoteColor(m.color) && m.rect.top - b.last.rect.bottom < math.max(8, m.rect.height)).lastOrNull;
    block == null ? blocks.add([m]) : block.add(m);
  }
  out.addAll([for (final b in blocks) (marks: b, text: '')]);
  out.sort((a, b) {
    final x = a.marks.first, y = b.marks.first;
    return x.page != y.page ? x.page.compareTo(y.page) : x.rect.top.compareTo(y.rect.top);
  });
  return out;
}

// ---- is it really there ------------------------------------------------------

/// [s] as quotes are compared: apart from spaces, hyphens (a word cut at a line's end) and the shape of quotation marks and capitals.
String plainQuote(String s) => s
    .toLowerCase()
    .replaceAll(RegExp('[\u00AD\u0002\uFFFE]'), '')
    .replaceAll(RegExp('[-\u2010\u2011]\\s*'), '')
    .replaceAll(RegExp('[\u2018\u2019]'), "'")
    .replaceAll(RegExp('[\u201C\u201D\u201E\u00AB\u00BB]'), '"')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// Whether [passage] stands in one of [sources] (each already as [plainQuote] made it). Parts of a passage with "..." between them must
/// each stand there, in their order.
bool saidIn(String passage, List<String> sources) {
  final parts = [
    for (final p in plainQuote(passage).split(RegExp(r'\[?(?:\.\.\.|\u2026)\]?')))
      if (p.replaceAll(RegExp(r'^[\s.,;:!?"\x27]+|[\s.,;:!?"\x27]+$'), '') case final t when t.isNotEmpty) t,
  ];
  if (parts.isEmpty) return false;
  final letter = RegExp(r'[\p{L}\p{N}]', unicode: true);
  return sources.any((source) {
    var from = 0;
    for (final part in parts) {
      var at = source.indexOf(part, from);
      // (whole words: "art" is not quoted from "part")
      while (at >= 0 && ((at > 0 && letter.hasMatch(source[at - 1])) || (at + part.length < source.length && letter.hasMatch(source[at + part.length])))) {
        at = source.indexOf(part, at + 1);
      }
      if (at < 0) return false;
      from = at + part.length;
    }
    return true;
  });
}

final _quoted = RegExp('\u201C([^\u201D]*)\u201D|\u201E([^\u201C\u201D]*)[\u201C\u201D]|\u00AB([^\u00BB]*)\u00BB|"([^"\n]*)"', unicode: true);

/// [answer] with every quoted passage (in quotation marks or as a block quote) that is in none of [sources] replaced by [leftOut].
/// One or two words in quotation marks are a term, not a quote.
String withoutInventedQuotes(String answer, List<String> sources, {required String leftOut}) {
  final plain = [for (final s in sources) plainQuote(s)];
  bool fine(String passage) => passage.trim().split(RegExp(r'\s+')).length < 3 || saidIn(passage, plain);
  final lines = answer.split('\n');
  final out = <String>[];
  for (var i = 0; i < lines.length; i++) {
    if (!lines[i].trimLeft().startsWith('>')) {
      out.add(lines[i]);
      continue;
    }
    final block = <String>[];
    while (i < lines.length && lines[i].trimLeft().startsWith('>')) {
      block.add(lines[i].trimLeft().substring(1).trim());
      i++;
    }
    i--;
    final said = joinLines(block)
        .replaceAll(RegExp(r'\s*(?:\[@[^\]]*\]|\([^()]*\d[^()]*\))\s*$'), '')
        .replaceAll(RegExp('^["\u201C\u201E\u00AB]|["\u201D\u201C\u00BB]\$'), '');
    out.addAll(fine(said) ? [for (final b in block) '> $b'] : [leftOut]);
  }
  return out.join('\n').replaceAllMapped(_quoted, (m) {
    final said = m[1] ?? m[2] ?? m[3] ?? m[4] ?? '';
    return fine(said) ? m[0]! : leftOut;
  });
}

// ---- in the document ---------------------------------------------------------

/// The link a quote in the written document keeps to its place; exports leave it out (see [withoutQuoteLinks]).
/// The start of the place a quote's link names (see `AtFragment`); what follows is the quote's anchor, which
/// still finds its page after pages were moved.
const quoteFragment = 'quote=';

String quoteLink(Quote q) => '[\u2197](note:${q.noteId}#$quoteFragment${q.anchor}.${q.since}.${q.page})';

/// What [quoteLink] names after [quoteFragment]: the mark, and the page it was on at the time it was read; null when it is not that.
({String mark, int since, int page})? parseQuoteAnchor(String anchor) {
  final parts = anchor.split('.');
  if (parts.length < 3) return null;
  final since = int.tryParse(parts[parts.length - 2]), page = int.tryParse(parts.last);
  return since == null || page == null ? null : (mark: parts.sublist(0, parts.length - 2).join('.'), since: since, page: page);
}

final _quoteLink = RegExp('[ \t]*\\[\u2197\\]\\(note:[^)\\s]*#quote=[^)\\s]*\\)');

String withoutQuoteLinks(String markdown) => markdown.replaceAll(_quoteLink, '');

/// The block quote of [q], cited to the source [key] (null: the person gave none, then the file's name stands in).
String quoteBlock(Quote q, {String? key}) {
  final cite = key == null ? '(${q.fileName.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '')}, p. ${q.pageLabel})' : '[@$key, p. ${q.pageLabel}]';
  return '> \u201C${q.text}\u201D $cite ${quoteLink(q)}';
}

/// Whether [q] is used in [document]: its words stand there. Worked out from the text, so it is right after undo as well.
bool isUsed(Quote q, String plainDocument) => q.text.isNotEmpty && saidIn(q.text, [plainDocument]);

/// The headings of [document] with the level of each, in order.
List<({String title, int level})> headingsOf(String document) {
  var fenced = false;
  final out = <({String title, int level})>[];
  for (final line in document.split('\n')) {
    if (line.trimLeft().startsWith('```')) fenced = !fenced;
    final m = fenced ? null : RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(line);
    if (m != null) out.add((title: m[2]!.trim(), level: m[1]!.length));
  }
  return out;
}

/// The heading each of [quotes] is quoted under in [document], by anchor; one that is not there, or stands before the first heading, is
/// not in the map. The text is gone through once for all of them.
Map<String, String> headingsOfQuotes(List<Quote> quotes, String document) {
  final sections = <(String, String)>[];
  String? heading;
  var section = StringBuffer();
  void close() {
    if (heading != null) sections.add((heading, plainQuote(section.toString())));
    section = StringBuffer();
  }

  for (final line in document.split('\n')) {
    final m = RegExp(r'^#{1,6}\s+(.*)$').firstMatch(line);
    if (m != null) {
      close();
      heading = m[1]!.trim();
    } else {
      section.writeln(line.replaceFirst(RegExp(r'^\s*>\s?'), ''));
    }
  }
  close();
  return {
    for (final q in quotes)
      for (final (title, _) in sections.where((s) => isUsed(q, s.$2)).take(1)) q.anchor: title,
  };
}

/// The heading [q] is quoted under in [document]; null when it is not there or stands before the first heading.
String? headingOfQuote(Quote q, String document) => headingsOfQuotes([q], document)[q.anchor];

/// Where the paragraph that [offset] is in ends.
int paragraphEnd(String document, int offset) {
  final blank = RegExp(r'\n[ \t]*\n').firstMatch(document.substring(offset.clamp(0, document.length)));
  return blank == null ? document.length : offset.clamp(0, document.length) + blank.start;
}

/// Where the part under [heading] ends: before the next heading; null when there is no such heading.
int? sectionEnd(String document, String heading) {
  var at = 0;
  var found = false;
  for (final line in document.split('\n')) {
    final m = RegExp(r'^#{1,6}\s+(.*)$').firstMatch(line);
    if (m != null) {
      if (found) return at;
      found = m[1]!.trim() == heading;
    }
    at += line.length + 1;
  }
  return found ? document.length : null;
}

/// [document] with [block] as a paragraph of its own at [at] (the end of a paragraph or a part; null: the end of the text).
String insertParagraph(String document, String block, {int? at}) {
  final end = (at ?? document.length).clamp(0, document.length);
  final before = document.substring(0, end).trimRight();
  final after = document.substring(end).replaceFirst(RegExp(r'^\n+'), '');
  return '${before.isEmpty ? '' : '$before\n\n'}$block\n${after.isEmpty ? '' : '\n$after'}';
}
