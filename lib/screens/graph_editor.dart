import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../graph/graph_edit_store.dart';
import '../graph/graph_edits.dart';
import '../graph/graph_model.dart';
import '../graph/graph_service.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/platform_dialog.dart';

/// Editing a graph by hand in the graph view: the state of it ([GraphEditor]), the bar of tools, the actions of a node and of a topic,
/// the gestures on the canvas, and the lists of what is hidden and of what no longer fits. Every change goes through
/// [GraphService.edits], so it is kept apart from the graph and can be taken back.
class GraphEditor extends ChangeNotifier {
  final GraphService service;

  /// Reads the graph [id] and its edits again (the view's, so that what is chosen stays chosen).
  final Future<void> Function(int id) reread;

  /// The graphs with their edits, by id (null: it could not be read).
  final results = <int, GraphEditResult?>{};

  GraphEditor(this.service, {required this.reread});

  bool _editing = false, _linking = false;
  bool get editing => _editing;

  /// Whether a drag or two taps draw a link instead of moving a node.
  bool get linking => _linking;

  /// The node the next tap is linked to.
  String? linkFrom;

  final _undo = <int, List<GraphChange>>{}, _redo = <int, List<GraphChange>>{};
  bool canUndo(int id) => _undo[id]?.isNotEmpty ?? false;
  bool canRedo(int id) => _redo[id]?.isNotEmpty ?? false;

  /// The view is gone: a change still on its way tells nobody.
  bool _gone = false;

  @override
  void notifyListeners() {
    if (!_gone) super.notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }

  void setEditing(bool on) {
    _editing = on;
    _linking = false;
    linkFrom = null;
    notifyListeners();
  }

  void setLinking(bool on) {
    _linking = on;
    linkFrom = null;
    notifyListeners();
  }

  Future<void> _last = Future.value();

  Future<void> _run(BuildContext context, int id, Future<void> Function(GraphDoc doc) body) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final run = _last.then((_) async {
      try {
        final doc = await service.doc(id);
        if (doc == null) return;
        await body(doc);
      } on ArgumentError {
        // (a node or topic it names is gone: edited or made again meanwhile)
        messenger?.showSnackBar(SnackBar(content: Text(tr('That could not be changed: the graph is not as it was. Try again.'))));
      }
      await reread(id);
      notifyListeners();
    });
    _last = run.then((_) {}, onError: (_) {});
    return run;
  }

  /// One change of the graph [id], to be taken back with [undo].
  Future<void> apply(BuildContext context, int id, Future<GraphChange> Function(GraphDoc doc) body) => _run(context, id, (doc) async {
        final change = await body(doc);
        if (change.isEmpty) return;
        (_undo[id] ??= []).add(change);
        _redo[id]?.clear();
      });

  Future<void> undo(BuildContext context, int id) => _step(context, id, _undo, _redo);
  Future<void> redo(BuildContext context, int id) => _step(context, id, _redo, _undo);

  Future<void> _step(BuildContext context, int id, Map<int, List<GraphChange>> from, Map<int, List<GraphChange>> to) => _run(context, id, (doc) async {
        final list = from[id];
        if (list == null || list.isEmpty) return;
        final back = await service.edits.undo(doc, list.removeLast());
        if (!back.isEmpty) (to[id] ??= []).add(back);
      });

  /// A tap on the node [node] while links are drawn.
  Future<void> tapLink(BuildContext context, int id, GraphNode node) async {
    if (node.kind == GraphNodeKind.topic) return;
    final from = linkFrom;
    if (from == null || from == node.id) {
      linkFrom = from == null ? node.id : null;
      notifyListeners();
      return;
    }
    linkFrom = null;
    await apply(context, id, (doc) => service.edits.link(doc, from, node.id));
  }

  // ---- dragging: a node to another place, or (while linking) a line to another node

  GraphNode? _dragged;
  Offset _dragStart = Offset.zero;
  bool _moved = false;

  /// Counts the steps of a drag, for the painter to see that something moved.
  int moves = 0;

  /// The line being drawn, in the graph's coordinates.
  ({Offset from, Offset to})? line;

  void dragStart(GraphNode node, Offset at) {
    _dragged = node;
    _dragStart = _linking ? at : Offset(node.x, node.y);
    _moved = false;
    if (_linking) linkFrom = null;
  }

  void dragBy(Offset by) {
    final node = _dragged;
    if (node == null) return;
    if (_linking) {
      line = (from: Offset(node.x, node.y), to: _dragStart + by);
    } else {
      node.x = _dragStart.dx + by.dx;
      node.y = _dragStart.dy + by.dy;
      _moved = true;
    }
    moves++;
    notifyListeners();
  }

  Future<void> dragEnd(BuildContext context, int id, GraphNode? Function(Offset at) nodeAt) async {
    final node = _dragged, drawn = line;
    _dragged = null;
    line = null;
    moves++;
    notifyListeners();
    if (node == null) return;
    if (drawn != null) {
      final to = nodeAt(drawn.to);
      if (to != null && to.id != node.id && to.kind != GraphNodeKind.topic && node.kind != GraphNodeKind.topic) await apply(context, id, (doc) => service.edits.link(doc, node.id, to.id));
    } else if (_moved) {
      await apply(context, id, (doc) => service.edits.moveNode(doc, node.id, node.x, node.y));
    }
  }
}

