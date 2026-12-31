import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../graph/concept_model.dart';
import '../graph/graph_model.dart';
import 'repo_changes.dart';
import 'repo_write.dart';

/// [payload] without what the graph holds of the notes [notes] (their points, with the links to them and the topics they were alone in;
/// of concepts their places, names and definitions, and the words they state relations with); null: it holds nothing of them, or cannot
/// be read.
String? graphWithout(String payload, Set<String> notes) {
  if (notes.isEmpty) return null;
  final g = KnowledgeGraph.decode(payload);
  if (g == null) return null;
  bool holds(GraphNode n) => n.places.isEmpty ? notes.contains(n.noteId ?? n.id) : n.places.any((p) => notes.contains(p.noteId));
  if (!g.nodes.any(holds) && !g.edges.any((e) => e.relations.any((r) => r.evidence.any((s) => notes.contains(s.noteId))))) return null;
  final kept = <int, int>{};
  final nodes = <GraphNode>[];
  final gone = <String>{}; // names that go
  final next = [for (final n in g.nodes) n.places.isEmpty ? (notes.contains(n.noteId ?? n.id) ? null : n) : _without(n, notes)];
  // (a topic's own node goes with the last of its members)
  final lived = {for (final n in next) if (n != null && n.kind != GraphNodeKind.topic) n.cluster};
  for (final (i, n) in next.indexed) {
    if (n != null && n.kind == GraphNodeKind.topic && !lived.contains(n.cluster)) next[i] = null;
  }
  for (final (i, n) in g.nodes.indexed) {
    final left = next[i];
    if (!identical(left, n)) gone.addAll([n.label, ...n.aliases]);
    if (left == null) continue;
    kept[i] = nodes.length;
    nodes.add(left);
  }
  final left = {for (final n in nodes) if (n.kind != GraphNodeKind.topic) ...[n.label.toLowerCase(), for (final a in n.aliases) a.toLowerCase()]};
  final hidden = {for (final name in gone) if (!left.contains(name.toLowerCase())) name.toLowerCase()};
  final topics = <int, int>{};
  final clusters = <GraphCluster>[];
  for (final (i, c) in g.clusters.indexed) {
    final members = [for (final n in nodes) if (n.cluster == i && n.kind != GraphNodeKind.topic) n];
    final size = nodes.where((n) => n.cluster == i).length;
    if (size == 0) continue;
    // (a topic that was named after what is gone takes the name of its biggest point)
    var label = c.label;
    if (hidden.contains(label.toLowerCase())) label = members.isEmpty ? '#${clusters.length + 1}' : members.reduce((a, b) => b.size > a.size ? b : a).label;
    topics[i] = clusters.length;
    clusters.add(GraphCluster(clusters.length, label, size, named: c.named && label == c.label, theme: c.theme));
  }
  for (final (i, n) in nodes.indexed) {
    n.cluster = topics[n.cluster] ?? -1;
    if (n.kind == GraphNodeKind.topic && n.cluster >= 0 && n.label != clusters[n.cluster].label) {
      nodes[i] = GraphNode(id: n.id, kind: n.kind, label: clusters[n.cluster].label, cluster: n.cluster, x: n.x, y: n.y, size: n.size);
    }
  }
  final edges = <GraphEdge>[];
  for (final e in g.edges) {
    if (!kept.containsKey(e.a) || !kept.containsKey(e.b)) continue;
    final relations = [
      for (final r in e.relations)
        if (r.evidence.any((s) => !notes.contains(s.noteId))) GraphRelation(r.kind, reversed: r.reversed, evidence: [for (final s in r.evidence) if (!notes.contains(s.noteId)) s]),
    ];
    // (a line that was only what a locked note states goes with it)
    if (e.kind == GraphEdgeKind.relation && relations.isEmpty) continue;
    edges.add(GraphEdge(kept[e.a]!, kept[e.b]!, e.weight, e.kind, relations));
  }
  return KnowledgeGraph(mode: g.mode, builtAt: g.builtAt, embedder: g.embedder, nodes: nodes, edges: edges, clusters: clusters).encode();
}

/// The concept [n] as the notes other than [notes] have it (the same node when none of them mentions it), or null when nothing is left.
GraphNode? _without(GraphNode n, Set<String> notes) {
  if (!n.places.any((p) => notes.contains(p.noteId))) return n;
  final places = [for (final p in n.places) if (!notes.contains(p.noteId)) p];
  if (places.isEmpty) return null;
  final names = <String, int>{};
  for (final p in places) {
    final name = splitAcronym(p.name).base;
    names[name] = (names[name] ?? 0) + 1;
  }
  final label = names.keys.any((x) => x.toLowerCase() == n.label.toLowerCase()) ? n.label : names.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  final main = places.where((p) => p.definition.isNotEmpty && p.definition == n.detail).firstOrNull ?? places.where((p) => p.definition.isNotEmpty).firstOrNull ?? places.first;
  return GraphNode(id: n.id, kind: n.kind, label: label, detail: main.definition, noteId: main.noteId, page: main.page, tag: n.tag, cluster: n.cluster, x: n.x, y: n.y, size: n.size, places: places, scope: n.scope);
}

/// The settings that say what each kept graph was made of, one a graph (see `GraphSources`): note -> its stamp and the hash of its text.
const graphSourcesPrefix = 'graph_from:';

/// Takes the hash of the text of [notes] out of what the graphs were made of. A locked note is out of its graphs already, so its entry
/// goes; with [gone] (a note deleted for good) it stays listed with no hash, so that the graph still counts it as gone.
Future<void> forgetGraphSources(DatabaseExecutor db, Set<String> notes, {bool gone = false}) async {
  final rows = await db.query('settings', columns: ['key', 'value'], where: 'substr(key, 1, ?) = ?', whereArgs: [graphSourcesPrefix.length, graphSourcesPrefix]);
  for (final r in rows) {
    Map<String, Object?> record;
    Map<String, Object?> listed;
    try {
      record = (jsonDecode(r['value'] as String) as Map).cast<String, Object?>();
      listed = (record['notes'] as Map).cast<String, Object?>();
    } catch (_) {
      continue;
    }
    if (!notes.any(listed.containsKey)) continue;
    for (final id in notes) {
      if (!listed.containsKey(id)) continue;
      if (gone) {
        listed[id] = ['', 0];
      } else {
        listed.remove(id);
      }
    }
    await db.update('settings', {'value': jsonEncode(record)}, where: 'key = ?', whereArgs: [r['key']]);
  }
}

/// Takes what the saved graphs and their earlier versions hold of the notes [notes] out of them. A graph that changed counts as made
/// again, so that the other devices take it.
Future<void> scrubGraphs(Database db, Set<String> notes) async {
  final tables = {for (final r in await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'")) r['name'] as String};
  final changed = <String>[];
  if (tables.contains('settings')) await forgetGraphSources(db, notes);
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
  if (changed.isNotEmpty) db.tellWritten((changes) => changes.add(RepoKind.graph, changed));
}
