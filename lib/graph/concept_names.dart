import 'concept_model.dart';

/// Whether the words of a quote name things, and whether they call two of them the same. Pure. A model says too easily that two names
/// standing side by side are one thing, or that "also called" means "is a": only what the words themselves say counts.

bool sameForm(String a, String b) => a == b || singularCandidates(a).contains(b) || singularCandidates(b).contains(a);

/// The words of [quote] as [conceptWords] has them, with "(" and ")" kept as words of their own.
List<String> _tokens(String quote) {
  final out = <String>[];
  var from = 0;
  for (final m in RegExp(r'[()\[\]（）]').allMatches(quote)) {
    out.addAll(conceptWords(quote.substring(from, m.start)));
    out.add('([（'.contains(m[0]!) ? '(' : ')');
    from = m.end;
  }
  return out..addAll(conceptWords(quote.substring(from)));
}

/// Where [name] (or the abbreviation written beside it) stands in [words], singular or plural.
List<({int start, int end})> _places(List<String> words, String name) {
  final split = splitAcronym(name);
  final forms = [conceptWords(split.base), if (split.acronym != null) conceptWords(split.acronym!)];
  final out = <({int start, int end})>[];
  for (final n in forms) {
    if (n.isEmpty) continue;
    for (var start = 0; start + n.length <= words.length; start++) {
      var all = true;
      for (var k = 0; all && k < n.length; k++) {
        // (and the plain English plural of a short word, which [singularCandidates] leaves alone: "arcs")
        all = sameForm(n[k], words[start + k]) || (n[k].length >= 3 && words[start + k] == '${n[k]}s');
      }
      if (all) out.add((start: start, end: start + n.length));
    }
  }
  return out;
}

/// Whether two names differ only by an ending of their last word ("Algorithmus", "Algorithmen"), with at least five letters of it in
/// common: one thing, whatever a model says of the two.
bool oneWordTwice(String a, String b) {
  final x = conceptWords(splitAcronym(a).base), y = conceptWords(splitAcronym(b).base);
  if (x.isEmpty || x.length != y.length) return false;
  for (var k = 0; k < x.length - 1; k++) {
    if (x[k] != y[k]) return false;
  }
  final p = x.last.length <= y.last.length ? x.last : y.last, q = identical(p, x.last) ? y.last : x.last;
  if (p.length >= 5 && q.startsWith(p) && const {'n', 'en', 'e', 's', 'es', 'er'}.contains(q.substring(p.length))) return true;
  bool ends(String one, String other) => one.length >= 7 && one.endsWith('us') && other == '${one.substring(0, one.length - 2)}en';
  return ends(p, q) || ends(q, p);
}

final _runningTime = RegExp(r'^\s*(?:[OoΘΩθω]|𝒪)\s*\(.*\)\s*$', unicode: true);
final _oneLetter = RegExp(r'^\s*\p{L}\s*$', unicode: true);

/// "Θ(|V|^2)", "log(n)", and what is left of one where the line was split at its "|" ("𝒪(").
final _bound = RegExp(r'^\s*(?:(?:[ΘΩθω]|𝒪)\s*\(|log\()', unicode: true);

/// "BF(t)", "f(n)": one or two letters with the bracket right after them. "pop()" is the name of an operation.
final _function = RegExp(r'^\s*\p{L}{1,2}\((?!\s*\))', unicode: true);

/// Whether a name is a function of something. It may well be related ("the balance condition requires BF(t)"), but is an example of
/// nothing.
bool isFunction(String name) => _function.hasMatch(name);

/// Whether a name is notation and no concept to relate: a single letter (but for the languages C and R) or a running time ("O(n log n)",
/// "Θ(n^2)").
bool isNotation(String name) => (_oneLetter.hasMatch(name) && !const {'C', 'R'}.contains(name.trim())) || _runningTime.hasMatch(name) || _bound.hasMatch(name);

/// Words that say nothing of what a thing is, and whole fields: "a heap is a concept" or "is a computer science" is no relation.
/// Kept short on purpose.
const _emptyNames = {
  'concept', 'concepts', 'term', 'terms', 'notion', 'konzept', 'begriff', 'concepto', 'termino', 'nocion', 'concetto', 'termine', 'nozione', //
  'computer science', 'informatik', 'informatique', 'informatica', 'mathematics', 'mathematik', 'mathematiques', 'matematicas', 'matematica',
};

