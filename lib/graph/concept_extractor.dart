import 'dart:math' as math;

import '../ai/ai_prompt.dart';
import '../ai/ai_service.dart';
import '../ai/ai_texts.dart';
import '../ai/document_index.dart';
import '../ai/note_knowledge.dart';
import '../ai/text_provider.dart';
import '../automations/note_sorter.dart';
import '../data/concept_repository.dart';
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../llm/embedding_service.dart';
import 'concept_model.dart';
import 'concept_names.dart';

typedef ParsedConcept = ({String name, ConceptKind kind, String definition, String quote});
typedef ParsedRelation = ({String from, ConceptRelation relation, String to, String quote});
typedef ParsedConcepts = ({List<ParsedConcept> concepts, List<ParsedRelation> relations});

/// A piece of the text given to the model, with the page it is on (null: none).
typedef ConceptPiece = ({String text, int? page});

/// The words a model writes for the relations, without spaces, hyphens and underscores. `isPrerequisiteFor` is said from the other
/// end and turned round by the parser.
const _relationWords = {
  'isa': ConceptRelation.isA,
  'isan': ConceptRelation.isA,
  'isakindof': ConceptRelation.isA,
  'isatypeof': ConceptRelation.isA,
  'kindof': ConceptRelation.isA,
  'typeof': ConceptRelation.isA,
  'subtypeof': ConceptRelation.isA,
  'partof': ConceptRelation.partOf,
  'ispartof': ConceptRelation.partOf,
  'componentof': ConceptRelation.partOf,
  'requires': ConceptRelation.requires,
  'require': ConceptRelation.requires,
  'prerequisite': ConceptRelation.requires,
  'hasprerequisite': ConceptRelation.requires,
  'dependson': ConceptRelation.requires,
  'needs': ConceptRelation.requires,
  'causes': ConceptRelation.causes,
  'cause': ConceptRelation.causes,
  'leadsto': ConceptRelation.causes,
  'resultsin': ConceptRelation.causes,
  'usedfor': ConceptRelation.usedFor,
  'isusedfor': ConceptRelation.usedFor,
  'contrastswith': ConceptRelation.contrastsWith,
  'contrasts': ConceptRelation.contrastsWith,
  'contrast': ConceptRelation.contrastsWith,
  'oppositeof': ConceptRelation.contrastsWith,
  'differsfrom': ConceptRelation.contrastsWith,
  'exampleof': ConceptRelation.exampleOf,
  'isanexampleof': ConceptRelation.exampleOf,
  'isexampleof': ConceptRelation.exampleOf,
  'instanceof': ConceptRelation.exampleOf,
  'relatedto': ConceptRelation.relatedTo,
};
const _backwards = {'prerequisiteof', 'isprerequisiteof', 'prerequisitefor', 'isprerequisitefor', 'requiredby', 'isrequiredby', 'requiredfor', 'isrequiredfor'};
const _otherName = {'alsocalled', 'alsoknownas', 'synonym', 'synonymof'};

/// Relation words that are also things a note may be about.
const _alsoNouns = {'contrast', 'contrasts', 'cause', 'causes', 'prerequisite', 'needs', 'require', 'requires', 'synonym'};

String _squashed(String s) => s.toLowerCase().replaceAll(RegExp(r'[\s_\-]'), '');

/// Whether [s] is a word for a relation, as a broken line puts it where a name belongs.
bool _isRelationWord(String s) {
  final w = _squashed(s);
  return !_alsoNouns.contains(w) && (_relationWords.containsKey(w) || _backwards.contains(w) || _otherName.contains(w));
}

/// The most words of a name: longer is a sentence or a heading, not something of an index.
const _maxNameWords = 8;

bool _isName(String s) {
  final words = conceptWords(s);
  return words.isNotEmpty && words.length <= _maxNameWords && s.length <= 80 && !_isRelationWord(s);
}

String _unquoted(String s) {
  var t = s.trim();
  while (t.length > 1 && '"\'“”„«»`'.contains(t[0])) {
    t = t.substring(1).trim();
  }
  while (t.isNotEmpty && '"\'“”„«»`'.contains(t[t.length - 1])) {
    t = t.substring(0, t.length - 1).trim();
  }
  return t;
}

