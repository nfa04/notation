import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../ai/ai_prompt.dart';
import '../ai/ai_texts.dart';
import 'concept_model.dart';

/// Which mentions are one concept. Pure and deterministic: the same mentions in any order give the same concepts.

/// How close two vectors (their cosine) have to be for what is decided by them. None of these is measured yet.
class ConceptThresholds {
  /// Two definitions under the same name that are less close than this are two different things (homonyms).
  final double homonymFloor;

  /// Two concepts with different names that are at least this close are asked about.
  final double likelyFloor;

  /// The same for two concepts where one name is inside the other ("search tree" in "binary search tree").
  final double containedFloor;

  const ConceptThresholds({this.homonymFloor = 0.35, this.likelyFloor = 0.82, this.containedFloor = 0.65});

  /// For vectors made of words only (no sentence model): two ways of saying one thing are far apart there, so nothing is kept apart or
  /// asked about by them alone.
  static const lexical = ConceptThresholds(homonymFloor: -2, likelyFloor: 2, containedFloor: 0.2);
}

/// Two concepts that may be one: a question for the model.
typedef ConceptPair = ({Concept a, Concept b, double similarity});

typedef MergedConcepts = ({List<Concept> concepts, List<ConceptPair> questions});

/// The most questions one concept is part of at once.
const maxQuestionsPerConcept = 3;

/// How many pairs are asked about in one request.
const conceptQuestionsPerRequest = 20;

/// Up to this many concepts every pair of vectors is compared; above it only those that fall in a bucket together.
const _compareAllUpTo = 600;

int _order(ConceptMention a, ConceptMention b) {
  var c = a.noteId.compareTo(b.noteId);
  if (c == 0) c = (a.page ?? -1).compareTo(b.page ?? -1);
  if (c == 0) c = a.definition.compareTo(b.definition);
  if (c == 0) c = a.name.compareTo(b.name);
  if (c == 0) c = a.quote.compareTo(b.quote);
  if (c == 0) c = a.kind.index - b.kind.index;
  return c;
}

Float32List? _unit(Float32List? v) {
  if (v == null) return null;
  var sum = 0.0;
  for (final x in v) {
    sum += x * x;
  }
  if (sum <= 0) return null;
  final length = math.sqrt(sum);
  final out = Float32List(v.length);
  for (var i = 0; i < v.length; i++) {
    out[i] = v[i] / length;
  }
  return out;
}

/// The cosine of two unit vectors; null when they cannot be compared (one missing, or of another model).
double? _cosine(Float32List? a, Float32List? b) {
  if (a == null || b == null || a.length != b.length) return null;
  var sum = 0.0;
  for (var i = 0; i < a.length; i++) {
    sum += a[i] * b[i];
  }
  return sum;
}

/// The written form most mentions use; of equals the shortest, then the first in the alphabet.
String _commonest(Iterable<String> forms) {
  final counts = <String, int>{};
  for (final f in forms) {
    counts[f] = (counts[f] ?? 0) + 1;
  }
  return (counts.keys.toList()
        ..sort((a, b) {
          var c = counts[b]! - counts[a]!;
          if (c == 0) c = a.length - b.length;
          return c != 0 ? c : a.compareTo(b);
        }))
      .first;
}

/// The mentions of one name split where their definitions are about different things. Each definition is compared with the first of a
/// group only, so that a chain of nearly-alike ones cannot pull two different things together. A mention without a definition goes to
/// the group most mentions are in.
List<List<ConceptMention>> _homonyms(List<ConceptMention> mentions, double floor) {
  final groups = <List<ConceptMention>>[];
  final leads = <Float32List>[];
  final rest = <ConceptMention>[];
  for (final m in mentions) {
    final v = m.definition.isEmpty ? null : _unit(m.vector);
    if (v == null) {
      rest.add(m);
      continue;
    }
    var best = -1;
    var closest = floor;
    for (var g = 0; g < groups.length; g++) {
      final c = _cosine(v, leads[g]) ?? 1; // (of another model: cannot tell them apart)
      if (c >= closest) {
        closest = c;
        best = g;
      }
    }
    if (best < 0) {
      groups.add([m]);
      leads.add(v);
    } else {
      groups[best].add(m);
    }
  }
  if (groups.isEmpty) return [rest];
  var largest = groups.first;
  for (final g in groups) {
    if (g.length > largest.length) largest = g;
  }
  largest.addAll(rest);
  return groups;
}