/// Whether [name] is too empty or too wide to be what something "is".
bool isEmptyName(String name) => _emptyNames.contains(conceptNorm(name));

/// Words that say the one before them is a kind of the one after.
final _kindCues = _phrases([
  'special case of', 'particular kind of', 'particular kinds of', 'kind of', 'kinds of', 'type of', 'types of', 'variant of', 'variants of', 'form of', 'forms of', 'instance of', //
  for (final w in ['spezialfall', 'sonderfall', 'art', 'variante', 'varianten', 'form']) for (final of in ['von', 'der', 'des']) '$w $of', //
  'cas particulier de', 'type de', 'sorte de', 'variante de', 'forme de', //
  'caso especial de', 'caso particular de', 'tipo de', 'forma de', //
  'caso particolare di', 'tipo di', 'variante di', 'forma di',
]);

/// What may stand between such words and the name: "instance of the more general idea of best-first search".
const _beforeGeneral = {'a', 'an', 'the', 'more', 'general', 'generic', 'broader', 'basic', 'abstract', 'idea', 'concept', 'notion', 'of', 'einem', 'einer', 'eines', 'allgemeinen', 'allgemeineren', 'un', 'une', 'una', 'uno'};

/// Whether [quote] says that [a] is a kind of [b]: "a is a special case of b", with [b] right after the words. Where [quote] does not
/// name [a] at all, only when [alone] is set ("self-balancing variants of BSTs").
bool saidKindOf(String a, String b, String quote, {bool alone = false}) {
  final t = _tokens(quote);
  final of = _places(t, a), generals = _places(t, b);
  if (generals.isEmpty || (of.isEmpty && !alone)) return false;
  for (final cue in _kindCues) {
    for (var at = 0; at + cue.length <= t.length; at++) {
      // ("in the form of" says how, not what)
      if (!_standsAt(t, cue, at) || (cue.first.startsWith('form') && t.sublist(at < 2 ? 0 : at - 2, at).contains('in'))) continue;
      var next = at + cue.length;
      while (next < t.length && _beforeGeneral.contains(t[next]) && !generals.any((p) => p.start == next)) {
        next++;
      }
      if (!generals.any((p) => p.start == next)) continue;
      if (of.isEmpty || of.any((p) => p.end <= at && !t.sublist(p.end, at).any(_negations.contains))) return true;
    }
  }
  return false;
}

/// Words that give an example of what was said before them.
final _forExample = RegExp(r'(?<![\p{L}])(?:such as|for example|for instance|including|e\.\s?g\.|(?:wie )?z\.\s?B\.|wie etwa|wie beispielsweise|zum Beispiel|par exemple|por ejemplo|per esempio|ad esempio)', caseSensitive: false, unicode: true);

/// Whether [name] is among what [quote] gives as examples (named in the sentence after "such as", "for example" ...); [first] is then
/// whether [other] stands right before those words.
({bool listed, bool first}) listedAsExample(String name, String other, String quote) {
  var listed = false;
  for (final m in _forExample.allMatches(quote)) {
    var rest = quote.substring(m.end);
    final end = _listEnd.firstMatch(rest);
    if (end != null) rest = rest.substring(0, end.start);
    if (_places(_tokens(rest), name).isEmpty) continue;
    listed = true;
    final head = _tokens(quote.substring(0, m.start));
    if (_places(head, other).any((p) => p.end == head.length)) return (listed: true, first: true);
  }
  return (listed: listed, first: false);
}

/// "(englisch depth-first search, DFS)": the words before a bracket, the language that opens it and its entries.
final _translated = RegExp(r'[(\[]([^()\[\]]*)[)\]]');

