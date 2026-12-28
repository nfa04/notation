/// What a course outline says about a course: the term, the teacher, the room, the credits, the graded parts and the weekly slots.
///
/// Pure: text in, rows out. It is read by rules ([readOutline]) or, from the answer of a model, checked against the text
/// ([checkAnswer]); either way every row carries the line it came from, and nothing is kept here. What the person confirms is put into
/// the course by [mergeOutline] and into the timetable by [mergeSlots]. The outline is someone else's text: it only ever becomes rows.
library;

import '../automations/date_finder.dart' show monthNumbers;
import 'course.dart';
import 'deadlines.dart' show isPracticePart;
import 'grades.dart';
import 'timetable.dart';

/// Why a row wants a second look.
enum OutlineDoubt {
  /// The outline does not say the year and no term tells it.
  yearGuessed,

  /// "03/04": which is the day and which the month is not told anywhere.
  orderGuessed,

  /// A range of days: the first is taken.
  range,

  /// Two places say different things, or the model says something its line does not.
  check,
}

/// Where a row comes from: the line, and its page (1 and up; 0: the text has no pages).
class OutlineSource {
  final String line;
  final int page;

  const OutlineSource(this.line, [this.page = 0]);
}

/// A single fact of the course (term, teacher, room, credits).
class OutlineFact {
  String value;
  final OutlineSource source;
  bool chosen;

  OutlineFact(this.value, this.source, {this.chosen = true});
}

class OutlinePart {
  String name;

  /// As [Assessment.kind].
  String kind;
  double? weight;
  DateTime? date;

  /// The words for a part that comes back ("every Monday"): it has no day.
  String every;
  final OutlineSource source;
  final Set<OutlineDoubt> doubts;
  bool chosen;

  OutlinePart({required this.name, this.kind = 'exam', this.weight, this.date, this.every = '', required this.source, Set<OutlineDoubt>? doubts, this.chosen = true})
      : doubts = doubts ?? {};
}

class OutlineSlot {
  int weekday;
  int startMinutes, endMinutes;
  String room;
  SlotKind kind;
  final OutlineSource source;
  final Set<OutlineDoubt> doubts;
  bool chosen;

  OutlineSlot({required this.weekday, required this.startMinutes, required this.endMinutes, this.room = '', this.kind = SlotKind.lecture, required this.source, Set<OutlineDoubt>? doubts, this.chosen = true})
      : doubts = doubts ?? {};
}

class OutlineReading {
  OutlineFact? term, teacher, room, credits;
  final List<OutlinePart> parts;
  final List<OutlineSlot> slots;

  OutlineReading({this.term, this.teacher, this.room, this.credits, List<OutlinePart>? parts, List<OutlineSlot>? slots})
      : parts = parts ?? [],
        slots = slots ?? [];

  bool get isEmpty => term == null && teacher == null && room == null && credits == null && parts.isEmpty && slots.isEmpty;
}

// ---- words -----------------------------------------------------------------

RegExp _re(String pattern, {bool caseSensitive = false}) => RegExp(pattern, caseSensitive: caseSensitive, unicode: true);

/// [words] as whole words.
RegExp _words(String words) => _re('(?<![\\p{L}])(?:$words)(?![\\p{L}])');

// (the order says which kind a line with several is: a "lab report" is a lab, a "final project" an assignment)
final _kinds = <String, RegExp>{
  'quiz': _words(r'quiz(?:zes)?|(?:online )?tests?|testate?|kurztests?|interrogations?|cuestionarios?'),
  'lab': _words(r'labs?|laboratory|laboratorio|laboratoire|praktikum|praktika|travaux pratiques|prácticas de laboratorio'),
  'assignment': _words(r'assignments?|homework|coursework|(?:problem|exercise) (?:sheets?|sets?)|(?:weekly )?sheets|projects?|essays?|reports?|term paper|'
      r'übungs(?:blätter|blatt|aufgaben|serien?)|hausaufgaben?|hausarbeit|seminararbeit|projekt(?:arbeit)?|abgaben?|devoirs?|projets?|dissertation|mémoire|'
      r'tareas?|entregas?|trabajos?|proyectos?|compit[oi]|consegn[ae]|relazione|progett[oi]|elaborat[oi]|tesina'),
  'exam': _words(r'mid-?terms?(?: exam(?:ination)?)?|exams?|examinations?|finals?|\p{L}*prüfung(?:en)?|\p{L}*klausur(?:en)?|examen(?:es)?|examens|partiels?|'
      r'parcial(?:es)?|esam[ei]|prova|appello|parziale'),
  'other': _words(r'participation|mitarbeit|attendance|anwesenheit|participación|partecipazione|presentations?|präsentation|vortrag|referat|exposé|oral'),
};

String? _kindOf(String text) => _kinds.entries.where((e) => e.value.hasMatch(text)).firstOrNull?.key;

/// Lines that name an exam and a day but are not a graded part.
final _notAPart = _re(r'registration|regist(?:er|ration) for|anmeld|inscri|iscrizion|resit|retake|nachprüfung|repetitionsprüfung|rattrapage|recuperación|recupero|'
    r'office hours?|sprechstunde|permanence|ricevimento|review session|fragestunde');
final _percent = _re(r'(\d{1,3}(?:[.,]\d+)?)\s*(?:%|percent\b|per cent\b|prozent\b|pour ?cent\b|por ?ciento\b|per ?cento\b)');

/// Before a percentage that is a condition, not a weight.
final _condition = _re(r'(?:at least|minimum(?: of)?|min\.|mindestens|au moins|au minimum|al menos|como mínimo|almeno)\s*$');
final _gradingHead = _re(r'^\W*(?:grading|assessment|evaluation|grade|marking|bewertung|leistungs|prüfungsleistung|notengebung|évaluation|notation|modalités d|evaluación|calificación|valutazione|voto)');
final _every = _re(r'(?<![\p{L}])(?:(?:every|each|jeden|jede|chaque|tous les|toutes les|todos los|todas las|cada|ogni)\s+\p{L}+|on (?:mon|tues|wednes|thurs|fri)days|'
    r'montags|dienstags|mittwochs|donnerstags|freitags|weekly|wöchentlich(?:e[ns]?)?|hebdomadaires?|semanal(?:es)?|settimanal[ei])(?![\p{L}])');

