import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/ai_service.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/graph/concept_extractor.dart';
import 'package:notes/graph/concept_model.dart';
import 'package:notes/graph/concept_names.dart';
import 'package:notes/graph/fact_extractor.dart';
import 'package:notation_content/models/canvas_models.dart';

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
    final checked = applyConceptChecks(rows, {for (final r in rows) r: ConceptVerdict.same});
    expect(checked.relations, [rows[1], rows[2]]);
  });

  test('nothing is a mere concept or a whole field, but it may be part of one', () {
    const text = 'A heap is a concept of computer science. Der binäre Suchbaum ist Teil der Informatik.';
    String line(String a, String kind, String b) => 'C | $a | concept | | $text\nC | $b | concept | | $text\nR | $a | $kind | $b | $text';
    expect(said(text, line('Heap', 'is a', 'Concept')), isEmpty);
    expect(said(text, line('Heap', 'example of', 'Computer science')), isEmpty);
    expect(said(text, line('Suchbaum', 'part of', 'Informatik')), hasLength(1));
  });

  test('running times are notation, a function is no example, a name with a bracket or an operation is neither', () {
    for (final name in ['Θ(|V|^2)', '𝒪(|E|⋅(log', '𝒪(', 'log(n)']) {
      expect(isNotation(name), isTrue, reason: name);
    }
    for (final name in ['BF(t)', 'f(n)']) {
      expect((isNotation(name), isFunction(name)), (false, true), reason: name);
    }
    for (final name in ['Binary search tree (BST)', 'Distanz (Attribute)', 'merge()', 'extract_max()', 'pop()', 'Set (mathematics)']) {
      expect((isNotation(name), isFunction(name)), (false, false), reason: name);
    }
    const text = 'Ein Knoten t mit BF(t)=0 wird als höhengleich bezeichnet. Die AVL-Bedingung verlangt BF(t).';
    String line(String a, String kind, String b) => 'C | $a | concept | | $text\nC | $b | concept | | $text\nR | $a | $kind | $b | $text';
    expect(said(text, line('BF(t)', 'example of', 'höhengleich')), isEmpty);
    expect(said(text, line('AVL-Bedingung', 'requires', 'BF(t)')), hasLength(1));
  });

  test('"a special case of" and the like make "is a" of whatever was written', () {
    for (final (text, a, kind, b, want) in [
      ('A greedy algorithm is a special case of a dynamic programming algorithm.', 'Greedy algorithm', 'part of', 'dynamic programming algorithm', ConceptRelation.isA),
      ('Stacks and queues can be implemented as particular kinds of priority queues.', 'Stack', 'used for', 'Priority queue', ConceptRelation.isA),
      ('It is an instance of the more general idea of best-first search.', "Dijkstra's algorithm", 'used for', 'best-first search', ConceptRelation.isA),
      ('Ein AVL-Baum ist eine Art von Suchbaum.', 'AVL-Baum', 'part of', 'Suchbaum', ConceptRelation.isA),
      ('Queues are a kind of list.', 'Queue', 'example of', 'List', ConceptRelation.exampleOf),
      ('The data comes in the form of a list to the queue.', 'Queue', 'used for', 'List', ConceptRelation.usedFor),
      ('Every type of list is stored by the queue.', 'Queue', 'used for', 'List', ConceptRelation.usedFor),
    ]) {
      expect(said(text, 'C | $a | concept | | $text\nC | $b | concept | | $text\nR | $a | $kind | $b | $text'), [(a, want, b)], reason: text);
    }
    const back = 'A greedy algorithm is a special case of a dynamic programming algorithm.';
    expect(said(back, 'R | dynamic programming algorithm | used for | Greedy algorithm | $back'), [('Greedy algorithm', ConceptRelation.isA, 'dynamic programming algorithm')]);
    const variants = 'self-balancing variants of BSTs are introduced';
    expect(said(variants, 'C | Binary search tree (BST) | concept | | $variants\nC | Self-balancing binary search tree | concept | | $variants\nR | Self-balancing binary search tree | part of | Binary search tree (BST) | $variants'),
        [('Self-balancing binary search tree', ConceptRelation.isA, 'Binary search tree (BST)')]);
  });

  test('what is given as an example is not what the other is an example of', () {
    const edge = 'A graph may associate to each edge some edge value, such as a symbolic label or a numeric attribute (cost, capacity, length, etc.).';
    expect(said(edge, 'R | Edge | example of | Length | $edge'), isEmpty);
    const stack = 'A stack may be implemented as, for example, a singly linked list with a pointer to the top element.';
    expect(said(stack, 'R | Stack | example of | Singly linked list | $stack'), isEmpty);
    const turned = 'They sort with a method, for example Quicksort.';
    expect(said(turned, 'R | method | example of | Quicksort | $turned'), [('Quicksort', ConceptRelation.isA, 'method')]);
    const right = 'Lists and queues are abstract data types, for example the queue.';
    expect(said(right, 'R | Queue | example of | Abstract data type | $right'), [('Queue', ConceptRelation.exampleOf, 'Abstract data type')]);
  });

  ConceptRelationRow quoted(String from, ConceptRelation kind, String to, String quote) => ConceptRelationRow(noteId: 'n', from: from, kind: kind, to: to, quote: quote);
  List<ConceptRelation> after(List<ConceptRelationRow> rows) => [for (final r in demoteUnsaid(rows).relations) r.kind];

  test('"part of" and "example of" stay only where a word says so', () {
    for (final (from, kind, to, quote) in [
      ('Stack pointer', ConceptRelation.partOf, 'Stack', 'The stack pointer is part of every stack'),
      ('Merge', ConceptRelation.partOf, 'Merge sort', 'Merge sort consists of splitting and merging'),
      ('Liste', ConceptRelation.partOf, 'Quicksort', 'Quicksort arbeitet mit zwei Teillisten der Liste'),
      ('Nœud', ConceptRelation.partOf, 'Arbre', 'Un arbre comprend au moins un nœud'),
      ('Hashing', ConceptRelation.exampleOf, 'Trade-off', 'Hashing is an example of a trade-off'),
      ('Heap', ConceptRelation.exampleOf, 'Baum', 'Bäume, zum Beispiel ein Heap'),
      ('Pila', ConceptRelation.exampleOf, 'Estructura', 'Un ejemplo de estructura es la pila'),
      ('Stack', ConceptRelation.exampleOf, 'Priority queue', 'Stacks can be implemented as particular kinds of priority queues'),
    ]) {
      expect(after([quoted(from, kind, to, quote)]), [kind], reason: quote);
    }
    for (final (from, kind, to, quote) in [
      ('Buffer', ConceptRelation.partOf, 'Merge sort', 'Merge sort copies the buffer'),
      ('Schlange', ConceptRelation.partOf, 'enqueue', 'enqueue zum Hinzufügen eines Objekts'),
      ('Edge', ConceptRelation.exampleOf, 'Length', 'each edge has a length'),
      // (the word is in a name)
      ('Mitotic phase', ConceptRelation.partOf, 'Cell cycle', 'The cell cycle and the mitotic phase'),
      ('Teile und herrsche', ConceptRelation.partOf, 'Mergesort', 'Mergesort folgt Teile und herrsche'),
    ]) {
      expect(after([quoted(from, kind, to, quote)]), [ConceptRelation.relatedTo], reason: quote);
    }
    // (what the look made "is a" is left alone)
    final kind = quoted('Heap', ConceptRelation.partOf, 'Tree', 'a heap, a tree');
    expect(after(applyConceptChecks([kind], {kind: ConceptVerdict.kind}).relations), [ConceptRelation.isA]);
  });

  test('a demoted relation keeps to the limits of "related to" and goes before the others', () {
    final ordinary = [for (final to in ['B', 'C', 'D']) quoted('Heap', ConceptRelation.relatedTo, to, 'q')];
    final demoted = quoted('Heap', ConceptRelation.partOf, 'E', 'q');
    final out = demoteUnsaid([...ordinary, demoted]);
    expect(out.made, 1);
    expect(out.relations.map((r) => r.to), ['B', 'C', 'E']);
    // (none where the two have another relation)
    expect(after([quoted('Heap', ConceptRelation.isA, 'Tree', 'q'), quoted('Heap', ConceptRelation.partOf, 'Tree', 'q')]), [ConceptRelation.isA]);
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

  ConceptRelationRow checkRow(String from, ConceptRelation kind, String to) => ConceptRelationRow(noteId: 'n', from: from, kind: kind, to: to, quote: 'q');

  test('the check chooses among statements, the one that was read first', () {
    final rows = [
      checkRow("Dijkstra's algorithm", ConceptRelation.usedFor, 'Priority queue'),
      checkRow('BST', ConceptRelation.isA, 'Self-balancing BST'),
      checkRow('Merge sort', ConceptRelation.partOf, 'Top-down merge sort'),
      checkRow('Heap', ConceptRelation.isA, 'Tree'),
      checkRow('Heap', ConceptRelation.contrastsWith, 'Stack'),
    ];
    final prompt = conceptCheckPrompt(rows.sublist(0, 4));
    expect(prompt.user, startsWith('Words and statements:\n1. Words: "q"\nA. Dijkstra\'s algorithm is used for Priority queue\nB. Priority queue is used for Dijkstra\'s algorithm\nC. none of these\n\n2. Words:'));
    expect(prompt.user, contains('C. BST and Self-balancing BST are two names of the same thing\nD. none of these'));
    expect(prompt.user, contains('C. Merge sort is a kind of Top-down merge sort\nD. none of these'));
    expect(prompt.system, contains('number | letter'));
    // (a letter that was not offered is no answer)
    expect(parseConceptChecks('1 | D\n1. b\n2: c\n**3** | C\n4 | A\n9 | A', rows.sublist(0, 4)), {0: ConceptVerdict.turned, 1: ConceptVerdict.none, 2: ConceptVerdict.kind, 3: ConceptVerdict.same});
    final checked = applyConceptChecks(rows, {rows[0]: ConceptVerdict.turned, rows[1]: ConceptVerdict.none, rows[2]: ConceptVerdict.kind});
    expect(checked.relations.map((r) => (r.from, r.kind, r.to)), [
      ('Priority queue', ConceptRelation.usedFor, "Dijkstra's algorithm"),
      ('Merge sort', ConceptRelation.isA, 'Top-down merge sort'),
      ('Heap', ConceptRelation.relatedTo, 'Tree'),
      ('Heap', ConceptRelation.contrastsWith, 'Stack'),
    ]);
    expect((checked.turned, checked.madeIsA, checked.dropped, checked.unanswered), (1, 1, 1, 1));
    final there = [checkRow('A thing', ConceptRelation.isA, 'B thing'), checkRow('B thing', ConceptRelation.isA, 'A thing'), checkRow('A thing', ConceptRelation.partOf, 'B thing')];
    expect(applyConceptChecks(there, {there[0]: ConceptVerdict.same, there[1]: ConceptVerdict.turned, there[2]: ConceptVerdict.kind}).relations, [there[0]]);
  });

  test('the checks of a note take no more requests than it has windows, ten lines at least', () {
    final rows = List.filled(100, const ConceptRelationRow(noteId: 'n', from: 'a', kind: ConceptRelation.isA, to: 'b'));
    expect(conceptCheckBatches(rows, 1).map((b) => b.length), [100]);
    expect(conceptCheckBatches(rows, 3).map((b) => b.length), [34, 34, 32]);
    expect(conceptCheckBatches(rows, 40).map((b) => b.length), List.filled(10, 10));
    expect(conceptCheckBatches(const [], 3), isEmpty);
  });

  test('what is listed after "such as" is a kind of what stands before it', () {
    const trees = 'Various height-balanced binary search trees such as AVL trees, Treaps, and red–black trees were introduced.';
    expect(said(trees, 'R | Treaps | part of | height-balanced binary search trees | $trees'), [('Treaps', ConceptRelation.isA, 'height-balanced binary search trees')]);
    // (the wrong way round is turned, and not kept twice)
    const back = 'R | height-balanced binary search trees | used for | Treaps | ';
    expect(said(trees, '$back$trees'), [('Treaps', ConceptRelation.isA, 'height-balanced binary search trees')]);
    expect(said(trees, 'R | Treaps | part of | height-balanced binary search trees | $trees\n$back$trees'), hasLength(1));
    const heaps = 'Variants of the basic heap data structure such as pairing heaps';
    expect(said(heaps, 'C | Heap | concept | | $heaps\nC | Pairing heap | concept | | $heaps\nR | Pairing heap | used for | Heap | $heaps'), [('Pairing heap', ConceptRelation.isA, 'Heap')]);
    const edge = 'A graph may associate to each edge some edge value, such as a symbolic label.';
    expect(said(edge, 'R | Symbolic label | part of | Edge | $edge'), [('Symbolic label', ConceptRelation.partOf, 'Edge')]);
  });

  test('the plural of an abbreviation is its concept', () {
    const text = 'A binary search tree (BST) is a tree. BSTs can be used for dynamic sets.';
    final kept = gated(text, 'C | Binary search tree (BST) | concept | | A binary search tree (BST) is a tree\nC | BSTs | concept | | BSTs can be used\nC | Dynamic set | concept | | used for dynamic sets\nR | BSTs | used for | Dynamic set | BSTs can be used for dynamic sets');
    expect(kept.mentions.map((m) => m.name).toSet(), {'Binary search tree (BST)', 'Dynamic set'});
    expect(kept.relations.single.from, 'Binary search tree (BST)');
    const said = 'A binary search tree (BST) is a tree';
    final apart = gated(text, 'C | Binary search tree | concept | | $said\nC | BST | concept | | $said\nC | BSTs | concept | | BSTs can be used\nA | Binary search tree | BST | $said\nR | BSTs | is a | Binary search tree | BSTs can be used');
    expect(apart.mentions.map((m) => m.name).toSet(), {'Binary search tree', 'BST'});
    expect(apart.relations.map((r) => r.kind), [ConceptRelation.alsoCalled]);
  });

  test('what "a X" is called in a relative clause is no second name of X', () {
    const text = 'Dafür wird ein Verfahren verwendet, das als Teilen oder auch Partitionieren bezeichnet wird.';
    expect(said(text, 'A | Verfahren | Partitionieren | $text'), isEmpty);
    expect(said(text, 'A | Teilen | Partitionieren | $text'), hasLength(1));
    for (final (line, a, b) in [
      ('A vertex, also known as a node.', 'Vertex', 'Node'),
      ('Eine Kante, die auch Bogen genannt wird.', 'Kante', 'Bogen'),
      ('A vertex, which is also called a node.', 'Vertex', 'Node'),
      ('Un nœud, qui est aussi appelé sommet.', 'Nœud', 'Sommet'),
    ]) {
      expect(said(line, 'A | $a | $b | $line'), hasLength(1), reason: line);
    }
    const plain = 'A vertex, which is called a node.';
    expect(said(plain, 'A | Vertex | Node | $plain'), isEmpty);
  });

  Future<(NoteRepository, String)> noteWith(String line) async {
    final dir = await Directory.systemTemp.createTemp('concepts_');
    addTearDown(() => deleteTree(dir));
    final repo = NoteRepository(await AppDatabase.open(path: '${dir.path}/n.db'));
    final id = await repo.createNote(title: 'Algorithms');
    await _write(repo, id, line);
    return (repo, id);
  }

  // the same relation again and again, as a small model does
  final circles = '$_answer\n${List.filled(100, 'R | Heap | is a | Binary tree | A heap is a binary tree').join('\n')}';

  test('an answer has run away after so many lines that say nothing new', () {
    final watch = RunawayWatch();
    final again = List.filled(RunawayWatch.most - 1, 'C | heap | term | Said again. | q').join('\n');
    // (lines that are not of the form count neither way, and neither does a line that is not finished)
    expect(watch.see('$_answer\nSome words.\n\n$again\nC | Heap | concept | Once more. | q'), isFalse);
    expect(watch.see('$_answer\nSome words.\n\n$again\nC | Heap | concept | Once more. | q\nC | Hea'), isTrue);
    expect(watch.answer, '$_answer\nSome words.\n\n$again\nC | Heap | concept | Once more. | q\n');
    // (another try begins from the beginning)
    final second = RunawayWatch();
    expect(second.see('$_answer\n$again\n'), isFalse);
    expect(second.see('C | Heap | concept | A tree. | q\n'), isFalse);
    expect(second.see('C | Heap | concept | A tree. | q\n$again\n'), isFalse);
    // (lines the parser makes nothing of repeat by their words)
    String junk(int n) => 'A | Heap | related to | $n | q\n';
    expect(RunawayWatch().see([for (var i = 0; i < 60; i++) junk(i)].join()), isFalse);
    expect(RunawayWatch().see(junk(0) * (RunawayWatch.most + 1)), isTrue);
    // (the other way round and another relation are new)
    final names = [for (var i = 0; i < 30; i++) 'N$i'];
    expect(RunawayWatch().see([for (final a in names) 'R | $a | is a | Tree | q', for (final a in names) 'R | Tree | is a | $a | q', for (final a in names) 'R | $a | part of | Tree | q', ''].join('\n')), isFalse);
  });

  test('a runaway answer is ended, used and not asked again', () async {
    final writer = _Streams((_) => circles);
    final (repo, id) = await noteWith(_heap);
    final extractor = ConceptExtractor(repo, const LexicalEmbedder(), ai: AiService(providers: [writer]));
    final cancel = AiCancel();
    expect(await extractor.extract(id, cancel: cancel), 2);
    expect(writer.reads, 1);
    // (the two concepts, the relation, and the lines that repeat it)
    expect(writer.written.first, 3 + RunawayWatch.most);
    expect(cancel.cancelled, isFalse);
    expect(await extractor.concepts.allRelations(), hasLength(1));
    expect(extractor.unreadWindows, 0);
  });

  test('a long answer that says new things is not ended, and one cut off is still asked again', () async {
    final long = '$_answer\n${[for (var i = 0; i < 100; i++) 'C | Thing $i | concept | | not in the text'].join('\n')}';
    for (final (cut, reads) in [(false, 1), (true, 2)]) {
      final writer = _Streams((_) => long, cut: cut);
      final (repo, id) = await noteWith(_heap);
      final extractor = ConceptExtractor(repo, const LexicalEmbedder(), ai: AiService(providers: [writer]));
      expect(await extractor.extract(id), 2);
      expect(writer.reads, reads);
      expect(writer.written.first, 103);
    }
  });

  test('a second try that runs away is ended too', () async {
    var tries = 0;
    final writer = _Streams((_) => tries++ == 0 ? _answer : circles, cut: true);
    final (repo, id) = await noteWith(_heap);
    final extractor = ConceptExtractor(repo, const LexicalEmbedder(), ai: AiService(providers: [writer]));
    expect(await extractor.extract(id), 2);
    expect(writer.written.take(2), [3, 3 + RunawayWatch.most]);
  });

  test('the person\'s cancel ends the reading at once', () async {
    final cancel = AiCancel();
    final writer = _Streams((_) => circles, afterLine: (n) {
      if (n == 2) cancel.cancel();
    });
    final (repo, id) = await noteWith(_heap);
    final extractor = ConceptExtractor(repo, const LexicalEmbedder(), ai: AiService(providers: [writer]));
    expect(await extractor.extract(id, cancel: cancel), 0);
    expect(writer.written, [2]);
    expect(await extractor.concepts.state(id), isNull);
  });

  test('a provider that gives no text before the end is read as before', () async {
    final writer = FactWriter()..answer = (document) => document.startsWith('Words and statements:') ? '1 | A' : circles;
    final (repo, id) = await noteWith(_heap);
    final extractor = ConceptExtractor(repo, const LexicalEmbedder(), ai: factWriterService(writer));
    expect(await extractor.extract(id), 2);
    expect(writer.calls, 2, reason: 'the note, and the check of its relation');
    expect(await extractor.concepts.allRelations(), hasLength(1));
  });

  test('an unchanged note asks nothing; a cancelled or failed run keeps what was there', () async {
    final (repo, id) = await noteWith(_heap);
    final writer = FactWriter()..answer = (document) => document.startsWith('Words and statements:') ? '1 | A' : _answer;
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
    writer.answer = (document) => document.startsWith('Words and statements:') ? throw StateError('the service is down') : _answer;
    await expectLater(extractor.extract(id), throwsStateError);
    expect(await extractor.concepts.state(id), read);
  });
}

/// A model that writes its answer line by line, tells of each as the providers do and stops when asked to. [cut]: every answer to the
/// reading of a window that is not stopped has reached its limit.
class _Streams extends FactWriter {
  _Streams(this.text, {this.cut = false, this.afterLine});
  final String Function(String document) text;
  final bool cut;
  final void Function(int lines)? afterLine;

  /// How often a window was read, and how many lines were written each time.
  int get reads => written.length;
  final written = <int>[];

  @override
  Future<String> complete(AiPrompt prompt, {int maxTokens = 256, void Function(String partial)? onPartial, AiCancel? cancel}) async {
    if (prompt.user.startsWith('Words and statements:')) return '1 | A';
    var said = '';
    var lines = 0;
    for (final line in text(prompt.user).split('\n')) {
      if (cancel?.cancelled ?? false) break;
      said += '$line\n';
      lines++;
      onPartial?.call(said);
      afterLine?.call(lines);
    }
    written.add(lines);
    if (cut && !(cancel?.cancelled ?? false)) cancel?.cutOff = true;
    return said.trim();
  }
}

Future<void> _write(NoteRepository repo, String id, String line) async {
  final n = (await repo.loadNote(id))!;
  n.textBoxes[0] = [TextBoxWidgetModel(id: 'b', position: const Offset(10, 10), initialText: line)];
  await repo.saveNote(n);
}
