import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import '../data/learning_repository.dart' show LearningItem;
import 'graph_model.dart';

/// What the person changed in a graph, kept apart from the graph itself and laid over it when it is shown (see [applyGraphEdits]). The
/// graph that was made (or synced) is never changed, and what comes out here is never kept as a graph: it is made again from the two.
///
/// The edits are rows of `learning_items` in the group `g:<graph uid>`:
///
/// * `gnode` (id `u:...`, which is also the id of the node): a node of the person's own: `title`, `detail`, `note`, `page`, `topic`, `x`,
///   `y`, `into`.
/// * `gpatch`: what is changed on a node of the made graph: `a` (its anchor), `title`, `detail`, `del`, `into` (an anchor: merged into),
///   `topic` (a topic reference), `x`, `y`.
/// * `gedge`: `a`, `b` (anchors) and `off`: a link taken away (true) or added (false).
/// * `gtopic`: a topic of the person's own (id `u:...`: `name`, `into`, `x`, `y`), or what is changed on a made one (`a`, a topic
///   reference, then `name`, `del`, `into`, `x`, `y`).
///
/// A node of a made graph has no id that lasts (a fact's id is its row in the facts table when the graph was made), so an *anchor* says
/// which node was meant: `{t: note, n, title, d}`, `{t: fact, id, n, p, s, title}` (`s` the sentence) or `{t: own, id}`. A topic is
/// referred to as `{t: topic, m: [member keys], label}`, `{t: own, id}` or `{t: none}`.

/// A graph as it was made, and the name it goes by on every device: what edits are made against.
typedef GraphDoc = ({String uid, KnowledgeGraph raw});

/// The least share of words (fact) or members (topic) two things have in common to be taken for the same.
const graphAnchorLikeness = 0.6;

/// The least share of members for a topic whose name is the same: in a small topic one reworded fact takes a lot of the share.
const graphSameNameLikeness = 0.4;

/// The longest title and text that are kept, and the most members a topic is remembered by.
const graphEditTitleCap = 500;
const graphEditTextCap = 4000;
const graphEditMemberCap = 2000;

String capText(String s, int most) => s.length <= most ? s : s.substring(0, most);

/// [text] as it is compared: lower case, only letters and digits, one space between words.
String normaliseSentence(String text) => capText(text, graphEditTextCap).toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

/// A short hash that is the same on every device.
String graphHash(String text, [int length = 16]) => sha1.convert(utf8.encode(text)).toString().substring(0, length);

/// The anchor of a node of a made graph (not of a topic).
Map<String, Object?> anchorOfNode(GraphNode n) => n.kind == GraphNodeKind.note
    ? {'t': 'note', 'n': n.noteId ?? n.id, 'title': capText(n.label, graphEditTitleCap), 'd': capText(n.detail, graphEditTitleCap)}
    : {'t': 'fact', 'id': n.id, 'n': n.noteId ?? '', 'p': n.page, 's': capText(n.detail, graphEditTextCap), 'title': capText(n.label, graphEditTitleCap)};

/// What tells one anchor from another (null: not an anchor). The same for the same note or sentence, whatever the id was.
String? anchorKey(Object? a) {
  if (a is! Map) return null;
  final t = a['t'], n = a['n'], id = a['id'];
  if (t == 'own') return id is String ? id : null;
  if (t == 'note') return n is String ? 'n|$n' : null;
  if (t == 'fact') return n is String && a['s'] is String ? 'f|$n|${normaliseSentence(a['s'] as String)}' : null;
  return null;
}

/// The key a node is a member of a topic by.
String memberKey(GraphNode n) => graphHash(n.id.startsWith('u:') ? n.id : anchorKey(anchorOfNode(n))!, 10);

/// The reference to the made topic [cluster] of [raw].
Map<String, Object?> topicRefOf(KnowledgeGraph raw, int cluster) => {'t': 'topic', 'm': _members(raw, cluster), 'label': capText(raw.clusters[cluster].label, graphEditTitleCap)};

