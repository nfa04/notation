import 'dart:typed_data';

/// The knowledge graph below the drawing of it: what is mentioned in the notes (`ConceptExtractor`), the concepts those mentions are
/// (`mergeConcepts`) and the names they are compared by.

/// What sort of thing a concept is. A word the model writes that is none of these is a [concept].
enum ConceptKind {
  concept,
  method,
  theorem,
  person,
  event,
  term;

  static ConceptKind of(String word) {
    final w = word.trim().toLowerCase();
    return values.where((k) => k.name == w).firstOrNull ?? concept;
  }
}

/// How one concept stands to another, read as "from [relation] to": a fixed list, so that the graph can tell them apart.
enum ConceptRelation {
  isA,
  partOf,
  requires,
  causes,
  usedFor,
  contrastsWith,
  exampleOf,
  relatedTo,

  /// The text itself calls the two the same thing. Not a relation of the graph: it only joins them into one concept (`mergeConcepts`)
  /// and is left out wherever relations are shown or counted. Last, so that the others keep their order.
  alsoCalled;

  static ConceptRelation of(String name) => values.where((r) => r.name == name).firstOrNull ?? relatedTo;
}

/// One place where a note speaks of a concept: the name as it was written there, what the note says it is, and the words of the note
/// that show it.
class ConceptMention {
  final String noteId;

  /// Zero-based; null when it is on no page.
  final int? page;
  final String name;
  final ConceptKind kind;

  /// One sentence; empty for a concept that was only named by a relation.
  final String definition;
  final String quote;

  /// The vector of the definition (of the name and quote without one).
  final Float32List? vector;

  const ConceptMention({required this.noteId, this.page, required this.name, this.kind = ConceptKind.concept, this.definition = '', this.quote = '', this.vector});

  /// The name without an abbreviation written beside it.
  String get base => splitAcronym(name).base;

  /// The abbreviation written beside the name, as in "Binary search tree (BST)".
  String? get acronym => splitAcronym(name).acronym;

  /// What the name is compared by (see [conceptNorm]); also what is stored beside it.
  String get norm => conceptNorm(base);

  ConceptMention withVector(Float32List v) => ConceptMention(noteId: noteId, page: page, name: name, kind: kind, definition: definition, quote: quote, vector: v);
}

/// A relation a note states, between two concepts it mentions.
class ConceptRelationRow {
  final String noteId;
  final int? page;
  final String from;
  final ConceptRelation kind;
  final String to;
  final String quote;

  const ConceptRelationRow({required this.noteId, this.page, required this.from, required this.kind, required this.to, this.quote = ''});
}

/// The relations that say the same read either way round.
const symmetricRelations = {ConceptRelation.contrastsWith, ConceptRelation.relatedTo};

/// A relation the person took out: "from [kind] to", by names and scopes as a [ConceptAnswer] has them, so that it stays out of
/// whatever is made of the notes later.
typedef ConceptWrong = ({String from, String fromScope, ConceptRelation kind, String to, String toScope});

/// A kept yes or no to "are these two the same concept?". A name is a [conceptNorm] name; the scope tells apart concepts that share
/// one (a kernel of an operating system and one of linear algebra) and is empty when the name means one thing only.
class ConceptAnswer {
  final String nameA, scopeA, nameB, scopeB;
  final bool same;

  const ConceptAnswer._(this.nameA, this.scopeA, this.nameB, this.scopeB, this.same);

  /// The two sides are put in one order, so that a question asked the other way round finds the same answer.
  factory ConceptAnswer(String nameA, String scopeA, String nameB, String scopeB, bool same) {
    final order = nameA.compareTo(nameB);
    return order < 0 || (order == 0 && scopeA.compareTo(scopeB) <= 0) ? ConceptAnswer._(nameA, scopeA, nameB, scopeB, same) : ConceptAnswer._(nameB, scopeB, nameA, scopeA, same);
  }
}

/// A concept of the notes: all the mentions that are one thing.
class Concept {
  /// Made from the main name, the same however the mentions are ordered.
  final String key;
  final String name;

  /// The [conceptNorm] of [name], and what tells it apart from another concept of that name (see [ConceptAnswer]).
  final String norm, scope;

  /// The norms of all the names it goes by.
  final Set<String> norms;

  /// The other ways it is written, abbreviations included.
  final List<String> aliases;
  final ConceptKind kind;

  /// The definition of the main mention; empty when no note defines it.
  final String definition;
  final List<ConceptMention> mentions;

  /// The vector of the main mention.
  final Float32List? vector;

  const Concept({required this.key, required this.name, required this.norm, this.scope = '', required this.norms, this.aliases = const [], required this.kind, this.definition = '', required this.mentions, this.vector});
}