/// A concept of the mentions that share the name [root] (and its plural or abbreviation). [lead] is the mention whose definition tells
/// it apart from another concept of that name ([homonym]).
Concept _concept(String root, List<ConceptMention> mentions, {required bool homonym}) {
  final sorted = [...mentions]..sort(_order);
  final own = [for (final m in sorted) if (m.norm == root) m];
  final named = own.isEmpty ? sorted : own;
  final name = _commonest(named.map((m) => m.base));
  final norm = conceptNorm(name);
  final lead = sorted.where((m) => m.definition.isNotEmpty && m.vector != null).firstOrNull;
  final main = named.where((m) => m.definition.isNotEmpty).firstOrNull ?? sorted.where((m) => m.definition.isNotEmpty).firstOrNull;
  final scope = homonym && lead != null ? sha1.convert(utf8.encode(lead.definition)).toString().substring(0, 8) : '';
  final aliases = <String, String>{};
  for (final m in sorted) {
    for (final form in [m.base, if (m.acronym != null) m.acronym!]) {
      if (form.toLowerCase() != name.toLowerCase()) aliases.putIfAbsent(form.toLowerCase(), () => form);
    }
  }
  final defined = sorted.where((m) => m.definition.isNotEmpty).toList();
  final kinds = <ConceptKind, int>{};
  for (final m in defined.isEmpty ? sorted : defined) {
    kinds[m.kind] = (kinds[m.kind] ?? 0) + 1;
  }
  final kind = (kinds.keys.toList()..sort((a, b) => kinds[b] != kinds[a] ? kinds[b]! - kinds[a]! : a.index - b.index)).first;
  return Concept(
    key: scope.isEmpty ? norm : '$norm~$scope',
    name: name,
    norm: norm,
    scope: scope,
    norms: {for (final m in sorted) m.norm},
    aliases: aliases.values.toList()..sort(),
    kind: kind,
    definition: main?.definition ?? '',
    mentions: sorted,
    vector: (main ?? named.first).vector,
  );
}

/// The names an answer about [c] can go by.
Iterable<String> _ids(Concept c) => c.norms.map((n) => '$n\u0000${c.scope}');

Map<String, Set<String>> _index(Iterable<ConceptAnswer> answers, bool same) {
  final out = <String, Set<String>>{};
  for (final a in answers) {
    if (a.same != same) continue;
    final x = '${a.nameA}\u0000${a.scopeA}', y = '${a.nameB}\u0000${a.scopeB}';
    (out[x] ??= {}).add(y);
    (out[y] ??= {}).add(x);
  }
  return out;
}

bool _answered(Map<String, Set<String>> index, Iterable<String> a, Set<String> b) => a.any((x) => index[x]?.any(b.contains) ?? false);

