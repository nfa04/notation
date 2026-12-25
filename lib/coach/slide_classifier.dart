/// Lightweight, language-aware classification of PDF / lecture slides to
/// estimate realistic study time without needing an LLM.
library;

enum SlideKind { core, thin, title, outline, divider, closing }

class SlideClassification {
  final SlideKind kind;
  final String reason;
  final int wordCount;

  const SlideClassification(this.kind, this.reason, this.wordCount);

  bool get important => kind == SlideKind.core;
}

final _wordPattern = RegExp(r'[\p{L}\p{N}]+', unicode: true);

int _countWords(String text) => _wordPattern.allMatches(text).length;

final _leadingMarker = RegExp(r'^(?:\d+[\.\)]\s*|[-•*–—]\s*)+');
final _trailingPunct = RegExp(r'[\s:.,;!?–—-]+$');

const _wbStart = r'(?<![\p{L}\p{N}])';
const _wbEnd = r'(?![\p{L}\p{N}])';

final _referencesTerm =
    r'(?:references|bibliography|further\s+reading|sources|literature|'
    r'literatur|quellen|quellenverzeichnis|literaturverzeichnis|'
    r'bibliographie|bibliograf[ií]a|referencias|fonti)';

final _referencesHeading = RegExp(
  '^(?:$_referencesTerm(?:\\s*(?:&|/|and|und|et|y|e|,)\\s*)?)+\$',
  caseSensitive: false,
  unicode: true,
);

final _referencesPrefix = RegExp(
  '^$_referencesTerm(?:\\s*[:\\-–—])',
  caseSensitive: false,
  unicode: true,
);

final _referencesShort = RegExp(
  '$_wbStart$_referencesTerm$_wbEnd',
  caseSensitive: false,
  unicode: true,
);

final _questionsHeading = RegExp(
  r'^(?:questions|any\s+questions|q\s*&\s*a|frage|fragen|noch\s+fragen)(?:\s*(?:$|[?!.:&/]))',
  caseSensitive: false,
  unicode: true,
);

final _closingShort = RegExp(
  '$_wbStart(?:any\\s+questions|q\\s*&\\s*a|noch\\s+fragen|thank\\s+you|'
  'thanks\\s+for\\s+listening|vielen\\s+dank|danke|merci|gracias|grazie|'
  'acknowledgments|acknowledgements|danksagung|contact|kontakt|'
  'impressum|copyright)$_wbEnd|$_wbStart(?:questions|fragen)\\s*\\?',
  caseSensitive: false,
  unicode: true,
);

final _outlineTerm =
    r"(?:outline|agenda|table\s+of\s+contents|contents|overview|roadmap|"
    r"today['’]s\s+topics|schedule|learning\s+objectives|learning\s+goals|"
    r"gliederung|inhalt|inhaltsverzeichnis|übersicht|lernziele|themen\s+heute|"
    r"sommaire|plan\s+du\s+cours|índice|contenidos|indice)";

final _outlinePrefix = RegExp(
  '^$_outlineTerm\\s*[:\\-–—]',
  caseSensitive: false,
  unicode: true,
);

final _outlineWord = RegExp(
  '$_wbStart$_outlineTerm$_wbEnd',
  caseSensitive: false,
  unicode: true,
);

final _sentenceEndingInDot = RegExp(r'([^.?!\n]+)\.');

final _dividerPrefix = RegExp(
  r'^(?:part|chapter|section|module|unit|lecture|teil|kapitel|abschnitt|'
  r'vorlesung|chapitre|partie|secci[oó]n)(?![\p{L}\p{N}])|^\d+[\.\)]\s+',
  caseSensitive: false,
  unicode: true,
);

String _stripHeading(String line) =>
    line.replaceFirst(_leadingMarker, '').replaceFirst(_trailingPunct, '').trim();

