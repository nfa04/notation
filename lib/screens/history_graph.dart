part of 'history_panel.dart';

/// The versions of a note as a graph: a lane for each line of work, merges joining them, tags and branches named, runs of automatic
/// versions folded into one, and what was set aside on top.
class _GraphView extends StatefulWidget {
  final _HistoryPanelState panel;
  final List<NoteVersion> versions;

  const _GraphView({required this.panel, required this.versions});

  @override
  State<_GraphView> createState() => _GraphViewState();
}

/// What is dragged in the graph: one version, or a folded run of them (from [oldest] to [newest]).
typedef _Dragged = ({NoteVersion newest, NoteVersion oldest, String title});

class _GraphViewState extends State<_GraphView> {
  _Dragged? _dragging;
  Map<String, List<String>> _tags = const {};
  Map<String, List<String>> _heads = const {}; // version -> the branches that are at it
  List<({String name, NoteVersion version})> _stashes = const [];
  final Set<String> _open = {};

  NoteHistory get _history => widget.panel.widget.history;
  String get _noteId => widget.panel.widget.noteId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_GraphView old) {
    super.didUpdateWidget(old);
    _load();
  }

  Future<void> _load() async {
    final tags = await _history.tags(_noteId);
    final stashes = await _history.stashes(_noteId);
    final heads = <String, List<String>>{};
    for (final b in await _history.branches(_noteId)) {
      final at = await _history.head(_noteId, b.name);
      if (at != null) (heads[at.id] ??= []).add(b.name);
    }
    if (!mounted) return;
    setState(() {
      _tags = tags;
      _stashes = stashes;
      _heads = heads;
    });
  }

  /// Cherry-picks what was dragged: the same review as from the menu.
  Future<void> _dropped(_Dragged d) => widget.panel._review(tr('Cherry-pick "{what}"', {'what': d.title}), HistoryOperation.cherryPick,
      () => _history.prepareCherryPick(d.newest, from: d.oldest), what: d.title);

  /// [child], which can be dragged to where the note is to get the changes of [data]. By touch it is held first, so that the list
  /// still scrolls.
  Widget _draggable(_Dragged data, Widget child) {
    if (widget.panel.widget.applyChanges == null) return child;
    final scheme = Theme.of(context).colorScheme;
    final feedback = Material(
      color: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6), side: BorderSide(color: scheme.outlineVariant)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Text.verbatim(data.title, style: Theme.of(context).textTheme.bodySmall),
      ),
    );
    void started() => setState(() => _dragging = data);
    void ended(DraggableDetails _) {
      if (mounted) setState(() => _dragging = null);
    }

    final touch = switch (Theme.of(context).platform) { TargetPlatform.android || TargetPlatform.iOS => true, _ => false };
    return touch
        ? LongPressDraggable<_Dragged>(data: data, feedback: feedback, dragAnchorStrategy: pointerDragAnchorStrategy, onDragStarted: started, onDragEnd: ended, child: child)
        : Draggable<_Dragged>(data: data, feedback: feedback, dragAnchorStrategy: pointerDragAnchorStrategy, onDragStarted: started, onDragEnd: ended, child: child);
  }

  /// [child] as a place to drop on: the version the note is at, and the strip that shows while something is dragged.
  Widget _dropTarget({required Key key, required Widget Function(bool over) builder}) => DragTarget<_Dragged>(
        key: key,
        // (the version the note is at dropped onto itself is a slip of the finger, not a pick)
        onWillAcceptWithDetails: (d) => !(_heads[d.data.newest.id]?.contains(widget.panel._active) ?? false),
        onAcceptWithDetails: (d) => _dropped(d.data),
        builder: (context, candidates, _) => builder(candidates.isNotEmpty),
      );

  Future<void> _stash() async {
    final name = await _askName(context, title: tr('Set changes aside...'));
    if (name == null || name.isEmpty || !mounted) return;
    await widget.panel._guarded(() async {
      await widget.panel.widget.current();
      final base = await _history.stash(_noteId, name);
      if (base != null) await widget.panel.widget.apply!(base);
    });
  }

  /// Asks before something is done that takes versions away for good.
  Future<void> _confirmed(String title, String what, String ok, Future<void> Function() job) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text.verbatim(title),
        content: Text.verbatim(what),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('graph-confirm'), onPressed: () => Navigator.pop(context, true), child: Text.verbatim(ok)),
        ],
      ),
    );
    if (yes == true && mounted) await widget.panel._guarded(job);
  }

  Future<void> _tag(NoteVersion v) async {
    final name = await _askName(context, title: tr('Add a tag...'));
    if (name == null || name.isEmpty || !mounted) return;
    await widget.panel._guarded(() => _history.addTag(v, name));
  }

  /// A name at a version. It gives way (cut short) where the panel is narrow.
  Widget _chip(String text, IconData icon) => Flexible(
        child: Padding(
          padding: const EdgeInsetsDirectional.only(end: 6),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 13),
            const SizedBox(width: 2),
            Flexible(child: Text.verbatim(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelSmall)),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final byId = {for (final v in widget.versions) if (v.reason != VersionReason.stash) v.id: v};
    final Parents parents = {for (final v in byId.values) v.id: [for (final p in v.parents) if (byId.containsKey(p)) p]};
    final times = {for (final v in byId.values) v.id: v.at.millisecondsSinceEpoch};
    bool plain(String id) {
      final v = byId[id]!;
      return !v.manual && (v.reason == VersionReason.edit || v.reason == VersionReason.left) && !_tags.containsKey(id) && !_heads.containsKey(id);
    }

    final order = newestFirst(parents, times);
    final runs = foldRuns(order, parents, plain);
    // a folded run is one node: its newest, made from what its oldest was made from
    final hidden = <String>{};
    final drawn = <String, List<String>>{...parents};
    for (final run in runs.entries) {
      if (_open.contains(run.key)) continue;
      hidden.addAll(run.value.skip(1));
      drawn[run.key] = parents[run.value.last]!;
    }
    final shown = [for (final id in order) if (!hidden.contains(id)) id];
    final rows = layoutLanes(shown, drawn);
    final lanes = rows.fold(1, (n, r) => [n, r.lane + 1, for (final i in [...r.through, ...r.below]) i + 1].reduce((a, b) => a > b ? a : b));
    final scheme = Theme.of(context).colorScheme;

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(key: const ValueKey('stash-new'), onPressed: _stash, icon: const Icon(Symbols.inventory_2, size: 18), label: const Text('Set changes aside...')),
        ),
      ),
      for (final s in _stashes)
        ListTile(
          key: ValueKey('stash-${s.name}'),
          dense: true,
          leading: const Icon(Symbols.inventory_2, size: 18),
          title: Text.verbatim(tr('Set aside: {name}', {'name': s.name})),
          subtitle: Text.verbatim(_when(context, s.version.at)),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(
              tooltip: tr('Bring back'),
              icon: const Icon(Symbols.unarchive, size: 18),
              onPressed: () => widget.panel._review(tr('Set aside: {name}', {'name': s.name}), HistoryOperation.cherryPick, () => _history.prepareCherryPick(s.version), what: s.name),
            ),
            IconButton(
              tooltip: tr('Throw away'),
              icon: const Icon(Symbols.delete, size: 18),
              onPressed: () => _confirmed(tr('Throw away "{name}"?', {'name': s.name}), tr('The changes that were set aside are deleted. This cannot be undone.'), tr('Throw away'),
                  () => _history.dropStash(_noteId, s.name)),
            ),
          ]),
        ),
      Expanded(
        child: Stack(children: [
          Positioned.fill(
              child: ListView.builder(
          itemCount: rows.length,
          itemBuilder: (context, i) {
            final row = rows[i];
            final v = byId[row.id]!;
            final run = !_open.contains(v.id) ? runs[v.id] : null;
            final tags = _tags[v.id] ?? const <String>[];
            final heads = _heads[v.id] ?? const <String>[];
            final title = run == null ? versionTitle(v) : tr('{n} automatic versions', {'n': run.length});
            final line = SizedBox(
              height: 52,
              child: Row(children: [
                SizedBox(width: 14.0 * lanes + 8, height: 52, child: CustomPaint(painter: _LanePainter(row, scheme.outline, scheme.primary, folded: run != null))),
                Expanded(
                  child: _draggable(
                    (newest: v, oldest: run == null ? v : byId[run.last]!, title: title),
                    InkWell(
                    key: ValueKey('graph-${v.id}'),
                    onTap: () => run == null ? widget.panel._show(v, widget.versions) : setState(() => _open.add(v.id)),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text.verbatim(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
                      Row(children: [
                        for (final b in heads) _chip(b, Symbols.account_tree),
                        for (final t in tags) _chip(t, Symbols.sell),
                        Flexible(child: Text.verbatim(_when(context, v.at), maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant))),
                      ]),
                    ]),
                  )),
                ),
                PopupMenuButton<String>(
                  key: ValueKey('graph-menu-${v.id}'),
                  tooltip: tr('More'),
                  onSelected: (c) {
                    if (c == 'show') {
                      setState(() => _open.add(v.id));
                    } else if (c == 'squash') {
                      _confirmed(tr('Combine into one?'), tr('Only the newest of these versions is kept; the others are deleted. This cannot be undone.'), tr('Combine into one'),
                          () => _history.squash(_noteId, [for (final id in run!.skip(1)) byId[id]!]));
                    } else if (c == 'tag') {
                      _tag(v);
                    } else if (c.startsWith('untag:')) {
                      widget.panel._guarded(() => _history.removeTag(_noteId, c.substring(6)));
                    } else if (c.startsWith('merge:')) {
                      widget.panel._merge(c.substring(6));
                    } else if (c.startsWith('rebase:')) {
                      widget.panel._rebase(c.substring(7));
                    } else if (c == 'pick' && run != null) {
                      _dropped((newest: v, oldest: byId[run.last]!, title: title)); // (the whole run, as dragging it does)
                    } else {
                      widget.panel._menu(c, v, widget.versions);
                    }
                  },
                  itemBuilder: (_) => [
                    if (run != null) const PopupMenuItem(value: 'show', child: Text('Show them')),
                    if (run != null) const PopupMenuItem(value: 'squash', child: Text('Combine into one')),
                    const PopupMenuItem(value: 'preview', child: Text('Preview')),
                    const PopupMenuItem(value: 'compare', child: Text('Compare with now')),
                    const PopupMenuItem(value: 'restore', child: Text('Restore')),
                    const PopupMenuItem(value: 'branch', child: Text('Branch from this version')),
                    const PopupMenuItem(value: 'pick', child: Text('Cherry-pick changes...')),
                    const PopupMenuItem(value: 'revert', child: Text('Revert changes...')),
                    for (final b in heads)
                      if (b != widget.panel._active) PopupMenuItem(value: 'merge:$b', child: Text.verbatim(tr('Merge "{from}" into "{into}"', {'from': b, 'into': widget.panel._active}))),
                    for (final b in heads)
                      if (b != widget.panel._active && widget.panel.widget.apply != null)
                        PopupMenuItem(value: 'rebase:$b', child: Text.verbatim(tr('Rebase "{branch}" onto "{onto}"', {'branch': widget.panel._active, 'onto': b}))),
                    const PopupMenuItem(value: 'tag', child: Text('Add a tag...')),
                    for (final t in tags) PopupMenuItem(value: 'untag:$t', child: Text.verbatim(tr('Remove the tag "{name}"', {'name': t}))),
                  ],
                ),
              ]),
            );
            if (!heads.contains(widget.panel._active) || widget.panel.widget.applyChanges == null) return line;
            return _dropTarget(
              key: const ValueKey('graph-drop-head'),
              builder: (over) => ColoredBox(color: over ? scheme.primaryContainer : Colors.transparent, child: line),
            );
          },
        )),
          // (the version the note is at may be scrolled out of sight)
          if (_dragging != null)
            Positioned(
              left: 8,
              right: 8,
              bottom: 8,
              child: _dropTarget(
                key: const ValueKey('graph-drop-strip'),
                builder: (over) => DecoratedBox(
                  decoration: BoxDecoration(
                      color: over ? scheme.primaryContainer : scheme.surfaceContainerHigh, border: Border.all(color: scheme.primary), borderRadius: BorderRadius.circular(8)),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Text.verbatim(tr('Drop here to cherry-pick into "{branch}"', {'branch': widget.panel._active}), textAlign: TextAlign.center),
                  ),
                ),
              ),
            ),
        ]),
      ),
    ]);
  }
}