/// The concepts that a note says go by each other's names ([said], its `alsoCalled` rows), as pairs of names like those of answers.
/// Of two concepts that share a name, the one the note mentions is meant.
void _saidSame(List<Concept> concepts, List<ConceptRelationRow> said, Map<String, Set<String>> same) {
  final there = <(String, String), List<(Concept, int?)>>{};
  for (final c in concepts) {
    for (final m in c.mentions) {
      final short = m.acronym;
      for (final name in {m.norm, if (short != null) conceptNorm(short)}) {
        (there[(m.noteId, name)] ??= []).add((c, m.page));
      }
    }
  }
  Concept? meant(ConceptRelationRow row, String end) {
    final norm = conceptNorm(splitAcronym(end).base);
    var found = there[(row.noteId, norm)];
    for (final s in singularCandidates(norm)) {
      found ??= there[(row.noteId, s)];
    }
    return found == null ? null : (found.where((f) => f.$2 == row.page).firstOrNull ?? found.first).$1;
  }

  for (final row in said) {
    if (row.kind != ConceptRelation.alsoCalled) continue;
    final a = meant(row, row.from), b = meant(row, row.to);
    if (a == null || b == null || identical(a, b)) continue;
    for (final x in _ids(a)) {
      for (final y in _ids(b)) {
        (same[x] ??= {}).add(y);
        (same[y] ??= {}).add(x);
      }
    }
  }
}

/// Concepts joined by the kept "same" answers and by what a note says. The largest comes first and is what the others are compared with: one joins only on
/// an answer about that main concept (not about something that has joined it), and never when a "different" stands between them.
List<Concept> _join(List<Concept> concepts, List<ConceptAnswer> answers, List<ConceptRelationRow> said) {
  final same = _index(answers, true), different = _index(answers, false);
  _saidSame(concepts, said, same);
  if (same.isEmpty) return concepts;
  final order = [...concepts]..sort((a, b) => a.mentions.length != b.mentions.length ? b.mentions.length - a.mentions.length : a.key.compareTo(b.key));
  final mains = <Concept>[];
  final mainOf = <String, int>{}; // name -> the groups whose main concept goes by it
  final members = <List<Concept>>[];
  final all = <Set<String>>[];
  for (final c in order) {
    int? into;
    for (final id in _ids(c)) {
      for (final other in same[id] ?? const <String>{}) {
        final g = mainOf[other];
        if (g != null && (into == null || g < into) && !_answered(different, _ids(c), all[g])) into = g;
      }
    }
    if (into == null) {
      for (final id in _ids(c)) {
        mainOf.putIfAbsent(id, () => mains.length);
      }
      mains.add(c);
      members.add([c]);
      all.add(_ids(c).toSet());
    } else {
      members[into].add(c);
      all[into].addAll(_ids(c));
    }
  }
  return [
    for (var g = 0; g < mains.length; g++) members[g].length == 1 ? mains[g] : _absorb(mains[g], members[g].sublist(1)),
  ];
}

Concept _absorb(Concept main, List<Concept> others) {
  final aliases = <String, String>{for (final a in main.aliases) a.toLowerCase(): a};
  for (final o in others) {
    for (final form in [o.name, ...o.aliases]) {
      if (form.toLowerCase() != main.name.toLowerCase()) aliases.putIfAbsent(form.toLowerCase(), () => form);
    }
  }
  return Concept(
    key: main.key,
    name: main.name,
    norm: main.norm,
    scope: main.scope,
    norms: {...main.norms, for (final o in others) ...o.norms},
    aliases: aliases.values.toList()..sort(),
    kind: main.kind,
    definition: main.definition.isNotEmpty ? main.definition : others.map((o) => o.definition).where((d) => d.isNotEmpty).firstOrNull ?? '',
    mentions: [...main.mentions, for (final o in others) ...o.mentions]..sort(_order),
    vector: main.vector,
  );
}

