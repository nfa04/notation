import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/graph/concept_merge.dart';
import 'package:notes/graph/concept_model.dart';

/// A unit vector at [degrees], so that the cosine between two is that of the angle between them.
Float32List _at(double degrees) => Float32List.fromList([math.cos(degrees * math.pi / 180), math.sin(degrees * math.pi / 180)]);

ConceptMention _m(String note, String name, {String definition = '', double? angle}) =>
    ConceptMention(noteId: note, name: name, definition: definition, quote: name, vector: angle == null ? null : _at(angle));

List<(String, String, int)> _shape(List<Concept> concepts) => [for (final c in concepts) (c.key, c.name, c.mentions.length)];

void main() {
  test('a plural is the same only when the singular is written too', () {
    final merged = mergeConcepts([_m('n1', 'Trees'), _m('n2', 'Tree'), _m('n3', 'Species'), _m('n4', 'Funktionen'), _m('n5', 'Funktion')]).concepts;
    expect(_shape(merged), [('funktion', 'Funktion', 2), ('species', 'Species', 1), ('tree', 'Tree', 2)]);
  });

  test('accents and hyphens do not tell two names apart', () {
    final merged = mergeConcepts([_m('n1', 'Schrödinger equation'), _m('n2', 'Schrodinger-Equation')]).concepts;
    expect(merged.single.key, 'schrodinger equation');
  });

  test('an abbreviation of the last words only is no name of the whole', () {
    final merged = mergeConcepts([_m('n1', 'Production of adenosine triphosphate (ATP)'), _m('n2', 'ATP'), _m('n3', 'Adenosine triphosphate (ATP)')]).concepts;
    expect(merged.map((c) => c.name).toSet(), {'Production of adenosine triphosphate (ATP)', 'Adenosine triphosphate (ATP)'});
    // (one that none of the words begins as, and the abbreviation written first)
    expect(splitAcronym('Fettsäuresynthese (mtFASII)').acronym, 'mtFASII');
    expect(splitAcronym('Sauerstoff (O2)').base, 'Sauerstoff (O2)');
    expect(splitAcronym('BST (binary search tree)').acronym, 'BST');
  });

  test('an abbreviation on its own joins the one concept it was written beside', () {
    final merged = mergeConcepts([_m('n1', 'Binary search tree (BST)'), _m('n2', 'BST')]).concepts;
    expect(merged.single.name, 'Binary search tree');
    expect(merged.single.aliases, ['BST']);
    expect(merged.single.mentions, hasLength(2));
  });

  test('an abbreviation that two concepts share stays on its own', () {
    final merged = mergeConcepts([_m('n1', 'Binary search tree (BST)'), _m('n2', 'Basic sorting table (BST)'), _m('n3', 'BST')]).concepts;
    expect(merged.map((c) => c.key), ['basic sorting table', 'binary search tree', 'bst']);
  });

  test('one name with two far definitions is two concepts, the same however the mentions come', () {
    final mentions = [
      _m('n1', 'Kernel', definition: 'The core of an operating system.', angle: 0),
      _m('n2', 'Kernel', definition: 'The vectors a linear map sends to zero.', angle: 90),
      _m('n3', 'Kernel', definition: 'The central program of an operating system.', angle: 10),
      _m('n4', 'kernel'),
      _m('n5', 'Heap'),
    ];
    final merged = mergeConcepts(mentions);
    expect(merged.concepts.map((c) => c.mentions.length), unorderedEquals([1, 3, 1]));
    final kernels = [for (final c in merged.concepts) if (c.norm == 'kernel') c];
    expect(kernels.map((c) => c.key).toSet(), hasLength(2));
    expect(kernels.every((c) => c.scope.isNotEmpty), isTrue);
    expect(merged.questions, isEmpty);
    for (var seed = 0; seed < 5; seed++) {
      final shuffled = [...mentions]..shuffle(math.Random(seed));
      expect(_shape(mergeConcepts(shuffled).concepts), _shape(merged.concepts));
    }
  });

  test('a definition is compared with the first of its group, so that a chain cannot pull two things together', () {
    final merged = mergeConcepts([
      _m('n1', 'Kernel', definition: 'a', angle: 0),
      _m('n2', 'Kernel', definition: 'b', angle: 50),
      _m('n3', 'Kernel', definition: 'c', angle: 100),
    ]).concepts;
    expect(merged.map((c) => c.mentions.length), unorderedEquals([2, 1]));
  });

  test('close concepts are asked about; a kept yes merges them and a kept no never does', () {
    final mentions = [_m('n1', 'Car', definition: 'A vehicle.', angle: 0), _m('n2', 'Automobile', definition: 'A road vehicle.', angle: 10)];
    final asked = mergeConcepts(mentions);
    expect(asked.concepts, hasLength(2));
    expect(asked.questions, hasLength(1));
    final yes = mergeConcepts(mentions, answers: [ConceptAnswer('car', '', 'automobile', '', true)]);
    expect(yes.concepts.single.mentions, hasLength(2));
    expect(yes.concepts.single.norms, {'car', 'automobile'});
    expect(yes.questions, isEmpty);
    final no = mergeConcepts(mentions, answers: [ConceptAnswer('car', '', 'automobile', '', false)]);
    expect(no.concepts, hasLength(2));
    expect(no.questions, isEmpty);
  });

  test('a yes about something that joined another concept does not chain on', () {
    final mentions = [_m('n1', 'Alpha', definition: 'a', angle: 0), _m('n2', 'Beta', definition: 'b', angle: 30), _m('n3', 'Gamma', definition: 'c', angle: 60)];
    expect(mergeConcepts(mentions).questions, hasLength(2));
    final merged = mergeConcepts(mentions, answers: [ConceptAnswer('alpha', '', 'beta', '', true), ConceptAnswer('beta', '', 'gamma', '', true)]);
    expect(merged.concepts.map((c) => c.key), ['alpha', 'gamma']);
    expect(merged.questions, isEmpty); // (alpha and gamma are not close)
  });

  test('a name inside another is asked about only when the vectors are close', () {
    final close = mergeConcepts([_m('n1', 'Search tree', definition: 'a', angle: 0), _m('n2', 'Binary search tree', definition: 'b', angle: 45)]);
    expect(close.questions, hasLength(1));
    final far = mergeConcepts([_m('n1', 'Search tree', definition: 'a', angle: 0), _m('n2', 'Binary search tree', definition: 'b', angle: 80)]);
    expect(far.questions, isEmpty);
  });

  test('two names of one note are not asked about, nor a name without a definition', () {
    for (final (a, b) in [('Left subtree', 'Right subtree'), ('Delete', 'Search'), ('IS-IS', 'OSPF'), ('Treap', 'Red-black tree'), ('Linker Teilbaum', 'Rechter Teilbaum')]) {
      expect(mergeConcepts([_m('n1', a, definition: 'x', angle: 0), _m('n1', b, definition: 'y', angle: 1)]).questions, isEmpty, reason: '$a, $b');
      expect(mergeConcepts([_m('n1', a, definition: 'x', angle: 0), _m('n2', b, angle: 1)]).questions, isEmpty, reason: '$a, $b');
      expect(mergeConcepts([_m('n1', a, definition: 'x', angle: 0), _m('n2', b, definition: 'y', angle: 1)]).questions, hasLength(1), reason: '$a, $b');
    }
  });

  ConceptRelationRow called(String note, String from, String to) => ConceptRelationRow(noteId: note, from: from, kind: ConceptRelation.alsoCalled, to: to);

  test('what a note calls by another name is one concept, unless the person said no, and without chains', () {
    final mentions = [_m('n1', 'Abstand'), _m('n1', 'Entfernung'), _m('n1', 'Kosten'), _m('n2', 'Abstand')];
    final said = [called('n1', 'Abstand', 'Entfernung'), called('n1', 'Abstand', 'Kosten')];
    final merged = mergeConcepts(mentions, said: said).concepts;
    expect(merged.single.name, 'Abstand');
    expect(merged.single.norms, {'abstand', 'entfernung', 'kosten'});
    final no = mergeConcepts(mentions, said: said, answers: [ConceptAnswer('abstand', '', 'kosten', '', false)]).concepts;
    expect(no.map((c) => c.key), ['abstand', 'kosten']);
    // (only about the main one: what joined it brings nothing along)
    final chain = mergeConcepts([_m('n1', 'Alpha'), _m('n2', 'Alpha'), _m('n1', 'Beta'), _m('n3', 'Beta'), _m('n3', 'Gamma')], said: [called('n1', 'Alpha', 'Beta'), called('n3', 'Beta', 'Gamma')]).concepts;
    expect(chain.map((c) => c.key), ['alpha', 'gamma']);
  });

  test('another name joins the one of two homonyms that the note mentions', () {
    final merged = mergeConcepts([
      _m('n1', 'Kernel', definition: 'The core of an operating system.', angle: 0),
      _m('n2', 'Kernel', definition: 'The vectors a linear map sends to zero.', angle: 90),
      _m('n2', 'Null space'),
    ], said: [called('n2', 'Kernel', 'Null space')]).concepts;
    expect(merged.map((c) => c.mentions.length), unorderedEquals([1, 2]));
    expect(merged.where((c) => c.mentions.length == 2).single.definition, contains('linear map'));
  });

  test('the pairs are asked about in one numbered request, and only what is answered is kept', () {
    final pairs = mergeConcepts([
      _m('n1', 'Car', definition: 'A vehicle.', angle: 0),
      _m('n2', 'Automobile', definition: 'A road vehicle.', angle: 5),
      _m('n3', 'Sun', definition: 'A star.', angle: 90),
      _m('n4', 'Sol', definition: 'The star of our system.', angle: 95),
    ]).questions;
    expect(pairs, hasLength(2));
    final prompt = conceptQuestionsPrompt(pairs);
    expect(prompt.user, allOf(contains('1.\nA) '), contains('2.\nA) '), contains('A vehicle.'), contains('A road vehicle.')));
    expect(prompt.system, contains('number | yes'));
    final answers = parseConceptAnswers('Here:\n**1** | Yes\n7 | yes\nnonsense', pairs);
    expect(answers.single.same, isTrue);
    expect({answers.single.nameA, answers.single.nameB}, {pairs.first.a.norm, pairs.first.b.norm});
    expect(parseConceptAnswers('1. 1 | no\n2) no.', pairs).map((a) => a.same), [false, false]);
  });
}