String _name(GraphNode n) => n.label.isEmpty ? n.detail : n.label;

/// The topics of the graph [id] as they are shown: what each goes by in the editing calls, and its name.
List<({String key, String name, int cluster})> _topics(GraphEditor editor, int id) {
  final r = editor.results[id];
  if (r == null) return const [];
  return [for (var c = 0; c < r.graph.clusters.length && c < r.topicKeys.length; c++) (key: r.topicKeys[c], name: r.graph.clusters[c].label, cluster: c)];
}

class _NodeText extends StatefulWidget {
  final String? title, detail;
  const _NodeText({this.title, this.detail});

  @override
  State<_NodeText> createState() => _NodeTextState();
}

class _NodeTextState extends State<_NodeText> {
  late final _title = TextEditingController(text: widget.title ?? '');
  late final _detail = TextEditingController(text: widget.detail ?? '');

  @override
  void dispose() {
    _title.dispose();
    _detail.dispose();
    super.dispose();
  }

  void _save() {
    if (_title.text.trim().isEmpty) return;
    Navigator.pop(context, (title: _title.text.trim(), detail: _detail.text.trim()));
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: Text(widget.title == null ? tr('New node') : tr('Edit node')),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(key: const ValueKey('graph-node-title'), controller: _title, autofocus: true, textInputAction: TextInputAction.next, decoration: InputDecoration(labelText: tr('Title'))),
              TextField(key: const ValueKey('graph-node-detail'), controller: _detail, minLines: 2, maxLines: 6, decoration: InputDecoration(labelText: tr('Details'))),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(key: const ValueKey('graph-node-save'), onPressed: _save, child: Text(tr('Save'))),
        ],
      );
}

class _TopicName extends StatefulWidget {
  final String? name;
  const _TopicName({this.name});

  @override
  State<_TopicName> createState() => _TopicNameState();
}