/// One row of the lanes: the lines through it and the dot of its version.
class _LanePainter extends CustomPainter {
  final GraphRow row;
  final Color line, dot;
  final bool folded;

  _LanePainter(this.row, this.line, this.dot, {required this.folded});

  @override
  void paint(Canvas canvas, Size size) {
    double x(int lane) => 11 + 14.0 * lane;
    final middle = size.height / 2;
    final paint = Paint()
      ..color = line
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    for (final i in row.through) {
      canvas.drawLine(Offset(x(i), 0), Offset(x(i), size.height), paint);
    }
    for (final i in row.above) {
      canvas.drawLine(Offset(x(i), 0), Offset(x(row.lane), middle), paint);
    }
    for (final i in row.below) {
      canvas.drawLine(Offset(x(row.lane), middle), Offset(x(i), size.height), paint);
    }
    final at = Offset(x(row.lane), middle);
    if (folded) {
      for (final dy in const [-5.0, 0.0, 5.0]) {
        canvas.drawCircle(at.translate(0, dy), 2, Paint()..color = dot);
      }
    } else {
      canvas.drawCircle(at, 4.5, Paint()..color = dot);
    }
  }

  @override
  bool shouldRepaint(covariant _LanePainter old) => old.row != row || old.line != line || old.dot != dot || old.folded != folded;
}
