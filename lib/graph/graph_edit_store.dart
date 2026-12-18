import '../data/learning_repository.dart';
import 'graph_edits.dart';
import 'graph_model.dart';

/// What one editing call changed, so that it can be taken back with [GraphEditStore.undo].
class GraphChange {
  final String uid;

  /// Each row as it was before (null: there was none).
  final Map<String, LearningItem?> before;

  const GraphChange(this.uid, this.before);

  bool get isEmpty => before.isEmpty;
}

/// Writes the edits of graphs (see graph_edits.dart). Every call takes the graph as it was made ([GraphDoc]), names nodes by their id
/// in the shown graph and topics by their key ([GraphEditResult.topicKeys]), and answers what it changed. Reading writes nothing; the
/// anchors of edits made before are brought up to date by the next edit.
class GraphEditStore {
  final LearningRepository learning;

  GraphEditStore(this.learning);

  Future<List<LearningItem>> rows(String uid) => learning.list(LearningRepository.graphGroup(uid));

  /// The graph of [doc] with its edits.
  Future<GraphEditResult> load(GraphDoc doc) async => applyGraphEdits(doc.raw, await rows(doc.uid));

  /// Forgets every edit of the graph [uid].
  Future<void> removeAll(String uid) => learning.removeGroup(LearningRepository.graphGroup(uid));

  // ---- nodes

  /// Adds a node of the person's own; the answer holds its id.
  Future<({String id, GraphChange change})> addNode(GraphDoc doc, {required String title, String detail = '', String? noteId, int? page, String? tag, String? topic, double? x, double? y}) async {
    final id = 'u:${LearningRepository.newId()}';
    final change = await _edit(doc, (s) async {
      await s.write(id, 'gnode', {'title': capText(title, graphEditTitleCap), 'detail': capText(detail, graphEditTextCap), 'note': ?noteId, 'page': ?page, 'tag': ?tag, 'topic': ?(topic == null ? null : s.topicRef(topic)), 'x': ?x, 'y': ?y});
    });
    return (id: id, change: change);
  }

  /// Renames a node or changes its text (a null leaves it; the made title or text again takes the change away).
  Future<GraphChange> editNode(GraphDoc doc, String nodeId, {String? title, String? detail}) => _edit(doc, (s) async {
        final made = s.madeNode(nodeId);
        final t = title == null ? null : capText(title, graphEditTitleCap), d = detail == null ? null : capText(detail, graphEditTextCap);
        await s.patch(nodeId, {
          if (t != null) 'title': made != null && t == made.label ? null : t,
          if (d != null) 'detail': made != null && d == made.detail ? null : d,
        });
      });

  /// Takes a node out of the picture (a made one is hidden, see [GraphEditResult.hidden]).
  Future<GraphChange> deleteNode(GraphDoc doc, String nodeId) => _edit(doc, (s) async {
        s.requireNode(nodeId);
        if (s.isOwn(nodeId)) {
          await s.forgetOwn(nodeId);
        } else {
          await s.patch(nodeId, {'del': true});
        }
      });

  /// Merges [fromId] into [intoId]: it goes, and its links lead to [intoId].
  Future<GraphChange> merge(GraphDoc doc, String fromId, String intoId) => _edit(doc, (s) async {
        if (fromId == intoId) throw ArgumentError.value(intoId, 'intoId', 'is the node itself');
        s.requireNode(intoId);
        await s.patch(fromId, {'into': s.anchorOf(intoId)});
      });

  Future<GraphChange> link(GraphDoc doc, String a, String b) => _edit(doc, (s) async {
        if (a == b) throw ArgumentError.value(b, 'b', 'is the node itself');
        s.requireNode(a);
        s.requireNode(b);
        final off = s.edgeRows(a, b).where((r) => r.data['off'] == true).toList();
        for (final r in off) {
          await s.drop(r.id);
        }
        await s.reload();
        if (!s.joined(a, b)) await s.edge(a, b, false);
      });

  Future<GraphChange> unlink(GraphDoc doc, String a, String b) => _edit(doc, (s) async {
        s.requireNode(a);
        s.requireNode(b);
        for (final r in s.edgeRows(a, b)) {
          await s.drop(r.id);
        }
        // (a made line, also one that came here through a merge, stays away only with a row that says so)
        await s.reload();
        if (s.joined(a, b)) await s.edge(a, b, true);
      });