/// Pairs of the unit [vectors] that are worth comparing: all of them when they are few, else those that fall on the same sides of the
/// same random planes in one of several tries (close vectors nearly always do, others seldom). The planes are the same every time.
void _near(List<Float32List?> vectors, void Function(int i, int j) pair) {
  if (vectors.length <= _compareAllUpTo) {
    for (var i = 0; i < vectors.length; i++) {
      for (var j = i + 1; j < vectors.length; j++) {
        pair(i, j);
      }
    }
    return;
  }
  const tries = 16, bits = 8;
  final size = vectors.firstWhere((v) => v != null, orElse: () => null)?.length;
  if (size == null) return;
  final random = math.Random(1);
  final planes = [
    for (var p = 0; p < tries * bits; p++) Float32List.fromList([for (var d = 0; d < size; d++) random.nextBool() ? 1.0 : -1.0]),
  ];
  final seen = <int>{};
  for (var t = 0; t < tries; t++) {
    final buckets = <int, List<int>>{};
    for (var i = 0; i < vectors.length; i++) {
      final v = vectors[i];
      if (v == null || v.length != size) continue;
      var code = 0;
      for (var b = 0; b < bits; b++) {
        code = code * 2 + ((_cosine(v, planes[t * bits + b])! > 0) ? 1 : 0);
      }
      final bucket = buckets[code] ??= [];
      for (final j in bucket) {
        if (seen.add(j * vectors.length + i)) pair(j, i);
      }
      bucket.add(i);
    }
  }
}

List<ConceptPair> _questions(List<Concept> concepts, List<ConceptAnswer> answers, ConceptThresholds thresholds) {
  final different = _index(answers, false);
  final vectors = [for (final c in concepts) _unit(c.vector)];
  final found = <int, double>{}; // i * length + j -> similarity
  // (two names that stand in one note are two things, as two entries of a list are: only the note itself can say they are one. And a
  // name without a definition shows nothing to decide by)
  final notes = [for (final c in concepts) {for (final m in c.mentions) m.noteId}];
  void consider(int i, int j, double floor) {
    if (i == j) return;
    if (concepts[i].definition.isEmpty || concepts[j].definition.isEmpty || notes[i].any(notes[j].contains)) return;
    final a = math.min(i, j), b = math.max(i, j);
    final similarity = _cosine(vectors[a], vectors[b]);
    if (similarity == null || similarity < floor) return;
    // (homonyms were told apart on purpose)
    if (concepts[a].norm == concepts[b].norm || _answered(different, _ids(concepts[a]), _ids(concepts[b]).toSet())) return;
    found[a * concepts.length + b] = similarity;
  }

  // one name inside another: every run of words of a name is looked up
  final byName = <String, List<int>>{};
  for (var i = 0; i < concepts.length; i++) {
    for (final n in concepts[i].norms) {
      (byName[n] ??= []).add(i);
    }
  }
  for (var i = 0; i < concepts.length; i++) {
    for (final n in concepts[i].norms) {
      final words = n.split(' ');
      for (var from = 0; from < words.length; from++) {
        for (var to = from + 1; to <= words.length; to++) {
          if (to - from == words.length) continue;
          for (final j in byName[words.sublist(from, to).join(' ')] ?? const <int>[]) {
            consider(i, j, thresholds.containedFloor);
          }
        }
      }
    }
  }
  if (thresholds.likelyFloor <= 1) _near(vectors, (i, j) => consider(i, j, thresholds.likelyFloor));

  final order = found.keys.toList()
    ..sort((x, y) => found[x] != found[y] ? found[y]!.compareTo(found[x]!) : x.compareTo(y));
  final asked = List<int>.filled(concepts.length, 0);
  final out = <ConceptPair>[];
  for (final k in order) {
    final i = k ~/ concepts.length, j = k % concepts.length;
    if (asked[i] >= maxQuestionsPerConcept || asked[j] >= maxQuestionsPerConcept) continue;
    asked[i]++;
    asked[j]++;
    out.add((a: concepts[i], b: concepts[j], similarity: found[k]!));
  }
  return out;
}

