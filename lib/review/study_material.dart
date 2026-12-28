import 'dart:math' as math;

import '../coach/slide_classifier.dart';
import '../l10n/language.dart';

/// How hard a part of the material is, as the person says it when the plan is made: it sets how long the part is given at first. What
/// the sessions show later (done or missed) is what the plan goes by after that.
enum Difficulty {
  easy(0.7),
  medium(1),
  hard(1.5);

  const Difficulty(this.factor);

  /// How much longer than the plain reading time the part takes.
  final double factor;

  static Difficulty byName(Object? name) => values.where((d) => d.name == name).firstOrNull ?? medium;
}

/// Minutes to work through one page of a PDF (reading it and writing down what matters).
const minutesPerPdfPage = 2.0;

/// Minutes for one handwritten page of a notebook.
const minutesPerNotebookPage = 2.0;

/// How thoroughly a person plans to work through PDF pages (minutes per average page).
enum StudyPace {
  skim(1.0),
  lecture(2.0),
  deep(4.0);

  const StudyPace(this.minutesPerPage);

  final double minutesPerPage;
}

/// Words a minute when a typed text is studied (slower than reading for pleasure: it is read to be remembered).
const studyWordsPerMinute = 100;

/// A going-over of a part later on takes this share of the time it was first learnt in.
const reviewShare = 0.35;

/// A part of the material: a chapter of a PDF (from its table of contents), a section of the written document (from its headings) or
/// a run of pages of a notebook or of a PDF that has no table of contents. It is what a session's work is made of.
class StudyUnit {
  /// Stable within its plan (the note and the place in it).
  final String id;
  final String noteId;
  final String title;

  /// The pages (zero-based, inclusive) it covers; null for a section of the written document.
  final int? fromPage, toPage;

  /// The pages as they were at a time, `[from, to, time]`: what [fromPage] and [toPage] are worked out from after pages of the note were
  /// moved (see `StudyPlanner.onPages`), so that a move taken back gives the part its pages again. Null: they were never moved.
  final (int, int, int)? base;

  /// How long it takes to work through once at a medium pace.
  final int minutes;
  final Difficulty difficulty;

  /// Taken into the plan (the person can leave a part out).
  final bool included;

  /// A run of pages cut by their number alone (its title is its pages): the material had nothing to cut it by, and it may be cut by its
  /// topics instead (see study_topics.dart).
  final bool plain;

  /// Changed by hand (title, minutes, cut or put together, written by hand): reading the material again keeps it as it is.
  final bool edited;

  /// Changed by hand in its time alone: it is still a run of pages that may be cut by its topics (see study_topics.dart).
  final bool timed;

  /// The headings of the written document it was made of, when its title no longer says them (see [textOfSection]).
  final List<String> sections;

  const StudyUnit({
    required this.id,
    required this.noteId,
    required this.title,
    this.fromPage,
    this.toPage,
    required this.minutes,
    this.difficulty = Difficulty.medium,
    this.included = true,
    this.plain = false,
    this.edited = false,
    this.timed = false,
    this.sections = const [],
    this.hidden = false,
    this.base,
  });

  /// Its note was locked since: it goes by a name that says nothing of it (see `StudyPlanner.hideLocked`).
  final bool hidden;

  /// Written by hand: it has no note.
  bool get manual => noteId.isEmpty;

  bool get hasPages => fromPage != null && toPage != null;

  int get pageCount => hasPages ? toPage! - fromPage! + 1 : 0;

  /// Minutes the first going-through is given.
  int get learnMinutes => math.max(1, (minutes * difficulty.factor).round());

  /// Minutes the later going-over is given.
  int get reviewMinutes => math.max(1, (learnMinutes * reviewShare).round());

  StudyUnit copyWith({String? title, int? minutes, Difficulty? difficulty, bool? included, bool? plain, bool? edited, bool? timed, List<String>? sections, bool? hidden}) => StudyUnit(
        id: id,
        noteId: noteId,
        title: title ?? this.title,
        fromPage: fromPage,
        toPage: toPage,
        minutes: minutes ?? this.minutes,
        difficulty: difficulty ?? this.difficulty,
        included: included ?? this.included,
        plain: plain ?? this.plain,
        edited: edited ?? this.edited,
        timed: timed ?? this.timed,
        sections: sections ?? this.sections,
        hidden: hidden ?? this.hidden,
        base: base,
      );