  /// Moves a node to the topic [topic] (null: into none).
  Future<GraphChange> moveToTopic(GraphDoc doc, String nodeId, String? topic) => _edit(doc, (s) async {
        s.requireNode(nodeId);
        final made = s.madeNode(nodeId);
        final base = made == null || made.cluster < 0 ? null : 'r${made.cluster}';
        // (an own node is in none without a word said; a made one is back where it was made when the word is taken away)
        final ref = topic == base ? null : (topic == null ? const {'t': 'none'} : s.topicRef(topic));
        await s.patch(nodeId, {'topic': ref});
      });

  /// Puts a node, or the hub of a topic, at a place, and pins it there (so that making the picture again leaves it where it is).
  Future<GraphChange> moveNode(GraphDoc doc, String nodeId, double x, double y, {bool pin = true}) {
    double round(double v) => (v * 100).roundToDouble() / 100;
    return _place(doc, nodeId, {'x': round(x), 'y': round(y), if (pin) 'pin': true});
  }

  /// Pins a node, or the hub of a topic, where it is shown now ([x], [y]).
  Future<GraphChange> pinNode(GraphDoc doc, String nodeId, double x, double y) => moveNode(doc, nodeId, x, y);

  /// Lets a pinned node go: it stays where it was put, but making the picture again lays it out like the others.
  Future<GraphChange> unpinNode(GraphDoc doc, String nodeId) => _place(doc, nodeId, const {'pin': null});

  /// Lets a node, or the hub of a topic, go back to the place the layout gave it.
  Future<GraphChange> resetPosition(GraphDoc doc, String nodeId) => _place(doc, nodeId, const {'x': null, 'y': null, 'pin': null});

  Future<GraphChange> _place(GraphDoc doc, String nodeId, Map<String, Object?> at) => _edit(doc, (s) async {
        final hub = s.topicOfHub(nodeId);
        if (hub != null) {
          await s.patchTopic(hub, at);
        } else {
          await s.patch(nodeId, at);
        }
      });

  // ---- topics

  /// Adds a topic of the person's own; the answer holds its key.
  Future<({String key, GraphChange change})> addTopic(GraphDoc doc, String name) async {
    final key = 'u:${LearningRepository.newId()}';
    final change = await _edit(doc, (s) => s.write(key, 'gtopic', {'name': capText(name.trim(), graphEditTitleCap), 'at': DateTime.now().millisecondsSinceEpoch}));
    return (key: key, change: change);
  }

  Future<GraphChange> renameTopic(GraphDoc doc, String topic, String name) => _edit(doc, (s) async {
        final clean = capText(name.trim(), graphEditTitleCap);
        if (clean.isEmpty) return;
        s.requireTopic(topic);
        await s.patchTopic(topic, {'name': s.isOwnTopic(topic) || clean != s.madeTopic(topic).label ? clean : null});
      });

  /// Merges the topic [from] into [into]: its nodes are in [into] then.
  Future<GraphChange> mergeTopics(GraphDoc doc, String from, String into) => _edit(doc, (s) async {
        if (from == into) throw ArgumentError.value(into, 'into', 'is the topic itself');
        await s.patchTopic(from, {'into': s.topicRef(into)});
      });

  /// Deletes a topic; its nodes are in none then.
  Future<GraphChange> deleteTopic(GraphDoc doc, String topic) => _edit(doc, (s) async {
        s.requireTopic(topic);
        if (s.isOwnTopic(topic)) {
          await s.drop(topic);
        } else {
          await s.patchTopic(topic, {'del': true});
        }
      });

  // ---- taking back

  /// Brings back what a [HiddenEdit] names: a deleted or merged node or topic, or a link taken away.
  Future<GraphChange> restore(GraphDoc doc, String rowId) => _edit(doc, (s) async {
        final r = s.row(rowId);
        if (r == null) return;
        if (r.kind == 'gedge') {
          await s.drop(rowId);
        } else {
          await s.writeOrDrop(r.id, r.kind, {...r.data}..removeWhere((k, _) => k == 'del' || k == 'into'));
        }
      });

  /// Takes a change back. The answer takes this back again (redo).
  Future<GraphChange> undo(GraphDoc doc, GraphChange change) => _edit(doc, refresh: false, (s) async {
        if (change.uid != doc.uid) throw ArgumentError.value(change.uid, 'change', 'is of another graph');
        for (final e in change.before.entries) {
          final was = e.value;
          if (was == null) {
            await s.drop(e.key);
          } else {
            await s.write(e.key, was.kind, was.data);
          }
        }
      });