/// What tells one topic reference from another; null: not a reference to a made topic.
String? topicRefKey(Object? ref) => ref is Map && ref['t'] == 'topic' && ref['m'] is List ? (ref['m'] as List).join(',') : null;

bool _isMember(KnowledgeGraph g, GraphNode n) => n.kind != GraphNodeKind.topic && (g.mode == 'notes' || n.kind != GraphNodeKind.note);

/// The keys of the members of a made topic, sorted; of a very big topic only the least ones (the same ones on every device).
List<String> _members(KnowledgeGraph raw, int cluster) {
  final keys = {for (final n in raw.nodes) if (n.cluster == cluster && _isMember(raw, n)) memberKey(n)}.toList()..sort();
  return keys.length > graphEditMemberCap ? keys.sublist(0, graphEditMemberCap) : keys;
}

double _jaccard(Set<String> a, Set<String> b) {
  if (a.isEmpty || b.isEmpty) return 0;
  final common = a.intersection(b).length;
  return common / (a.length + b.length - common);
}

/// What an edit does, to say it.
enum GraphEditWhat { renamed, detail, deleted, merged, linked, unlinked, moved, placed, topicRenamed, topicDeleted, topicMerged }

/// Edits that name a node or topic the graph no longer has. Nothing of them is lost: attach them to another, make the node the
/// person's own, or discard them (see `GraphEditStore`).
class UnmatchedEdit {
  /// What tells the lost node or topic from the others (give the whole object back to the store).
  final String key;
  final bool isTopic;

  /// The anchor or topic reference as it was kept.
  final Map<String, Object?> anchor;

  /// What the lost node or topic was.
  final String title;
  final String detail;
  final String? noteId;
  final int? page;

  /// The new title and text an edit gave it, if one did.
  final String? newTitle;
  final String? newDetail;

  final List<String> rowIds;
  final Set<GraphEditWhat> what;

  const UnmatchedEdit({required this.key, required this.isTopic, required this.anchor, required this.title, this.detail = '', this.noteId, this.page, this.newTitle, this.newDetail, required this.rowIds, required this.what});
}

/// Something an edit took out of the picture, to bring back with `GraphEditStore.restore`.
class HiddenEdit {
  final String rowId;
  final GraphEditWhat what;

  /// The name of what is gone (for a link: both ends).
  final String title;

  const HiddenEdit(this.rowId, this.what, this.title);
}

/// A graph with the edits laid over it.
class GraphEditResult {
  /// What to show. The graph that was made itself when there are no edits.
  final KnowledgeGraph graph;

  final List<UnmatchedEdit> unmatched;
  final List<HiddenEdit> hidden;

  /// What each topic of [graph] goes by in the editing calls, by its number: `r<n>` a made one, `u:...` one of the person's own.
  final List<String> topicKeys;

  /// Which node of the made graph (or own node) each anchor was taken for ([anchorKey] to node id).
  final Map<String, String> nodeOfAnchor;

  /// Which topic each topic reference was taken for ([topicRefKey] to topic key).
  final Map<String, String> topicOfRef;

  const GraphEditResult(this.graph, {this.unmatched = const [], this.hidden = const [], this.topicKeys = const [], this.nodeOfAnchor = const {}, this.topicOfRef = const {}});

  /// How many edits (rows) no longer fit.
  int get unmatchedCount => {for (final u in unmatched) ...u.rowIds}.length;
}

String? _string(Object? v) => v is String ? v : null;
double? _double(Object? v) => v is num && v.isFinite ? v.toDouble() : null;

class _Lost {
  final bool topic;
  final Map anchor;
  final rows = <String>{};
  final what = <GraphEditWhat>{};
  String? title, detail;

  _Lost(this.topic, this.anchor);
}