  /// This part with the pages [from]..[to], worked out from [base].
  StudyUnit onPages(int? from, int? to, (int, int, int)? base) => StudyUnit(
        id: id,
        noteId: noteId,
        title: title == (hasPages ? pagesTitle(fromPage!, toPage!) : null) ? pagesTitle(from!, to!) : title,
        fromPage: from,
        toPage: to,
        minutes: minutes,
        difficulty: difficulty,
        included: included,
        plain: plain,
        edited: edited,
        timed: timed,
        sections: sections,
        hidden: hidden,
        base: base,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'note': noteId,
        'title': title,
        if (fromPage != null) 'from': fromPage,
        if (toPage != null) 'to': toPage,
        if (base case (final a, final b, final at)) 'base': [a, b, at],
        'min': minutes,
        'diff': difficulty.name,
        if (!included) 'off': true,
        if (plain) 'plain': true,
        if (hidden) 'hid': true,
        if (edited) 'edited': true,
        if (timed) 'timed': true,
        if (sections.isNotEmpty) 'sec': sections,
      };

  static StudyUnit? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String || j['note'] is! String) return null;
    final from = (j['from'] as num?)?.toInt(), to = (j['to'] as num?)?.toInt();
    final title = (j['title'] as String?) ?? '';
    return StudyUnit(
      id: j['id'] as String,
      noteId: j['note'] as String,
      title: title,
      fromPage: from,
      toPage: to,
      // (kept before this was: a title that is its pages)
      plain: j['plain'] == true || j['edited'] != true && from != null && to != null && title == pagesTitle(from, to),
      edited: j['edited'] == true,
      timed: j['timed'] == true,
      hidden: j['hid'] == true,
      sections: [for (final s in (j['sec'] as List?) ?? const []) if (s is String) s],
      base: switch (j['base']) { [final num a, final num b, final num at] => (a.toInt(), b.toInt(), at.toInt()), _ => null },
      minutes: math.max(1, (j['min'] as num?)?.toInt() ?? 10),
      difficulty: Difficulty.byName(j['diff']),
      included: j['off'] != true,
    );
  }

  @override
  String toString() => 'StudyUnit($title, ${hasPages ? 'pp. ${fromPage! + 1}-${toPage! + 1}, ' : ''}$minutes min)';
}

/// A heading with the page (zero-based) it starts on: a line of a PDF's table of contents.
typedef PageHeading = ({String title, int level, int page});

/// The level of the headings that cut the material into parts: the top level, or the one under it when the top level has fewer than
/// three headings (a book whose only top heading is its title, or a course in two halves).
int _cutLevel(Iterable<int> levels) {
  final all = levels.toList();
  if (all.isEmpty) return 1;
  final top = all.reduce(math.min);
  if (all.where((l) => l == top).length >= 3) return top;
  final next = all.where((l) => l > top);
  if (next.isEmpty) return top;
  final second = next.reduce(math.min);
  return all.where((l) => l <= second).length >= 3 ? second : top;
}

/// Seconds at the standard pace that the slides [from]..[to] (zero-based, inclusive) of a deck take.
double _deckSeconds(int from, int to, int totalPages, List<String> pageTexts, {bool skipNonImportant = true}) {
  var sum = 0.0;
  for (var p = from; p <= to; p++) {
    final text = p < pageTexts.length ? pageTexts[p] : '';
    sum += deckSlideSeconds(classifySlide(text, page: p, totalPages: totalPages), skipNonImportant: skipNonImportant);
  }
  return sum;
}

int _pagesMinutes(
  int from,
  int to,
  int totalPages, {
  required double perPage,
  required bool skipNonImportant,
  List<String> pageTexts = const [],
  bool deck = false,
}) {
  if (to < from) return 1;
  if (pageTexts.isEmpty) return math.max(1, ((to - from + 1) * perPage).round());
  if (deck) {
    final seconds = _deckSeconds(from, to, totalPages, pageTexts, skipNonImportant: skipNonImportant);
    return math.max(1, (seconds * perPage / minutesPerPdfPage / 60).round());
  }
  var sum = 0.0;
  for (var p = from; p <= to; p++) {
    final text = p < pageTexts.length ? pageTexts[p] : '';
    if (text.trim().isEmpty) {
      // (a scan, or a page that is a picture: nothing is known of it, so it counts as any page)
      sum += perPage;
      continue;
    }
    sum += estimateSlideMinutes(
      classifySlide(text, page: p, totalPages: totalPages),
      basePerPage: perPage,
      skipNonImportant: skipNonImportant,
    );
  }
  return math.max(1, sum.round());
}