  // ---- edits that no longer fit

  /// Attaches the edits of a lost node to the node [nodeId].
  Future<GraphChange> attach(GraphDoc doc, UnmatchedEdit lost, String nodeId) => _edit(doc, (s) async {
        if (lost.isTopic) throw ArgumentError.value(lost.key, 'lost', 'is a topic');
        s.requireNode(nodeId);
        await s.repoint(lost, s.anchorOf(nodeId));
      });

  /// Attaches the edits of a lost topic to the topic [topic].
  Future<GraphChange> attachTopic(GraphDoc doc, UnmatchedEdit lost, String topic) => _edit(doc, (s) async {
        if (!lost.isTopic) throw ArgumentError.value(lost.key, 'lost', 'is not a topic');
        await s.repoint(lost, s.topicRef(topic));
      });

  /// Makes the lost node or topic one of the person's own, with what the edits gave it. The answer holds its id or key.
  Future<({String id, GraphChange change})> keepAsOwn(GraphDoc doc, UnmatchedEdit lost) async {
    final id = 'u:${LearningRepository.newId()}';
    final change = await _edit(doc, (s) async {
      final data = <String, Object?>{
        if (lost.isTopic) ...{
          'name': lost.newTitle ?? lost.title,
          'at': DateTime.now().millisecondsSinceEpoch,
        } else ...{
          'title': lost.newTitle ?? lost.title,
          'detail': lost.newDetail ?? lost.detail,
          if (lost.noteId?.isNotEmpty ?? false) 'note': lost.noteId,
          'page': ?lost.page,
        },
      };
      // what the changes of the lost thing itself said goes with it
      for (final r in [...s.allRows]) {
        if (r.kind == 'gedge' || s.keyOf(r.data['a'], lost.isTopic) != lost.key) continue;
        for (final k in const ['topic', 'into', 'x', 'y']) {
          if (r.data[k] != null) data[k] = r.data[k];
        }
        await s.drop(r.id);
      }
      await s.write(id, lost.isTopic ? 'gtopic' : 'gnode', data);
      await s.repoint(lost, {'t': 'own', 'id': id});
    });
    return (id: id, change: change);
  }

  /// Lets the edits of a lost node or topic go.
  Future<GraphChange> discard(GraphDoc doc, UnmatchedEdit lost) => _edit(doc, (s) async {
        bool isLost(Object? v) => s.keyOf(v, lost.isTopic) == lost.key;
        for (final r in [...s.allRows]) {
          if (r.kind == 'gedge') {
            if (isLost(r.data['a']) || isLost(r.data['b'])) await s.drop(r.id);
          } else if (isLost(r.data['a'])) {
            await s.drop(r.id);
          } else {
            final left = {...r.data}..removeWhere((k, v) => isLost(v));
            if (left.length != r.data.length) await s.writeOrDrop(r.id, r.kind, left);
          }
        }
      });

  // ----

  Future<void> _last = Future.value();

  /// Runs one editing call after the one before, first bringing the anchors of the other edits up to date.
  Future<GraphChange> _edit(GraphDoc doc, Future<void> Function(_Edit s) body, {bool refresh = true}) {
    final run = _last.then((_) async {
      final s = _Edit(learning, doc);
      await s.reload();
      if (refresh) await s.refreshAnchors();
      await body(s);
      return GraphChange(doc.uid, s.before);
    });
    _last = run.then((_) {}, onError: (_) {});
    return run;
  }
}

/// The state of one editing call: the rows as they are and the graph they make.
class _Edit {
  final LearningRepository learning;
  final GraphDoc doc;
  final before = <String, LearningItem?>{};
  List<LearningItem> allRows = const [];
  late GraphEditResult result;

  _Edit(this.learning, this.doc);

  String get group => LearningRepository.graphGroup(doc.uid);
  KnowledgeGraph get raw => doc.raw;

  Future<void> reload() async {
    allRows = await learning.list(group);
    result = applyGraphEdits(raw, allRows);
  }

  LearningItem? row(String id) => allRows.where((r) => r.id == id).firstOrNull;

