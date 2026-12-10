import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../../data/card_repository.dart';
import '../../data/note_repository.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../review/mastery.dart';
import '../../review/mastery_service.dart';
import '../../style/platform_dialog.dart';
import '../occlusion_editor.dart';
import '../review_export.dart';
import '../review_view.dart';
import 'card_settings_dialog.dart';
import 'common.dart';

/// The cards kept for review by where they came from. Needs no AI.
class HubCardsTab extends StatefulWidget {
  final NoteRepository repository;
  final CardRepository cards;
  final MasteryService? mastery;
  final HubScope scope;
  final DateTime Function()? clock;

  const HubCardsTab({super.key, required this.repository, required this.cards, required this.scope, this.mastery, this.clock});

  @override
  State<HubCardsTab> createState() => _HubCardsTabState();
}

class _HubCardsTabState extends State<HubCardsTab> {
  List<HubDeck>? _decks;
  StreamSubscription<void>? _sub;
  var _query = '';

  DateTime _now() => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _sub = widget.cards.changes.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final decks = await loadHubDecks(widget.cards, _now());
    if (mounted) setState(() => _decks = decks);
  }

  Future<void> _review(String source) async {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: widget.cards, source: source, repository: widget.repository, clock: widget.clock)));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return HubList(children: [
      HubToolbar(
        name: 'cards',
        onSearch: (q) => setState(() => _query = q),
        newButton: HubNewButton(name: 'cards', ways: [
          (
            key: 'hub-new-occlusion',
            icon: Symbols.select,
            label: tr('New occlusion card from picture...'),
            onPressed: () async {
              if (await newOcclusionFromPicture(context, widget.cards) != null) _load();
            },
          ),
          (
            key: 'hub-import-anki',
            icon: Symbols.file_download,
            label: tr('Import from Anki'),
            onPressed: () async {
              if (await importCardsFromAnki(context, widget.cards) != null) _load();
            },
          ),
        ]),
        actions: [
          if (_decks?.isNotEmpty ?? false)
            IconButton(key: const ValueKey('hub-export-anki'), tooltip: tr('Export to Anki'), icon: const Icon(Symbols.ios_share), onPressed: () => exportCardsToAnki(context, widget.cards, repository: widget.repository)),
          IconButton(key: const ValueKey('hub-retention'), tooltip: tr('Card settings'), icon: const Icon(Symbols.tune), onPressed: () => askRetention(context, widget.cards)),
        ],
      ),
      ..._rows(context, widget.scope.loaded ? _decks : null),
    ]);
  }

  List<Widget> _rows(BuildContext context, List<HubDeck>? all) {
    if (all == null) return const [Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator.adaptive()))];
    if (all.isEmpty) {
      return [HubQuiet(tr('No cards yet. Make them with Flashcards in the assistant of a note or on a topic of the graph, keep a maths mistake from the check, or import a deck from Anki.'), key: const ValueKey('hub-no-cards'))];
    }
    final titles = widget.scope.noteTitles;
    // the ones with cards due first, then by name
    final decks = [
      for (final d in all)
        if (widget.scope.hasNote(d.source)) (source: d.source, name: cardSourceName(d.source, titles), count: d.count, due: d.due),
    ]..sort((a, b) => (a.due > 0) != (b.due > 0) ? (a.due > 0 ? -1 : 1) : a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final shown = [for (final d in decks) if (hubMatches(d.name, _query)) d];
    if (shown.isEmpty) return [HubQuiet(tr('Nothing matches'))];
    final scheme = Theme.of(context).colorScheme;
    final index = widget.mastery?.index;
    return [
      for (final d in shown)
        ListTile(
          key: ValueKey('deck-${d.source}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: Icon(d.source == CardRepository.graphSource ? Symbols.hub : (d.source == CardRepository.pictureSource ? Symbols.image : d.source.startsWith(ankiSourcePrefix) ? Symbols.file_download : Symbols.description)),
          title: Text.verbatim(d.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text.verbatim(
              '${trCount(d.count, '{n} card', '{n} cards')} · ${d.due == 0 ? tr('none due') : tr('{n} due', {'n': d.due})}${index != null && MasteryIndex.isNoteSource(d.source) && index.forNote(d.source, _now()).recall != null ? ' · ${tr('recall {r} %', {'r': (index.forNote(d.source, _now()).recall! * 100).round()})}' : ''}',
              key: ValueKey('deck-line-${d.source}'),
              style: TextStyle(color: d.due > 0 ? scheme.primary : scheme.onSurfaceVariant)),
          trailing: PopupMenuButton<String>(
            key: ValueKey('deck-menu-${d.source}'),
            tooltip: tr('More'),
            onSelected: (v) => v == 'delete' ? _deleteDeck(d.source, d.name, d.count) : _review(d.source),
            itemBuilder: (_) => [
              PopupMenuItem(value: 'review', child: Text('Review')),
              PopupMenuItem(key: ValueKey('deck-delete-${d.source}'), value: 'delete', child: Text('Delete the cards')),
            ],
          ),
          onTap: () => _review(d.source),
        ),
    ];
  }

  /// Asks whether to delete every card of a deck (with what was answered on them), and deletes them when the answer is yes.
  Future<void> _deleteDeck(String source, String name, int count) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text.verbatim(trCount(count, 'Delete {n} card of "{name}"?', 'Delete the {n} cards of "{name}"?').replaceAll('{name}', name)),
        content: Text('The cards and what you answered on them are deleted on all your devices. The note itself stays.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancel')),
          FilledButton(key: const ValueKey('deck-delete-confirm'), onPressed: () => Navigator.pop(context, true), child: Text('Delete')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await widget.cards.removeSource(source);
    _load();
  }
}