/// Lays [rows] (the rows of one graph's group) over [raw]. Pure: the same input gives the same result, and neither is changed.
GraphEditResult applyGraphEdits(KnowledgeGraph raw, Iterable<LearningItem> rows) {
  final all = [for (final r in rows) if (!r.removed) r]..sort((a, b) => a.hlc != b.hlc ? a.hlc.compareTo(b.hlc) : a.id.compareTo(b.id));
  if (all.isEmpty) return GraphEditResult(raw, topicKeys: [for (var c = 0; c < raw.clusters.length; c++) 'r$c']);
  final ownNodes = [for (final r in all) if (r.kind == 'gnode' && r.id.startsWith('u:')) r];
  final patches = [for (final r in all) if (r.kind == 'gpatch' && anchorKey(r.data['a']) != null) r];
  final edgeRows = [for (final r in all) if (r.kind == 'gedge' && anchorKey(r.data['a']) != null && anchorKey(r.data['b']) != null) r];
  final ownTopics = [for (final r in all) if (r.kind == 'gtopic' && r.data['a'] == null && r.id.startsWith('u:')) r];
  final topicPatches = [for (final r in all) if (r.kind == 'gtopic' && topicRefKey(r.data['a']) != null) r];
  final ownIds = {for (final r in ownNodes) r.id};
  final ownTopicIds = {for (final r in ownTopics) r.id};

  // ---- which node each anchor means
  final anchors = <String, List<Map>>{};
  void note(Object? a) {
    final key = anchorKey(a);
    if (key != null && (a as Map)['t'] != 'own') (anchors[key] ??= []).add(a);
  }

  for (final r in patches) {
    note(r.data['a']);
    note(r.data['into']);
  }
  for (final r in ownNodes) {
    note(r.data['into']);
  }
  for (final r in edgeRows) {
    note(r.data['a']);
    note(r.data['b']);
  }
  final matched = _matchNodes(raw, anchors);
  String? nodeOf(Object? a) {
    if (a is! Map) return null;
    if (a['t'] == 'own') return ownIds.contains(a['id']) ? a['id'] as String : null;
    return matched[anchorKey(a)];
  }

  // ---- which topic each reference means
  final refs = <String, Map>{};
  void noteTopic(Object? ref) {
    final key = topicRefKey(ref);
    if (key != null) refs[key] = ref as Map;
  }

  for (final r in [...patches, ...ownNodes]) {
    noteTopic(r.data['topic']);
  }
  for (final r in [...ownTopics, ...topicPatches]) {
    noteTopic(r.data['into']);
  }
  final topicOfRef = _matchTopics(raw, {for (final r in topicPatches) topicRefKey(r.data['a'])!: r.data['a'] as Map}, refs);
  String? topicOf(Object? ref) {
    if (ref is! Map) return null;
    if (ref['t'] == 'own') return ownTopicIds.contains(ref['id']) ? ref['id'] as String : null;
    return topicOfRef[topicRefKey(ref)];
  }

  // ---- what no longer fits
  final lost = <String, _Lost>{};
  void miss(Object? a, LearningItem row, GraphEditWhat what, {bool topic = false, String? title, String? detail}) {
    // (something of the person's own that is not here was deleted, or has not arrived yet: nothing to ask about)
    if (a is! Map || a['t'] == 'own' || a['t'] == 'none') return;
    final ref = topicRefKey(a);
    final key = topic ? (ref == null ? null : 't|$ref') : anchorKey(a);
    if (key == null) return;
    final l = lost[key] ??= _Lost(topic, a);
    l.rows.add(row.id);
    l.what.add(what);
    l.title = title ?? l.title;
    l.detail = detail ?? l.detail;
  }

  Set<GraphEditWhat> whatOf(Map<String, Object?> d) => {
        if (d['title'] != null) GraphEditWhat.renamed,
        if (d['detail'] != null) GraphEditWhat.detail,
        if (d['del'] == true) GraphEditWhat.deleted,
        if (d['into'] != null) GraphEditWhat.merged,
        if (d['topic'] != null) GraphEditWhat.moved,
        if (d['x'] != null) GraphEditWhat.placed,
      };

  // ---- the changes of each node (a later row wins)
  final changes = <String, Map<String, Object?>>{};
  final rowOfChange = <String, Map<String, LearningItem>>{};
  for (final r in [...ownNodes, ...patches]) {
    final id = r.kind == 'gnode' ? r.id : nodeOf(r.data['a']);
    if (id == null) {
      for (final w in whatOf(r.data)) {
        miss(r.data['a'], r, w, title: _string(r.data['title']), detail: _string(r.data['detail']));
      }
      continue;
    }
    for (final e in r.data.entries) {
      if (e.key == 'a') continue;
      (changes[id] ??= {})[e.key] = e.value;
      (rowOfChange[id] ??= {})[e.key] = r;
    }
  }
  final mergeInto = <String, String>{};
  for (final e in changes.entries) {
    final into = e.value['into'];
    if (into == null) continue;
    final to = nodeOf(into);
    if (to == null) {
      miss(into, rowOfChange[e.key]!['into']!, GraphEditWhat.merged);
    } else if (to != e.key) {
      mergeInto[e.key] = to;
    }
  }
  final merged = <String, String>{for (final id in mergeInto.keys) id: ?_endOf(mergeInto, id)};
  final deleted = {for (final e in changes.entries) if (e.value['del'] == true) e.key};
  String? standIn(String id) {
    final end = merged[id] ?? id;
    return deleted.contains(id) || deleted.contains(end) ? null : end;
  }

  // ---- topics: what became of each
  final topicChanges = <String, Map<String, Object?>>{};
  final topicRows = <String, Map<String, LearningItem>>{};
  for (final r in [...ownTopics, ...topicPatches]) {
    final key = r.data['a'] == null ? r.id : topicOf(r.data['a']);
    if (key == null) {
      for (final w in [
        if (r.data['name'] != null) GraphEditWhat.topicRenamed,
        if (r.data['del'] == true) GraphEditWhat.topicDeleted,
        if (r.data['into'] != null) GraphEditWhat.topicMerged,
        if (r.data['x'] != null) GraphEditWhat.placed,
      ]) {
        miss(r.data['a'], r, w, topic: true, title: _string(r.data['name']));
      }
      continue;
    }
    for (final e in r.data.entries) {
      if (e.key == 'a') continue;
      (topicChanges[key] ??= {})[e.key] = e.value;
      (topicRows[key] ??= {})[e.key] = r;
    }
  }
  final topicInto = <String, String>{};
  for (final e in topicChanges.entries) {
    final into = e.value['into'];
    if (into == null) continue;
    final to = topicOf(into);
    if (to == null) {
      miss(into, topicRows[e.key]!['into']!, GraphEditWhat.topicMerged, topic: true);
    } else if (to != e.key) {
      topicInto[e.key] = to;
    }
  }

  // The topic that stands for [key] now; null: none (deleted).
  String? topicStandIn(String key) {
    final end = _endOf(topicInto, key) ?? key;
    return topicChanges[end]?['del'] == true ? null : end;
  }

  // ---- the nodes
  final hubs = <int, GraphNode>{for (final n in raw.nodes) if (n.kind == GraphNodeKind.topic && n.cluster >= 0) n.cluster: n};
  final kept = <({GraphNode node, String? topic, bool placed})>[];
  GraphNode make(GraphNode n, Map<String, Object?> c) => GraphNode(
        id: n.id,
        kind: n.kind,
        label: _string(c['title']) ?? n.label,
        detail: _string(c['detail']) ?? n.detail,
        noteId: n.noteId,
        page: n.page,
        tag: n.tag,
        x: _double(c['x']) ?? n.x,
        y: _double(c['y']) ?? n.y,
        size: n.size,
        pinned: c['pin'] == true,
      );

  String? topicFor(String? base, Map<String, Object?> c, LearningItem? row) {
    var key = base;
    final ref = c['topic'];
    if (ref != null) {
      if (ref is Map && ref['t'] == 'none') {
        key = null;
      } else {
        final to = topicOf(ref);
        if (to == null) {
          miss(ref, row!, GraphEditWhat.moved, topic: true);
        } else {
          key = to;
        }
      }
    }
    return key == null ? null : topicStandIn(key);
  }

  for (final n in raw.nodes) {
    if (n.kind == GraphNodeKind.topic || standIn(n.id) != n.id) continue;
    final c = changes[n.id] ?? const <String, Object?>{};
    final base = n.cluster < 0 || n.cluster >= raw.clusters.length ? null : 'r${n.cluster}';
    kept.add((node: make(n, c), topic: topicFor(base, c, rowOfChange[n.id]?['topic']), placed: true));
  }
  for (final r in ownNodes) {
    if (standIn(r.id) != r.id) continue;
    final c = changes[r.id] ?? r.data;
    final base = GraphNode(id: r.id, kind: GraphNodeKind.fact, label: '', noteId: _string(r.data['note']), page: r.data['page'] is int ? r.data['page'] as int : null, tag: _string(r.data['tag']));
    kept.add((node: make(base, c), topic: topicFor(null, c, rowOfChange[r.id]?['topic']), placed: _double(c['x']) != null && _double(c['y']) != null));
  }
  final index = {for (var i = 0; i < kept.length; i++) kept[i].node.id: i};

  // ---- the lines (the ones of the topic hubs are made again below)
  final lines = <(int, int), GraphEdge>{};
  int rank(GraphEdgeKind k) => switch (k) { GraphEdgeKind.contradicts => 3, GraphEdgeKind.link => 2, GraphEdgeKind.cites => 1, _ => 0 };
  void line(int a, int b, double weight, GraphEdgeKind kind) {
    if (a == b) return;
    final key = a < b ? (a, b) : (b, a);
    final old = lines[key];
    if (old == null || rank(kind) > rank(old.kind) || (rank(kind) == rank(old.kind) && weight > old.weight)) lines[key] = GraphEdge(key.$1, key.$2, weight, kind);
  }

  for (final e in raw.edges) {
    if (e.kind == GraphEdgeKind.member || e.a < 0 || e.b < 0 || e.a >= raw.nodes.length || e.b >= raw.nodes.length) continue;
    final a = standIn(raw.nodes[e.a].id), b = standIn(raw.nodes[e.b].id);
    final i = a == null ? null : index[a], j = b == null ? null : index[b];
    if (i != null && j != null) line(i, j, e.weight, e.kind);
  }
  final off = <HiddenEdit>[];
  for (final r in edgeRows) {
    final a = nodeOf(r.data['a']), b = nodeOf(r.data['b']);
    final isOff = r.data['off'] == true;
    if (a == null) miss(r.data['a'], r, isOff ? GraphEditWhat.unlinked : GraphEditWhat.linked);
    if (b == null) miss(r.data['b'], r, isOff ? GraphEditWhat.unlinked : GraphEditWhat.linked);
    if (a == null || b == null) continue;
    final from = standIn(a), to = standIn(b);
    final i = from == null ? null : index[from], j = to == null ? null : index[to];
    if (i == null || j == null || i == j) continue;
    final key = i < j ? (i, j) : (j, i);
    if (isOff) {
      lines.remove(key);
      off.add(HiddenEdit(r.id, GraphEditWhat.unlinked, '${kept[i].node.label} - ${kept[j].node.label}'));
    } else if (!lines.containsKey(key)) {
      line(i, j, 1, GraphEdgeKind.user);
    }
  }

  // ---- the topics, numbered again from 0 (the view takes a topic's number for its place in the list)
  final used = <String, List<int>>{};
  for (var i = 0; i < kept.length; i++) {
    final t = kept[i].topic;
    if (t != null && _isMember(raw, kept[i].node)) used.putIfAbsent(t, () => []).add(i);
  }
  bool alive(String key) => topicStandIn(key) == key;
  final mine = ownTopics.where((r) => alive(r.id)).toList()
    ..sort((a, b) {
      final c = (_double(a.data['at']) ?? 0).compareTo(_double(b.data['at']) ?? 0);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
  final ordered = [
    for (var c = 0; c < raw.clusters.length; c++)
      if (alive('r$c') && (used.containsKey('r$c') || topicChanges.containsKey('r$c'))) 'r$c',
    for (final r in mine) r.id,
  ];
  final number = {for (var c = 0; c < ordered.length; c++) ordered[c]: c};
  final clusters = <GraphCluster>[];
  for (var c = 0; c < ordered.length; c++) {
    final key = ordered[c];
    final made = key.startsWith('r') ? raw.clusters[int.parse(key.substring(1))] : null;
    final name = _string(topicChanges[key]?['name']);
    clusters.add(GraphCluster(c, name ?? made?.label ?? '', used[key]?.length ?? 0, named: name != null || (made?.named ?? false)));
  }
  for (final k in kept) {
    k.node.cluster = k.topic == null ? -1 : number[k.topic] ?? -1;
  }

  // ---- places for what has none yet, near what it is joined to
  var cx = 0.0, cy = 0.0, count = 0;
  for (final k in kept) {
    if (!k.placed) continue;
    cx += k.node.x;
    cy += k.node.y;
    count++;
  }
  if (count > 0) {
    cx /= count;
    cy /= count;
  }
  final near = <int, List<int>>{};
  for (final e in lines.values) {
    (near[e.a] ??= []).add(e.b);
    (near[e.b] ??= []).add(e.a);
  }
  for (var i = 0; i < kept.length; i++) {
    if (kept[i].placed) continue;
    final n = kept[i].node;
    var from = [for (final j in near[i] ?? const <int>[]) if (kept[j].placed) kept[j].node];
    if (from.isEmpty) from = [for (final j in used[kept[i].topic] ?? const <int>[]) if (kept[j].placed) kept[j].node];
    final seed = int.parse(graphHash(n.id, 8), radix: 16);
    final angle = seed % 6283 / 1000;
    final radius = from.isEmpty ? 60 + 28 * math.sqrt((seed % 97).toDouble()) : 70.0;
    n.x = (from.isEmpty ? cx : from.fold(0.0, (s, o) => s + o.x) / from.length) + radius * math.cos(angle);
    n.y = (from.isEmpty ? cy : from.fold(0.0, (s, o) => s + o.y) / from.length) + radius * math.sin(angle);
  }
  for (var i = 0; i < kept.length; i++) {
    final n = kept[i].node;
    if (n.id.startsWith('u:')) n.size = 1 + math.min(4.0, math.sqrt((near[i]?.length ?? 0).toDouble())) * 0.45;
  }

  // ---- the hubs of the topics
  final nodes = [for (final k in kept) k.node];
  final edges = lines.values.toList();
  for (var c = 0; c < ordered.length; c++) {
    final key = ordered[c];
    final members = used[key] ?? const <int>[];
    final own = !key.startsWith('r');
    final old = own ? null : hubs[int.parse(key.substring(1))];
    // (a topic of the person's own has one always, so that it can be seen; a made one that had one keeps it)
    final wanted = own || (old != null && members.isNotEmpty) || (old == null && raw.mode == 'facts' && members.length >= 3);
    if (!wanted) continue;
    var x = _double(topicChanges[key]?['x']), y = _double(topicChanges[key]?['y']);
    if (x == null || y == null) {
      if (old != null) {
        x = old.x;
        y = old.y;
      } else if (members.isNotEmpty) {
        x = members.fold(0.0, (s, i) => s + nodes[i].x) / members.length;
        y = members.fold(0.0, (s, i) => s + nodes[i].y) / members.length;
      } else {
        final seed = int.parse(graphHash(key, 8), radix: 16);
        x = cx + (120 + seed % 200) * math.cos(seed % 6283 / 1000);
        y = cy + (120 + seed % 200) * math.sin(seed % 6283 / 1000);
      }
    }
    final hub = nodes.length;
    nodes.add(GraphNode(id: old?.id ?? 'topic:$key', kind: GraphNodeKind.topic, label: clusters[c].label, cluster: c, x: x, y: y, size: 2 + math.min(3.0, math.log(math.max(1, members.length)) * 0.7), pinned: topicChanges[key]?['pin'] == true));
    for (final m in members) {
      edges.add(GraphEdge(hub, m, 0.6, GraphEdgeKind.member));
    }
  }

  // ---- what to say
  final unmatched = <UnmatchedEdit>[];
  for (final e in lost.entries) {
    final l = e.value, a = l.anchor.cast<String, Object?>();
    unmatched.add(UnmatchedEdit(
      key: e.key,
      isTopic: l.topic,
      anchor: a,
      title: _string(a[l.topic ? 'label' : 'title']) ?? '',
      detail: _string(a[a['t'] == 'note' ? 'd' : 's']) ?? '',
      noteId: _string(a['n']),
      page: a['p'] is int ? a['p'] as int : null,
      newTitle: l.title,
      newDetail: l.detail,
      rowIds: l.rows.toList()..sort(),
      what: l.what,
    ));
  }
  unmatched.sort((a, b) => a.key.compareTo(b.key));
  final rawById = {for (final n in raw.nodes) n.id: n};
  final ownById = {for (final r in ownNodes) r.id: r};
  String nameOf(String id) => _string(changes[id]?['title']) ?? rawById[id]?.label ?? _string(ownById[id]?.data['title']) ?? '';
  final hidden = [
    for (final e in changes.entries)
      if (e.value['del'] == true)
        HiddenEdit(rowOfChange[e.key]!['del']!.id, GraphEditWhat.deleted, nameOf(e.key))
      else if (merged[e.key] != null)
        HiddenEdit(rowOfChange[e.key]!['into']!.id, GraphEditWhat.merged, nameOf(e.key)),
    for (final e in topicChanges.entries)
      if (e.value['del'] == true || topicInto[e.key] != null)
        HiddenEdit(
          topicRows[e.key]![e.value['del'] == true ? 'del' : 'into']!.id,
          e.value['del'] == true ? GraphEditWhat.topicDeleted : GraphEditWhat.topicMerged,
          _string(e.value['name']) ?? (e.key.startsWith('r') ? raw.clusters[int.parse(e.key.substring(1))].label : ''),
        ),
    ...off,
  ];
  final graph = KnowledgeGraph(mode: raw.mode, builtAt: raw.builtAt, nodes: nodes, edges: edges, clusters: clusters, embedder: raw.embedder, edited: true);
  return GraphEditResult(graph, unmatched: unmatched, hidden: hidden, topicKeys: ordered, nodeOfAnchor: {...matched, for (final id in ownIds) id: id}, topicOfRef: topicOfRef);
}

/// The end of the chain of merges from [id]; null: [id] is not merged, or the chain goes round.
String? _endOf(Map<String, String> into, String id) {
  var at = id;
  final seen = {id};
  while (into[at] != null) {
    at = into[at]!;
    if (!seen.add(at)) return null;
  }
  return at == id ? null : at;
}

/// One node for each anchor, one anchor for each node: same id and same text; then same note and same text; then same note and
/// enough of the same words, the same page first.
Map<String, String> _matchNodes(KnowledgeGraph raw, Map<String, List<Map>> anchors) {
  final out = <String, String>{};
  if (anchors.isEmpty) return out;
  final taken = <String>{};
  void take(String key, String id) {
    out[key] = id;
    taken.add(id);
  }

  final keys = anchors.keys.toList()..sort();
  final notes = <String, String>{for (final n in raw.nodes) if (n.kind == GraphNodeKind.note) n.noteId ?? n.id: n.id};
  for (final key in keys) {
    if (key.startsWith('n|') && notes[key.substring(2)] != null) take(key, notes[key.substring(2)]!);
  }
  final facts = <String, GraphNode>{};
  final byText = <String, List<GraphNode>>{};
  final byNote = <String, List<GraphNode>>{};
  for (final n in raw.nodes) {
    if (n.kind != GraphNodeKind.fact) continue;
    facts[n.id] = n;
    (byText[anchorKey(anchorOfNode(n))!] ??= []).add(n);
    (byNote[n.noteId ?? ''] ??= []).add(n);
  }
  for (final key in keys) {
    if (!key.startsWith('f|')) continue;
    for (final a in anchors[key]!) {
      final n = facts[a['id']];
      if (n != null && !taken.contains(n.id) && anchorKey(anchorOfNode(n)) == key) {
        take(key, n.id);
        break;
      }
    }
  }
  for (final key in keys) {
    if (!key.startsWith('f|') || out.containsKey(key)) continue;
    final n = (byText[key] ?? const <GraphNode>[]).where((n) => !taken.contains(n.id)).firstOrNull;
    if (n != null) take(key, n.id);
  }
  final words = <String, Set<String>>{};
  Set<String> wordsOf(String text) => normaliseSentence(text).split(' ').where((w) => w.isNotEmpty).toSet();
  final pairs = <(int, double, String, String)>[];
  for (final key in keys) {
    if (!key.startsWith('f|') || out.containsKey(key)) continue;
    final a = anchors[key]!.last;
    final mine = wordsOf(a['s'] as String);
    for (final n in byNote[a['n']] ?? const <GraphNode>[]) {
      if (taken.contains(n.id)) continue;
      final score = _jaccard(mine, words[n.id] ??= wordsOf(n.detail));
      if (score >= graphAnchorLikeness) pairs.add((n.page == a['p'] ? 0 : 1, score, key, n.id));
    }
  }
  pairs.sort((x, y) => x.$1 != y.$1 ? x.$1.compareTo(y.$1) : x.$2 != y.$2 ? y.$2.compareTo(x.$2) : x.$3 != y.$3 ? x.$3.compareTo(y.$3) : x.$4.compareTo(y.$4));
  for (final (_, _, key, id) in pairs) {
    if (!out.containsKey(key) && !taken.contains(id)) take(key, id);
  }
  return out;
}

/// The made topic each reference means ([topicRefKey] to `r<n>`). The ones that are changed ([patched]) are one to one, the best
/// likeness first; the others (a node moved to a topic) may share one.
Map<String, String> _matchTopics(KnowledgeGraph raw, Map<String, Map> patched, Map<String, Map> others) {
  final out = <String, String>{};
  if (patched.isEmpty && others.isEmpty) return out;
  final members = [for (var c = 0; c < raw.clusters.length; c++) _members(raw, c).toSet()];
  List<(double, int, String, int)> candidates(Map<String, Map> refs) {
    final found = <(double, int, String, int)>[];
    for (final e in refs.entries) {
      final mine = {for (final k in e.value['m'] as List) '$k'};
      for (var c = 0; c < members.length; c++) {
        final score = _jaccard(mine, members[c]);
        final other = e.value['label'] != raw.clusters[c].label || raw.clusters[c].label.isEmpty;
        if (score >= (other ? graphAnchorLikeness : graphSameNameLikeness)) found.add((score, other ? 1 : 0, e.key, c));
      }
    }
    return found..sort((x, y) => x.$1 != y.$1 ? y.$1.compareTo(x.$1) : x.$2 != y.$2 ? x.$2.compareTo(y.$2) : x.$3 != y.$3 ? x.$3.compareTo(y.$3) : x.$4.compareTo(y.$4));
  }

  final taken = <int>{};
  for (final (_, _, key, c) in candidates(patched)) {
    if (!out.containsKey(key) && taken.add(c)) out[key] = 'r$c';
  }
  for (final (_, _, key, c) in candidates({for (final e in others.entries) if (!patched.containsKey(e.key)) e.key: e.value})) {
    out.putIfAbsent(key, () => 'r$c');
  }
  return out;
}