// ---- the language and the term -----------------------------------------------

/// Whether the text is mostly in another language than English (then 03/04 is the third of April).
bool _notEnglish(String text) {
  int count(String words) => _words(words).allMatches(text).length;
  final english = count('the|and|of|is|are|will|week|lecture');
  final other = [
    count('der|die|das|und|ist|wird|vorlesung|prüfung'),
    count('le|les|des|est|et|cours|examen|semaine'),
    count('el|los|las|es|clase|semana|profesor'),
    count('il|gli|della|sono|lezione|settimana|esame'),
  ].reduce((a, b) => a > b ? a : b);
  return other > english;
}

/// From when to when the exams of a term can be.
typedef _Window = ({DateTime from, DateTime to});

final _season = _re(r'(?<![\p{L}])(autumn|fall|herbst|automne|otoño|autunnale|autunno|winter|hiver|invernale|invierno|inverno|spring|primaverile|frühjahrs?|frühlings?|printemps|primavera|summer|sommer|été|verano|estivo|estate)'
    r'[\s-]*(?:semester|semestre|term|trimester)?[\s:]*(\d{4}|\d{2})(?:\s*/\s*(?:\d{4}|\d{2}))?(?!\d)');
// (the short forms of German universities, in capitals only)
final _shortTerm = _re(r'(?<![\p{L}])(HS|FS|WS|SS|WiSe|SoSe)\s?(\d{4}|\d{2})(?:\s*/\s*(?:\d{4}|\d{2}))?(?!\d)', caseSensitive: true);
final _academicYear = _re(r'(?:academic year|studienjahr|année (?:universitaire|académique)|curso(?: académico)?|anno accademico)\s*:?\s*(20\d\d)\s*[/–-]\s*(?:20)?\d\d');

({String text, _Window window})? _termIn(String line) {
  _Window of(String season, int y) {
    final s = season.toLowerCase();
    if (const ['autumn', 'fall', 'herbst', 'automne', 'otoño', 'autunno', 'autunnale', 'hs'].contains(s)) return (from: DateTime(y, 8, 1), to: DateTime(y + 1, 3, 31));
    if (const ['winter', 'hiver', 'invierno', 'inverno', 'invernale', 'ws', 'wise'].contains(s)) return (from: DateTime(y, 10, 1), to: DateTime(y + 1, 4, 30));
    if (const ['summer', 'sommer', 'été', 'verano', 'estate', 'estivo', 'ss', 'sose'].contains(s)) return (from: DateTime(y, 4, 1), to: DateTime(y, 10, 31));
    return (from: DateTime(y, 1, 1), to: DateTime(y, 9, 30));
  }

  final m = _season.firstMatch(line) ?? _shortTerm.firstMatch(line);
  if (m != null) {
    var y = int.parse(m[2]!);
    if (y < 100) y += 2000;
    if (y >= 2000 && y < 2100) return (text: m[0]!.trim(), window: of(m[1]!, y));
  }
  final a = _academicYear.firstMatch(line);
  if (a == null) return null;
  final y = int.parse(a[1]!);
  return (text: a[0]!.trim(), window: (from: DateTime(y, 8, 1), to: DateTime(y + 1, 9, 30)));
}

// ---- dates -------------------------------------------------------------------

final _months = <String, int>{
  ...monthNumbers,
  'enero': 1, 'febrero': 2, 'marzo': 3, 'abril': 4, 'mayo': 5, 'junio': 6, 'julio': 7, 'agosto': 8, 'septiembre': 9, 'setiembre': 9,
  'octubre': 10, 'noviembre': 11, 'diciembre': 12, 'ene': 1, 'abr': 4, 'ago': 8, 'dic': 12,
  'gennaio': 1, 'febbraio': 2, 'aprile': 4, 'maggio': 5, 'giugno': 6, 'luglio': 7, 'settembre': 9, 'ottobre': 10, 'dicembre': 12,
  'giu': 6, 'lug': 7, 'ott': 10,
};
final _monthName = (_months.keys.toList()..sort((a, b) => b.length.compareTo(a.length))).join('|');

const _year = r'(?:,?\s+(?:de\s+|del\s+)?(\d{4})(?!\d))?';
final _iso = _re(r'(?<![\d.])(\d{4})-(\d{1,2})-(\d{1,2})(?!\d)');
final _dayRange = _re('(?<![\\d.])(\\d{1,2})(?:st|nd|rd|th|\\.)?\\s*[-–—]\\s*\\d{1,2}(?:st|nd|rd|th|\\.)?\\s*(?:de\\s+|of\\s+)?($_monthName)(?![\\p{L}])\\.?$_year');
final _numericRange = _re(r'(?<![\d.])(\d{1,2})\.\s*[-–—]\s*\d{1,2}\.(\d{1,2})\.(\d{4})?(?!\d)');
final _dayMonth = _re('(?<![\\d.])(\\d{1,2})(?:st|nd|rd|th|er|º|\\.)?\\s*(?:of\\s+|de\\s+|di\\s+)?($_monthName)(?![\\p{L}])\\.?$_year');
final _monthDay = _re(
    r'(?<![\p{L}])(January|February|March|April|May|June|July|August|September|October|November|December|Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sept|Sep|Oct|Nov|Dec)\.?\s+'
    '(\\d{1,2})(?:st|nd|rd|th)?(?![\\d%]|[.:]\\d)$_year',
    caseSensitive: true);
final _numeric = _re(r'(?<![\d./])(\d{1,2})([./])(\d{1,2})\2(\d{4}|\d{2})(?![\d])');
final _dotted = _re(r'(?<![\d.])(\d{1,2})\.(\d{1,2})\.(?!\d)');
final _slashed = _re(r'(?<![\d./])(\d{1,2})/(\d{1,2})(?![\d/%])');
final _dateCue = _re(r'(?:(?<![\p{L}])(?:on|date|due|by|am|le|el|il|del|datum|fecha|data)|[:(|])\s*$');
final _between = _re(r'^\s*(?:[-–—]|to|until|bis|au|al|hasta)\s*(?:the\s+)?$');