class _TopicNameState extends State<_TopicName> {
  late final _field = TextEditingController(text: widget.name ?? '');

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _save() {
    if (_field.text.trim().isNotEmpty) Navigator.pop(context, _field.text.trim());
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: Text(widget.name == null ? tr('New topic') : tr('Rename the topic')),
        content: TextField(key: const ValueKey('graph-topic-name'), controller: _field, autofocus: true, onSubmitted: (_) => _save(), decoration: InputDecoration(labelText: tr('Name of the topic'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(key: const ValueKey('graph-topic-save'), onPressed: _save, child: Text(tr('Save'))),
        ],
      );
}

/// A list to choose one thing from, with a search; the answer is its key.
class _Pick extends StatefulWidget {
  final String title;
  final List<({String key, String name})> items;
  const _Pick(this.title, this.items);

  @override
  State<_Pick> createState() => _PickState();
}

class _PickState extends State<_Pick> {
  var _query = '';

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final shown = [for (final i in widget.items) if (q.isEmpty || i.name.toLowerCase().contains(q)) i];
    return PlatformAlertDialog(
      title: Text.verbatim(widget.title),
      content: SizedBox(
        width: 420,
        height: 360,
        child: Column(children: [
          TextField(key: const ValueKey('graph-pick-search'), onChanged: (v) => setState(() => _query = v), decoration: InputDecoration(prefixIcon: const Icon(Symbols.search), hintText: tr('Search'), isDense: true)),
          Expanded(
            child: ListView.builder(
              itemCount: shown.length,
              itemBuilder: (context, i) => ListTile(
                key: ValueKey('graph-pick-${shown[i].key}'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text.verbatim(shown[i].name, maxLines: 2, overflow: TextOverflow.ellipsis),
                onTap: () => Navigator.pop(context, shown[i].key),
              ),
            ),
          ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel')))],
    );
  }
}

Future<String?> _pickNode(BuildContext context, KnowledgeGraph g, String title, {String? not}) => showDialog<String>(
      context: context,
      builder: (context) => _Pick(title, [for (final n in g.nodes) if (n.kind != GraphNodeKind.topic && n.id != not) (key: n.id, name: _name(n))]),
    );

Future<String?> _pickTopic(BuildContext context, GraphEditor editor, int id, String title, {String? not, bool none = false}) => showDialog<String>(
      context: context,
      builder: (context) => _Pick(title, [if (none) (key: 'none', name: tr('No topic')), for (final t in _topics(editor, id)) if (t.key != not) (key: t.key, name: t.name)]),
    );

/// Asks for a new node and adds it near [at] (the graph's coordinates), in the topic [topic]; its id.
Future<String?> addGraphNode(BuildContext context, GraphEditor editor, int id, {Offset? at, String? topic}) async {
  final text = await showDialog<({String title, String detail})>(context: context, builder: (context) => const _NodeText());
  if (text == null || !context.mounted) return null;
  var x = at?.dx, y = at?.dy;
  final nodes = editor.results[id]?.graph.nodes ?? const <GraphNode>[];
  // (not on top of another)
  while (x != null && y != null && nodes.any((n) => (Offset(n.x, n.y) - Offset(x!, y!)).distance < 24)) {
    x += 36;
    y += 24;
  }
  String? made;
  await editor.apply(context, id, (doc) async {
    final added = await editor.service.edits.addNode(doc, title: text.title, detail: text.detail, topic: topic, x: x, y: y);
    made = added.id;
    return added.change;
  });
  return made;
}

Future<void> addGraphTopic(BuildContext context, GraphEditor editor, int id) async {
  final name = await showDialog<String>(context: context, builder: (context) => const _TopicName());
  if (name == null || !context.mounted) return;
  await editor.apply(context, id, (doc) async => (await editor.service.edits.addTopic(doc, name)).change);
}

Future<void> _renameTopic(BuildContext context, GraphEditor editor, int id, String key, String name) async {
  final next = await showDialog<String>(context: context, builder: (context) => _TopicName(name: name));
  if (next == null || !context.mounted) return;
  await editor.apply(context, id, (doc) => editor.service.edits.renameTopic(doc, key, next));
}

Future<void> _mergeTopic(BuildContext context, GraphEditor editor, int id, String key) async {
  final into = await _pickTopic(context, editor, id, tr('Merge the topic into'), not: key);
  if (into == null || !context.mounted) return;
  await editor.apply(context, id, (doc) => editor.service.edits.mergeTopics(doc, key, into));
}

Future<void> _deleteTopic(BuildContext context, GraphEditor editor, int id, String key) => editor.apply(context, id, (doc) => editor.service.edits.deleteTopic(doc, key));

Widget _action(String key, IconData icon, String label, VoidCallback onPressed) => OutlinedButton.icon(key: ValueKey(key), onPressed: onPressed, icon: Icon(icon, size: 16), label: Text.verbatim(label));

/// The menu of a topic in the list of topics: rename, merge, delete.
class GraphTopicMenu extends StatelessWidget {
  final GraphEditor editor;
  final int graphId, cluster;
  const GraphTopicMenu({super.key, required this.editor, required this.graphId, required this.cluster});

  @override
  Widget build(BuildContext context) {
    final t = _topics(editor, graphId).where((t) => t.cluster == cluster).firstOrNull;
    if (t == null) return const SizedBox.shrink();
    return PopupMenuButton<String>(
      key: ValueKey('graph-topic-menu-$cluster'),
      tooltip: tr('This topic'),
      padding: EdgeInsets.zero,
      iconSize: 18,
      icon: const Icon(Symbols.more_vert),
      onSelected: (v) {
        switch (v) {
          case 'rename':
            unawaited(_renameTopic(context, editor, graphId, t.key, t.name));
          case 'merge':
            unawaited(_mergeTopic(context, editor, graphId, t.key));
          case 'delete':
            unawaited(_deleteTopic(context, editor, graphId, t.key));
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem(key: const ValueKey('graph-topic-rename'), value: 'rename', child: Text(tr('Rename'))),
        PopupMenuItem(key: const ValueKey('graph-topic-merge'), value: 'merge', child: Text(tr('Merge the topic into'))),
        PopupMenuItem(key: const ValueKey('graph-topic-delete'), value: 'delete', child: Text(tr('Delete'))),
      ],
    );
  }
}

/// What can be done with the chosen node, in the side panel.
class GraphNodeEditActions extends StatelessWidget {
  final GraphEditor editor;
  final int graphId;
  final GraphNode node;

  /// Chooses the node with that id.
  final void Function(String? nodeId) onSelect;

  const GraphNodeEditActions({super.key, required this.editor, required this.graphId, required this.node, required this.onSelect});

  GraphEditStore get _store => editor.service.edits;
  KnowledgeGraph get _graph => editor.results[graphId]!.graph;

  Future<void> _edit(BuildContext context) async {
    final text = await showDialog<({String title, String detail})>(context: context, builder: (context) => _NodeText(title: node.label, detail: node.detail));
    if (text == null || !context.mounted) return;
    await editor.apply(context, graphId, (doc) => _store.editNode(doc, node.id, title: text.title, detail: text.detail));
  }

  Future<void> _link(BuildContext context) async {
    final to = await _pickNode(context, _graph, tr('Link to'), not: node.id);
    if (to == null || !context.mounted) return;
    await editor.apply(context, graphId, (doc) => _store.link(doc, node.id, to));
  }

  Future<void> _merge(BuildContext context) async {
    final into = await _pickNode(context, _graph, tr('Merge into'), not: node.id);
    if (into == null || !context.mounted) return;
    await editor.apply(context, graphId, (doc) => _store.merge(doc, node.id, into));
    onSelect(into);
  }

  Future<void> _move(BuildContext context) async {
    final topic = await _pickTopic(context, editor, graphId, tr('Move to a topic'), none: true);
    if (topic == null || !context.mounted) return;
    await editor.apply(context, graphId, (doc) => _store.moveToTopic(doc, node.id, topic == 'none' ? null : topic));
  }

  @override
  Widget build(BuildContext context) {
    final result = editor.results[graphId];
    if (result == null) return const SizedBox.shrink();
    final hub = node.kind == GraphNodeKind.topic;
    final topic = hub ? _topics(editor, graphId).where((t) => t.cluster == node.cluster).firstOrNull : null;
    final reset = _action('graph-node-reset', Symbols.restart_alt, tr('Reset position'), () => editor.apply(context, graphId, (doc) => _store.resetPosition(doc, node.id)));
    final pin = node.pinned
        ? _action('graph-node-unpin', Symbols.keep_off, tr('Unpin'), () => editor.apply(context, graphId, (doc) => _store.unpinNode(doc, node.id)))
        : _action('graph-node-pin', Symbols.keep, tr('Pin in place'), () => editor.apply(context, graphId, (doc) => _store.pinNode(doc, node.id, node.x, node.y)));
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(spacing: 6, runSpacing: 6, children: [
        if (!hub) ...[
          _action('graph-node-edit', Symbols.edit, tr('Rename or edit'), () => _edit(context)),
          _action('graph-node-link', Symbols.add_link, tr('Link to'), () => _link(context)),
          _action('graph-node-merge', Symbols.merge, tr('Merge into'), () => _merge(context)),
          _action('graph-node-topic', Symbols.drive_file_move, tr('Move to a topic'), () => _move(context)),
          pin,
          reset,
          _action('graph-node-delete', Symbols.delete, tr('Delete'), () async {
            await editor.apply(context, graphId, (doc) => _store.deleteNode(doc, node.id));
            onSelect(null);
          }),
        ] else if (topic != null) ...[
          _action('graph-hub-add', Symbols.add_circle, tr('Add a node'), () async {
            final made = await addGraphNode(context, editor, graphId, at: Offset(node.x + 60, node.y + 40), topic: topic.key);
            if (made != null) onSelect(made);
          }),
          _action('graph-hub-rename', Symbols.edit, tr('Rename the topic'), () => _renameTopic(context, editor, graphId, topic.key, topic.name)),
          _action('graph-hub-merge', Symbols.merge, tr('Merge the topic into'), () => _mergeTopic(context, editor, graphId, topic.key)),
          pin,
          reset,
          _action('graph-hub-delete', Symbols.delete, tr('Delete the topic'), () async {
            await _deleteTopic(context, editor, graphId, topic.key);
            onSelect(null);
          }),
        ],
      ]),
    );
  }
}

/// The tools above the picture while it is edited.
class GraphEditBar extends StatelessWidget {
  final GraphEditor editor;
  final int graphId;
  final VoidCallback onAddNode;
  const GraphEditBar({super.key, required this.editor, required this.graphId, required this.onAddNode});

  @override
  Widget build(BuildContext context) {
    final hidden = editor.results[graphId]?.hidden.length ?? 0;
    final theme = Theme.of(context);
    return Padding(
      key: const ValueKey('graph-edit-bar'),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
          IconButton(key: const ValueKey('graph-add-node'), tooltip: tr('Add a node'), icon: const Icon(Symbols.add_circle), onPressed: onAddNode),
          IconButton(key: const ValueKey('graph-add-link'), tooltip: tr('Add a link'), isSelected: editor.linking, icon: const Icon(Symbols.add_link), onPressed: () => editor.setLinking(!editor.linking)),
          IconButton(key: const ValueKey('graph-add-topic'), tooltip: tr('New topic'), icon: const Icon(Symbols.create_new_folder), onPressed: () => addGraphTopic(context, editor, graphId)),
          IconButton(key: const ValueKey('graph-undo'), tooltip: tr('Undo'), icon: const Icon(Symbols.undo), onPressed: editor.canUndo(graphId) ? () => editor.undo(context, graphId) : null),
          IconButton(key: const ValueKey('graph-redo'), tooltip: tr('Redo'), icon: const Icon(Symbols.redo), onPressed: editor.canRedo(graphId) ? () => editor.redo(context, graphId) : null),
          IconButton(
            key: const ValueKey('graph-hidden'),
            tooltip: tr('Hidden items'),
            icon: Badge(isLabelVisible: hidden > 0, label: Text.verbatim('$hidden'), child: const Icon(Symbols.visibility_off)),
            onPressed: () => showGraphHidden(context, editor, graphId),
          ),
          TextButton(key: const ValueKey('graph-edit-done'), onPressed: () => editor.setEditing(false), child: Text(tr('Done'))),
        ]),
        Text.verbatim(
          editor.linking ? tr('Drag from one node to another, or tap one and then the other.') : tr('Drag a node to move it. Long press or double-click on empty space to add one.'),
          key: const ValueKey('graph-edit-hint'),
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ]),
    );
  }
}

/// "N edits no longer fit", with the way to the list of them.
class GraphUnmatchedBanner extends StatelessWidget {
  final GraphEditor editor;
  final int graphId;
  const GraphUnmatchedBanner({super.key, required this.editor, required this.graphId});

  @override
  Widget build(BuildContext context) {
    final count = editor.results[graphId]?.unmatchedCount ?? 0;
    if (count == 0) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('graph-unmatched'),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      padding: const EdgeInsetsDirectional.only(start: 12),
      decoration: BoxDecoration(color: scheme.tertiaryContainer, borderRadius: BorderRadius.circular(8)),
      child: Row(children: [
        Icon(Symbols.link_off, size: 18, color: scheme.onTertiaryContainer),
        const SizedBox(width: 8),
        Expanded(child: Text.verbatim(trCount(count, '{n} edit no longer fits', '{n} edits no longer fit'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onTertiaryContainer))),
        TextButton(key: const ValueKey('graph-unmatched-review'), onPressed: () => showGraphUnmatched(context, editor, graphId), child: Text(tr('Review'))),
      ]),
    );
  }
}

String _what(GraphEditWhat w) => switch (w) {
      GraphEditWhat.renamed => tr('Renamed'),
      GraphEditWhat.detail => tr('Text changed'),
      GraphEditWhat.deleted => tr('Deleted'),
      GraphEditWhat.merged => tr('Merged'),
      GraphEditWhat.linked => tr('Link added'),
      GraphEditWhat.unlinked => tr('Link removed'),
      GraphEditWhat.moved => tr('Moved to a topic'),
      GraphEditWhat.placed => tr('Moved'),
      GraphEditWhat.topicRenamed => tr('Topic renamed'),
      GraphEditWhat.topicDeleted => tr('Topic deleted'),
      GraphEditWhat.topicMerged => tr('Topic merged'),
    };

/// A sheet over the graph that follows the edits made in it.
Future<void> _sheet(BuildContext context, GraphEditor editor, List<Widget> Function(BuildContext context) children) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (context, scroll) => ListenableBuilder(
          listenable: editor,
          builder: (context, _) => ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: children(context)),
        ),
      ),
    );