const _folded = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a', 'ă': 'a', 'ą': 'a', 'ç': 'c', 'ć': 'c', 'č': 'c', 'ď': 'd', 'đ': 'd', //
  'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ė': 'e', 'ę': 'e', 'ě': 'e', 'ğ': 'g', 'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ī': 'i', 'ı': 'i', //
  'ł': 'l', 'ľ': 'l', 'ñ': 'n', 'ń': 'n', 'ň': 'n', 'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', 'ō': 'o', 'ő': 'o', 'ŕ': 'r', 'ř': 'r', //
  'ś': 's', 'š': 's', 'ş': 's', 'ș': 's', 'ť': 't', 'ţ': 't', 'ț': 't', 'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ū': 'u', 'ů': 'u', 'ű': 'u', //
  'ý': 'y', 'ÿ': 'y', 'ź': 'z', 'ż': 'z', 'ž': 'z', 'ß': 'ss', 'œ': 'oe', 'æ': 'ae',
};
final _foldable = RegExp('[${_folded.keys.join()}]');

/// Apostrophes are dropped ("Newton's" is "Newtons"), and so are the accents of a text that writes them as marks of their own.
final _dropped = RegExp('[\'’ʼ\u0300-\u036f]');
final _notWord = RegExp(r'[^\p{L}\p{M}\p{N}+#]+', unicode: true);

/// The words of [text] as they are compared: in lower case, without accents, hyphens and punctuation.
List<String> conceptWords(String text) => text
    .toLowerCase()
    .replaceAll(_dropped, '')
    .replaceAllMapped(_foldable, (m) => _folded[m[0]]!)
    .split(_notWord)
    .where((w) => w.isNotEmpty)
    .toList();

/// What two names are compared by.
String conceptNorm(String name) => conceptWords(name).join(' ');

final _capital = RegExp(r'\p{Lu}', unicode: true);
final _letter = RegExp(r'\p{L}', unicode: true);

/// Whether [s] is written as an abbreviation: one short word, mostly capitals.
bool isAcronym(String s) {
  final t = s.trim();
  if (t.length < 2 || t.length > 8 || t.contains(' ')) return false;
  final capitals = _capital.allMatches(t).length;
  return capitals >= 2 && capitals * 2 >= _letter.allMatches(t).length;
}

final _bracketed = RegExp(r'^(.*[^\s(])\s*\(([^()]+)\)$');

/// "Binary search tree (BST)" (or the other way round) as the name and the abbreviation. Anything else in brackets, as in
/// "Kernel (algebra)", is part of the name. So is an abbreviation that stands for the last words only ("Production of adenosine
/// triphosphate (ATP)"): it begins as a later word does, and not as the first.
({String base, String? acronym}) splitAcronym(String name) {
  final m = _bracketed.firstMatch(name.trim());
  if (m != null) {
    final head = m[1]!.trim(), inside = m[2]!.trim();
    if (isAcronym(inside)) {
      final short = conceptNorm(inside), words = conceptNorm(head).split(' ');
      final first = short.isEmpty ? ' ' : short[0]; // (no word begins with a space)
      final ofLastWords = !words.first.startsWith(first) && words.skip(1).any((w) => w.startsWith(first));
      return ofLastWords ? (base: name.trim(), acronym: null) : (base: head, acronym: inside);
    }
    if (isAcronym(head) && inside.contains(' ')) return (base: inside, acronym: head);
  }
  return (base: name.trim(), acronym: null);
}

/// What [norm] could be the plural of, in the languages the app is in (English, French, Spanish, German), all shorter than it. None of
/// these is certain ("species" is not the plural of "specy"): two names are only one when the singular is itself written somewhere.
List<String> singularCandidates(String norm) {
  if (norm.isEmpty) return const [];
  final words = norm.split(' ');
  final last = words.last, head = words.sublist(0, words.length - 1);
  final out = <String>[];
  void add(String word) {
    final s = [...head, word].join(' ');
    if (s != norm && !out.contains(s)) out.add(s);
  }

  String cut(int n) => last.substring(0, last.length - n);
  if (last.length >= 5 && last.endsWith('s') && !last.endsWith('ss')) add(cut(1));
  if (last.length >= 5 && last.endsWith('ies')) add('${cut(3)}y');
  if (last.length >= 5 && RegExp(r'(s|x|z|ch|sh|o|[lrndj])es$').hasMatch(last)) add(cut(2));
  if (last.length >= 5 && RegExp(r'(au|eu|ou)x$').hasMatch(last)) add(cut(1));
  if (last.length >= 5 && last.endsWith('aux')) add('${cut(3)}al');
  // (German: a shorter singular than five letters is too often another word, as "plan" and "plane" are)
  if (last.length >= 7 && last.endsWith('en')) add(cut(2));
  if (last.length >= 6 && (last.endsWith('n') || last.endsWith('e'))) add(cut(1));
  // (French and Spanish put the plural on every word: "arbres binaires")
  if (words.length > 1) {
    final each = [for (final w in words) w.length >= 4 && w.endsWith('s') && !w.endsWith('ss') ? w.substring(0, w.length - 1) : w].join(' ');
    if (each != norm && !out.contains(each)) out.add(each);
  }
  return out;
}