class _Date {
  final int start, end;
  final DateTime date;
  final Set<OutlineDoubt> doubts;
  _Date(this.start, this.end, this.date, this.doubts);
}

class _Dates {
  final _Window? window;
  final DateTime today;

  /// Which of 03/04 is the month, as far as the rest of the text tells; null: not told.
  final bool? dayFirst;

  /// The text writes the month before the day in words ("March 3"): where the order of numbers is not told, they are read so too,
  /// and still said to be a guess.
  final bool monthFirst;

  _Dates(this.window, this.today, this.dayFirst, {this.monthFirst = false});

  static DateTime? _valid(int y, int m, int d) {
    if (m < 1 || m > 12 || d < 1 || d > 31 || y < 2000 || y > 2100) return null;
    final date = DateTime(y, m, d);
    return date.month == m && date.day == d ? date : null;
  }

  /// The day [d].[m] in the year that fits the term; without a term, the one near today, and said to be a guess.
  (DateTime, bool)? _inYear(int m, int d) {
    final w = window;
    if (w != null) {
      for (var y = w.from.year; y <= w.to.year; y++) {
        final date = _valid(y, m, d);
        if (date != null && !date.isBefore(w.from) && !date.isAfter(w.to)) return (date, false);
      }
    }
    final from = w?.from ?? DateTime(today.year, today.month, today.day - 90);
    for (var y = from.year; y <= from.year + 2; y++) {
      final date = _valid(y, m, d);
      if (date != null && !date.isBefore(from)) return (date, true);
    }
    return null;
  }

  List<_Date> of(String line) {
    final out = <_Date>[];
    void add(Match m, int month, int day, String? year, [Set<OutlineDoubt>? doubts]) {
      if (out.any((o) => m.start < o.end && m.end > o.start)) return;
      final d = {...?doubts};
      DateTime? date;
      if (year != null) {
        var y = int.parse(year);
        if (y < 100) y += 2000;
        date = _valid(y, month, day);
      } else if (_inYear(month, day) case (final found, final guessed)) {
        date = found;
        if (guessed) d.add(OutlineDoubt.yearGuessed);
      }
      if (date != null) out.add(_Date(m.start, m.end, date, d));
    }

    for (final m in _iso.allMatches(line)) {
      add(m, int.parse(m[2]!), int.parse(m[3]!), m[1]);
    }
    for (final m in _dayRange.allMatches(line)) {
      add(m, _months[m[2]!.toLowerCase()]!, int.parse(m[1]!), m[3], {OutlineDoubt.range});
    }
    for (final m in _numericRange.allMatches(line)) {
      add(m, int.parse(m[2]!), int.parse(m[1]!), m[3], {OutlineDoubt.range});
    }
    for (final m in _dayMonth.allMatches(line)) {
      add(m, _months[m[2]!.toLowerCase()]!, int.parse(m[1]!), m[3]);
    }
    for (final m in _monthDay.allMatches(line)) {
      add(m, _months[m[1]!.toLowerCase()]!, int.parse(m[2]!), m[3]);
    }
    void numbers(Match m, int a, int b, String? year, {required bool dots}) {
      var day = a, month = b;
      final doubts = <OutlineDoubt>{};
      if (b > 12 && a <= 12) {
        day = b;
        month = a;
      } else if (a <= 12 && b <= 12 && a != b && !dots) {
        if (dayFirst == false) {
          day = b;
          month = a;
        } else if (dayFirst == null) {
          if (monthFirst) {
            day = b;
            month = a;
          }
          doubts.add(OutlineDoubt.orderGuessed);
        }
      }
      add(m, month, day, year, doubts);
    }

    for (final m in _numeric.allMatches(line)) {
      numbers(m, int.parse(m[1]!), int.parse(m[3]!), m[4], dots: m[2] == '.');
    }
    for (final m in _dotted.allMatches(line)) {
      numbers(m, int.parse(m[1]!), int.parse(m[2]!), null, dots: true);
    }
    for (final m in _slashed.allMatches(line)) {
      if (_dateCue.hasMatch(line.substring(0, m.start))) numbers(m, int.parse(m[1]!), int.parse(m[2]!), null, dots: false);
    }
    out.sort((a, b) => a.start.compareTo(b.start));
    // ("from 12 January to 14 January" is one range)
    for (var i = out.length - 1; i > 0; i--) {
      if (_between.hasMatch(line.substring(out[i - 1].end, out[i].start))) {
        out[i - 1].doubts.add(OutlineDoubt.range);
        out.removeAt(i);
      }
    }
    return out;
  }

  /// Which way round the text writes its numbers: told by one that can only be read one way.
  static bool? orderIn(String text) {
    for (final m in [..._numeric.allMatches(text).map((m) => (m[1]!, m[3]!)), ..._slashed.allMatches(text).map((m) => (m[1]!, m[2]!))]) {
      final a = int.parse(m.$1), b = int.parse(m.$2);
      if (a > 12 && b <= 12) return true;
      if (b > 12 && a <= 12 && a > 0) return false;
    }
    return _notEnglish(text) ? true : null;
  }
}

// ---- lines -------------------------------------------------------------------

/// The lines of a page as they are meant: a cell of a table that came on its own line, and the rest of a sentence that was broken,
/// are put back on the line before.
List<String> _linesOf(String page) {
  final out = <String>[];
  final onlyFigures = _re(r'^(?:\d{1,3}(?:[.,]\d+)?\s*%|\d{1,2}[./]\d{1,2}[./](?:\d{2,4})?)(?:[\s|,;]+.{0,20})?$');
  final goesOn = _re(r'^\p{Ll}', caseSensitive: true);
  for (final raw in page.split('\n')) {
    final line = raw.replaceAll('\t', ' | ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (line.isEmpty) {
      out.add('');
      continue;
    }
    final last = out.isEmpty ? '' : out.last;
    if (last.isNotEmpty && !RegExp(r'[.:;!?]$').hasMatch(last) && (onlyFigures.hasMatch(line) || goesOn.hasMatch(line))) {
      out[out.length - 1] = '$last $line';
    } else {
      out.add(line);
    }
  }
  return out;
}