/// The parts of a PDF of [pageCount] pages from its table of contents: one per heading of the level that cuts it best (see [_cutLevel]),
/// from its page to the page before the next one. Headings that start on the same page are one part. Pages before the first heading are a
/// part of their own when there are at least three of them (fewer: a title page and the contents, which are not studied). Null when there
/// is no table of contents to go by (then the pages are cut evenly, see [unitsFromPages]).
List<StudyUnit>? unitsFromOutline(
  String noteId,
  List<PageHeading> outline,
  int pageCount, {
  int idFrom = 0,
  double perPage = minutesPerPdfPage,
  bool skipNonImportant = true,
  List<String> pageTexts = const [],
}) {
  if (pageCount <= 0) return null;
  final valid = [for (final h in outline) if (h.page >= 0 && h.page < pageCount && h.title.trim().isNotEmpty) h];
  if (valid.length < 2) return null;
  final level = _cutLevel(valid.map((h) => h.level));
  final cuts = <({String title, int page})>[];
  for (final h in valid.where((h) => h.level <= level)) {
    if (cuts.isNotEmpty && cuts.last.page == h.page) {
      cuts[cuts.length - 1] = (title: '${cuts.last.title}, ${h.title.trim()}', page: h.page);
    } else if (cuts.isEmpty || h.page > cuts.last.page) {
      cuts.add((title: h.title.trim(), page: h.page));
    }
  }
  if (cuts.length < 2) return null;
  final deck = isSlideDeck(pageTexts);
  final out = <StudyUnit>[];
  var n = idFrom;
  if (cuts.first.page >= 3) {
    out.add(_pagesUnit(noteId, n++, 0, cuts.first.page - 1, pageCount, perPage: perPage, skipNonImportant: skipNonImportant, pageTexts: pageTexts, deck: deck));
  }
  for (var i = 0; i < cuts.length; i++) {
    final from = cuts[i].page, to = i + 1 < cuts.length ? cuts[i + 1].page - 1 : pageCount - 1;
    out.add(StudyUnit(
      id: '$noteId#${n++}',
      noteId: noteId,
      title: cuts[i].title,
      fromPage: from,
      toPage: to,
      minutes: _pagesMinutes(from, to, pageCount, perPage: perPage, skipNonImportant: skipNonImportant, pageTexts: pageTexts, deck: deck),
    ));
  }
  return out;
}

/// What a run of pages (zero-based, inclusive) is called.
String pagesTitle(int from, int to) => from == to ? tr('Page {n}', {'n': from + 1}) : tr('Pages {from}-{to}', {'from': from + 1, 'to': to + 1});

StudyUnit _pagesUnit(
  String noteId,
  int n,
  int from,
  int to,
  int totalPages, {
  required double perPage,
  bool skipNonImportant = true,
  List<String> pageTexts = const [],
  bool deck = false,
}) =>
    StudyUnit(
      id: '$noteId#$n',
      noteId: noteId,
      title: pagesTitle(from, to),
      fromPage: from,
      toPage: to,
      minutes: _pagesMinutes(from, to, totalPages, perPage: perPage, skipNonImportant: skipNonImportant, pageTexts: pageTexts, deck: deck),
      plain: true,
    );

/// [pageCount] pages cut into even runs of about [pagesPerUnit] (the last run takes a short rest instead of leaving a page or two alone).
List<StudyUnit> unitsFromPages(
  String noteId,
  int pageCount, {
  double perPage = minutesPerPdfPage,
  int? pagesPerUnit,
  int idFrom = 0,
  bool skipNonImportant = true,
  List<String> pageTexts = const [],
}) {
  if (pageCount <= 0) return const [];
  final size = pagesPerUnit ?? math.max(1, (30 / perPage).round()).clamp(1, 15); // about half an hour each
  final count = math.max(1, (pageCount / size).round());
  final deck = isSlideDeck(pageTexts);
  final out = <StudyUnit>[];
  for (var i = 0; i < count; i++) {
    final from = (i * pageCount / count).round(), to = ((i + 1) * pageCount / count).round() - 1;
    if (to >= from) {
      out.add(_pagesUnit(noteId, idFrom + i, from, to, pageCount, perPage: perPage, skipNonImportant: skipNonImportant, pageTexts: pageTexts, deck: deck));
    }
  }
  return out;
}