/// The concepts and relations the model wrote, in `C | name | kind | definition | quote`, `R | from | relation | to | quote` and
/// `A | name | other name | quote` lines (the last as a relation `alsoCalled`). Every other line is left out.
ParsedConcepts parseConcepts(String text) {
  final concepts = <ParsedConcept>[];
  final relations = <ParsedRelation>[];
  for (final raw in text.split('\n')) {
    final line = raw
        .trim()
        .replaceAll('**', '')
        .replaceAll('__', '')
        .replaceFirst(RegExp(r'^([-*•]\s+|\d+[.)]\s*)'), '')
        .replaceFirst(RegExp(r'^\|'), '')
        .replaceFirst(RegExp(r'\|$'), '');
    final parts = line.split('|').map((p) => p.trim()).toList();
    if (parts.length < 4) continue;
    final type = parts[0].toLowerCase();
    if (type == 'a' || type == 'alias') {
      final name = _unquoted(parts[1]), other = _unquoted(parts[2]);
      if (!_isName(name) || !_isName(other) || name.toLowerCase() == 'name') continue;
      relations.add((from: name, relation: ConceptRelation.alsoCalled, to: other, quote: _unquoted(parts.sublist(3).join(' | '))));
      continue;
    }
    if (parts.length < 5) continue;
    // (a quote may itself hold a bar, as a formula does)
    final quote = _unquoted(parts.sublist(4).join(' | '));
    if (type == 'c' || type == 'concept') {
      final name = _unquoted(parts[1]);
      if (!_isName(name) || name.toLowerCase() == 'name') continue;
      concepts.add((name: name, kind: ConceptKind.of(parts[2]), definition: parts[3], quote: quote));
    } else if (type == 'r' || type == 'relation') {
      var word = _squashed(parts[2]), target = parts[3], said = quote;
      // (a line with two relation words, as "a | is a | example of | b": the second is the one meant)
      if (parts.length >= 6 && _isRelationWord(parts[3])) {
        word = _squashed(parts[3]);
        target = parts[4];
        said = _unquoted(parts.sublist(5).join(' | '));
      }
      var from = _unquoted(parts[1]), to = _unquoted(target);
      if (!_isName(from) || !_isName(to) || from.toLowerCase() == 'from') continue;
      var relation = _otherName.contains(word) ? ConceptRelation.alsoCalled : _relationWords[word] ?? ConceptRelation.relatedTo;
      if (_backwards.contains(word)) {
        relation = ConceptRelation.requires;
        (from, to) = (to, from);
      }
      relations.add((from: from, relation: relation, to: to, quote: said));
    }
  }
  return (concepts: concepts, relations: relations);
}

/// Watches the answer of one reading request as it is written and says when it has run away: a small model goes on listing what it
/// has listed, until it reaches the limit. That is [most] lines in a row that say nothing new: a concept with a name written before,
/// or a relation written before (the same two names, the same way round, and the same relation; the words quoted aside). A line of
/// the form that the parser makes nothing of repeats when the very line was written before. Lines of another form count neither way.
///
/// Measured on the kept answers of one run of a 4B model and four of a larger one: the answers that came to their own end have
/// three such lines in a row at most, apart from three that were going round in circles too (38 to 75 lines), and ending those
/// loses nothing the gate would keep. In the 4B model's run all 16 answers that reached the limit are ended, less than half as much
/// is written and no relation is lost.
class RunawayWatch {
  static const most = 20;

  final _said = <String>{};
  String _read = '';
  int _stale = 0;

  /// The whole lines written until it ran away; null while it has not.
  String? answer;

  /// Takes the text so far, as a provider's `onPartial` gives it; true once the answer has run away.
  bool see(String partial) {
    if (answer != null) return true;
    // (another try of the same request starts from the beginning)
    if (!partial.startsWith(_read)) {
      _said.clear();
      _read = '';
      _stale = 0;
    }
    var at = _read.length;
    for (var end = partial.indexOf('\n', at); end >= 0; end = partial.indexOf('\n', at)) {
      final written = partial.substring(at, end);
      final line = parseConcepts(written);
      at = end + 1;
      final said = [
        for (final c in line.concepts) conceptNorm(c.name),
        for (final r in line.relations) '${conceptNorm(r.from)}\u0000${r.relation.name}\u0000${conceptNorm(r.to)}',
      ];
      // (a line of the form that gives nothing, as "A | a | related to | b | words", counts by its very words)
      if (said.isEmpty && '|'.allMatches(written).length < 3) continue;
      if (_said.add(said.isEmpty ? written.trim() : said.join('\u0001'))) {
        _stale = 0;
      } else if (++_stale >= most) {
        answer = partial.substring(0, at);
        return true;
      }
    }
    _read = partial.substring(0, at);
    return false;
  }
}

/// How many letters of a word may be wrong (misread handwriting) for it to count as the same. Not measured.
int _allowedErrors(int length) => length <= 3
    ? 0
    : length <= 6
        ? 1
        : 2;

bool _sameWord(String a, String b) {
  if (a == b) return true;
  final allowed = _allowedErrors(math.min(a.length, b.length));
  if (allowed == 0 || (a.length - b.length).abs() > allowed) return false;
  var row = List<int>.generate(b.length + 1, (j) => j);
  for (var i = 1; i <= a.length; i++) {
    final next = List<int>.filled(b.length + 1, i);
    var best = i;
    for (var j = 1; j <= b.length; j++) {
      next[j] = math.min(math.min(row[j] + 1, next[j - 1] + 1), row[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1));
      best = math.min(best, next[j]);
    }
    if (best > allowed) return false;
    row = next;
  }
  return row[b.length] <= allowed;
}

/// Finds whether words the model says it copied are really in a window, and on which page.
class QuoteFinder {
  final List<String> _words = [];
  final List<int?> _pages = [];

