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
import '../card_browser.dart';
import '../card_editor.dart';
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

  /// Opens a note at a page (from the card browser); null: not offered.
  final void Function(String noteId, int? page)? onOpenNoteAt;

  const HubCardsTab({super.key, required this.repository, required this.cards, required this.scope, this.mastery, this.clock, this.onOpenNoteAt});

  @override
  State<HubCardsTab> createState() => _HubCardsTabState();
}

class _HubCardsTabState extends State<HubCardsTab> {
  List<HubDeck>? _decks;
  Map<String, String> _names = const {};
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
    final loaded = await loadHubDecks(widget.cards, _now());
    if (mounted) {
      setState(() {
        _decks = loaded.decks;
        _names = loaded.names;
      });
    }
  }

  Future<void> _review(HubDeck deck) async {
    await Navigator.push(
        context, MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: widget.cards, source: deck.ids == null ? deck.source : null, cardIds: deck.ids, repository: widget.repository, clock: widget.clock)));
    _load();
  }

  Future<void> _browse([String? deck]) async {
    await Navigator.push(
        context, MaterialPageRoute<void>(builder: (_) => CardBrowser(repository: widget.repository, cards: widget.cards, scope: widget.scope, deck: deck, onOpenNoteAt: widget.onOpenNoteAt, clock: widget.clock)));
    _load();
  }

  Future<void> _newCard() async {
    await openCardEditor(context, widget.cards, repository: widget.repository);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return HubList(children: [
      HubToolbar(
        name: 'cards',
        onSearch: (q) => setState(() => _query = q),
        newButton: HubNewButton(name: 'cards', ways: [
          (key: 'hub-new-card', icon: Symbols.edit, label: tr('New card'), onPressed: _newCard),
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
          if (_decks?.isNotEmpty ?? false) IconButton(key: const ValueKey('hub-browse-cards'), tooltip: tr('All cards'), icon: const Icon(Symbols.list), onPressed: _browse),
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
    // the cards of notes that are gone are one line of their own; of the other decks, those with cards due come first, then by name
    final lost = [for (final d in all) if (widget.scope.hasNote(d.source) && isDeletedSource(d.source, titles)) d];
    final decks = [
      for (final d in all)
        if (widget.scope.hasNote(d.source) && !isDeletedSource(d.source, titles)) (deck: d, name: cardSourceName(d.source, titles, _names)),
    ]..sort((a, b) => (a.deck.due > 0) != (b.deck.due > 0) ? (a.deck.due > 0 ? -1 : 1) : a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final shown = [for (final d in decks) if (hubMatches(d.name, _query)) d];
    final lostCount = lost.fold<int>(0, (n, d) => n + d.count);
    final showLost = lostCount > 0 && hubMatches(tr('Deleted notes'), _query);
    if (shown.isEmpty && !showLost) return [HubQuiet(tr('Nothing matches'))];
    final scheme = Theme.of(context).colorScheme;
    final index = widget.mastery?.index;
    IconData iconOf(String source) => source == CardRepository.graphSource
        ? Symbols.hub
        : source == CardRepository.pictureSource
            ? Symbols.image
            : source.startsWith(ankiSourcePrefix)
                ? Symbols.file_download
                : source.startsWith(CardRepository.handPrefix)
                    ? Symbols.style
                    : Symbols.description;
    return [
      for (final (:deck, :name) in shown)
        ListTile(
          key: ValueKey('deck-${deck.source}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: Icon(iconOf(deck.source)),
          title: Text.verbatim(name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text.verbatim(
              '${trCount(deck.count, '{n} card', '{n} cards')} · ${deck.due == 0 ? tr('none due') : tr('{n} due', {'n': deck.due})}${index != null && MasteryIndex.isNoteSource(deck.source) && index.forNote(deck.source, _now()).recall != null ? ' · ${tr('recall {r} %', {'r': (index.forNote(deck.source, _now()).recall! * 100).round()})}' : ''}',
              key: ValueKey('deck-line-${deck.source}'),
              style: TextStyle(color: deck.due > 0 ? scheme.primary : scheme.onSurfaceVariant)),
          trailing: PopupMenuButton<String>(
            key: ValueKey('deck-menu-${deck.source}'),
            tooltip: tr('More'),
            onSelected: (v) => switch (v) { 'delete' => _deleteDeck(deck, name), 'browse' => _browse(deck.source), _ => _review(deck) },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'review', child: Text('Review')),
              PopupMenuItem(key: ValueKey('deck-browse-${deck.source}'), value: 'browse', child: Text('Show the cards')),
              PopupMenuItem(key: ValueKey('deck-delete-${deck.source}'), value: 'delete', child: Text('Delete the cards')),
            ],
          ),
          onTap: () => _review(deck),
        ),
      if (showLost)
        ListTile(
          key: const ValueKey('deck-deleted-notes'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: const Icon(Symbols.delete_history),
          title: Text('Deleted notes', maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text.verbatim(trCount(lostCount, '{n} card', '{n} cards'), style: TextStyle(color: scheme.onSurfaceVariant)),
          onTap: () => _browse(CardBrowser.deletedNotes),
        ),
    ];
  }

  /// Asks whether to delete every card of a deck (with what was answered on them), and deletes them when the answer is yes.
  Future<void> _deleteDeck(HubDeck deck, String name) async {
    final source = deck.source, count = deck.count;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text.verbatim(trCount(count, 'Delete {n} card of "{name}"?', 'Delete the {n} cards of "{name}"?').replaceAll('{name}', name)),
        content: Text.verbatim(tr(MasteryIndex.isNoteSource(source)
            ? 'The cards and what you answered on them are deleted on all your devices. The note itself stays.'
            : 'The cards and what you answered on them are deleted on all your devices.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancel')),
          FilledButton(key: const ValueKey('deck-delete-confirm'), onPressed: () => Navigator.pop(context, true), child: Text('Delete')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    deck.ids == null ? await widget.cards.removeSource(source) : await widget.cards.removeAll(deck.ids!);
    if (source.startsWith(CardRepository.handPrefix)) await widget.cards.learning.remove(source.substring(CardRepository.handPrefix.length));
    _load();
  }
}