// ---- graded parts ------------------------------------------------------------

final _leadIn = _re(r'^.*?(?<![\p{L}])(?:consists? of|composed of|is based on|made up of|setzt sich (?:aus )?zusammen aus|setzt sich zusammen:|besteht aus|'
    r'comprend|se compose de|se compone de|consta de|è composto da|si compone di)(?![\p{L}])\s*:?');
final _leadWords = _re(r'^(?:(?:the|a|an|ein|eine|einer|das|die|der|un|une|le|la|les|el|los|las|una|il|lo|gli)(?![\p{L}])\s*|l[’\x27]|[-*•·]\s*|\d{1,2}[.)]\s+)+');
final _tailWords = _re(r'(?:(?<![\p{L}])(?:counts?|worth|for|on|is|are|held|takes place|due|am|le|el|il|zählt|findet|statt|compte|pour|vale|cuenta|conta|'
    r'weighs?|with|of|the|final grade|grade|mark|note|nota|voto|ist|est|es|è|will be|handed in|abzugeben)(?![\p{L}])|[\s,;:.\-–—|=])+$');

/// The name of the part a clause is about, with its dates and percentages taken out.
String _nameIn(String clause) {
  var text = clause.replaceFirst(_leadIn, '').trim();
  String tidy(String s) => s.replaceFirst(_leadWords, '').replaceFirst(_tailWords, '').replaceAll(RegExp(r'\s+'), ' ').trim();
  final segments = [for (final s in text.split(RegExp(r'[:(|)\[\]=]| [-–—] |…|\.{3,}'))) tidy(s)];
  var name = segments.where((s) => _kindOf(s) != null).firstOrNull ?? segments.where((s) => s.length > 2).firstOrNull ?? '';
  if (name.split(' ').length > 5) {
    // (a sentence: the word for the part, with a word before it that says which)
    for (final kind in _kinds.values) {
      final m = kind.firstMatch(name);
      if (m == null) continue;
      final before = _re(r'(?:(?:final|written|oral|mid-?term|weekly|bonus|group|second|first|online|schriftliche|mündliche|wöchentliche)\s+)$').firstMatch(name.substring(0, m.start));
      name = '${before?[0] ?? ''}${m[0]}';
      break;
    }
  }
  if (name.length > 60) name = name.substring(0, 60).trimRight();
  return name.isEmpty ? '' : name[0].toUpperCase() + name.substring(1);
}

final _sentenceEnd = _re(r'(?<=[.!?])\s+(?=\p{Lu})', caseSensitive: true);
final _abbreviation = _re(r'(?<![\p{L}])(?:Prof|Dr|Nr|No|St)\.$');

/// The sentences of a line ("am 12. November" and "Prof. Dr." are not cut).
List<String> _sentencesOf(String line) {
  final out = <String>[];
  for (final piece in line.split(_sentenceEnd)) {
    final first = RegExp(r'^\p{L}+', unicode: true).firstMatch(piece)?.group(0)?.toLowerCase();
    if (out.isNotEmpty && (_months.containsKey(first) || _abbreviation.hasMatch(out.last))) {
      out[out.length - 1] = '${out.last} $piece';
    } else {
      out.add(piece);
    }
  }
  return out;
}

/// The clauses of a line that names several percentages, one for each.
List<String> _clausesOf(String line) {
  if (_percent.allMatches(line).length < 2) return [line];
  final out = <String>[];
  var held = '';
  for (final piece in line.split(_re(r';\s|,\s(?!\d{4})|\s(?:and|und|et|y|e|sowie|plus)\s|\s\+\s'))) {
    held = held.isEmpty ? piece : '$held, $piece';
    if (_percent.hasMatch(piece)) {
      out.add(held);
      held = '';
    }
  }
  if (held.isNotEmpty && out.isNotEmpty) out[out.length - 1] = '${out.last}, $held';
  return out;
}

/// The words of [text] as names are compared: without case, accents and plural.
List<String> _wordsOf(String text) {
  var s = text.toLowerCase().replaceAll(RegExp(r'mid[\s-]term'), 'midterm');
  const accents = {'à': 'a', 'á': 'a', 'â': 'a', 'ä': 'a', 'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e', 'í': 'i', 'ì': 'i', 'î': 'i', 'ó': 'o', 'ò': 'o', 'ô': 'o', 'ö': 'o', 'ú': 'u', 'ù': 'u', 'û': 'u', 'ü': 'u', 'ñ': 'n', 'ç': 'c', 'ß': 'ss'};
  s = s.split('').map((c) => accents[c] ?? c).join();
  const skip = {'the', 'de', 'di', 'of'};
  return [
    for (var w in s.split(RegExp(r'[^a-z0-9]+')))
      if (w.isNotEmpty && !skip.contains(w)) w.length > 3 && w.endsWith('s') ? w.substring(0, w.length - 1) : w,
  ];
}

/// [name] as it is compared: its words, without the word "exam" where other words say which it is.
Set<String> _tokens(String name) {
  const generic = {'exam', 'examination', 'examen', 'esame', 'prufung', 'klausur'};
  final words = _wordsOf(name);
  final telling = {for (final w in words) if (!generic.contains(w)) w};
  return telling.isEmpty ? {'exam'} : telling;
}

int _distance(String a, String b) {
  var row = List.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final next = [i, ...List.filled(b.length, 0)];
    for (var j = 1; j <= b.length; j++) {
      final change = row[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1);
      next[j] = [change, row[j] + 1, next[j - 1] + 1].reduce((x, y) => x < y ? x : y);
    }
    row = next;
  }
  return row.last;
}