  QuoteFinder(List<ConceptPiece> pieces) {
    for (final p in pieces) {
      for (final w in conceptWords(p.text)) {
        _words.add(w);
        _pages.add(p.page);
      }
    }
  }

  /// The share of the words of a quote that must be found, in order and close together. A quote of three words or less must be there
  /// whole. Not measured.
  static const share = 0.75;

  /// The most words of a quote that are looked at.
  static const maxWords = 40;

  /// Null when [quote] is not in the window; otherwise the page of the place that matches it best (the first of equals).
  ({int? page})? find(String quote) {
    var q = conceptWords(quote);
    if (q.length > maxWords) q = q.sublist(0, maxWords);
    // (one short word is in any text: it shows nothing)
    if (q.isEmpty || (q.length == 1 && q.single.length < 4)) return null;
    final needed = q.length <= 3 ? q.length : (q.length * share).ceil();
    final hits = [for (final w in q) [for (final t in _words) _sameWord(w, t)]];
    final int reach = q.length + math.max<int>(2, q.length ~/ 3);

    // how many words of the quote stand, in order, between [start] and [end]
    int run(int start, int end) {
      final row = List<int>.filled(q.length + 1, 0);
      for (var t = start; t < end; t++) {
        var diagonal = 0;
        for (var i = 1; i <= q.length; i++) {
          final above = row[i];
          row[i] = hits[i - 1][t] ? diagonal + 1 : math.max(above, row[i - 1]);
          diagonal = above;
        }
      }
      return row[q.length];
    }

    var best = 0, at = -1;
    for (var start = 0; start < _words.length && best < q.length; start++) {
      if (!hits.any((h) => h[start])) continue;
      final found = run(start, math.min(_words.length, start + reach));
      if (found > best) {
        best = found;
        at = start;
      }
    }
    if (best < needed) return null;
    // (a stray "a" or "the" before the place, perhaps on the page before, must not give the page)
    final end = math.min(_words.length, at + reach);
    while (at + 1 < end && run(at + 1, end) == best) {
      at++;
    }
    return (page: _pages[at]);
  }
}

/// The most "related to" relations a concept is in, and the least a note may have of them.
const _relatedPerConcept = 3, _relatedPerNote = 3;