/// How a slide deck is cut: a part has at most this many slides and about this much time at the standard pace (so that the cuts are the
/// same whatever pace is chosen), a divider slide starts a new part once the current one has some slides and about five minutes (a slide
/// with a picture and a title looks like a divider), a short rest at the end joins
/// the part before, and parts of the table of contents shorter than this are put together.
const _deckPartSlides = 25, _deckPartSeconds = 15 * 60, _deckDividerAfter = 5, _deckTail = 4, _deckShortSeconds = 5 * 60;

/// The parts of a slide deck that has no table of contents, cut at its divider slides and by size.
List<StudyUnit> _unitsFromDeck(String noteId, int pageCount, List<String> pageTexts, {required double perPage, required bool skipNonImportant}) {
  final starts = <({int page, String? title})>[(page: 0, title: null)];
  var seconds = 0.0;
  for (var p = 0; p < pageCount; p++) {
    final size = p - starts.last.page;
    final heading = size >= _deckDividerAfter && seconds >= _deckShortSeconds && p < pageTexts.length ? dividerTitle(pageTexts[p]) : null;
    if (heading != null || size >= _deckPartSlides || seconds >= _deckPartSeconds) {
      starts.add((page: p, title: heading));
      seconds = 0;
    }
    seconds += _deckSeconds(p, p, pageCount, pageTexts);
  }
  if (starts.length > 1 && pageCount - starts.last.page < _deckTail) starts.removeLast();
  return [
    for (final (i, s) in starts.indexed)
      () {
        final to = i + 1 < starts.length ? starts[i + 1].page - 1 : pageCount - 1;
        final unit = _pagesUnit(noteId, i, s.page, to, pageCount, perPage: perPage, skipNonImportant: skipNonImportant, pageTexts: pageTexts, deck: true);
        return s.title == null ? unit : unit.copyWith(title: s.title, plain: false);
      }(),
  ];
}

/// The parts of a deck's table of contents with the short neighbouring ones put together (one bookmark a slide would give a part a
/// slide), called "first - last".
List<StudyUnit> _mergeDeckParts(String noteId, List<StudyUnit> parts, int pageCount, List<String> pageTexts, {required double perPage, required bool skipNonImportant}) {
  bool short(List<StudyUnit> g) => _deckSeconds(g.first.fromPage!, g.last.toPage!, pageCount, pageTexts) < _deckShortSeconds;
  bool fits(List<StudyUnit> g, StudyUnit last) => last.toPage! - g.first.fromPage! + 1 <= _deckPartSlides;
  final groups = <List<StudyUnit>>[];
  for (final u in parts) {
    if (groups.isNotEmpty && short(groups.last) && fits(groups.last, u)) {
      groups.last.add(u);
    } else {
      groups.add([u]);
    }
  }
  // (a short rest at the end joins the part before)
  if (groups.length > 1 && short(groups.last) && fits(groups[groups.length - 2], groups.last.last)) {
    final rest = groups.removeLast();
    groups.last.addAll(rest);
  }
  return [
    for (final (n, g) in groups.indexed)
      () {
        final from = g.first.fromPage!, to = g.last.toPage!;
        final named = [for (final u in g) if (!u.plain) u.title];
        return StudyUnit(
          id: '$noteId#$n',
          noteId: noteId,
          title: named.isEmpty ? pagesTitle(from, to) : (named.length == 1 ? named.single : '${named.first} - ${named.last}'),
          fromPage: from,
          toPage: to,
          minutes: _pagesMinutes(from, to, pageCount, perPage: perPage, skipNonImportant: skipNonImportant, pageTexts: pageTexts, deck: true),
          plain: named.isEmpty,
        );
      }(),
  ];
}

final _headingLine = RegExp(r'^(?:\{(?:align|indent|spacing)=[^}\n]*\})? {0,3}(#{1,6})[ \t]+(.+?)[ \t]*#*[ \t]*$');
final _fenceLine = RegExp(r'^ {0,3}(```|~~~)');
final _word = RegExp(r'[\p{L}\p{N}]+', unicode: true);