/// Whether two names are of the same part. Numbers must agree ("Quiz 1" is not "Quiz 2").
bool samePartName(String a, String b) {
  final x = _tokens(a), y = _tokens(b);
  Set<String> numbers(Set<String> s) => {for (final w in s) if (int.tryParse(w) != null) w};
  if (numbers(x).join() != numbers(y).join()) return false;
  if (x.length == y.length && x.containsAll(y)) return true;
  final p = (x.toList()..sort()).join(' '), q = (y.toList()..sort()).join(' ');
  return p.length >= 6 && q.length >= 6 && _distance(p, q) <= 1;
}

/// Puts [found] with the part of the same name, or adds it: a table of weights and a list of dates speak of the same parts.
void _addPart(List<OutlinePart> parts, OutlinePart found) {
  final same = parts.where((p) => samePartName(p.name, found.name)).firstOrNull;
  if (same == null) {
    parts.add(found);
    return;
  }
  if (same.weight != null && found.weight != null && same.weight != found.weight) same.doubts.add(OutlineDoubt.check);
  if (same.date != null && found.date != null && same.date != found.date) same.doubts.add(OutlineDoubt.check);
  if (same.date == null && found.date != null) {
    same.date = found.date;
    same.doubts.addAll(found.doubts);
  }
  same.weight ??= found.weight;
  if (found.doubts.contains(OutlineDoubt.check)) same.doubts.add(OutlineDoubt.check);
  if (same.every.isEmpty) same.every = found.every;
}

// ---- weekly slots ------------------------------------------------------------

final _fullDays = <int, String>{
  1: r'mondays?|montags?|lundis?|lunes|luned[ìi]',
  2: r'tuesdays?|dienstags?|mardis?|martes|marted[ìi]',
  3: r'wednesdays?|mittwochs?|mercredis?|mi[ée]rcoles|mercoled[ìi]',
  4: r'thursdays?|donnerstags?|jeudis?|jueves|gioved[ìi]',
  5: r'fridays?|freitags?|vendredis?|viernes|venerd[ìi]',
  6: r'saturdays?|samstags?|samedis?|sábados?|sabato',
};
// (the short forms as they are written, with a capital: "do" and "mar" are words too; a line needs a time besides)
final _shortDays = <int, String>{1: 'Mon|Mo|Lun', 2: 'Tue|Tues|Di|Mar', 3: 'Wed|Mi|Mer|Mié', 4: 'Thu|Thur|Thurs|Do|Jeu|Jue|Gio', 5: 'Fri|Fr|Ven|Vie', 6: 'Sat|Sa|Sam'};
final _days = [
  for (final e in _fullDays.entries) (e.key, _words(e.value)),
  for (final e in _shortDays.entries) (e.key, _re('(?<![\\p{L}])(?:${e.value})(?![\\p{L}])', caseSensitive: true)),
];

const _clock = r'([01]?\d|2[0-3])(?:\s?[:.h]\s?([0-5]\d)|\s?h(?![\p{L}]))?\s*(am|pm|uhr)?';
final _timeRange = _re('(?<![\\d.:/])$_clock\\s*(?:[-–—]|to(?![\\p{L}])|bis|à|alle|a las|a(?![\\p{L}])|hasta)\\s*$_clock(?![\\d./:]*\\d)');
final _notASlot = _re(r'office hours?|sprechstunde|permanence|ricevimento|tutorías|consultation|deadline|hand(?:ed)? in|due (?:on|by|every)|abgabe|à rendre|consegna');
final _exerciseWords = _re(r'exercises?|tutorials?|übung(?:en)?|exercices?|(?<![\p{L}])TD(?![\p{L}])|ejercicios?|prácticas?|esercitazion[ei]');
final _labWords = _words(r'labs?|laboratory|praktikum|TP|laboratorio|laboratoire');
// (case matters after the word, so that "room B12 on Fridays" ends at B12)
final _roomAfterWord = _re(r'(?<![\p{L}])(?:[Rr]oom|[Rr]m\.|[Rr]aum|[Ss]alle|[Aa]ula|[Ss]ala)\s*:?\s*([\p{Lu}\d][\p{L}\d.\-/]*(?:\s[\p{Lu}\d][\p{Lu}\d.\-]*(?!\p{L})){0,2})', caseSensitive: true);
final _roomCode = _re(r'(?<![\p{L}\d])(\p{Lu}{1,4}(?:\s\p{Lu})?\s?\d{1,3}(?:\.\d{1,3})?)(?![\p{L}\d])', caseSensitive: true);

String _roomIn(String text) => (_roomAfterWord.firstMatch(text) ?? _roomCode.firstMatch(text))?[1]?.replaceFirst(RegExp(r'[.\-/]+$'), '') ?? '';

/// The weekdays a line names, where they stand, in their order.
List<(int, int, int)> _daysIn(String line) {
  final days = <(int, int, int)>[]; // start, end, weekday
  for (final (day, re) in _days) {
    for (final m in re.allMatches(line)) {
      if (!days.any((d) => m.start < d.$2 && m.end > d.$1)) days.add((m.start, m.end, day));
    }
  }
  return days..sort((a, b) => a.$1.compareTo(b.$1));
}

/// From when to when a match of [_timeRange] is, in minutes of the day.
(int, int) _minutesOf(RegExpMatch r) {
  int minutes(String h, String? m, String? half) {
    var hour = int.parse(h);
    if (half?.toLowerCase() == 'pm' && hour < 12) hour += 12;
    return hour * 60 + int.parse(m ?? '0');
  }

  var start = minutes(r[1]!, r[2], r[3]);
  final end = minutes(r[4]!, r[5], r[6]);
  // ("2-4 pm")
  if (r[3] == null && r[6]?.toLowerCase() == 'pm' && start + 12 * 60 <= end) start += 12 * 60;
  return (start, end);
}