/// What of the answers of a note's windows is kept: a line counts only when its quote is in its window (whose place gives the page), and
/// a relation only between two concepts of this note - one that is missing is made (without a definition) when the quote names it.
///
/// Another name (`alsoCalled`) counts only when the quote itself says so (see [saidAsNames]); a relation whose quote does is one too.
/// What the quote itself speaks against is left out and told to [onDrop]: "unclear" when it gives one end as another name of
/// something it does not name, "negated" when it says that the one is not the other. A line that has "x such as a" the wrong way round
/// becomes "a is a x".
///
/// Further by the words: "a is a special case (kind, variant...) of b" makes any specific relation "is a"; what is given as an example
/// is never what the other is an example of; "is a" or "example of" a word like "concept" or a whole field is "unclear", as is a
/// function as an example. [onDrop] is also told "isA" for a change to "is a".
/// "Related to" is what a model writes for anything, so both names must stand in its quote, the two must have no other relation, and
/// there are only so many of them.
({List<ConceptMention> mentions, List<ConceptRelationRow> relations}) gateConcepts(String noteId, List<({List<ConceptPiece> pieces, ParsedConcepts answer})> windows, {void Function(String why)? onDrop}) {
  final finders = [for (final w in windows) QuoteFinder(w.pieces)];
  final mentions = <ConceptMention>[];
  final at = <String, int>{}; // norm and page -> the mention of it
  void keep(ConceptMention m) {
    final k = '${m.norm}\u0000${m.page}';
    final i = at[k];
    if (i == null) {
      at[k] = mentions.length;
      mentions.add(m);
    } else if (mentions[i].definition.isEmpty && m.definition.isNotEmpty) {
      mentions[i] = m;
    }
  }

  // abbreviation -> how the concept it stands for is written, for its plural ("BSTs" beside "Binary search tree (BST)")
  final shorts = <String, String>{};
  for (final w in windows) {
    for (final c in w.answer.concepts) {
      final short = splitAcronym(c.name).acronym;
      if (short != null) shorts[conceptNorm(short)] = c.name;
    }
  }
  // (then what the text calls it, and only then the abbreviation listed by itself)
  for (final w in windows) {
    for (final r in w.answer.relations) {
      if (r.relation != ConceptRelation.alsoCalled || isAcronym(r.from) == isAcronym(r.to) || !saidAsNames(r.from, r.to, r.quote)) continue;
      final (short, long) = isAcronym(r.from) ? (r.from, r.to) : (r.to, r.from);
      shorts.putIfAbsent(conceptNorm(short), () => long);
    }
  }
  for (final w in windows) {
    for (final c in w.answer.concepts) {
      if (isAcronym(c.name)) shorts.putIfAbsent(conceptNorm(c.name), () => c.name);
    }
  }
  String whole(String name) {
    final one = name.trim();
    if (one.length < 3 || !one.endsWith('s')) return name;
    final short = one.substring(0, one.length - 1);
    return isAcronym(short) ? shorts[conceptNorm(short)] ?? name : name;
  }

  for (var w = 0; w < windows.length; w++) {
    for (final c in windows[w].answer.concepts) {
      final found = finders[w].find(c.quote);
      if (found != null) keep(ConceptMention(noteId: noteId, page: found.page, name: whole(c.name), kind: c.kind, definition: c.definition, quote: c.quote));
    }
  }

  // every name the concepts of this note go by -> how it is written
  final names = <String, String>{};
  void know(ConceptMention m) {
    names.putIfAbsent(m.norm, () => m.name);
    final short = m.acronym;
    if (short != null) names.putIfAbsent(conceptNorm(short), () => m.name);
  }

  mentions.forEach(know);

  String? resolve(String end) {
    final norm = conceptNorm(splitAcronym(whole(end)).base);
    final direct = names[norm];
    if (direct != null) return direct;
    for (final e in names.entries) {
      if (sameForm(norm, e.key)) return e.value;
    }
    return null;
  }

  final relations = <ConceptRelationRow>[];
  final seen = <String>{};
  for (var w = 0; w < windows.length; w++) {
    for (final r in windows[w].answer.relations) {
      final found = finders[w].find(r.quote);
      if (found == null) continue;
      var kind = r.relation;
      var (f, t) = (r.from, r.to);
      if (isNotation(f) || isNotation(t)) continue;
      var from = resolve(f), to = resolve(t);
      if (kind != ConceptRelation.alsoCalled && oneWordTwice(f, t)) continue;
      // ("data structures such as heaps": the heap is one of them, not their piece or their tool, and they are not one of the heap)
      if (kind != ConceptRelation.alsoCalled && kind != ConceptRelation.contrastsWith) {
        if (saidSuchAs(f, t, r.quote)) {
          if (kind == ConceptRelation.partOf || kind == ConceptRelation.usedFor || kind == ConceptRelation.exampleOf) kind = ConceptRelation.isA;
        } else if (saidSuchAs(t, f, r.quote)) {
          kind = ConceptRelation.isA;
          (f, t, from, to) = (t, f, to, from);
        }
      }
      // ("a greedy algorithm is a special case of ...": whatever was written, it is a kind of it)
      if (_isSpecific(kind) && kind != ConceptRelation.contrastsWith) {
        final made = kind == ConceptRelation.exampleOf ? kind : ConceptRelation.isA;
        var turn = false;
        if (saidKindOf(f, t, r.quote, alone: !_quoted(f, from, r.quote)) || (turn = saidKindOf(t, f, r.quote))) {
          if (made != kind) onDrop?.call('isA');
          kind = made;
          if (turn) (f, t, from, to) = (t, f, to, from);
        }
      }
      if (kind == ConceptRelation.exampleOf && (isFunction(f) || isFunction(t))) {
        onDrop?.call('unclear');
        continue;
      }
      // ("... a symbolic label, for example": what is given as the example is not what the other is one of)
      if (kind == ConceptRelation.exampleOf) {
        final example = listedAsExample(t, f, r.quote);
        if (example.first) {
          onDrop?.call('isA');
          kind = ConceptRelation.isA;
          (f, t, from, to) = (t, f, to, from);
        } else if (example.listed) {
          onDrop?.call('unclear');
          continue;
        }
      }
      if (kind == ConceptRelation.alsoCalled) {
        if (!saidAsNames(f, t, r.quote)) continue;
      } else if (saidAsNames(f, t, r.quote, relation: true, anyKind: kind != ConceptRelation.isA)) {
        kind = ConceptRelation.alsoCalled;
      } else if ((!_quoted(f, from, r.quote) && namedAsOther(t, r.quote)) || (!_quoted(t, to, r.quote) && namedAsOther(f, r.quote))) {
        onDrop?.call('unclear');
        continue;
      } else if (kind != ConceptRelation.contrastsWith && saidNotToBe(f, t, r.quote)) {
        onDrop?.call('negated');
        continue;
      }
      if (kind == ConceptRelation.relatedTo && !(_quoted(f, from, r.quote) && _quoted(t, to, r.quote))) continue;
      if ((kind == ConceptRelation.isA || kind == ConceptRelation.exampleOf) && isEmptyName(t)) {
        onDrop?.call('unclear');
        continue;
      }
      bool named(String end) => namedInQuote(end, r.quote) && (finders[w].find(end) != null || conceptNorm(end).length < 4);
      if ((from == null && !named(f)) || (to == null && !named(t))) continue;
      final a = from ?? whole(f), b = to ?? whole(t);
      if (sameForm(conceptNorm(splitAcronym(a).base), conceptNorm(splitAcronym(b).base))) continue;
      for (final missing in [if (from == null) whole(f), if (to == null) whole(t)]) {
        final m = ConceptMention(noteId: noteId, page: found.page, name: missing, quote: r.quote);
        keep(m);
        know(m);
      }
      // (two names of one thing are the same said either way round)
      final ends = [conceptNorm(a), conceptNorm(b)];
      if (kind == ConceptRelation.alsoCalled) ends.sort();
      if (!seen.add('${ends[0]}\u0000${kind.name}\u0000${ends[1]}')) continue;
      relations.add(ConceptRelationRow(noteId: noteId, page: found.page, from: a, kind: kind, to: b, quote: r.quote));
    }
  }
  return (mentions: mentions, relations: _fewRelated(relations));
}

