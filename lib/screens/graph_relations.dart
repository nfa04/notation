import 'package:flutter/widgets.dart' show IconData;
import 'package:material_symbols_icons/symbols.dart';

import '../graph/concept_model.dart';
import '../graph/graph_model.dart';
import '../l10n/language.dart';
import '../review/mastery.dart';

/// The words for a graph of concepts, and its relations seen from one concept.

/// The name of a kind of graph, and its icon.
String graphModeName(String mode) => switch (GraphMode.of(mode)) {
      GraphMode.notes => tr('Notes'),
      GraphMode.facts => tr('Facts'),
      GraphMode.concepts => tr('Concepts'),
    };

IconData graphModeIcon(String mode) => switch (GraphMode.of(mode)) {
      GraphMode.notes => Symbols.description,
      GraphMode.facts => Symbols.lightbulb_outline,
      GraphMode.concepts => Symbols.account_tree,
    };

/// What sort of thing a concept node is (its tag), in words.
String conceptKindName(String? tag) => switch (ConceptKind.of(tag ?? '')) {
      ConceptKind.concept => tr('Concept'),
      ConceptKind.method => tr('Method'),
      ConceptKind.theorem => tr('Theorem'),
      ConceptKind.person => tr('Person'),
      ConceptKind.event => tr('Historical event'),
      ConceptKind.term => tr('Technical term'),
    };

/// Whether a relation has a direction: "contrasts with" and "related to" say the same from both ends.
bool relationDirected(ConceptRelation kind) => kind != ConceptRelation.contrastsWith && kind != ConceptRelation.relatedTo;

/// A relation as it is written on a line and named in the filter.
String relationWords(ConceptRelation kind) => switch (kind) {
      ConceptRelation.isA => tr('is a'),
      ConceptRelation.partOf => tr('part of'),
      ConceptRelation.requires => tr('requires'),
      ConceptRelation.causes => tr('causes'),
      ConceptRelation.usedFor => tr('used for'),
      ConceptRelation.contrastsWith => tr('contrasts with'),
      ConceptRelation.exampleOf => tr('example of'),
      ConceptRelation.relatedTo || ConceptRelation.alsoCalled => tr('related to'), // (alsoCalled is never in a graph)
    };

/// The heading over the other concepts of a relation, as the chosen concept sees it ([from]: it is what the relation is said of).
String relationHeading(ConceptRelation kind, bool from) => switch (kind) {
      ConceptRelation.isA => from ? tr('Is a kind of') : tr('Kinds of it'),
      ConceptRelation.partOf => from ? tr('Part of') : tr('Has parts'),
      ConceptRelation.requires => from ? tr('Requires') : tr('Required by'),
      ConceptRelation.causes => from ? tr('Causes') : tr('Caused by'),
      ConceptRelation.usedFor => from ? tr('Used for') : tr('Uses'),
      ConceptRelation.contrastsWith => tr('Contrasts with'),
      ConceptRelation.exampleOf => from ? tr('Example of') : tr('Examples'),
      ConceptRelation.relatedTo || ConceptRelation.alsoCalled => tr('Related to'),
    };

/// What is written on a line: at most two of its relations, then how many more.
String lineLabel(List<GraphRelation> relations) {
  final words = {for (final r in relations) relationWords(r.kind)}.toList();
  if (words.length <= 2) return words.join(', ');
  return '${words.take(2).join(', ')} +${words.length - 2}';
}

/// One concept at the other end of a relation, with the words of the notes that state it.
class RelationEnd {
  final int other;
  final List<GraphEvidence> evidence;

  const RelationEnd(this.other, this.evidence);
}

/// The concepts that stand in one relation to the chosen one.
class RelationGroup {
  final ConceptRelation kind;
  final bool from;
  final List<RelationEnd> ends;

  const RelationGroup(this.kind, this.from, this.ends);

  String get heading => relationHeading(kind, from);
}

/// The order the relations of a concept are listed in: what it needs before what is merely near it.
const _listed = [
  ConceptRelation.requires,
  ConceptRelation.isA,
  ConceptRelation.partOf,
  ConceptRelation.exampleOf,
  ConceptRelation.usedFor,
  ConceptRelation.causes,
  ConceptRelation.contrastsWith,
  ConceptRelation.relatedTo,
];

/// The relations of node [i] among [edges], grouped by type and direction, the others by name. A relation without a direction is one
/// group whichever way the notes said it.
List<RelationGroup> relationGroups(KnowledgeGraph g, int i, Iterable<GraphEdge> edges) {
  final found = <(ConceptRelation, bool), Map<int, List<GraphEvidence>>>{};
  for (final e in edges) {
    if (e.a != i && e.b != i) continue;
    final other = e.a == i ? e.b : e.a;
    for (final r in e.relations) {
      final from = !relationDirected(r.kind) || (e.a == i) != r.reversed;
      ((found[(r.kind, from)] ??= {})[other] ??= []).addAll(r.evidence);
    }
  }
  return [
    for (final kind in _listed)
      for (final from in const [true, false])
        if (found[(kind, from)] case final ends?)
          RelationGroup(kind, from, [
            for (final other in ends.keys.toList()..sort((a, b) => g.nodes[a].label.toLowerCase().compareTo(g.nodes[b].label.toLowerCase()))) RelationEnd(other, ends[other]!),
          ]),
  ];
}

/// The places in the notes a concept rests on, as what is known is asked for: where it is defined and where its relations are stated.
List<Place> placesOfConcept(KnowledgeGraph g, int i) {
  final n = g.nodes[i];
  final out = <(String, int?)>{
    if (n.noteId != null) (n.noteId!, n.page),
    for (final p in n.places) if (p.definition.isNotEmpty) (p.noteId, p.page),
    for (final r in g.relationsOf(i)) for (final s in r.relation.evidence) (s.noteId, s.page),
  };
  return [for (final (noteId, page) in out) Place(noteId, page)];
}
