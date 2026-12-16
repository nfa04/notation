import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/graph/graph_model.dart';
import 'package:notes/screens/graph_view.dart';

void main() {
  int? bruteForceHit(KnowledgeGraph g, Offset p, double scale) {
    int? best;
    var bestDistance = double.infinity;
    final pad = 8 / scale;
    for (var i = 0; i < g.nodes.length; i++) {
      final n = g.nodes[i];
      final d = (Offset(n.x, n.y) - p).distance;
      final reach = 5.0 * n.size + pad;
      if (d <= reach && d < bestDistance) {
        best = i;
        bestDistance = d;
      }
    }
    return best;
  }

  int? gridHit(KnowledgeGraph g, GraphSpatialGrid grid, Offset p, double scale) {
    final pad = 8 / scale;
    final candidates = grid.query(p.dx, p.dy, grid.maxNodeRadius + pad);
    int? best;
    var bestDistance = double.infinity;
    for (final i in candidates) {
      final n = g.nodes[i];
      final d = (Offset(n.x, n.y) - p).distance;
      final reach = 5.0 * n.size + pad;
      if (d <= reach && (d < bestDistance || (d == bestDistance && (best == null || i < best)))) {
        best = i;
        bestDistance = d;
      }
    }
    return best;
  }

  test('GraphSpatialGrid query returns a superset matching brute-force hits across 2,000 random nodes', () {
    final rng = math.Random(42);
    final nodes = <GraphNode>[
      for (var i = 0; i < 2000; i++)
        GraphNode(
          id: 'n$i',
          kind: GraphNodeKind.fact,
          label: 'Node $i',
          x: (rng.nextDouble() - 0.5) * 10000, // [-5000, 5000]
          y: (rng.nextDouble() - 0.5) * 10000,
          size: 0.5 + rng.nextDouble() * 3.5, // [0.5, 4.0]
        ),
    ];
    final graph = KnowledgeGraph(
      mode: 'facts',
      builtAt: DateTime(2026),
      nodes: nodes,
      edges: const [],
      clusters: const [],
    );

    final grid = GraphSpatialGrid(graph);
    final expectedMaxRadius = nodes.map((n) => 5.0 * n.size).reduce(math.max);
    expect(grid.maxNodeRadius, expectedMaxRadius);

    var totalCandidates = 0;
    const queryCount = 200;
    for (var q = 0; q < queryCount; q++) {
      // Mix random coordinates and points directly near random nodes (positive and negative).
      final Offset p;
      if (q < 100) {
        final target = nodes[rng.nextInt(nodes.length)];
        p = Offset(
          target.x + (rng.nextDouble() - 0.5) * 30,
          target.y + (rng.nextDouble() - 0.5) * 30,
        );
      } else {
        p = Offset(
          (rng.nextDouble() - 0.5) * 10000,
          (rng.nextDouble() - 0.5) * 10000,
        );
      }

      for (final scale in const [0.25, 1.0, 3.0]) {
        final pad = 8 / scale;
        final candidates = grid.query(p.dx, p.dy, grid.maxNodeRadius + pad);
        totalCandidates += candidates.length;

        // Every node within brute-force reach must appear in candidates.
        final candidateSet = candidates.toSet();
        for (var i = 0; i < nodes.length; i++) {
          final n = nodes[i];
          final d = (Offset(n.x, n.y) - p).distance;
          if (d <= 5.0 * n.size + pad) {
            expect(candidateSet.contains(i), isTrue, reason: 'missed node $i at (${n.x}, ${n.y}) for query $p');
          }
        }

        // Nearest hit must match brute force 100%.
        expect(gridHit(graph, grid, p, scale), bruteForceHit(graph, p, scale));
      }
    }

    // Average candidate count per query should be a tiny fraction of 2,000.
    expect(totalCandidates / (queryCount * 3), lessThan(80));
  });

  test('GraphSpatialGrid handles negative coordinates and cell boundaries cleanly', () {
    final nodes = [
      GraphNode(id: 'a', kind: GraphNodeKind.fact, label: 'A', x: -64.0, y: -64.0, size: 1.0),
      GraphNode(id: 'b', kind: GraphNodeKind.fact, label: 'B', x: -0.01, y: -0.01, size: 1.0),
      GraphNode(id: 'c', kind: GraphNodeKind.fact, label: 'C', x: 0.0, y: 0.0, size: 1.0),
      GraphNode(id: 'd', kind: GraphNodeKind.fact, label: 'D', x: 64.0, y: -128.0, size: 2.0),
    ];
    final graph = KnowledgeGraph(
      mode: 'facts',
      builtAt: DateTime(2026),
      nodes: nodes,
      edges: const [],
      clusters: const [],
    );
    final grid = GraphSpatialGrid(graph);

    expect(grid.query(-64.0, -64.0, 5.0), contains(0));
    expect(grid.query(0.0, 0.0, 1.0), containsAll([1, 2]));
    expect(grid.query(64.0, -128.0, 10.0), contains(3));
    expect(grid.query(500.0, 500.0, 20.0), isEmpty);
    expect(grid.query(0.0, 0.0, -1.0), isEmpty);
  });
}