/// Whether [quote] holds the name of an end, as written by the model or as the concept goes.
bool _quoted(String written, String? resolved, String quote) => namedInQuote(written, quote) || (resolved != null && namedInQuote(resolved, quote));

(String, String) _pair(ConceptRelationRow r) {
  final a = conceptNorm(splitAcronym(r.from).base), b = conceptNorm(splitAcronym(r.to).base);
  return a.compareTo(b) <= 0 ? (a, b) : (b, a);
}

bool _isSpecific(ConceptRelation kind) => kind != ConceptRelation.relatedTo && kind != ConceptRelation.alsoCalled;

/// [relations] without the "related to" ones of pairs that have another relation, and with no more of them than a note and a concept
/// may have, the first written first.
List<ConceptRelationRow> _fewRelated(List<ConceptRelationRow> relations) {
  final specific = [for (final r in relations) if (_isSpecific(r.kind)) r];
  final taken = {for (final r in specific) _pair(r)};
  final most = math.max(_relatedPerNote, specific.length);
  final of = <String, int>{};
  var count = 0;
  final out = <ConceptRelationRow>[];
  for (final r in relations) {
    if (r.kind == ConceptRelation.relatedTo) {
      final (a, b) = _pair(r);
      if (count >= most || (of[a] ?? 0) >= _relatedPerConcept || (of[b] ?? 0) >= _relatedPerConcept || !taken.add((a, b))) continue;
      of[a] = (of[a] ?? 0) + 1;
      of[b] = (of[b] ?? 0) + 1;
      count++;
    }
    out.add(r);
  }
  return out;
}

/// What the model chooses for a relation it is asked to look at again: the statement as it was read, the same the other way round, that
/// the one is a kind of the other, or none of these (two names of one thing is that too: only the words make another name).
enum ConceptVerdict { same, turned, kind, none }

/// Whether a relation is looked at again: the ones that claim something in one direction.
bool isChecked(ConceptRelation kind) => _isSpecific(kind) && kind != ConceptRelation.contrastsWith;

const _asSentence = {
  ConceptRelation.isA: 'is a',
  ConceptRelation.partOf: 'is part of',
  ConceptRelation.requires: 'requires',
  ConceptRelation.causes: 'causes',
  ConceptRelation.usedFor: 'is used for',
  ConceptRelation.exampleOf: 'is an example of',
};

/// How many relations one request looks at, where the note has windows enough for that. Measured: 10 are judged better than 30.
const conceptChecksPerRequest = 10;

/// [relations] (those to check) in the requests that look at them: at most as many as the note has windows.
List<List<ConceptRelationRow>> conceptCheckBatches(List<ConceptRelationRow> relations, int windows) {
  if (relations.isEmpty) return const [];
  final size = math.max(conceptChecksPerRequest, (relations.length / math.max(1, windows)).ceil());
  return [for (var at = 0; at < relations.length; at += size) relations.sublist(at, math.min(relations.length, at + size))];
}

/// The statements [r] is chosen from, the one that was read always first (a model leans to the first).
List<({String words, ConceptVerdict verdict})> _choices(ConceptRelationRow r) => [
      (words: '${r.from} ${_asSentence[r.kind]} ${r.to}', verdict: ConceptVerdict.same),
      (words: '${r.to} ${_asSentence[r.kind]} ${r.from}', verdict: ConceptVerdict.turned),
      if (r.kind == ConceptRelation.partOf) (words: '${r.from} is a kind of ${r.to}', verdict: ConceptVerdict.kind),
      if (r.kind == ConceptRelation.isA || r.kind == ConceptRelation.exampleOf) (words: '${r.from} and ${r.to} are two names of the same thing', verdict: ConceptVerdict.none),
      (words: 'none of these', verdict: ConceptVerdict.none),
    ];

const _letters = 'ABCD';

AiPrompt conceptCheckPrompt(List<ConceptRelationRow> relations) => AiTask.conceptCheck.template.fill(
    {'relations': [for (final (i, r) in relations.indexed) '${i + 1}. Words: "${r.quote.replaceAll(RegExp(r'\s+'), ' ')}"\n${[for (final (k, c) in _choices(r).indexed) '${_letters[k]}. ${c.words}'].join('\n')}'].join('\n\n')},
    format: AiTexts.conceptCheckFormat.fill(), exact: true, noThinking: true);

final _verdictLine = RegExp(r'^\W*(\d+)\s*[|.:)\-–]\s*\W*([A-Da-d])\b');