  Future<void> _remember(String id) async {
    if (!before.containsKey(id)) before[id] = await learning.get(id);
  }

  Future<void> write(String id, String kind, Map<String, Object?> data) async {
    await _remember(id);
    final made = await learning.put(group, kind, data, id: id);
    allRows = [for (final r in allRows) if (r.id != id) r, made];
  }

  Future<void> drop(String id) async {
    await _remember(id);
    await learning.remove(id);
    allRows = [for (final r in allRows) if (r.id != id) r];
  }

  /// Writes [data], or drops the row when nothing but its anchor is left of a change.
  Future<void> writeOrDrop(String id, String kind, Map<String, Object?> data) => data['a'] != null && data.length == 1 ? drop(id) : write(id, kind, data);

  // ---- nodes

  GraphNode? madeNode(String id) => raw.nodes.where((n) => n.id == id && n.kind != GraphNodeKind.topic).firstOrNull;
  bool isOwn(String id) => row(id)?.kind == 'gnode';

  void requireNode(String id) {
    if (madeNode(id) == null && !isOwn(id)) throw ArgumentError.value(id, 'nodeId', 'is not a node of the graph');
  }

  Map<String, Object?> anchorOf(String id) => isOwn(id) ? {'t': 'own', 'id': id} : anchorOfNode(madeNode(id)!);

  /// Changes some keys of a node (null takes one away).
  Future<void> patch(String nodeId, Map<String, Object?> set) async {
    requireNode(nodeId);
    if (set.isEmpty) return;
    Map<String, Object?> changed(Map<String, Object?> data) => {...data, ...set}..removeWhere((k, v) => v == null && set.containsKey(k));
    if (isOwn(nodeId)) {
      await write(nodeId, 'gnode', changed(row(nodeId)!.data));
      return;
    }
    await reload();
    final there = [for (final r in allRows) if (r.kind == 'gpatch' && result.nodeOfAnchor[anchorKey(r.data['a'])] == nodeId) r]..sort((a, b) => b.hlc.compareTo(a.hlc));
    // (a key to change is taken from the other rows of the node, so that an older one does not show through)
    for (final r in there.skip(1)) {
      final left = {...r.data}..removeWhere((k, _) => set.containsKey(k));
      if (left.length != r.data.length) await writeOrDrop(r.id, r.kind, left);
    }
    final anchor = anchorOfNode(madeNode(nodeId)!);
    if (there.isNotEmpty) {
      await writeOrDrop(there.first.id, 'gpatch', changed(there.first.data));
    } else {
      final data = changed({'a': anchor});
      if (data.length > 1) await write(_freeId('${doc.uid}:p:${graphHash(anchorKey(anchor)!)}'), 'gpatch', data);
    }
  }

  /// [wanted], unless a row that means something else has it.
  String _freeId(String wanted) => row(wanted) == null ? wanted : '$wanted:${LearningRepository.newId()}';

  /// Takes a node of the person's own away, with what names it.
  Future<void> forgetOwn(String id) async {
    for (final r in [...allRows]) {
      if (r.id == id) continue;
      if (r.kind == 'gedge' && (anchorKey(r.data['a']) == id || anchorKey(r.data['b']) == id)) {
        await drop(r.id);
      } else if (anchorKey(r.data['into']) == id) {
        await writeOrDrop(r.id, r.kind, {...r.data}..remove('into'));
      }
    }
    await drop(id);
  }

  // ---- links

  /// The rows about the line between two nodes.
  List<LearningItem> edgeRows(String a, String b) => [
        for (final r in allRows)
          if (r.kind == 'gedge')
            if ((result.nodeOfAnchor[anchorKey(r.data['a'])], result.nodeOfAnchor[anchorKey(r.data['b'])]) case final ends when ends == (a, b) || ends == (b, a)) r,
      ];

  /// Whether the shown graph joins [a] and [b].
  bool joined(String a, String b) {
    final g = result.graph;
    return g.edges.any((e) => (g.nodes[e.a].id == a && g.nodes[e.b].id == b) || (g.nodes[e.a].id == b && g.nodes[e.b].id == a));
  }

  Future<void> edge(String a, String b, bool off) async {
    final from = anchorOf(a), to = anchorOf(b);
    final keys = [anchorKey(from)!, anchorKey(to)!]..sort();
    await write(_freeId('${doc.uid}:e:${graphHash(keys.join('\n'))}'), 'gedge', {'a': from, 'b': to, 'off': off});
  }