/// What the edits took out of the picture, to bring back.
Future<void> showGraphHidden(BuildContext context, GraphEditor editor, int id) => _sheet(context, editor, (context) {
      final hidden = editor.results[id]?.hidden ?? const <HiddenEdit>[];
      return [
        Text(tr('Hidden items'), style: Theme.of(context).textTheme.titleMedium),
        if (hidden.isEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text(tr('Nothing is hidden.'))),
        for (final h in hidden)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text.verbatim(h.title, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text.verbatim(_what(h.what)),
            trailing: TextButton(key: ValueKey('graph-restore-${h.rowId}'), onPressed: () => editor.apply(context, id, (doc) => editor.service.edits.restore(doc, h.rowId)), child: Text(tr('Restore'))),
          ),
      ];
    });

/// The edits that name what the graph no longer has: attach them to something else, keep it as the person's own, or discard them.
Future<void> showGraphUnmatched(BuildContext context, GraphEditor editor, int id) => _sheet(context, editor, (context) {
      final store = editor.service.edits;
      final lost = editor.results[id]?.unmatched ?? const <UnmatchedEdit>[];
      Future<void> attach(UnmatchedEdit u) async {
        final to = u.isTopic ? await _pickTopic(context, editor, id, tr('Attach to a topic')) : await _pickNode(context, editor.results[id]!.graph, tr('Attach to a node'));
        if (to == null || !context.mounted) return;
        await editor.apply(context, id, (doc) => u.isTopic ? store.attachTopic(doc, u, to) : store.attach(doc, u, to));
      }

      return [
        Text(tr('Edits that no longer fit'), style: Theme.of(context).textTheme.titleMedium),
        Padding(padding: const EdgeInsets.only(top: 4), child: Text(tr('The graph was made again and these are not in it any more. Nothing is lost until you discard it.'), style: Theme.of(context).textTheme.bodySmall)),
        if (lost.isEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text(tr('Everything fits again.'))),
        for (final (i, u) in lost.indexed) ...[
          const Divider(height: 24),
          Text.verbatim(u.newTitle ?? u.title, style: Theme.of(context).textTheme.titleSmall),
          if ((u.newDetail ?? u.detail).isNotEmpty) Text.verbatim(u.newDetail ?? u.detail, maxLines: 4, overflow: TextOverflow.ellipsis),
          Text.verbatim([for (final w in u.what) _what(w)].join(', '), style: Theme.of(context).textTheme.bodySmall),
          Wrap(spacing: 8, children: [
            TextButton(key: ValueKey('graph-lost-attach-$i'), onPressed: () => attach(u), child: Text(tr('Attach elsewhere'))),
            TextButton(key: ValueKey('graph-lost-keep-$i'), onPressed: () => editor.apply(context, id, (doc) async => (await store.keepAsOwn(doc, u)).change), child: Text(tr('Keep as my own'))),
            TextButton(key: ValueKey('graph-lost-discard-$i'), onPressed: () => editor.apply(context, id, (doc) => store.discard(doc, u)), child: Text(tr('Discard'))),
          ]),
        ],
      ];
    });