/// The `number | letter` lines of [text] about [relations]: place -> what was chosen (the first line of a number counts; a letter that
/// was not offered is no answer).
Map<int, ConceptVerdict> parseConceptChecks(String text, List<ConceptRelationRow> relations) {
  final out = <int, ConceptVerdict>{};
  for (final raw in text.split('\n')) {
    final m = _verdictLine.firstMatch(raw.replaceAll('**', '').trim());
    if (m == null) continue;
    final i = (int.tryParse(m[1]!) ?? 0) - 1;
    if (i < 0 || i >= relations.length) continue;
    final choices = _choices(relations[i]), letter = _letters.indexOf(m[2]!.toUpperCase());
    if (letter < choices.length) out.putIfAbsent(i, () => choices[letter].verdict);
  }
  return out;
}

/// [relations] after the check: [verdicts] by the relations that were looked at. What was read stays; one chosen the other way round is
/// turned, and one that is a kind becomes "is a" (either goes when that is there already); "none of these" goes; one with no answer
/// says only that the two are connected ("related to"), unless the pair has something else.
({List<ConceptRelationRow> relations, int turned, int madeIsA, int dropped, int unanswered}) applyConceptChecks(List<ConceptRelationRow> relations, Map<ConceptRelationRow, ConceptVerdict> verdicts) {
  String said(String from, ConceptRelation kind, String to) => '${conceptNorm(from)}\u0000${kind.name}\u0000${conceptNorm(to)}';
  final there = {for (final r in relations) if (!isChecked(r.kind) || verdicts[r] == ConceptVerdict.same) said(r.from, r.kind, r.to)};
  // the pairs that keep a relation of their own, or are "related to" already
  final taken = {for (final r in relations) if (r.kind == ConceptRelation.relatedTo || (_isSpecific(r.kind) && (!isChecked(r.kind) || (verdicts[r] != null && verdicts[r] != ConceptVerdict.none)))) _pair(r)};
  var turned = 0, madeIsA = 0, dropped = 0, unanswered = 0;
  final out = <ConceptRelationRow>[];
  for (final r in relations) {
    if (!isChecked(r.kind)) {
      out.add(r);
      continue;
    }
    switch (verdicts[r]) {
      case ConceptVerdict.same:
        out.add(r);
      case ConceptVerdict.turned:
        if (there.add(said(r.to, r.kind, r.from))) {
          turned++;
          out.add(ConceptRelationRow(noteId: r.noteId, page: r.page, from: r.to, kind: r.kind, to: r.from, quote: r.quote));
        } else {
          dropped++;
        }
      case ConceptVerdict.kind:
        if (there.add(said(r.from, ConceptRelation.isA, r.to))) {
          madeIsA++;
          out.add(ConceptRelationRow(noteId: r.noteId, page: r.page, from: r.from, kind: ConceptRelation.isA, to: r.to, quote: r.quote));
        } else {
          dropped++;
        }
      case ConceptVerdict.none:
        dropped++;
      case null:
        unanswered++;
        if (taken.add(_pair(r))) out.add(ConceptRelationRow(noteId: r.noteId, page: r.page, from: r.from, kind: ConceptRelation.relatedTo, to: r.to, quote: r.quote));
    }
  }
  // (one says the other: "push is used for the stack" and "push requires the stack")
  final used = {for (final r in out) if (r.kind == ConceptRelation.usedFor) said(r.from, r.kind, r.to)};
  out.removeWhere((r) => r.kind == ConceptRelation.requires && used.contains(said(r.from, ConceptRelation.usedFor, r.to)));
  return (relations: out, turned: turned, madeIsA: madeIsA, dropped: dropped, unanswered: unanswered);
}

/// [relations] after the second look, with "part of" and "example of" whose quote has no word that says so (see [saidPartOf]) made
/// "related to": the look was asked which way round such a statement goes, and takes one of them more often than the words allow. It
/// runs after the look, which turns many of them into a right "is a". The two need not both be in the quote, as the look found them
/// connected, but the limits of "related to" hold, and where one bites these go before the others. [made] counts them all.
({List<ConceptRelationRow> relations, int made}) demoteUnsaid(List<ConceptRelationRow> relations) {
  bool unsaid(ConceptRelationRow r) =>
      (r.kind == ConceptRelation.partOf && !saidPartOf(r.from, r.to, r.quote)) || (r.kind == ConceptRelation.exampleOf && !saidExampleOf(r.from, r.to, r.quote));
  final all = [for (final r in relations) unsaid(r) ? ConceptRelationRow(noteId: r.noteId, page: r.page, from: r.from, kind: ConceptRelation.relatedTo, to: r.to, quote: r.quote) : r];
  final demoted = [for (var i = 0; i < all.length; i++) if (!identical(all[i], relations[i])) all[i]];
  if (demoted.isEmpty) return (relations: relations, made: 0);
  final kept = Set<ConceptRelationRow>.identity()..addAll(_fewRelated([...demoted, for (var i = 0; i < all.length; i++) if (identical(all[i], relations[i])) all[i]]));
  return (relations: [for (final r in all) if (kept.contains(r)) r], made: demoted.length);
}

