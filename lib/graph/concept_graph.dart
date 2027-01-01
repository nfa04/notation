import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'concept_model.dart';
import 'graph_builder.dart';
import 'graph_model.dart';

/// From the merged concepts and the relations the notes state to what `buildGraph` takes. Pure.

/// The node of the concept with the key [key]: the same after every build. (A hash, so that the id says no name.)
String conceptNodeId(String key) => 'c:${sha1.convert(utf8.encode(key)).toString().substring(0, 12)}';

Float32List? _unit(Float32List? v) {
  if (v == null) return null;
  var sum = 0.0;
  for (final x in v) {
    sum += x * x;
  }
  if (sum <= 0) return null;
  final length = math.sqrt(sum);
  return Float32List.fromList([for (final x in v) x / length]);
}

/// The inputs and relations of a graph of [concepts], with the [rows] of the notes they were merged from. A relation end means the
/// concept its note mentions under that name (so that of two homonyms the right one is taken). A concept that is mentioned once, has no
/// definition and no relation is left out. A relation in [wrong] is not given, under whichever of their names the two concepts were
/// taken out; its concepts stay.
({List<GraphInput> inputs, List<GraphLink> relations}) conceptGraphData(List<Concept> concepts, List<ConceptRelationRow> rows, {Iterable<ConceptWrong> wrong = const []}) {
  // (note, name) -> what is mentioned so there, and name -> the concepts that go by it anywhere
  final there = <String, Map<String, List<(Concept, int?)>>>{};
  final anywhere = <String, Set<Concept>>{};
  for (final c in concepts) {
    for (final m in c.mentions) {
      final short = m.acronym;
      for (final name in {m.norm, if (short != null) conceptNorm(short)}) {
        ((there[m.noteId] ??= {})[name] ??= []).add((c, m.page));
        (anywhere[name] ??= {}).add(c);
      }
    }
  }

  Concept? meant(ConceptRelationRow row, String end) {
    final norm = conceptNorm(splitAcronym(end).base);
    final names = there[row.noteId] ?? const <String, List<(Concept, int?)>>{};
    var found = names[norm];
    if (found == null) {
      for (final s in singularCandidates(norm)) {
        found ??= names[s];
      }
    }
    if (found != null) {
      return (found.where((f) => f.$2 == row.page).firstOrNull ?? found.first).$1;
    }
    final all = anywhere[norm];
    return all != null && all.length == 1 ? all.single : null;
  }

  final out = wrong.toSet();
  bool takenOut(Concept a, ConceptRelation kind, Concept b) => a.norms.any((x) => b.norms.any((y) => out.contains((from: x, fromScope: a.scope, kind: kind, to: y, toScope: b.scope))));

  final links = <GraphLink>[];
  final related = <String>{};
  for (final row in rows) {
    if (row.kind == ConceptRelation.alsoCalled) continue; // (another name, no relation: the merge has taken it in)
    final a = meant(row, row.from), b = meant(row, row.to);
    if (a == null || b == null || a.key == b.key) continue;
    related.addAll([a.key, b.key]);
    // (after the line above: what was related stays in the graph, so that taking a line out takes no node with it)
    if (out.isNotEmpty && (takenOut(a, row.kind, b) || (symmetricRelations.contains(row.kind) && takenOut(b, row.kind, a)))) continue;
    links.add((
      from: conceptNodeId(a.key),
      to: conceptNodeId(b.key),
      relation: GraphRelation(row.kind, evidence: [GraphEvidence(noteId: row.noteId, page: row.page, quote: row.quote)]),
    ));
  }

  final inputs = <GraphInput>[];
  for (final c in concepts) {
    if (c.mentions.length < 2 && c.definition.isEmpty && !related.contains(c.key)) continue;
    final main = c.mentions.where((m) => c.definition.isNotEmpty && m.definition == c.definition).firstOrNull ?? c.mentions.first;
    inputs.add(GraphInput(
      id: conceptNodeId(c.key),
      kind: GraphNodeKind.concept,
      label: c.name,
      detail: c.definition,
      noteId: main.noteId,
      page: main.page,
      tag: c.kind.name,
      vector: _unit(c.vector),
      keywords: telltaleWords('${c.name} ${c.definition}'),
      places: [for (final m in c.mentions) GraphPlace(noteId: m.noteId, page: m.page, quote: m.quote, name: m.name, definition: m.definition)],
      scope: c.scope,
    ));
  }
  return (inputs: inputs, relations: links);
}