// ---- the gestures on the picture

/// Takes a pointer that goes down on a node and then moves: it wins over the pan and zoom of the picture by moving first (its slop is
/// half of theirs). A tap, a second finger before it moved, and a pointer beside the nodes are left to the others.
class _NodeDragRecognizer extends OneSequenceGestureRecognizer {
  bool Function(Offset local) onNode = (_) => false;
  void Function(Offset local)? onStart;
  void Function(Offset by)? onUpdate;
  VoidCallback? onEnd;

  int? _pointer;
  Offset _local = Offset.zero, _global = Offset.zero;
  bool _dragging = false;

  @override
  bool isPointerAllowed(PointerDownEvent event) => event.buttons == kPrimaryButton && onNode(event.localPosition);

  @override
  void addPointer(PointerDownEvent event) {
    if (_pointer != null) {
      if (!_dragging) _giveUp();
      return;
    }
    super.addPointer(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _pointer = event.pointer;
    _local = event.localPosition;
    _global = event.position;
    _dragging = false;
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (event is PointerMoveEvent) {
      if (!_dragging && (event.position - _global).distance > computeHitSlop(event.kind, gestureSettings)) {
        _dragging = true;
        resolve(GestureDisposition.accepted);
        onStart?.call(_local);
      }
      if (_dragging) onUpdate?.call(event.localPosition - _local);
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      final dragged = _dragging;
      if (!dragged) resolve(GestureDisposition.rejected);
      _stop(event.pointer);
      if (dragged) onEnd?.call();
    }
  }

  void _giveUp() {
    final p = _pointer!;
    resolve(GestureDisposition.rejected);
    _stop(p);
  }

  void _stop(int pointer) {
    stopTrackingPointer(pointer);
    _pointer = null;
    _dragging = false;
  }

  @override
  void rejectGesture(int pointer) {
    if (pointer == _pointer) _stop(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'graph node drag';
}

/// The dragging of nodes, around the picture inside its pan and zoom: positions are in the picture's own coordinates.
class GraphNodeDrag extends StatelessWidget {
  final bool Function(Offset local) onNode;
  final void Function(Offset local) onStart;
  final void Function(Offset by) onUpdate;
  final VoidCallback onEnd;
  final Widget child;
  const GraphNodeDrag({super.key, required this.onNode, required this.onStart, required this.onUpdate, required this.onEnd, required this.child});

  @override
  Widget build(BuildContext context) => RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          _NodeDragRecognizer: GestureRecognizerFactoryWithHandlers<_NodeDragRecognizer>(
            _NodeDragRecognizer.new,
            (r) => r
              ..onNode = onNode
              ..onStart = onStart
              ..onUpdate = onUpdate
              ..onEnd = onEnd
              ..gestureSettings = MediaQuery.maybeGestureSettingsOf(context),
          ),
        },
        child: child,
      );
}

class _EmptyLongPress extends LongPressGestureRecognizer {
  bool Function(Offset local) empty = (_) => true;

