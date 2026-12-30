import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/graph/concept_extractor.dart';
import 'package:notes/graph/concept_model.dart';
import 'package:notes/graph/fact_extractor.dart';
import 'package:notes/models/canvas_models.dart';

import 'fact_writer_fake.dart';
import 'support/temp_dir.dart';

const _heap = 'A heap is a binary tree in which every parent is at least as large as its children.';
const _answer = 'C | Heap | concept | A tree with the largest element on top. | A heap is a binary tree\n'
    'C | Binary tree | concept | A tree with at most two children per node. | a binary tree in which every parent\n'
    'R | Heap | is a | Binary tree | A heap is a binary tree';

void main() {
  setUpAll(AppDatabase.initFfi);

  test('lines of the answer become concepts and relations; the rest is left out', () {
    final parsed = parseConcepts('''
Here they are:
1. C | Heap | Concept | A tree. | A heap is a tree
- **C** | Sorting | gadget | Putting things in order. | "sorting puts in order"
| C | Stack | term | Last in, first out. | a stack |
C | name | kind | one-sentence definition | quote
C | Too few | concept | parts
C | This is a whole sentence that no index of any book would ever list | concept | x | y
R | Heap | is_a | Tree | q
R | Heap | Is A | Tree | q
R | Heap | prerequisite | Tree | q
R | Heap | prerequisite of | Tree | q
R | Heap | frobnicates | Tree | q
R | from | relation | to | quote
''');
    expect(parsed.concepts.map((c) => (c.name, c.kind)), [('Heap', ConceptKind.concept), ('Sorting', ConceptKind.concept), ('Stack', ConceptKind.term)]);
    expect(parsed.concepts[1].quote, 'sorting puts in order');
    expect(parsed.relations.map((r) => (r.from, r.relation, r.to)), [
      ('Heap', ConceptRelation.isA, 'Tree'),
      ('Heap', ConceptRelation.isA, 'Tree'),
      ('Heap', ConceptRelation.requires, 'Tree'),
      ('Tree', ConceptRelation.requires, 'Heap'),
      ('Heap', ConceptRelation.relatedTo, 'Tree'),
    ]);
  });

  const pieces = <ConceptPiece>[
    (text: 'Sorting puts the things of a list in an order.', page: 0),
    (text: _heap, page: 1),
    (text: 'Heaps are used for priority queues.', page: 2),
  ];

  test('a quote must be in the window, misread letters aside, and gives its page', () {
    final finder = QuoteFinder(pieces);
    expect(finder.find('every parent is at least as large')?.page, 1);
    expect(finder.find('A hcap is a binarv tree')?.page, 1);
    expect(finder.find('used for priority queues')?.page, 2);
    expect(finder.find('a list in an order')?.page, 0);
    expect(finder.find('heaps were invented by Williams in 1964'), isNull);
    expect(finder.find('the'), isNull);
    expect(finder.find(''), isNull);
  });

  test('only what the text shows is kept, and relations only between concepts of the note', () {
    final kept = gateConcepts('n', [
      (
        pieces: pieces,
        answer: parseConcepts('''
$_answer
C | Fibonacci heap | concept | Invented. | Fibonacci heaps have amortised bounds
R | Heap | used for | Priority queue | Heaps are used for priority queues
R | Heap | related to | Dijkstra | Heaps are used for priority queues
R | Heap | is a | Heaps | Heaps are used for priority queues
'''),
      ),
    ]);
    expect(kept.mentions.map((m) => (m.name, m.page, m.definition.isEmpty)), [('Heap', 1, false), ('Binary tree', 1, false), ('Priority queue', 2, true)]);
    expect(kept.relations.map((r) => (r.from, r.kind, r.to, r.page)), [('Heap', ConceptRelation.isA, 'Binary tree', 1), ('Heap', ConceptRelation.usedFor, 'Priority queue', 2)]);
  });

  ({List<ConceptMention> mentions, List<ConceptRelationRow> relations}) gated(String text, String answer) => gateConcepts('n', [(pieces: [(text: text, page: 0)], answer: parseConcepts(answer))]);
  List<(String, ConceptRelation, String)> said(String text, String answer) => [for (final r in gated(text, answer).relations) (r.from, r.kind, r.to)];

  test('another name counts only when the text calls it so', () {
    const de = 'Abstand wird synonym auch als Entfernung, Kosten oder Gewicht bezeichnet.';
    final lines = [for (final other in ['Entfernung', 'Kosten', 'Gewicht']) 'A | Abstand | $other | $de'].join('\n');
    expect(said(de, lines), [for (final other in ['Entfernung', 'Kosten', 'Gewicht']) ('Abstand', ConceptRelation.alsoCalled, other)]);
    expect(gated(de, lines).mentions.map((m) => m.name), ['Abstand', 'Entfernung', 'Kosten', 'Gewicht']);
    for (final (text, a, b) in [
      ('The left subtree and the right subtree.', 'Left subtree', 'Right subtree'),
      ('Operations: insert, delete, search.', 'Delete', 'Search'),
      ('Link state protocols: IS-IS, OSPF.', 'IS-IS', 'OSPF'),
      ('Der linke Teilbaum und der rechte Teilbaum.', 'Linker Teilbaum', 'Rechter Teilbaum'),
    ]) {
      expect(said(text, 'A | $a | $b | $text'), isEmpty, reason: text);
    }
    const tree = 'A tree (German: Baum) has no cycle.';
    expect(said(tree, 'A | Tree | Baum | $tree'), [('Tree', ConceptRelation.alsoCalled, 'Baum')]);
  });

  test('an "is a" that the text means as another name is one; a stated kind stays', () {
    const edges = 'These are also known as edges but also sometimes arrows or arcs.';
    expect(said(edges, 'R | Edge | is a | Arrow | $edges'), [('Edge', ConceptRelation.alsoCalled, 'Arrow')]);
    const de = 'Eine Kante, auch Bogen genannt, verbindet zwei Knoten.';
    expect(said(de, 'R | Kante | is a | Bogen | $de'), [('Kante', ConceptRelation.alsoCalled, 'Bogen')]);
    const bst = 'BST, also called a sorted binary tree, is a binary tree.';
    expect(said(bst, 'R | BST | is a | Binary tree | $bst'), [('BST', ConceptRelation.isA, 'Binary tree')]);
  });

  test('"a X known as Y" says what Y is, not a second name for X', () {
    for (final (text, a, b) in [
      ('This is a partial differential equation known as the Hamilton–Jacobi–Bellman equation.', 'Partial differential equation', 'Hamilton–Jacobi–Bellman equation'),
      ('We get a second-order partial differential equation known as the HJB equation.', 'Partial differential equation', 'HJB equation'),
      ('Ein Verfahren, bekannt als Quicksort.', 'Verfahren', 'Quicksort'),
      ('Un algoritmo conocido como Quicksort.', 'Algoritmo', 'Quicksort'),
    ]) {
      expect(said(text, 'A | $a | $b | $text'), isEmpty, reason: text);
    }
    for (final (text, a, b) in [
      ('The Hamiltonian, known as the total energy.', 'Hamiltonian', 'Total energy'),
      ('A vertex, also known as a node.', 'Vertex', 'Node'),
      ('Ein Knoten, auch bekannt als Ecke.', 'Knoten', 'Ecke'),
      ('Un nodo, también conocido como vértice.', 'Nodo', 'Vértice'),
    ]) {
      expect(said(text, 'A | $a | $b | $text'), [(a, ConceptRelation.alsoCalled, b)], reason: text);
    }
    for (final (text, a, b) in [
      ('The HJB equation is referred to as a partial differential equation.', 'HJB equation', 'Partial differential equation'),
      ('Die Wurzel, bekannt als Knoten.', 'Wurzel', 'Knoten'),
      ('La raíz, conocida como nodo.', 'Raíz', 'Nodo'),
    ]) {
      expect(said(text, 'R | $a | is a | $b | $text'), [(a, ConceptRelation.isA, b)], reason: text);
    }
  });

  test('"or" alone joins two things, not two names', () {
    for (final (text, a, b) in [
      ('Choose Extract Min or Extract Max.', 'Extract Min', 'Extract Max'),
      ('Extract Min oder Extract Max.', 'Extract Min', 'Extract Max'),
      ('Extract Min ou Extract Max.', 'Extract Min', 'Extract Max'),
    ]) {
      expect(said(text, 'A | $a | $b | $text'), isEmpty, reason: text);
    }
    for (final (text, a, b) in [
      ('An edge, or sometimes an arc.', 'Edge', 'Arc'),
      ('Eine Kante oder auch Bogen.', 'Kante', 'Bogen'),
      ('Un arc ou encore une flèche.', 'Arc', 'Flèche'),
    ]) {
      expect(said(text, 'A | $a | $b | $text'), [(a, ConceptRelation.alsoCalled, b)], reason: text);
    }
  });

  test('words of naming make another name of any relation', () {
    for (final (text, kind, a, b) in [
      ('Dabei wird der Abstand synonym auch als Entfernung bezeichnet.', 'related to', 'Abstand', 'Entfernung'),
      ('Quicksort, sometimes called partition-exchange sort.', 'used for', 'Quicksort', 'partition-exchange sort'),
    ]) {
      expect(said(text, 'R | $a | $kind | $b | $text'), [(a, ConceptRelation.alsoCalled, b)], reason: text);
    }
    for (final (text, a, b) in [
      ('Heaps are sometimes also used for sorting.', 'Heap', 'Sorting'),
      ('Der Stapel wird auch als Puffer verwendet.', 'Stapel', 'Puffer'),
      ('A hash table needs a good hash function, also called a digest.', 'Hash table', 'digest'),
      ('A max-heap, or a min-heap, respectively (a.k.a. peek).', 'Heap', 'peek'),
      ('Heaps support peek, also known as find-max.', 'Heap', 'find-max'),
    ]) {
      expect(said(text, 'R | $a | used for | $b | $text'), [(a, ConceptRelation.usedFor, b)], reason: text);
    }
  });

  test('a line whose words give another name of something they do not name is left out', () {
    const also = 'also called an ordered or sorted binary tree';
    const text = 'A binary search tree (BST), $also, is a rooted binary tree.';
    const lines = 'C | Binary search tree (BST) | concept | | $text\nR | Binary search tree | is a | Ordered binary tree | $also\nR | Binary search tree | is a | Sorted binary tree | $also';
    expect(said(text, lines), isEmpty);
    const sort = 'For this reason, it is sometimes called partition-exchange sort.';
    expect(said('Quicksort divides. $sort', 'C | Quicksort | concept | | Quicksort divides\nR | Quicksort | used for | partition-exchange sort | $sort'), isEmpty);
    expect(said('Quicksort divides. $sort', 'C | Quicksort | concept | | Quicksort divides\nR | partition-exchange sort | used for | Quicksort | $sort'), isEmpty);
    const known = 'It is a method known as Quicksort.';
    expect(said('Sorting. $known', 'C | Sorting | concept | | Sorting\nC | Quicksort | concept | | $known\nR | Sorting | used for | Quicksort | $known'), hasLength(1));
  });

  test('an abbreviation is another name', () {
    for (final (text, a, b) in [
      ('Ein binärer Suchbaum, häufig abgekürzt als BST.', 'BST', 'Binärer Suchbaum'),
      ('The binary search tree, abbreviated BST.', 'Binary search tree', 'BST'),
      ('Ein Stapelspeicher (kurz Stack).', 'Stapelspeicher', 'Stack'),
    ]) {
      expect(said(text, 'R | $a | is a | $b | $text').map((r) => r.$2), [ConceptRelation.alsoCalled], reason: text);
    }
    for (final (text, a, b) in [
      ('Die Suche wird abgekürzt durch eine Heuristik.', 'Suche', 'Heuristik'),
      ('Der Stapel speichert kurz Werte.', 'Stapel', 'Werte'),
    ]) {
      expect(said(text, 'R | $a | used for | $b | $text'), [(a, ConceptRelation.usedFor, b)], reason: text);
    }
  });

  test('what the words deny is no relation, a contrast aside', () {
    const text = 'The Gale-Shapley algorithm is not a greedy algorithm.';
    expect(said(text, 'R | Gale-Shapley algorithm | related to | Greedy algorithm | $text'), isEmpty);
    expect(said(text, 'R | Gale-Shapley algorithm | contrasts with | Greedy algorithm | $text'), hasLength(1));
    const de = 'Ein Heap ist kein Suchbaum.';
    expect(said(de, 'R | Heap | is a | Suchbaum | $de'), isEmpty);
    const only = 'A heap is not only a tree.';
    expect(said(only, 'R | Heap | is a | Tree | $only'), [('Heap', ConceptRelation.isA, 'Tree')]);
  });

  test('two forms of one word, letters and running times are not related', () {
    for (final (text, a, b) in [
      ('Greedy-Algorithmen oder gierige Algorithmen: ein Greedy-Algorithmus wählt.', 'Greedy-Algorithmus', 'Greedy-Algorithmen'),
      ('Mergesort runs in O(n⋅log n).', 'Mergesort', 'O(n⋅log n)'),
      ('Insertion sort is O(n2) on a list.', 'Insertion sort', 'O(n2)'),
      ('The node n of a tree.', 'n', 'Tree'),
    ]) {
      expect(said(text, 'C | $a | concept | | $text\nR | $a | is a | $b | $text'), isEmpty, reason: text);
    }
    const c = 'C is a programming language.';
    expect(said(c, 'C | C | concept | | $c\nR | C | is a | Programming language | $c'), [('C', ConceptRelation.isA, 'Programming language')]);
    const bf = 'BF(t) is used for the AVL tree.';
    expect(said(bf, 'C | BF(t) | term | | $bf\nC | AVL tree | concept | | $bf\nR | BF(t) | used for | AVL tree | $bf'), hasLength(1));
  });

  test('every entry of a bracket that opens with a language is a name', () {
    const text = 'Tiefensuche (englisch depth-first search, DFS) ist ein Verfahren.';
    expect(said(text, 'R | DFS | is a | Tiefensuche | $text'), [('DFS', ConceptRelation.alsoCalled, 'Tiefensuche')]);
    const list = 'Ein Verfahren (etwa depth-first search, DFS) hilft.';
    expect(said(list, 'R | DFS | is a | Verfahren | $list'), [('DFS', ConceptRelation.isA, 'Verfahren')]);
  });

  test('"used for" and "requires" of the same two in one direction: "used for" stays', () {
    ConceptRelationRow row(ConceptRelation kind, String from, String to) => ConceptRelationRow(noteId: 'n', from: from, kind: kind, to: to, quote: 'push pop peek');
    final rows = [row(ConceptRelation.requires, 'push', 'Stack'), row(ConceptRelation.usedFor, 'push', 'Stack'), row(ConceptRelation.requires, 'Stack', 'push')];
    final checked = applyConceptChecks(rows, {for (final r in rows) r: ConceptVerdict.yes});
    expect(checked.relations, [rows[1], rows[2]]);
  });

  test('a relation word is never a name, and a doubled one is read as the second', () {
    final parsed = parseConcepts('R | Queue | is a | example of | Linear data structure | A queue is an example\n'
        'C | example of | concept | x | y\n'
        'R | Queue | is a | is a | q\n'
        'A | Queue | FIFO | a queue, also called FIFO');
    expect(parsed.concepts, isEmpty);
    expect(parsed.relations.map((r) => (r.from, r.relation, r.to)), [
      ('Queue', ConceptRelation.exampleOf, 'Linear data structure'),
      ('Queue', ConceptRelation.alsoCalled, 'FIFO'),
    ]);
  });

  test('"related to" needs both names in its words, no other relation and there are only so many', () {
    const text = 'Heap, stack, queue, list, tree and graph belong together. A heap is a tree. Dijkstra invented it.';
    const all = 'Heap, stack, queue, list, tree and graph belong together';
    final concepts = [for (final n in ['Heap', 'Stack', 'Queue', 'List', 'Tree', 'Graph', 'Dijkstra']) 'C | $n | concept | | $text'].join('\n');
    final kept = said(text, '$concepts\n'
        'R | Heap | related to | Tree | $all\n'
        'R | Heap | is a | Tree | A heap is a tree\n'
        'R | Heap | related to | Dijkstra | Dijkstra invented it\n'
        'R | Heap | related to | Stack | $all\n'
        'R | Heap | related to | Queue | $all\n'
        'R | Heap | related to | List | $all\n'
        'R | Heap | related to | Graph | $all\n'
        'R | Stack | related to | Queue | $all\n'
        'R | List | related to | Tree | $all');
    // (no more than three of them in all, as there is only one relation that says more)
    expect(kept.where((r) => r.$2 == ConceptRelation.relatedTo).map((r) => (r.$1, r.$3)), [('Heap', 'Stack'), ('Heap', 'Queue'), ('Heap', 'List')]);
    expect(kept.first, ('Heap', ConceptRelation.isA, 'Tree'));
  });

  test('the check turns a relation round, drops it, or leaves it as a connection only', () {
    ConceptRelationRow row(String from, ConceptRelation kind, String to) => ConceptRelationRow(noteId: 'n', from: from, kind: kind, to: to, quote: 'q');
    final rows = [
      row("Dijkstra's algorithm", ConceptRelation.usedFor, 'Priority queue'),
      row('BST', ConceptRelation.isA, 'Self-balancing BST'),
      row('Merge sort', ConceptRelation.partOf, 'Top-down merge sort'),
      row('Heap', ConceptRelation.isA, 'Tree'),
      row('Heap', ConceptRelation.contrastsWith, 'Stack'),
    ];
    final prompt = conceptCheckPrompt(rows.sublist(0, 4));
    expect(prompt.user, allOf(contains("1. Dijkstra's algorithm is used for Priority queue\nWords: \"q\""), contains('4. Heap is a Tree')));
    expect(prompt.system, contains('number | swapped'));
    final verdicts = parseConceptChecks('1 | swapped\n**2** | no\n4. yes\n9 | yes', 4);
    expect(verdicts, {0: ConceptVerdict.swapped, 1: ConceptVerdict.no, 3: ConceptVerdict.yes});
    final checked = applyConceptChecks(rows, {for (final e in verdicts.entries) rows[e.key]: e.value});
    expect(checked.relations.map((r) => (r.from, r.kind, r.to)), [
      ('Priority queue', ConceptRelation.usedFor, "Dijkstra's algorithm"),
      ('Merge sort', ConceptRelation.relatedTo, 'Top-down merge sort'),
      ('Heap', ConceptRelation.isA, 'Tree'),
      ('Heap', ConceptRelation.contrastsWith, 'Stack'),
    ]);
    expect((checked.turned, checked.dropped, checked.unanswered), (1, 1, 1));
    final there = [row('A thing', ConceptRelation.isA, 'B thing'), row('B thing', ConceptRelation.isA, 'A thing')];
    expect(applyConceptChecks(there, {there[0]: ConceptVerdict.yes, there[1]: ConceptVerdict.swapped}).relations, [there[0]]);
  });

  test('the checks of a note take no more than a request for every two windows, thirty lines at least', () {
    final rows = List.filled(100, const ConceptRelationRow(noteId: 'n', from: 'a', kind: ConceptRelation.isA, to: 'b'));
    expect(conceptCheckBatches(rows, 1).map((b) => b.length), [100]);
    expect(conceptCheckBatches(rows, 5).map((b) => b.length), [34, 34, 32]);
    expect(conceptCheckBatches(rows, 40).map((b) => b.length), [30, 30, 30, 10]);
    expect(conceptCheckBatches(const [], 3), isEmpty);
  });

  Future<(NoteRepository, String)> noteWith(String line) async {
    final dir = await Directory.systemTemp.createTemp('concepts_');
    addTearDown(() => deleteTree(dir));
    final repo = NoteRepository(await AppDatabase.open(path: '${dir.path}/n.db'));
    final id = await repo.createNote(title: 'Algorithms');
    await _write(repo, id, line);
    return (repo, id);
  }

  test('an unchanged note asks nothing; a cancelled or failed run keeps what was there', () async {
    final (repo, id) = await noteWith(_heap);
    final writer = FactWriter()..answer = (document) => document.startsWith('Statements:') ? '1 | yes' : _answer;
    final extractor = ConceptExtractor(repo, const LexicalEmbedder(), ai: factWriterService(writer));
    expect(await extractor.extract(id), 2);
    expect(await extractor.extract(id), 2);
    expect(writer.calls, 2, reason: 'the note, and the check of its relation');
    final read = await extractor.concepts.state(id);
    expect(await extractor.concepts.allRelations(), hasLength(1));

    await _write(repo, id, '$_heap Heaps are used for priority queues.');
    final cancel = AiCancel();
    writer.answer = (_) {
      cancel.cancel();
      return 'C | Priority queue | concept | A queue. | used for priority queues';
    };
    await extractor.extract(id, cancel: cancel);
    expect((await extractor.concepts.allMentions()).map((m) => m.name), ['Heap', 'Binary tree']);
    expect(await extractor.concepts.state(id), read);

    writer.answer = (_) => throw StateError('the service is down');
    await expectLater(extractor.extract(id), throwsStateError);
    writer.answer = (_) => 'Sorry, I cannot.';
    expect(await extractor.extract(id), 0);
    expect((await extractor.concepts.allMentions()).map((m) => m.name), ['Heap', 'Binary tree']);
    expect(await extractor.concepts.state(id), read);

    // (a check that fails keeps nothing of the note either)
    writer.answer = (document) => document.startsWith('Statements:') ? throw StateError('the service is down') : _answer;
    await expectLater(extractor.extract(id), throwsStateError);
    expect(await extractor.concepts.state(id), read);
  });
}

Future<void> _write(NoteRepository repo, String id, String line) async {
  final n = (await repo.loadNote(id))!;
  n.textBoxes[0] = [TextBoxWidgetModel(id: 'b', position: const Offset(10, 10), initialText: line)];
  await repo.saveNote(n);
}