/// Whether [a] and [b] are both names of one thing by a bracket that follows the one directly and begins with a language word: the
/// name before it and every entry of it.
bool _namedByBracket(String a, String b, String quote) {
  for (final m in _translated.allMatches(quote)) {
    final inside = m[1]!.split(RegExp(r'[,;]'));
    if (!_languages.contains(conceptWords(inside.first).firstOrNull)) continue;
    final before = _tokens(quote.substring(0, m.start));
    final entries = [for (final e in inside) conceptWords(e).skipWhile((w) => _languages.contains(w) || w == 'kurz').join(' ')];
    bool head(String name) => _places(before, name).any((p) => p.end == before.length);
    bool entry(String name) {
      final split = splitAcronym(name);
      return entries.any((e) => sameForm(e, conceptNorm(split.base)) || (split.acronym != null && e == conceptNorm(split.acronym!)));
    }

    if ((head(a) && entry(b)) || (head(b) && entry(a)) || (entry(a) && entry(b))) return true;
  }
  return false;
}

/// Words that say one thing is a piece of another, in the five languages of the app, as [conceptWords] has them.
final _partWords = RegExp(r'(?<!\S)(?:' //
    r'part|parts|contain\w*|consist\w*|compos\w*|compris\w*|includ\w*|component\w*|inside|within|made (?:up )?of|each(?: \S+){1,3} has|has (?:a|an|the)|have|phase\w*|step|steps|stage|stages|'
    r'teil\w*|bestandteil\w*|besteh\w*|enthalt\w*|umfass\w*|innerhalb|\w*gliedert|schritt\w*|hat|haben|gehor\w*|'
    r'partie|parties|comprend\w*|contien\w*|contenir|constitue\w*|etape|etapes|linterieur|'
    r'parte|partes|consta|constan|compuest\w*|compone\w*|contiene\w*|contener|incluy\w*|incluir|dentro|paso|pasos|etapa|etapas|fase|fases|tiene|tienen|'
    r'parti|contengono|allinterno|passo|passi|fasi|tappa|tappe|hanno|ha (?:un|una|uno|il|la)'
    r')(?!\S)');

/// Words that say one thing is an example of another.
final _exampleWords = RegExp(r'(?<!\S)(?:example\w*|instance\w*|such as|e g|including|beispiel\w*|z b|etwa|exemple\w*|telle?s? que|notamment|ejemplo\w*|tal(?:es)? como|esempio|esempi)(?!\S)');

/// The words of [quote] outside the names [a] and [b]: "mitotic phase" at an end says nothing of a phase.
String _outsideNames(String a, String b, String quote) {
  final t = _tokens(quote);
  for (final p in [..._places(t, a), ..._places(t, b)]) {
    t.fillRange(p.start, p.end, '_');
  }
  return t.join(' ');
}

/// Whether [quote] has a word that says [a] is part of [b] (or the other way round), beside their names.
bool saidPartOf(String a, String b, String quote) => _partWords.hasMatch(_outsideNames(a, b, quote));

/// Whether [quote] has a word that says [a] is an example of [b], beside their names, or says that it is a kind of it.
bool saidExampleOf(String a, String b, String quote) => _exampleWords.hasMatch(_outsideNames(a, b, quote)) || saidKindOf(a, b, quote);

/// Whether the words of [name] stand together in [quote].
bool namedInQuote(String name, String quote) => _places(_tokens(quote), name).isNotEmpty;

List<List<String>> _phrases(List<String> written) => [for (final w in written) w.split(' ')];

/// Words that call what follows by another name (as [conceptWords] has them), in the five languages of the app.
final _naming = _phrases([
  'also called', 'also known as', 'also referred to as', 'also termed', 'also named', 'aka', 'a k a', //
  'sometimes called', 'also sometimes', 'sometimes also', 'or sometimes', 'synonym', 'synonyms', 'synonymous', 'synonymously',
  'auch genannt', 'auch als', 'synonyme', 'synonymen', 'oder auch',
  'aussi appele', 'aussi appelee', 'egalement appele', 'egalement appelee', 'appele aussi', 'appelee aussi', 'aussi connu sous le nom', 'aussi connu comme', 'ou encore', 'synonyme de',
  'tambien llamado', 'tambien llamada', 'tambien conocido como', 'tambien conocida como', 'o tambien', 'sinonimo', 'sinonimos',
  'detto anche', 'detta anche', 'anche detto', 'anche detta', 'chiamato anche', 'chiamata anche', 'anche chiamato', 'anche chiamata', 'noto anche come', 'nota anche come', 'o anche', 'sinonimi',
]);