List<OutlineSlot> _slotsIn(String line, String heading, OutlineSource source) {
  if (_notASlot.hasMatch(line) || (_kindOf(line) == 'exam' || _kindOf(line) == 'quiz')) return const [];
  final ranges = _timeRange.allMatches(line).toList();
  if (ranges.isEmpty) return const [];
  final days = _daysIn(line);
  if (days.isEmpty) return const [];
  // (days stand before their time, "Tue and Thu 10-12, Fri 14-16"; or after it, "10-12 on Tuesdays")
  final daysFirst = days.first.$1 < ranges.first.start;
  final out = <OutlineSlot>[];
  for (final (i, r) in ranges.indexed) {
    final from = daysFirst ? (i == 0 ? 0 : ranges[i - 1].end) : r.end;
    final to = daysFirst ? r.start : (i + 1 < ranges.length ? ranges[i + 1].start : line.length);
    final segment = line.substring(daysFirst ? from : r.start, daysFirst ? (i + 1 < ranges.length ? (days.where((d) => d.$1 >= r.end).firstOrNull?.$1 ?? line.length) : line.length) : to);
    final (start, end) = _minutesOf(r);
    if (start < 6 * 60 || end <= start) continue;
    final words = ranges.length == 1 ? '$heading $line' : '$heading $segment';
    final kind = _labWords.hasMatch(words) ? SlotKind.lab : (_exerciseWords.hasMatch(words) ? SlotKind.exercise : SlotKind.lecture);
    final room = _roomIn(ranges.length == 1 ? line : segment);
    for (final d in days.where((d) => d.$1 >= from && d.$2 <= to)) {
      out.add(OutlineSlot(weekday: d.$3, startMinutes: start, endMinutes: end, room: room, kind: kind, source: source));
    }
  }
  return out;
}

// ---- the other facts ---------------------------------------------------------

final _credits = _re(r'(?<![\d.,])(\d{1,2}(?:[.,]\d)?)\s*(?:ECTS(?![\p{L}])|credit(?:s| points?)(?![\p{L}])|kreditpunkte|crédits(?![\p{L}])|créditos(?![\p{L}])|crediti(?![\p{L}])|(?:CP|LP|KP|CFU)(?![\p{L}]))');
final _creditsAfter = _re(r'(?<![\p{L}])(?:credits?|ECTS(?: credits)?|credit points|kreditpunkte|crédits(?: ECTS)?|créditos(?: ECTS)?|crediti|CFU)\s*:\s*(\d{1,2}(?:[.,]\d)?)(?![\d])');
final _teacherLine = _re(r'^\W*(?:lecturers?|instructors?|teachers?|professors?|taught by|dozent(?:in|en)?|dozierende[r]?|leitung|enseignante?s?|professeure?|responsable(?: du cours)?|'
    r'profesora?|docentes?|insegnante)\s*(?::|(?<=taught by))\s*(.{2,60}?)\s*(?:\||$)');
final _professor = _re(r'(?<![\p{L}])Prof\.(?:\s?Dr\.)?\s+(?:\p{Lu}\.\s?)*\p{Lu}[\p{L}\-’\x27]+(?:\s\p{Lu}[\p{L}\-]+)?', caseSensitive: true);
final _roomLine = _re(r'^\W*(?:room|raum|salle|aula|sala|location|ort|lieu|lugar|luogo)\s*:\s*(.{1,30}?)\s*(?:\||$)');

/// What [pages] (the text of each page; one for a text without pages) say about a course, by rules. [courseTerm] is the term the
/// course has already, used when the outline says none.
OutlineReading readOutline(List<String> pages, {required DateTime today, String courseTerm = ''}) {
  final all = pages.join('\n');
  final lines = <OutlineSource>[];
  for (final (i, page) in pages.indexed) {
    for (final line in _linesOf(page)) {
      lines.add(OutlineSource(line, pages.length > 1 ? i + 1 : 0));
    }
    lines.add(const OutlineSource(''));
  }
  final reading = OutlineReading();
  _Window? window;
  for (final s in lines) {
    final term = _termIn(s.line);
    if (term == null) continue;
    reading.term = OutlineFact(term.text, s);
    window = term.window;
    break;
  }
  final dates = _Dates(window ?? _termIn(courseTerm)?.window, today, _Dates.orderIn(all), monthFirst: _monthDay.hasMatch(all) && !_dayMonth.hasMatch(all));

  var grading = 0; // lines left that a heading about grading covers
  var heading = '';
  for (final s in lines) {
    final line = s.line;
    if (line.isEmpty) {
      grading = grading > 6 ? grading : 0;
      heading = '';
      continue;
    }
    if (_gradingHead.hasMatch(line)) grading = 9;
    final credits = _credits.firstMatch(line) ?? _creditsAfter.firstMatch(line);
    if (credits != null) reading.credits ??= OutlineFact(credits[1]!.replaceAll(',', '.'), s);
    final teacher = _teacherLine.firstMatch(line)?[1] ?? _professor.firstMatch(line)?[0];
    if (teacher != null) reading.teacher ??= OutlineFact(teacher.replaceFirst(RegExp(r'[.,;]+$'), ''), s);
    final room = _roomLine.firstMatch(line)?[1];
    if (room != null) reading.room ??= OutlineFact(room.replaceFirst(RegExp(r'[.,;]+$'), ''), s);
    for (final slot in _slotsIn(line, heading, s)) {
      if (!reading.slots.any((x) => x.weekday == slot.weekday && x.startMinutes == slot.startMinutes && x.kind == slot.kind)) reading.slots.add(slot);
    }
    if (line.endsWith(':')) heading = line;

    if (!_notAPart.hasMatch(line)) {
      for (final clause in _sentencesOf(line).expand(_clausesOf)) {
        final percent = _percent.allMatches(clause).where((m) => !_condition.hasMatch(clause.substring(0, m.start))).firstOrNull;
        final found = dates.of(clause);
        var bare = clause;
        for (final m in [..._percent.allMatches(clause).map((m) => (m.start, m.end)), ...found.map((d) => (d.start, d.end))].toList()..sort((a, b) => b.$1.compareTo(a.$1))) {
          bare = bare.replaceRange(m.$1, m.$2, ' | ');
        }
        final kind = _kindOf(bare);
        final date = found.firstOrNull;
        // (a line is a part when it says how much something counts, or when something graded has a day)
        final weighted = percent != null && (kind != null || grading > 0);
        if (!weighted && !(percent == null && date != null && (kind == 'exam' || kind == 'quiz' || kind == 'assignment'))) continue;
        final name = _nameIn(bare);
        final weight = percent == null ? null : double.tryParse(percent[1]!.replaceAll(',', '.'));
        if (name.isEmpty || (weight != null && weight > 100) || RegExp(r'^(?:total|summe|somme|totale)\b', caseSensitive: false).hasMatch(name)) continue;
        _addPart(
            reading.parts,
            OutlinePart(
              name: name,
              kind: kind ?? 'other',
              weight: weight,
              date: date?.date,
              every: date != null ? '' : _every.firstMatch(clause)?.group(0) ?? '',
              source: s,
              doubts: {...?date?.doubts},
            ));
      }
    }
    if (grading > 0) grading--;
  }
  // (what counts nothing that is said is offered, not taken: unless nothing at all says what it counts)
  if (reading.parts.any((p) => p.weight != null)) {
    for (final p in reading.parts) {
      p.chosen = p.weight != null;
    }
  }
  final lecture = reading.slots.where((s) => s.kind == SlotKind.lecture && s.room.isNotEmpty).firstOrNull;
  if (lecture != null) reading.room ??= OutlineFact(lecture.room, lecture.source);
  return reading;
}