/// Classifies a single slide based on its extracted text and position.
SlideClassification classifySlide(
  String text, {
  required int page,
  required int totalPages,
  bool hasVisuals = false,
}) {
  final w = _countWords(text);
  final lines = [
    for (final raw in text.split('\n'))
      if (raw.trim().isNotEmpty) raw.trim(),
  ];

  if (w < 8 && !hasVisuals) {
    return SlideClassification(SlideKind.thin, 'Few words', w);
  }

  final firstLine = lines.isNotEmpty ? lines.first : '';
  final firstStripped = _stripHeading(firstLine);

  // Closing: References / Bibliography (match heading/first line regardless of word count, or short text).
  if (_referencesHeading.hasMatch(firstStripped) ||
      _referencesPrefix.hasMatch(firstLine.replaceFirst(_leadingMarker, '').trim()) ||
      (w < 25 && _referencesShort.hasMatch(text))) {
    return SlideClassification(SlideKind.closing, 'References', w);
  }

  // Closing: Q&A / Thanks / Contact / Imprint (when short).
  if (w < 45) {
    if (_questionsHeading.hasMatch(firstLine.replaceFirst(_leadingMarker, '').trim()) ||
        _closingShort.hasMatch(text)) {
      return SlideClassification(SlideKind.closing, 'Closing slide', w);
    }
  }

  // Outline / TOC / Agenda / Learning Objectives (first 1-2 lines, w < 120).
  if (w < 120) {
    for (final line in lines.take(2)) {
      final clean = line.replaceFirst(_leadingMarker, '').trim();
      if (_outlinePrefix.hasMatch(clean) ||
          (_countWords(clean) <= 6 && _outlineWord.hasMatch(clean))) {
        return SlideClassification(SlideKind.outline, 'Outline', w);
      }
    }
  }

  // Title / cover slide.
  if ((page == 0 || (page == 1 && totalPages > 4)) && w < 35) {
    final hasLongSentence = _sentenceEndingInDot
        .allMatches(text)
        .any((m) => _countWords(m.group(1)!) >= 12);
    if (!hasLongSentence) {
      return SlideClassification(SlideKind.title, 'Title slide', w);
    }
  }

  // Section divider.
  if (w < 20 && !hasVisuals && lines.length <= 4) {
    final isSingleShortHeading =
        lines.length == 1 && w <= 6 && !lines.first.endsWith('.');
    if (_dividerPrefix.hasMatch(firstLine) || isSingleShortHeading) {
      return SlideClassification(SlideKind.divider, 'Section divider', w);
    }
  }

  return SlideClassification(SlideKind.core, '', w);
}

/// Whether the pages of a PDF are a slide deck: at least five of them have text, and half of those have 90 words or fewer (a textless
/// scan is not one).
bool isSlideDeck(List<String> pageTexts) {
  final counts = [for (final t in pageTexts) if (_countWords(t) case final n when n > 0) n]..sort();
  if (counts.length < 5) return false;
  final mid = counts.length ~/ 2;
  final median = counts.length.isOdd ? counts[mid] : (counts[mid - 1] + counts[mid]) / 2;
  return median <= 90;
}

/// Seconds to study a slide of a deck at the standard pace: by its words; a few for one that is little but a picture; none for a title,
/// outline, divider or closing slide that is skipped.
double deckSlideSeconds(SlideClassification c, {bool skipNonImportant = true}) {
  if (c.kind == SlideKind.thin) return 12;
  if (!c.important) return skipNonImportant ? 0 : 15;
  return (12 + 0.6 * c.wordCount).clamp(10, 150).toDouble();
}

final _pageNumberLine = RegExp(r'^\d+(?:\s*[/|]\s*\d+)?$');

/// The heading of a slide that opens a section of a deck (null: it is none), for cutting a deck into parts. Unlike [classifySlide], which
/// calls every page of under eight words thin, a short single heading counts.
String? dividerTitle(String text) {
  final lines = [
    for (final raw in text.split('\n'))
      if (raw.trim().isNotEmpty && !_pageNumberLine.hasMatch(raw.trim())) raw.trim(),
  ];
  final w = lines.fold<int>(0, (n, l) => n + _countWords(l));
  if (w == 0 || w >= 20 || lines.length > 4) return null;
  final first = lines.first;
  if (!_dividerPrefix.hasMatch(first) && !(lines.length == 1 && w <= 6 && !first.endsWith('.'))) return null;
  // (not a slide that ends the deck or lists what is in it)
  if (classifySlide(text, page: 2, totalPages: 3, hasVisuals: true).kind != SlideKind.core) return null;
  final title = _stripHeading(first);
  return title.isEmpty ? null : title;
}

/// Estimates study time in minutes for a classified slide.
double estimateSlideMinutes(
  SlideClassification c, {
  double basePerPage = 2.0,
  bool skipNonImportant = true,
}) {
  if (!c.important) return skipNonImportant ? 0.0 : 0.25;
  final w = c.wordCount;
  if (w < 35) return 0.65 * basePerPage;
  if (w <= 120) return (0.75 + 0.35 * ((w - 35) / 85.0)) * basePerPage;
  if (w <= 300) return (1.10 + 0.65 * ((w - 120) / 180.0)) * basePerPage;
  return 2.0 * basePerPage;
}