/// Words of naming that say less: "a X known as Y" says what Y is (an X), not that X has a second name. They never turn an "is a" into
/// another name, and do not count after "a X". With one of [_alsoWords] just before them they are as good as [_naming].
final _plainNaming = _phrases(['known as', 'referred to as', 'bekannt als', 'connu sous le nom', 'conocido como', 'conocida como', 'noto come', 'nota come']);
const _alsoWords = {'also', 'sometimes', 'auch', 'aussi', 'egalement', 'tambien', 'anche'};

/// Those of [_naming] that are as often a plain "or also", "also as" or "sometimes also": enough beside an "is a", not to make another
/// name of a relation that says something else.
const _loose = {'also sometimes', 'sometimes also', 'or sometimes', 'auch als', 'oder auch', 'ou encore', 'o tambien', 'o anche'};
final _surelyNaming = [for (final p in _naming) if (!_loose.contains(p.join(' '))) p];

/// Words that give the abbreviation, which follows at once ("abgekürzt durch" shortens something else).
final _abbreviating = _phrases([
  'abbreviated', 'abbreviated as', 'abbreviated to', 'abgekurzt', 'abgekurzt als', 'abrege', 'abrege en', 'abregee', 'abregee en', //
  'abreviado', 'abreviado como', 'abreviada', 'abreviada como', 'abbreviato', 'abbreviato in', 'abbreviata', 'abbreviata in',
]);

/// "(kurz BST)", ", kurz BST": elsewhere "kurz" is an everyday word.
final _kurz = RegExp(r'[(,]\s*kurz:?\s+', caseSensitive: false);

/// Words that may as well explain as name: enough for a line that says "other name", not to turn an "is a" into one.
final _explaining = _phrases(['i e', 'that is', 'd h', 'das heisst', 'cest a dire', 'es decir', 'cioe', 'ossia', 'ovvero']);

/// "English: ..." before a translation.
const _languages = {'english', 'englisch', 'engl', 'anglais', 'ingles', 'inglese', 'german', 'deutsch', 'allemand', 'aleman', 'tedesco', 'french', 'franzosisch', 'francais', 'latin', 'latein', 'lateinisch'};

const _synonymWords = {'synonym', 'synonyms', 'synonymous', 'synonymously', 'synonyme', 'synonymes', 'synonymen', 'sinonimo', 'sinonimos', 'sinonimi'};
const _negations = {'not', 'nicht', 'kein', 'keine', 'pas', 'non', 'no', 'never', 'nie'};
const _isVerbs = {'is', 'are', 'ist', 'sind', 'est', 'sont', 'es', 'son', 'e', 'sono'};
const _aOne = {'a', 'an', 'ein', 'eine', 'einen', 'einem', 'einer', 'eines', 'un', 'une', 'una', 'uno'};

/// Words after "is a" that still speak of names: "is a synonym for", "ist ein anderes Wort für".
const _aboutNames = {'another', 'anderes', 'anderer', 'andere', 'autre', 'otro', 'otra', 'altro', 'altra', 'name', 'word', 'wort', 'term', 'begriff', 'bezeichnung', 'nom', 'mot', 'nombre', 'nome'};

/// Whether "is a" stands before [at], with at most two words between: then what is there is said to be a kind of something, not a name.
bool _afterIsA(List<String> t, int at) {
  for (var j = at - 2; j >= 0 && j >= at - 4; j--) {
    if (_isVerbs.contains(t[j]) && _aOne.contains(t[j + 1])) {
      final between = t.sublist(j + 2, at);
      return !between.any((w) => _synonymWords.contains(w) || _aboutNames.contains(w));
    }
  }
  return false;
}

/// Whether "a" or "an" stands before [at], with at most two words between.
bool _afterAOne(List<String> t, int at) => t.sublist(at < 3 ? 0 : at - 3, at).any(_aOne.contains);

/// Whether [name] is what follows a "(kurz" or ", kurz" of [quote].
bool _afterKurz(String quote, String name) => _kurz.allMatches(quote).any((m) => _places(conceptWords(quote.substring(m.end)), name).any((p) => p.start == 0));