/// What the person is told when there is no model to find the concepts.
String get noConceptWriterMessage => tr('Finding the concepts needs an AI model: set one up in the Settings (on this device, or a service).');

/// Takes the concepts and their relations out of the notes and keeps them, a note at a time and only when its text changed, as
/// `FactExtractor` does with facts.
class ConceptExtractor {
  final NoteRepository _notes;
  final ConceptRepository concepts;
  final AiService? ai;
  final TextEmbedder embedder;

  /// Who is asked instead of the provider of [ai] (the background reading counts its requests, see `GraphReading`).
  final TextModelProvider? asked;

  ConceptExtractor(this._notes, this.embedder, {this.ai, this.asked}) : concepts = ConceptRepository(_notes.database);

  TextModelProvider? get _provider => asked ?? ai?.provider;

  /// The notes this extractor found read as they are, or read: note -> the hash of the text.
  final readHashes = <String, int>{};

  /// The most requests reading note [id] would take, those that check the relations included (0: something to write down without
  /// asking); null: it is read as it is.
  Future<int?> pendingRequests(String id) async {
    final chunks = await chunksOfNote(_notes, id);
    final text = chunks.map((c) => c.text).join('\n');
    final state = await concepts.state(id);
    if (state != null && state.textHash == NoteSorter.hashOf(text) && state.extractor == version) return null;
    if (text.trim().length < NoteSorter.minText) return 0;
    final windows = _windows(chunks).where(_worth).length;
    return 2 * windows;
  }

  static bool _worth(List<ConceptPiece> window) => window.fold<int>(0, (n, p) => n + p.text.length) >= 40;

  /// What `concept_state.extractor` says of what was read with this prompt and this gate.
  static const version = 'c2';

  /// How many times a window the model gave nothing usable for is asked again.
  static const retries = 2;

  /// The most windows of one note that are read.
  static const maxWindows = 40;

  static AiPrompt promptFor(String text) => AiTask.conceptExtraction.template.fill({'text': text}, format: AiTexts.conceptsFormat.fill(), exact: true, noThinking: true);

  /// The length of a window of a note given to the model at once (characters), after what the provider can read.
  int get windowLength {
    final p = _provider;
    final context = p is ContextSized ? (p as ContextSized).contextChars : 3500;
    return (context ~/ 2).clamp(1600, 4800);
  }

  bool get canWrite => ai?.provider?.state == ProviderState.ready;

  /// How many windows the model gave nothing usable for in the runs of this extractor (after the retries).
  int unreadWindows = 0;

  /// What became of the relations that were looked at again, in the runs of this extractor.
  int checkedRelations = 0, turnedRelations = 0, madeIsARelations = 0, madeRelatedRelations = 0, droppedRelations = 0, unansweredRelations = 0;

  /// The lines the quote itself spoke against (see [gateConcepts]).
  int unclearRelations = 0, negatedRelations = 0;