// ---- the answer of a model ---------------------------------------------------

/// [text] as quotes are compared: without case, extra spaces and quotation marks.
String _plain(String text) => text.toLowerCase().replaceAll(RegExp(r'["“”«»„]'), '').replaceAll(RegExp(r'\s+'), ' ').trim();

/// The rows of a model's [answer] (`TERM | value | quote`, `PART | name | kind | weight | date | quote`, `SLOT | day | from | to |
/// room | kind | quote`, and so on). A row is kept only when its quote is really in [pages], and a value of one word or number only
/// when the outline has it too; what its own quote does not show is marked to check. Anything else in the answer is ignored.
OutlineReading checkAnswer(String answer, List<String> pages, {required DateTime today, String courseTerm = ''}) {
  final plainPages = [for (final p in pages) _plain(p)];
  final all = plainPages.join(' ');
  final reading = OutlineReading();
  OutlineSource? sourceOf(String quote) {
    final q = _plain(quote);
    if (q.length < 4 || !all.contains(q)) return null;
    final page = plainPages.indexWhere((p) => p.contains(q));
    return OutlineSource(quote.replaceAll(RegExp(r'^["“«„\s]+|["”»\s]+$'), ''), pages.length > 1 ? page + 1 : 0);
  }

  // (a quoted line with the one before and the one after it: where the name of its part may stand)
  String around(OutlineSource source) {
    final q = _plain(source.line);
    for (final page in pages) {
      final lines = [for (final l in page.split('\n')) if (_plain(l).isNotEmpty) _plain(l)];
      final at = lines.join(' ').indexOf(q);
      if (at < 0) continue;
      var from = 0, offset = 0;
      for (final (i, l) in lines.indexed) {
        if (offset <= at) from = i;
        offset += l.length + 1;
      }
      var to = from;
      for (var end = lines.take(from + 1).join(' ').length; end < at + q.length && to + 1 < lines.length; to++) {
        end += lines[to + 1].length + 1;
      }
      return lines.sublist(from > 0 ? from - 1 : 0, to + 2 > lines.length ? lines.length : to + 2).join(' ');
    }
    return q;
  }

  bool there(String value) => value.isNotEmpty && value.length <= 80 && all.contains(_plain(value));
  int? time(String s) {
    final m = RegExp(r'^([01]?\d|2[0-3])[:.h]([0-5]\d)$').firstMatch(s);
    return m == null ? null : int.parse(m[1]!) * 60 + int.parse(m[2]!);
  }

  const weekdays = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];
  final hasTerm = pages.any((p) => p.split('\n').any((l) => _termIn(l) != null)) || _termIn(courseTerm) != null;
  for (final raw in answer.split('\n')) {
    final cells = [for (final c in raw.split('|')) c.trim()];
    if (cells.length < 3) continue;
    // (the quote is last, and may hold the bar of a table row)
    final label = cells.first.toUpperCase().replaceAll(RegExp(r'[^A-Z]'), '');
    final fields = switch (label) { 'PART' => 4, 'SLOT' => 5, 'TERM' || 'TEACHER' || 'ROOM' || 'CREDITS' => 1, _ => 0 };
    if (fields == 0 || cells.length < fields + 2) continue;
    final source = sourceOf(cells.sublist(fields + 1).join(' | ')) ?? sourceOf(cells.sublist(fields + 1).join(' '));
    if (source == null) continue;
    final value = cells[1];
    switch (label) {
      case 'TERM':
        if (there(value)) reading.term ??= OutlineFact(value, source);
      case 'TEACHER':
        if (there(value)) reading.teacher ??= OutlineFact(value, source);
      case 'ROOM':
        if (there(value)) reading.room ??= OutlineFact(value, source);
      case 'CREDITS':
        final n = double.tryParse(value.replaceAll(',', '.'));
        if (n != null && n > 0 && n <= 60 && there(value)) reading.credits ??= OutlineFact(value.replaceAll(',', '.'), source);
      case 'PART':
        if (value.isEmpty || value.length > 80 || reading.parts.length >= 30) continue;
        final kind = cells[2].toLowerCase();
        final weight = double.tryParse(cells[3].replaceAll('%', '').replaceAll(',', '.').trim());
        final doubts = <OutlineDoubt>{};
        final quote = _plain(source.line);
        bool quoted(num n) {
          final s = n == n.roundToDouble() ? '${n.round()}' : '$n';
          return RegExp('(?<![0-9])0?${s.replaceAll('.', '[.,]')}(?![0-9])').hasMatch(quote);
        }

        final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(cells[4]);
        final date = m == null ? null : _Dates._valid(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
        if (date != null) {
          if (!quoted(date.day)) doubts.add(OutlineDoubt.check);
          if (!quote.contains('${date.year}') && !hasTerm) doubts.add(OutlineDoubt.yearGuessed);
        }
        // (a shortened name is fine; one whose words are not there may be a translation, or made up)
        final words = _wordsOf(around(source));
        if (!_tokens(value).every((t) => words.any((w) => w.startsWith(t)))) doubts.add(OutlineDoubt.check);
        final real = weight != null && weight >= 0 && weight <= 100 ? weight : null;
        if (real != null && !quoted(real)) doubts.add(OutlineDoubt.check);
        _addPart(reading.parts,
            OutlinePart(name: value, kind: const ['exam', 'assignment', 'quiz', 'lab', 'other'].contains(kind) ? kind : 'other', weight: real, date: date, source: source, doubts: doubts));
      case 'SLOT':
        final day = weekdays.indexOf(value.toLowerCase()) + 1;
        final start = time(cells[2]), end = time(cells[3]);
        if (day < 1 || start == null || end == null || end <= start || reading.slots.length >= 20) continue;
        final room = cells[4];
        final shown = _daysIn(source.line).any((d) => d.$3 == day) && _timeRange.allMatches(source.line).map(_minutesOf).contains((start, end));
        reading.slots.add(OutlineSlot(weekday: day, startMinutes: start, endMinutes: end, room: there(room) ? room : '', kind: SlotKind.byName(cells[5].toLowerCase()), source: source, doubts: {if (!shown) OutlineDoubt.check}));
    }
  }
  if (reading.parts.any((p) => p.weight != null)) {
    for (final p in reading.parts) {
      p.chosen = p.weight != null;
    }
  }
  return reading;
}