/// Where one of [_abbreviating] ends right before [at] (a bracket may stand between).
bool _abbreviatedBefore(List<String> t, int at) {
  final end = at > 0 && t[at - 1] == '(' ? at - 1 : at;
  return _abbreviating.any((p) => p.length <= end && _standsAt(t, p, end - p.length));
}

bool _standsAt(List<String> t, List<String> phrase, int start) {
  if (start < 0 || start + phrase.length > t.length) return false;
  for (var k = 0; k < phrase.length; k++) {
    if (t[start + k] != phrase[k]) return false;
  }
  return true;
}

/// What may stand between a name and the words that give it another one: "X is also called", "X, which is often called".
const _filler = {'is', 'are', 'was', 'which', 'also', 'often', 'sometimes', 'ist', 'sind', 'wird', 'werden', 'auch', 'oft', 'haufig', 'est', 'sont', 'aussi', 'es', 'son', 'tambien', 'e', 'sono', 'anche'};

/// Whether only [_filler], and at most two of it, stands from [from] to [to], a closed bracket ("(BST)") aside.
bool _onlyFiller(List<String> t, int from, int to) {
  var at = from;
  if (at < to && t[at] == '(') {
    final end = t.indexOf(')', at);
    // (a bracket right after the name may hold the cue itself: "Abstand (auch ...")
    at = end < 0 || end >= to ? at + 1 : end + 1;
  }
  return to - at <= 2 && t.sublist(at, to).every(_filler.contains);
}

/// Whether one of [phrases] stands between [from] and [to], ending at most 3 words before [to] and beginning at most 6 after [from].
/// With [alsoOnly], only where one of [_alsoWords] stands among the two words before it; with [close], only where nothing but
/// [_filler] stands after [from].
bool _cueBetween(List<String> t, int from, int to, List<List<String>> phrases, {bool alsoOnly = false, bool close = false}) {
  for (final p in phrases) {
    for (var start = from; start + p.length <= to && start - from <= 6; start++) {
      if (to - (start + p.length) > 3) continue;
      if (_standsAt(t, p, start) && (!close || _onlyFiller(t, from, start)) && (!alsoOnly || t.sublist(start - from < 2 ? from : start - 2, start).any(_alsoWords.contains))) return true;
    }
  }
  return false;
}

/// Whether [name] stands in [quote] right after words that give another name or an abbreviation, at most 3 words between, whatever it
/// is the other name of. "Also called an ordered or sorted binary tree" gives "Ordered binary tree" too.
bool namedAsOther(String name, String quote) {
  if (_afterKurz(quote, name)) return true;
  final t = _tokens(quote);
  final split = splitAcronym(name);
  const and = {'or', 'oder', 'ou', 'o', 'oppure', 'and', 'und', 'et', 'y', 'e'};
  bool startsAt(int at) {
    if (_places(t, name).any((p) => p.start == at)) return true;
    final n = conceptWords(split.base);
    return n.length > 1 && at + n.length + 2 <= t.length && sameForm(n.first, t[at]) && and.contains(t[at + 1]) && [for (var k = 1; k < n.length; k++) sameForm(n[k], t[at + 2 + k])].every((same) => same);
  }

  for (var at = 0; at < t.length; at++) {
    if (!startsAt(at)) continue;
    if (_abbreviatedBefore(t, at)) return true;
    for (var end = at; end >= 0 && end >= at - 3; end--) {
      if (_surelyNaming.any((p) => _standsAt(t, p, end - p.length))) return true;
      if (_plainNaming.any((p) => _standsAt(t, p, end - p.length) && t.sublist(end - p.length < 2 ? 0 : end - p.length - 2, end - p.length).any(_alsoWords.contains))) return true;
    }
  }
  return false;
}

/// "is not", with the words that may stand before it ("n'est pas").
final _isNot = _phrases(['is not', 'are not', 'isn t', 'aren t', 'ist kein', 'ist keine', 'ist keinen', 'ist nicht', 'sind kein', 'sind keine', 'sind nicht', 'n est pas', 'est pas', 'ne sont pas', 'sont pas', 'no es', 'no son', 'non e', 'non sono']);
const _articles = {'a', 'an', 'the', 'ein', 'eine', 'einen', 'einem', 'einer', 'der', 'die', 'das', 'un', 'une', 'le', 'la', 'les', 'el', 'los', 'las', 'una', 'uno', 'il', 'lo', 'gli', 'i'};