  @override
  bool isPointerAllowed(PointerDownEvent event) => empty(event.localPosition) && super.isPointerAllowed(event);
}

/// Long press and double-click on empty space of the picture (positions are in the view's coordinates). The double-click is read
/// beside the gestures, so that a single tap is not held back.
class GraphAddGestures extends StatefulWidget {
  final bool Function(Offset local) isEmpty;
  final void Function(Offset local) onAdd;
  final Widget child;
  const GraphAddGestures({super.key, required this.isEmpty, required this.onAdd, required this.child});

  @override
  State<GraphAddGestures> createState() => _GraphAddGesturesState();
}

class _GraphAddGesturesState extends State<GraphAddGestures> {
  final _down = <int, Offset>{};
  bool _several = false;
  Offset? _tap;
  Timer? _forget;

  @override
  void dispose() {
    _forget?.cancel();
    super.dispose();
  }

  void _up(PointerUpEvent e) {
    final from = _down.remove(e.pointer);
    if (from == null || _several || (e.localPosition - from).distance > kTouchSlop || !widget.isEmpty(e.localPosition)) {
      _tap = null;
      return;
    }
    final before = _tap;
    _forget?.cancel();
    if (before != null && (before - e.localPosition).distance < kDoubleTapSlop) {
      _tap = null;
      widget.onAdd(e.localPosition);
    } else {
      _tap = e.localPosition;
      _forget = Timer(kDoubleTapTimeout, () => _tap = null);
    }
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (e) {
          if (_down.isEmpty) _several = false;
          if (e.buttons != kPrimaryButton || _down.isNotEmpty) _several = true;
          _down[e.pointer] = e.localPosition;
        },
        onPointerUp: _up,
        onPointerCancel: (e) => _down.remove(e.pointer),
        child: RawGestureDetector(
          gestures: {
            _EmptyLongPress: GestureRecognizerFactoryWithHandlers<_EmptyLongPress>(
              _EmptyLongPress.new,
              (r) => r
                ..empty = widget.isEmpty
                ..onLongPressStart = (d) {
                  _tap = null;
                  _down.clear();
                  widget.onAdd(d.localPosition);
                },
            ),
          },
          child: widget.child,
        ),
      );
}