int _words(String text) => _word.allMatches(text).length;

/// How many words [text] has.
int wordCount(String text) => _words(text);

List<({int line, int level, String title})> _headsOf(List<String> lines) {
  final heads = <({int line, int level, String title})>[];
  var inCode = false;
  for (var i = 0; i < lines.length; i++) {
    if (_fenceLine.hasMatch(lines[i])) {
      inCode = !inCode;
      continue;
    }
    if (inCode) continue;
    final m = _headingLine.firstMatch(lines[i]);
    if (m == null) continue;
    final title = m.group(2)!.replaceAll(RegExp(r'[*_`]'), '').trim();
    if (title.isNotEmpty) heads.add((line: i, level: m.group(1)!.length, title: title));
  }
  return heads;
}

/// The text of the part [title] of a written document, as [unitsFromText] cut it: the words under the heading of that name (up to the
/// next heading that cuts), the words before the first heading (any other name), or one of the even parts ("name (2/3)") of a long text
/// without headings. The whole text when nothing fits.
String textOfSection(String text, String title) {
  final lines = text.split('\n');
  final heads = _headsOf(lines);
  final part = RegExp(r'^(.*) \((\d+)/(\d+)\)$').firstMatch(title);
  if (heads.isEmpty) {
    if (part == null) return text;
    final words = text.split(RegExp(r'\s+'));
    final n = int.parse(part[3]!), i = int.parse(part[2]!) - 1;
    if (n < 1 || i < 0 || i >= n) return text;
    return words.sublist(i * words.length ~/ n, (i + 1) * words.length ~/ n).join(' ');
  }
  final level = _cutLevel(heads.map((h) => h.level));
  final cuts = [for (final h in heads) if (h.level <= level) h];
  for (var i = 0; i < cuts.length; i++) {
    if (cuts[i].title != title) continue;
    final end = i + 1 < cuts.length ? cuts[i + 1].line : lines.length;
    return lines.sublist(cuts[i].line + 1, end).join('\n');
  }
  final before = lines.sublist(0, cuts.first.line).join('\n');
  return before.trim().isEmpty ? text : before;
}

/// The sections of a written document by its headings (of the level that cuts it best), each as long as its words take to study. Text
/// before the first heading is a section of its own ([lead] is what it is called) when it has at least 50 words. A document without
/// headings is one section ([lead]), or several of about half an hour each when it is long. Empty when there is nothing to study.
List<StudyUnit> unitsFromText(String noteId, String text, {String? lead, int idFrom = 0}) {
  lead ??= tr('Introduction');
  final lines = text.split('\n');
  final heads = _headsOf(lines);
  int minutesOf(int words) => math.max(2, (words / studyWordsPerMinute).round());
  var n = idFrom;
  final out = <StudyUnit>[];
  if (heads.isEmpty) {
    final words = _words(text);
    if (words < 20) return const [];
    // a long text without headings: even parts of about half an hour
    final parts = math.max(1, (words / (studyWordsPerMinute * 30)).round());
    if (parts == 1) return [StudyUnit(id: '$noteId#$n', noteId: noteId, title: lead, minutes: minutesOf(words))];
    return [
      for (var i = 0; i < parts; i++) StudyUnit(id: '$noteId#${n + i}', noteId: noteId, title: '$lead (${i + 1}/$parts)', minutes: minutesOf(words ~/ parts)),
    ];
  }
  final level = _cutLevel(heads.map((h) => h.level));
  final cuts = [for (final h in heads) if (h.level <= level) h];
  final before = _words(lines.sublist(0, cuts.first.line).join('\n'));
  if (before >= 50) out.add(StudyUnit(id: '$noteId#${n++}', noteId: noteId, title: lead, minutes: minutesOf(before)));
  for (var i = 0; i < cuts.length; i++) {
    final end = i + 1 < cuts.length ? cuts[i + 1].line : lines.length;
    final words = _words(lines.sublist(cuts[i].line + 1, end).join('\n'));
    if (words < 5) continue; // a heading with nothing under it
    out.add(StudyUnit(id: '$noteId#${n++}', noteId: noteId, title: cuts[i].title, minutes: minutesOf(words)));
  }
  return out;
}

/// What can be read about a note without opening it, to cut it into parts.
class NoteShape {
  final String noteId;
  final String title;

