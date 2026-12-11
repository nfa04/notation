import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../graph/graph_model.dart';
import 'repo_changes.dart';

/// [payload] without what the graph holds of the notes [notes] (their points, with the links to them and the topics they were alone in);
/// null: it holds nothing of them, or cannot be read.
String? graphWithout(String payload, Set<String> notes) {
  if (notes.isEmpty) return null;
  final g = KnowledgeGraph.decode(payload);
  if (g == null || !g.nodes.any((n) => notes.contains(n.noteId ?? n.id))) return null;
  final kept = <int, int>{};
  final nodes = <GraphNode>[];
  for (final (i, n) in g.nodes.indexed) {
    if (notes.contains(n.noteId ?? n.id)) continue;
    kept[i] = nodes.length;
    nodes.add(n);
  }
  final topics = <int, int>{};
  final clusters = <GraphCluster>[];
  for (final (i, c) in g.clusters.indexed) {
    final size = nodes.where((n) => n.cluster == i).length;
    if (size == 0) continue;
    topics[i] = clusters.length;
    clusters.add(GraphCluster(clusters.length, c.label, size, named: c.named));
  }
  for (final n in nodes) {
    n.cluster = topics[n.cluster] ?? -1;
  }
  return KnowledgeGraph(
    mode: g.mode,
    builtAt: g.builtAt,
    embedder: g.embedder,
    nodes: nodes,
    edges: [
      for (final e in g.edges)
        if (kept.containsKey(e.a) && kept.containsKey(e.b)) GraphEdge(kept[e.a]!, kept[e.b]!, e.weight, e.kind),
    ],
    clusters: clusters,
  ).encode();
}

/// Takes what the saved graphs and their earlier versions hold of the notes [notes] out of them. A graph that changed counts as made
/// again, so that the other devices take it.
Future<void> scrubGraphs(Database db, Set<String> notes) async {
  final tables = {for (final r in await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'")) r['name'] as String};
  final changed = <String>[];
  if (tables.contains('saved_graphs')) {
    for (final r in await db.query('saved_graphs')) {
      final next = graphWithout(r['payload'] as String, notes);
      if (next == null) continue;
      final now = DateTime.now().millisecondsSinceEpoch, was = r['updated_at'] as int;
      await db.update('saved_graphs', {'payload': next, 'updated_at': now > was ? now : was + 1}, where: 'id = ?', whereArgs: [r['id']]);
      if (r['uid'] case final String uid) changed.add(uid);
    }
  }
  if (tables.contains('graph_versions')) {
    for (final r in await db.query('graph_versions', columns: ['id', 'payload'])) {
      final next = graphWithout(r['payload'] as String, notes);
      if (next != null) await db.update('graph_versions', {'payload': next, 'nodes': KnowledgeGraph.decode(next)!.nodes.length}, where: 'id = ?', whereArgs: [r['id']]);
    }
  }
  if (changed.isNotEmpty) RepoChanges.shared.announce(RepoKind.graph, changed);
}