/// "not only", "nicht nur": no negation.
const _only = {'only', 'just', 'merely', 'unlike', 'nur', 'bloss', 'lediglich', 'seulement', 'solo', 'solamente', 'soltanto'};

/// Whether [quote] says of [a] that it is not [b], or the other way round: "is not" right between the two, with nothing but articles
/// and at most one adverb.
bool saidNotToBe(String a, String b, String quote) {
  final t = _tokens(quote);
  final of = [_places(t, a), _places(t, b)];
  for (var i = 0; i < 2; i++) {
    for (final x in of[i]) {
      for (final y in of[1 - i]) {
        if (y.start < x.end) continue;
        final between = t.sublist(x.end, y.start);
        for (final p in _isNot) {
          for (var at = 0; at + p.length <= between.length; at++) {
            if (!_standsAt(between, p, at)) continue;
            final rest = [...between.sublist(0, at), ...between.sublist(at + p.length)];
            if (rest.any(_only.contains)) continue;
            if (rest.where((w) => !_articles.contains(w) && w != 'n' && w != 'ne').length <= 1) return true;
          }
        }
      }
    }
  }
  return false;
}

/// Words that give examples of what stands right before them. "como" and "come" are left out: they mean "as" as often.
final _suchAs = RegExp(r'[,(]?\s*(?<![\p{L}])(?:such as|wie (?:etwa |beispielsweise |z\.\s?B\. )?|tel(?:le)?s? que)(?![\p{L}])|[,(]\s*z\.\s?B\.', caseSensitive: false, unicode: true);
final _listEnd = RegExp(r'[.;:!?](?:\s|$)|…');
final _listBreak = RegExp(r',|(?<![\p{L}])(?:and|or|und|oder|sowie|et|ou)(?![\p{L}])', unicode: true);
final _variants = _phrases(['variants of', 'variant of', 'varianten von', 'varianten der', 'varianten des', 'variantes de']);

/// Whether [quote] gives [a] as one of the examples of [x]: "x such as ..., a, ...", with [x] right before the words and in the plural
/// ("the tree height, such as" says nothing of a tree), or after "variants of".
bool saidSuchAs(String a, String x, String quote) {
  final split = splitAcronym(a);
  for (final m in _suchAs.allMatches(quote)) {
    final head = _tokens(quote.substring(0, m.start));
    final named = _places(head, x).any((p) {
      if (p.end == head.length && RegExp(r'(s|en)$').hasMatch(head[p.end - 1])) return true;
      // ("variants of the basic heap data structure such as")
      return head.length - p.end <= 2 && _variants.any((v) => [for (var at = p.start - v.length; at >= 0 && at >= p.start - v.length - 3; at--) at].any((at) => _standsAt(head, v, at)));
    });
    if (!named) continue;
    var list = quote.substring(m.end).replaceAll(RegExp(r'\([^()]*\)'), ' ');
    final end = _listEnd.firstMatch(list);
    if (end != null) list = list.substring(0, end.start);
    for (final entry in list.split(_listBreak)) {
      final words = conceptWords(entry).skipWhile(_articles.contains).toList();
      if (words.isEmpty) continue;
      if (_places(words, split.base).any((p) => p.start == 0 && p.end == words.length) || (split.acronym != null && _places(words, split.acronym!).any((p) => p.start == 0 && p.end == words.length))) return true;
      // (an entry this long is the sentence going on)
      if (words.length > 5) break;
    }
  }
  return false;
}

/// The start of a relative clause: after a comma, or "which" and "that" without one ("that is," explains and is none).
final _relative = RegExp(r'(?:,\s*(?:das|der|die|den|dem|qui|que)|,?\s+(?:which|that(?!\s+is\s*,)))(?=\s)', caseSensitive: false);

/// What may stand between the pronoun of a relative clause and its "also": "which is also called", "qui est aussi appelé".
const _be = {'is', 'are', 'was', 'ist', 'sind', 'wird', 'werden', 'est', 'sont', 'es', 'son', 'e', 'sono'};