// ---- into the course ---------------------------------------------------------

/// For each of [found], the graded part of [course] it is a change of (none: it is new). A part of the course is taken once; practice
/// exams are never taken.
List<Assessment?> matchParts(Course course, List<OutlinePart> found) {
  final left = [for (final p in course.parts) if (!isPracticePart(p)) p];
  final out = List<Assessment?>.filled(found.length, null);
  // (the same name first, so that a near one does not take another's part)
  for (final exact in [true, false]) {
    for (final (i, f) in found.indexed) {
      if (out[i] != null) continue;
      final m = left.where((p) => exact ? p.name.trim().toLowerCase() == f.name.trim().toLowerCase() : samePartName(p.name, f.name)).firstOrNull;
      if (m != null) {
        out[i] = m;
        left.remove(m);
      }
    }
  }
  return out;
}

/// [mine] with what [found] says put in: its weight and its day (the time of day stays). Its id, name, kind and grade are kept, so that
/// what is linked to it (a study plan) stays linked.
Assessment changedPart(Assessment mine, OutlinePart found) {
  final date = found.date, was = mine.due;
  return mine.copyWith(
    weight: found.weight,
    due: date == null ? null : () => was == null ? date : DateTime(date.year, date.month, date.day, was.hour, was.minute),
  );
}

/// Whether [found] says something else than [mine] has.
bool changesPart(Assessment mine, OutlinePart found) {
  final next = changedPart(mine, found);
  return next.weight != mine.weight || next.due != mine.due;
}

/// [course] with the chosen rows of [reading] put in. A part of the same name is changed, never doubled.
Course mergeOutline(Course course, OutlineReading reading, {required String Function() newId}) {
  String? text(OutlineFact? f) => f == null || !f.chosen || f.value.trim().isEmpty ? null : f.value.trim();
  final matches = matchParts(course, reading.parts);
  final changed = <String, Assessment>{};
  final added = <Assessment>[];
  for (final (i, found) in reading.parts.indexed) {
    if (!found.chosen || found.name.trim().isEmpty) continue;
    final mine = matches[i];
    if (mine != null) {
      changed[mine.id] = changedPart(mine, found);
    } else {
      added.add(Assessment(id: newId(), name: found.name.trim(), kind: found.kind, weight: found.weight ?? 0, due: found.date));
    }
  }
  return course.copyWith(
    term: text(reading.term),
    teacher: text(reading.teacher),
    room: text(reading.room),
    credits: double.tryParse(text(reading.credits)?.replaceAll(',', '.') ?? ''),
    parts: [for (final p in course.parts) changed[p.id] ?? p, ...added],
  );
}

/// What the parts that count would add up to (practice exams left out).
double weightSum(Course course) => course.parts.where((p) => p.counts && !isPracticePart(p)).fold(0.0, (s, p) => s + p.weight);

/// The slot of [table] that [found] is: the same day of the week and the same start.
TimetableSlot? sameSlot(Timetable? table, OutlineSlot found) => table?.slots.where((s) => s.weekday == found.weekday && s.startMinutes == found.startMinutes).firstOrNull;

/// Whether [found] is in the timetable just as it says (a room it does not name changes nothing).
bool slotThere(Timetable? table, OutlineSlot found) {
  final s = sameSlot(table, found);
  return s != null && s.endMinutes == found.endMinutes && s.kind == found.kind && (found.room.isEmpty || s.room == found.room);
}

/// [table] with the chosen slots of [found] put in: one at a time that is there already is changed, never doubled.
Timetable mergeSlots(Timetable table, List<OutlineSlot> found, {required String Function() newId}) {
  var slots = table.slots;
  for (final f in found) {
    if (!f.chosen || f.endMinutes <= f.startMinutes) continue;
    final there = sameSlot(table.copyWith(slots: slots), f);
    slots = there == null
        ? [...slots, TimetableSlot(id: newId(), weekday: f.weekday, startMinutes: f.startMinutes, endMinutes: f.endMinutes, room: f.room, kind: f.kind)]
        : [for (final s in slots) s.id == there.id ? s.copyWith(endMinutes: f.endMinutes, kind: f.kind, room: f.room.isEmpty ? null : f.room) : s];
  }
  return table.copyWith(slots: slots);
}
