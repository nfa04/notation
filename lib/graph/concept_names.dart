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

/// Whether one of [phrases] stands between [from] and [to], ending at most 3 words before [to] and beginning at most 6 after [from].
/// With [alsoOnly], only where one of [_alsoWords] stands among the two words before it.
bool _cueBetween(List<String> t, int from, int to, List<List<String>> phrases, {bool alsoOnly = false}) {
  for (final p in phrases) {
    for (var start = from; start + p.length <= to && start - from <= 6; start++) {
      if (to - (start + p.length) > 3) continue;
      var all = true;
      for (var k = 0; all && k < p.length; k++) {
        all = t[start + k] == p[k];
      }
      if (all && (!alsoOnly || t.sublist(start - from < 2 ? from : start - 2, start).any(_alsoWords.contains))) return true;
    }
  }
  return false;
}

/// Whether the words of [quote] call [a] and [b] two names of one thing: both stand in it, with words that say so between or beside
/// them, or one in brackets right after the other. With [relation], only what turns an "is a" into another name: words of naming
/// before the second of the two.
bool saidAsNames(String a, String b, String quote, {bool relation = false}) {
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