  /// Reads note [id] unless that is up to date. Returns how many mentions are kept of it. Throws when there is no model or the model
  /// fails; what was kept stays then, as it does when the run is cancelled.
  Future<int> extract(String id, {AiCancel? cancel, AiPool? pool}) async {
    final chunks = await chunksOfNote(_notes, id);
    final text = chunks.map((c) => c.text).join('\n');
    final hash = NoteSorter.hashOf(text);
    final state = await concepts.state(id);
    if (state != null && state.textHash == hash && state.extractor == version) {
      if (state.model == embedder.modelId) {
        readHashes[id] = hash;
        return concepts.mentionCount(id);
      }
      // (another sentence model: the vectors are made again from what is kept, without asking the AI model)
      return _keep(id, hash, await concepts.mentionsOf(id), await concepts.relationsOf(id), cancel);
    }
    var found = (mentions: <ConceptMention>[], relations: <ConceptRelationRow>[]);
    if (text.trim().length >= NoteSorter.minText) {
      final provider = _provider;
      if (provider == null || provider.state != ProviderState.ready) throw StateError(noConceptWriterMessage);
      final big = provider is ContextSized && (provider as ContextSized).contextChars > 20000;

      /// Null: nothing usable came. An answer that runs away (see [RunawayWatch]) is ended and used as far as it got, and the window is
      /// not asked again for more room.
      Future<ParsedConcepts?> read(List<ConceptPiece> window) async {
        for (var attempt = 0; attempt <= retries; attempt++) {
          if (cancel?.cancelled ?? false) return null;
          try {
            Future<String> ask() async {
              // (a cancel of this request only: ending it must not end the run, which the person's [cancel] still does)
              final watch = RunawayWatch(), own = AiCancel(cancel);
              try {
                final written = await AiService.completeWhole(provider, promptFor(window.map((p) => p.text).join('\n')), maxTokens: big ? 2400 : 1200, cancel: own, onPartial: (partial) {
                  if (watch.see(partial)) own.cancel();
                });
                return watch.answer ?? written;
              } catch (_) {
                // (a connection that fails as it is closed)
                final kept = watch.answer;
                if (kept == null || (cancel?.cancelled ?? false)) rethrow;
                return kept;
              }
            }

            final answer = await (pool == null ? ask() : pool.run(ask));
            final parsed = parseConcepts(answer);
            // (an empty answer: the window has nothing to take out, which is not an error)
            if (answer.trim().isEmpty || parsed.concepts.isNotEmpty || parsed.relations.isNotEmpty) return parsed;
          } catch (_) {
            if (cancel?.cancelled ?? false) return null;
            if (attempt == retries) rethrow;
          }
        }
        unreadWindows++;
        return null;
      }

      final windows = _windows(chunks).where(_worth).toList();
      final width = pool?.width ?? (provider is ParallelRequests ? parallelOf(provider) : (big ? 3 : 1));
      final answers = await runParallel(windows, width, (w, _) => read(w), cancel: cancel);
      if (cancel?.cancelled ?? false) return 0;
      // (a model that could make nothing of any window has not read the note)
      if (windows.isNotEmpty && answers.every((a) => a == null)) return 0;
      found = gateConcepts(id, [
        for (var k = 0; k < windows.length; k++)
          if (answers[k] != null) (pieces: windows[k], answer: answers[k]!),
      ], onDrop: (why) {
        switch (why) {
          case 'negated':
            negatedRelations++;
          case 'isA':
            madeIsARelations++;
          default:
            unclearRelations++;
        }
      });

      // the relations that claim something are looked at again, with the same retries: a failure keeps nothing of the note
      Future<Map<int, ConceptVerdict>> check(List<ConceptRelationRow> batch) async {
        for (var attempt = 0; attempt <= retries; attempt++) {
          if (cancel?.cancelled ?? false) break;
          try {
            Future<String> ask() => AiService.completeWhole(provider, conceptCheckPrompt(batch), maxTokens: math.max(big ? 2400 : 1200, 16 * batch.length + 100), cancel: cancel);
            final verdicts = parseConceptChecks(await (pool == null ? ask() : pool.run(ask)), batch);
            if (verdicts.isNotEmpty) return verdicts;
          } catch (_) {
            if (cancel?.cancelled ?? false) break;
            if (attempt == retries) rethrow;
          }
        }
        return const {};
      }

      final batches = conceptCheckBatches([for (final r in found.relations) if (isChecked(r.kind)) r], windows.length);
      final checks = await runParallel(batches, width, (b, _) => check(b), cancel: cancel);
      if (cancel?.cancelled ?? false) return 0;
      final checked = applyConceptChecks(found.relations, {
        for (var k = 0; k < batches.length; k++)
          for (final e in (checks[k] ?? const <int, ConceptVerdict>{}).entries) batches[k][e.key]: e.value,
      });
      checkedRelations += batches.fold(0, (n, b) => n + b.length);
      turnedRelations += checked.turned;
      madeIsARelations += checked.madeIsA;
      droppedRelations += checked.dropped;
      unansweredRelations += checked.unanswered;
      final said = demoteUnsaid(checked.relations);
      madeRelatedRelations += said.made;
      found = (mentions: found.mentions, relations: said.relations);
    }
    return _keep(id, hash, found.mentions, found.relations, cancel);
  }

  Future<int> _keep(String id, int hash, List<ConceptMention> found, List<ConceptRelationRow> relations, AiCancel? cancel) async {
    final mentions = [
      for (final m in found) m.withVector(await embedder.embed(m.definition.isNotEmpty ? m.definition : '${m.name}. ${m.quote}')),
    ];
    if (cancel?.cancelled ?? false) return 0;
    await concepts.replaceNote(id, hash, embedder.modelId, version, mentions, relations);
    readHashes[id] = hash;
    return mentions.length;
  }

  /// The note in windows of about [windowLength] characters, each the pieces it is made of with their pages; a long passage is cut at
  /// its sentences. A very long note is read as an even spread of its windows.
  List<List<ConceptPiece>> _windows(List<DocChunk> chunks) {
    final max = windowLength;
    final windows = <List<ConceptPiece>>[];
    var window = <ConceptPiece>[];
    var length = 0;
    void add(String piece, int? page) {
      if (window.isNotEmpty && length + piece.length + 1 > max) {
        windows.add(window);
        window = [];
        length = 0;
      }
      window.add((text: piece, page: page));
      length += piece.length + 1;
    }

    for (final c in chunks) {
      if (c.text.length <= max) {
        add(c.text, c.page);
      } else {
        for (final sentence in c.text.split(RegExp(r'(?<=[.!?])\s+'))) {
          for (var i = 0; i < sentence.length; i += max) {
            add(sentence.substring(i, math.min(sentence.length, i + max)), c.page);
          }
        }
      }
    }
    if (window.isNotEmpty) windows.add(window);
    if (windows.length <= maxWindows) return windows;
    final step = windows.length / maxWindows;
    return [for (var i = 0; i < maxWindows; i++) windows[(i * step).floor()]];
  }
}