  // ---- topics

  bool isOwnTopic(String key) => row(key)?.kind == 'gtopic' && row(key)!.data['a'] == null;

  void requireTopic(String key) {
    if (!result.topicKeys.contains(key) && !isOwnTopic(key)) throw ArgumentError.value(key, 'topic', 'is not a topic of the graph');
  }

  GraphCluster madeTopic(String key) => raw.clusters[int.parse(key.substring(1))];

  Map<String, Object?> topicRef(String key) {
    requireTopic(key);
    return isOwnTopic(key) ? {'t': 'own', 'id': key} : topicRefOf(raw, int.parse(key.substring(1)));
  }

  /// The topic whose hub the node [id] is.
  String? topicOfHub(String id) {
    final hub = result.graph.nodes.where((n) => n.id == id && n.kind == GraphNodeKind.topic).firstOrNull;
    return hub == null || hub.cluster < 0 ? null : result.topicKeys[hub.cluster];
  }

  Future<void> patchTopic(String key, Map<String, Object?> set) async {
    requireTopic(key);
    Map<String, Object?> changed(Map<String, Object?> data) => {...data, ...set}..removeWhere((k, v) => v == null && set.containsKey(k));
    if (isOwnTopic(key)) {
      await write(key, 'gtopic', changed(row(key)!.data));
      return;
    }
    await reload();
    final there = [for (final r in allRows) if (r.kind == 'gtopic' && r.data['a'] != null && result.topicOfRef[topicRefKey(r.data['a'])] == key) r]..sort((a, b) => b.hlc.compareTo(a.hlc));
    if (there.isNotEmpty) {
      await writeOrDrop(there.first.id, 'gtopic', changed(there.first.data));
    } else {
      final ref = topicRef(key);
      final data = changed({'a': ref});
      if (data.length > 1) await write(_freeId('${doc.uid}:t:${graphHash('${topicRefKey(ref)}|${ref['label']}')}'), 'gtopic', data);
    }
  }

  // ---- anchors

  /// What [value] (an anchor or topic reference) is told apart by, to find the lost one.
  String? keyOf(Object? value, bool topic) {
    if (!topic) return anchorKey(value);
    final ref = topicRefKey(value);
    return ref == null ? null : 't|$ref';
  }

  /// Puts [to] wherever the lost anchor or reference is named.
  Future<void> repoint(UnmatchedEdit lost, Map<String, Object?> to) async {
    for (final r in [...allRows]) {
      if (!r.data.values.any((v) => keyOf(v, lost.isTopic) == lost.key)) continue;
      final data = {for (final e in r.data.entries) e.key: keyOf(e.value, lost.isTopic) == lost.key ? to : e.value};
      if (r.kind == 'gedge' && anchorKey(data['a']) == anchorKey(data['b'])) {
        await drop(r.id);
      } else {
        await write(r.id, r.kind, data);
      }
    }
    await reload();
  }

  /// Brings anchors and references that were matched up to the graph as it is now (made again, ids and words may have changed).
  Future<void> refreshAnchors() async {
    final made = {for (final n in raw.nodes) if (n.kind != GraphNodeKind.topic) n.id: n};
    final refs = <String, Map<String, Object?>>{};
    Object? fresh(Object? v) {
      if (v is! Map) return v;
      if (v['t'] == 'topic') {
        final key = result.topicOfRef[topicRefKey(v)];
        if (key == null) return v;
        final now = refs[key] ??= topicRefOf(raw, int.parse(key.substring(1)));
        return topicRefKey(now) == topicRefKey(v) ? v : now;
      }
      final n = made[result.nodeOfAnchor[anchorKey(v)]];
      if (n == null) return v;
      final now = anchorOfNode(n);
      // (the words of a node are what finds it again, the id is a hint: both are kept fresh)
      return anchorKey(now) == anchorKey(v) && now['id'] == v['id'] ? v : now;
    }

    var any = false;
    for (final r in [...allRows]) {
      final data = {for (final e in r.data.entries) e.key: const {'a', 'b', 'into', 'topic'}.contains(e.key) ? fresh(e.value) : e.value};
      if (r.data.keys.every((k) => identical(r.data[k], data[k]))) continue;
      await write(r.id, r.kind, data);
      any = true;
    }
    if (any) await reload();
  }
}
