import 'package:flutter_test/flutter_test.dart';
import 'package:notes/graph/graph_model.dart';
import 'package:notes/review/study_material.dart';
import 'package:notes/review/topic_places.dart';

void main() {
  final unit = StudyUnit(id: 'u', noteId: 'n', title: 'Cells', fromPage: 0, toPage: 9, minutes: 30);

  GraphNode fact(String id, int cluster, int page) => GraphNode(id: id, kind: GraphNodeKind.fact, label: id, noteId: 'n', page: page, cluster: cluster, x: 0, y: 0, size: 1);
  GraphNode note(String id, int cluster) => GraphNode(id: id, kind: GraphNodeKind.note, label: id, noteId: 'n', cluster: cluster, x: 0, y: 0, size: 1);

  KeptGraph kept(int id, String mode, List<GraphNode> nodes) {
    final g = KnowledgeGraph(mode: mode, builtAt: DateTime(2026), nodes: nodes, edges: const [], clusters: [for (final c in {for (final n in nodes) n.cluster}) GraphCluster(c, 'Topic $c', 1)]);
    return (id: id, graph: g, places: TopicPlaces(g));
  }

  test('the graph whose topics cover most of the part wins', () {
    final few = kept(1, 'facts', [fact('a', 0, 1)]);
    final many = kept(2, 'facts', [fact('a', 0, 1), fact('b', 1, 2), fact('c', 1, 3), fact('far', 2, 15)]);
    expect(many.places.placesCovered(unit), 3, reason: 'the fact on page 15 is outside the part');
    expect(bestGraphFor([few, many], unit)?.id, 2);
    expect(bestGraphFor([many, few], unit, preferred: 1)?.id, 2, reason: 'the default graph only breaks ties');
  });

  test('a place that two topics have counts once', () {
    final g = kept(1, 'facts', [fact('a', 0, 1), fact('b', 1, 1)]);
    expect(g.places.placesCovered(unit), 1);
  });

  test('ties go to facts before notes, then to the default graph, then to the newest', () {
    final notes = kept(9, 'notes', [note('n1', 0)]);
    final factsOld = kept(3, 'facts', [fact('a', 0, 1)]);
    final factsNew = kept(4, 'facts', [fact('a', 0, 1)]);
    expect(bestGraphFor([notes, factsOld], unit, preferred: 9)?.id, 3, reason: 'facts before notes, even against the default graph');
    expect(bestGraphFor([factsOld, factsNew], unit, preferred: 3)?.id, 3);
    expect(bestGraphFor([factsOld, factsNew], unit)?.id, 4);
    expect(bestGraphFor([factsNew, factsOld], unit)?.id, 4, reason: 'the order of the list does not matter');
  });

  test('no graph with anything in the part gives none', () {
    expect(bestGraphFor([kept(1, 'facts', [fact('far', 0, 15)])], unit), isNull);
    expect(bestGraphFor(const [], unit), isNull);
  });
}
