import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../../data/knowledge_repository.dart' show SavedGraph;
import '../../graph/graph_service.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../graph_view.dart' show deleteGraphWithDialog, renameGraphWithDialog;
import 'common.dart';

/// The kept knowledge graphs. Opening or making one goes to the graph view ([onOpen], [onNew]; null: not offered). A blank one, to be
/// filled by hand, needs no AI: it is offered whenever a graph can be opened.
class HubMapsTab extends StatefulWidget {
  final GraphService service;
  final HubScope scope;
  final void Function(int graphId)? onOpen;
  final VoidCallback? onNew;

  const HubMapsTab({super.key, required this.service, required this.scope, this.onOpen, this.onNew});

  @override
  State<HubMapsTab> createState() => _HubMapsTabState();
}

class _HubMapsTabState extends State<HubMapsTab> {
  var _query = '';
  var _read = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _blank() async {
    final id = await widget.service.createBlank();
    widget.onOpen?.call(id);
  }

  Future<void> _load() async {
    try {
      await widget.service.refresh(force: true);
    } catch (_) {
      // (graphs that cannot be read: none shown)
    }
    if (mounted) setState(() => _read = true);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.service,
        builder: (context, _) => HubList(children: [
          HubToolbar(
            name: 'maps',
            onSearch: (q) => setState(() => _query = q),
            newButton: widget.onNew == null && widget.onOpen == null
                ? null
                : HubNewButton(name: 'maps', ways: [
                    if (widget.onNew != null) (key: 'hub-new-map', icon: Symbols.hub, label: tr('Generate graph'), onPressed: widget.onNew!),
                    if (widget.onOpen != null) (key: 'hub-new-blank-map', icon: Symbols.edit, label: tr('New blank graph'), onPressed: () => unawaited(_blank())),
                  ]),
          ),
          ..._list(context),
        ]),
      );

  List<Widget> _list(BuildContext context) {
    final graphs = [for (final g in widget.service.graphs.reversed) if (widget.scope.hasFolder(g.folderId)) g];
    if (graphs.isEmpty) {
      if (!_read) return const [Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator.adaptive()))];
      return [HubQuiet(tr('No maps yet. A map shows how the topics in your notes hang together.'), key: const ValueKey('hub-no-maps'))];
    }
    final shown = [for (final g in graphs) if (hubMatches(g.name, _query)) g];
    if (shown.isEmpty) return [HubQuiet(tr('Nothing matches'))];
    return [for (final g in shown) _row(context, g)];
  }

  Widget _row(BuildContext context, SavedGraph g) => ListTile(
        key: ValueKey('hub-map-${g.id}'),
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        leading: Icon(g.mode == 'notes' ? Symbols.description : Symbols.lightbulb_outline),
        title: Text.verbatim(g.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text.verbatim(
            '${g.mode == 'notes' ? tr('Notes') : tr('Facts')} · ${widget.scope.folderNames[g.folderId] ?? tr('All notes')} · ${MaterialLocalizations.of(context).formatMediumDate(g.builtAt)}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        trailing: PopupMenuButton<String>(
          key: ValueKey('hub-map-menu-${g.id}'),
          tooltip: tr('This graph'),
          onSelected: (v) {
            switch (v) {
              case 'rename':
                unawaited(renameGraphWithDialog(context, widget.service, g));
              case 'delete':
                unawaited(deleteGraphWithDialog(context, widget.service, g));
              default:
                widget.onOpen?.call(g.id);
            }
          },
          itemBuilder: (context) => [
            if (widget.onOpen != null) PopupMenuItem(value: 'open', child: Text(tr('Open'))),
            PopupMenuItem(key: ValueKey('hub-map-rename-${g.id}'), value: 'rename', child: Text(tr('Rename'))),
            PopupMenuItem(key: ValueKey('hub-map-delete-${g.id}'), value: 'delete', child: Text(tr('Delete'))),
          ],
        ),
        onTap: widget.onOpen == null ? null : () => widget.onOpen!(g.id),
      );
}