/// "ein Verfahren verwendet, das als Partitionieren bezeichnet wird": the clause says what this [a] is called, not that [a] has a second
/// name [b]. It does where "also" follows the pronoun at once: "eine Kante, die auch Bogen genannt wird".
bool _calledInClause(String a, String b, String quote) {
  for (final m in _relative.allMatches(quote)) {
    final head = _tokens(quote.substring(0, m.start));
    if (!_places(head, a).any((p) => head.length - p.end <= 1 && _afterAOne(head, p.start))) continue;
    final tail = _tokens(quote.substring(m.end));
    final also = tail.skip(tail.isNotEmpty && _be.contains(tail.first) ? 1 : 0).firstOrNull;
    if (!_alsoWords.contains(also) && _places(tail, b).isNotEmpty) return true;
  }
  return false;
}

/// Whether the words of [quote] call [a] and [b] two names of one thing: both stand in it, with words that say so between or beside
/// them, or one in brackets right after the other. With [relation], only what turns an "is a" into another name: words of naming
/// before the second of the two. With [anyKind] (a relation other than "is a"), only words that surely name, close after the first.
bool saidAsNames(String a, String b, String quote, {bool relation = false, bool anyKind = false}) {
  if (_namedByBracket(a, b, quote)) return true;
  if (_calledInClause(a, b, quote) || _calledInClause(b, a, quote)) return false;
  final t = _tokens(quote);
  final of = [_places(t, a), _places(t, b)];
  for (var i = 0; i < 2; i++) {
    for (final x in of[i]) {
      for (final y in of[1 - i]) {
        if (y.start < x.end) continue;
        // ("... is a sorted binary tree": the second name is said to be what the first is, wherever else it stands)
        if (of[1 - i].any((p) => p.start >= x.end && _afterIsA(t, p.start))) continue;
        final between = t.sublist(x.end, y.start);
        if (between.any(_negations.contains)) continue;
        if (between.length <= 6 && (_abbreviatedBefore(t, y.start) || _afterKurz(quote, i == 0 ? b : a))) return true;
        if (anyKind) {
          if (_cueBetween(t, x.end, y.start, _surelyNaming, close: true) || _cueBetween(t, x.end, y.start, _plainNaming, alsoOnly: true, close: true)) return true;
          // ("Warteschlange (englisch queue)", "wird auch Entfernung genannt")
          if (y.start > x.end && _languages.contains(t[y.start - 1]) && (between.length == 1 || (y.start >= 2 && t[y.start - 2] == '('))) return true;
          if (between.length <= 4 && between.contains('auch') && (t[y.start - 1] == 'auch' || t[y.start - 1] == 'als') && y.end < t.length && (t[y.end].startsWith('genannt') || t[y.end].startsWith('bezeichnet'))) return true;
          continue;
        }
        if (_cueBetween(t, x.end, y.start, _naming) || _cueBetween(t, x.end, y.start, _plainNaming, alsoOnly: true)) return true;
        // (any place of the first name: in "a X (XY) known as Y" the article stands before X, not before XY)
        if (!relation && _cueBetween(t, x.end, y.start, _plainNaming) && !of[i].any((p) => p.end <= y.start && _afterAOne(t, p.start))) return true;
        if (y.start > x.end && y.start - x.end <= 6 && _languages.contains(t[y.start - 1])) return true;
        // (German puts the verb last: "wird auch Entfernung genannt")
        if (between.length <= 6 && between.contains('auch') && t.sublist(y.end, y.end + 3 > t.length ? t.length : y.end + 3).any((w) => w.startsWith('genannt') || w.startsWith('bezeichnet'))) return true;
        if (relation) continue;
        if (_cueBetween(t, x.end, y.start, _explaining)) return true;
        if (between.length == 1 && between.first == '(' && y.end < t.length && t[y.end] == ')') return true;
        if (between.length > 6) continue;
        // ("Synonyms: a, b" and "a, b (synonyms)")
        if (between.length <= 3 && (t.sublist(x.start < 2 ? 0 : x.start - 2, x.start).any(_synonymWords.contains) || t.sublist(y.end, y.end + 2 > t.length ? t.length : y.end + 2).any(_synonymWords.contains))) return true;
      }
    }
  }
  return false;
}