/// The concepts of [mentions], in the order of their keys, and the pairs the model should be asked about. [answers] are what it
/// (or the person) said before. [said] are the relations of the notes: of them the `alsoCalled` ones join concepts, as a kept yes does,
/// unless a kept no stands against it. Whoever merges gives them, or the graph and the look-up would disagree.
MergedConcepts mergeConcepts(List<ConceptMention> mentions, {List<ConceptAnswer> answers = const [], List<ConceptRelationRow> said = const [], ConceptThresholds thresholds = const ConceptThresholds()}) {
  final byNorm = <String, List<ConceptMention>>{};
  for (final m in [...mentions]..sort(_order)) {
    if (m.norm.isNotEmpty) (byNorm[m.norm] ??= []).add(m);
  }

  // plurals, only where the singular is written too
  String rootOf(String norm) {
    for (final s in singularCandidates(norm)) {
      if (byNorm.containsKey(s)) return rootOf(s);
    }
    return norm;
  }

  final groups = <String, List<ConceptMention>>{};
  for (final norm in byNorm.keys.toList()..sort()) {
    (groups[rootOf(norm)] ??= []).addAll(byNorm[norm]!);
  }

  // an abbreviation on its own joins the concept it was written beside, when there is only one
  final owners = <String, Set<String>>{};
  for (final e in groups.entries) {
    for (final m in e.value) {
      if (m.acronym != null) (owners[conceptNorm(m.acronym!)] ??= {}).add(e.key);
    }
  }
  for (final root in groups.keys.toList()) {
    final bare = groups[root]!.every((m) => m.acronym == null && (isAcronym(m.name) || (m.name.endsWith('s') && isAcronym(m.name.substring(0, m.name.length - 1)))));
    if (!bare) continue;
    final found = {for (final n in [root, ...singularCandidates(root)]) ...?owners[n]}..remove(root);
    if (found.length == 1 && groups.containsKey(found.single)) groups[found.single]!.addAll(groups.remove(root)!);
  }

  var concepts = <Concept>[];
  for (final e in groups.entries) {
    final split = _homonyms([...e.value]..sort(_order), thresholds.homonymFloor);
    for (final g in split) {
      concepts.add(_concept(e.key, g, homonym: split.length > 1));
    }
  }
  concepts = _join(concepts, answers, said)..sort((a, b) => a.key.compareTo(b.key));
  return (concepts: concepts, questions: _questions(concepts, answers, thresholds));
}

String _described(Concept c) => c.definition.isNotEmpty ? '${c.name}: ${c.definition}' : '${c.name}: "${c.mentions.first.quote}"';

/// One request about all of [pairs] (at most [conceptQuestionsPerRequest] should be given): the answer is read by
/// [parseConceptAnswers].
AiPrompt conceptQuestionsPrompt(List<ConceptPair> pairs) => AiTask.conceptMerge.template.fill(
    {'pairs': [for (final (i, p) in pairs.indexed) '${i + 1}.\nA) ${_described(p.a)}\nB) ${_described(p.b)}'].join('\n\n')},
    format: AiTexts.conceptMergeFormat.fill(), exact: true, noThinking: true);

final _answerLine = RegExp(r'^\|?\s*(?:[-*•]\s*)?(?:\d+[.)]\s+(?=\d))?(\d+)\s*[.):]?\s*[|:\-–]?\s*(yes|no)\b', caseSensitive: false);

/// The answers in `number | yes/no` lines to [pairs], to be kept. A pair without an answer is not merged and not kept, so that it is
/// asked again.
List<ConceptAnswer> parseConceptAnswers(String text, List<ConceptPair> pairs) {
  final out = <int, ConceptAnswer>{};
  for (final raw in text.split('\n')) {
    final m = _answerLine.firstMatch(raw.replaceAll('**', '').trim());
    if (m == null) continue;
    final i = (int.tryParse(m[1]!) ?? 0) - 1;
    if (i < 0 || i >= pairs.length) continue;
    final p = pairs[i];
    out.putIfAbsent(i, () => ConceptAnswer(p.a.norm, p.a.scope, p.b.norm, p.b.scope, m[2]!.toLowerCase() == 'yes'));
  }
  return out.values.toList();
}