  /// Pages of its PDF (0: none).
  final int pdfPages;

  /// The table of contents of the PDF (page numbers are the note's).
  final List<PageHeading> pdfOutline;

  /// Notebook pages that have something on them beyond the PDF (handwriting, text boxes, pictures).
  final int notebookPages;

  /// Extracted text for each PDF page (zero-based index), when available.
  final List<String> pdfPageTexts;

  /// The written document.
  final String documentText;

  final bool locked;

  const NoteShape({
    required this.noteId,
    this.title = '',
    this.pdfPages = 0,
    this.pdfOutline = const [],
    this.pdfPageTexts = const [],
    this.notebookPages = 0,
    this.documentText = '',
    this.locked = false,
  });
}

/// The parts of a note: the chapters of its PDF (by its table of contents, else runs of pages), the sections of its written document, and
/// its notebook pages in runs. A locked note gives none (nothing of it is read).
List<StudyUnit> unitsOfNote(
  NoteShape note, {
  double perPage = minutesPerPdfPage,
  bool skipNonImportant = true,
  List<String> pageTexts = const [],
}) {
  if (note.locked) return const [];
  final texts = pageTexts.isNotEmpty ? pageTexts : note.pdfPageTexts;
  final out = <StudyUnit>[];
  if (note.pdfPages > 0) {
    final deck = isSlideDeck(texts);
    final outlined = unitsFromOutline(note.noteId, note.pdfOutline, note.pdfPages, perPage: perPage, skipNonImportant: skipNonImportant, pageTexts: texts);
    out.addAll(switch (outlined) {
      null when deck => _unitsFromDeck(note.noteId, note.pdfPages, texts, perPage: perPage, skipNonImportant: skipNonImportant),
      null => unitsFromPages(note.noteId, note.pdfPages, perPage: perPage, skipNonImportant: skipNonImportant, pageTexts: texts),
      _ when deck => _mergeDeckParts(note.noteId, outlined, note.pdfPages, texts, perPage: perPage, skipNonImportant: skipNonImportant),
      _ => outlined,
    });
  }
  out.addAll(unitsFromText(note.noteId, note.documentText, lead: note.title.trim().isEmpty ? null : note.title.trim(), idFrom: out.length));
  // handwriting on pages of its own (a PDF's pages that were written on are counted with the PDF)
  final extra = note.notebookPages - note.pdfPages;
  if (extra > 0 && !(note.pdfPages == 0 && out.isNotEmpty && note.notebookPages <= 1)) {
    final start = note.pdfPages;
    for (final u in unitsFromPages(note.noteId, extra, perPage: minutesPerNotebookPage, idFrom: out.length)) {
      out.add(StudyUnit(
        id: u.id,
        noteId: u.noteId,
        title: pagesTitle(u.fromPage! + start, u.toPage! + start),
        fromPage: u.fromPage! + start,
        toPage: u.toPage! + start,
        minutes: u.minutes,
        plain: true,
      ));
    }
  }
  return out;
}

/// [units] with the parts of [note]'s PDF timed again for [skipNonImportant]: the parts stay as they were cut (ids, pages, titles), and
/// those changed by hand, or not made of pages of the PDF, keep their time.
List<StudyUnit> retimedUnits(List<StudyUnit> units, NoteShape note, {required double perPage, required bool skipNonImportant}) {
  final texts = note.pdfPageTexts;
  final deck = isSlideDeck(texts);
  return [
    for (final u in units)
      if (u.noteId == note.noteId && !u.edited && u.hasPages && u.toPage! < note.pdfPages)
        u.copyWith(minutes: _pagesMinutes(u.fromPage!, u.toPage!, note.pdfPages, perPage: perPage, skipNonImportant: skipNonImportant, pageTexts: texts, deck: deck))
      else
        u,
  ];
}

/// Rescales unedited page-based units from [fromPerPage] to [toPerPage].
List<StudyUnit> rescalePageUnits(
  List<StudyUnit> units, {
  required double fromPerPage,
  required double toPerPage,
}) {
  if (fromPerPage <= 0) return units;
  return [
    for (final u in units)
      if (u.hasPages && !u.edited)
        u.copyWith(minutes: math.max(1, (u.minutes * toPerPage / fromPerPage).round()))
      else
        u,
  ];
}
