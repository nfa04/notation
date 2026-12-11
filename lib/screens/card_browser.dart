import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ai/flashcards.dart';
import '../data/card_repository.dart';
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/mastery.dart';
import '../style/platform_dialog.dart';
import 'card_editor.dart';
import 'hub/common.dart';

/// One card as a line of the browser.
class _Line {
  final ReviewCard card;

  /// The deck it is in (see `CardRepository.groupOf`) and that deck's name.
  final String group, deck;
  final String question;

  /// What the search looks through, in small letters.
  final String words;
  final bool suspended;

  /// Its note is not there any more.
  final bool lost;

  /// The note that can be opened; null: none.
  final String? note;
  final int? page;

  const _Line({required this.card, required this.group, required this.deck, required this.question, required this.words, required this.suspended, required this.lost, this.note, this.page});
}

/// Every card, or those of one deck: searched, edited, suspended, deleted, one at a time or several.
class CardBrowser extends StatefulWidget {
  /// The deck that stands for the cards of notes that are gone.
  static const deletedNotes = 'deleted';

  final NoteRepository repository;
  final CardRepository cards;

  /// What the hub is narrowed to.
  final HubScope scope;

  /// The deck shown at first (a source, `hand:<deck>`, or [deletedNotes]); null: all.
  final String? deck;
  final void Function(String noteId, int? page)? onOpenNoteAt;
  final DateTime Function()? clock;

  const CardBrowser({super.key, required this.repository, required this.cards, required this.scope, this.deck, this.onOpenNoteAt, this.clock});

  @override
  State<CardBrowser> createState() => _CardBrowserState();
}

class _CardBrowserState extends State<CardBrowser> {
  List<_Line>? _lines;
  Map<String, String> _decks = const {};
  late String? _deck = widget.deck;
  var _query = '';
  final _selected = <String>{};
  StreamSubscription<void>? _sub;
  var _loading = 0;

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
    final turn = ++_loading;
    final all = await widget.cards.all();
    final meta = await widget.cards.learning.allCardMeta();
    final decks = await widget.cards.handDecks();
    final titles = {for (final n in await widget.repository.listNotes()) n.id: n.shownTitle};
    if (!mounted || turn != _loading) return;
    final names = <String, String>{};
    final lines = <_Line>[];
    // (the newest first)
    for (final c in all.reversed) {
      final group = CardRepository.groupOf(c, meta, decks);
      if (!widget.scope.hasNote(group)) continue;
      final lost = isDeletedSource(group, titles);
      final deck = names[group] ??= lost ? tr('Deleted notes') : cardSourceName(group, titles, decks);
      final (front, back) = c.card.faces;
      final region = RegionCard.of(c.card);
      final plain = front.replaceAll('**', '').replaceAll(RegExp(r'\s+'), ' ').trim();
      final note = region?.note ?? (MasteryIndex.isNoteSource(c.source) ? c.source : null);
      lines.add(_Line(
        card: c,
        group: group,
        deck: deck,
        question: plain.isEmpty ? tr('Picture card') : plain,
        words: '$front\n$back\n$deck'.toLowerCase(),
        suspended: meta[c.id]?.suspended ?? false,
        lost: lost,
        note: titles.containsKey(note) ? note : null,
        page: region?.page ?? c.card.page,
      ));
    }
    setState(() {
      _lines = lines;
      _decks = decks;
      _selected.retainAll({for (final l in lines) l.card.id});
    });
  }

  bool _inDeck(_Line l) => _deck == null || (_deck == CardBrowser.deletedNotes ? l.lost : l.group == _deck);

  List<_Line> get _shown {
    final q = _query.trim().toLowerCase();
    return [for (final l in _lines ?? const <_Line>[]) if (_inDeck(l) && (q.isEmpty || l.words.contains(q))) l];
  }

  Future<void> _edit(_Line l) async {
    if (await openCardEditor(context, widget.cards, repository: widget.repository, existing: l.card) && mounted) _load();
  }

  Future<void> _new() async {
    final deck = _deck == CardBrowser.deletedNotes ? null : _deck;
    // (cards of the graph and of pictures are not written by hand)
    final source = deck == CardRepository.graphSource || deck == CardRepository.pictureSource ? null : deck;
    if (await openCardEditor(context, widget.cards, repository: widget.repository, source: source) && mounted) _load();
  }

  void _open(_Line l) {
    Navigator.popUntil(context, (r) => r.isFirst);
    widget.onOpenNoteAt!(l.note!, l.page);
  }

  Future<void> _suspend(Iterable<String> ids, bool suspended) async {
    await widget.cards.setSuspended(ids.toList(), suspended);
    if (mounted) _load();
  }

  Future<void> _delete(List<String> ids) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text.verbatim(trCount(ids.length, 'Delete {n} card?', 'Delete {n} cards?')),
        content: const Text('The cards and what you answered on them are deleted on all your devices.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('browser-delete-confirm'), onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await widget.cards.removeAll(ids);
    if (mounted) _load();
  }

  /// Puts cards of deleted notes into a deck made by hand.
  Future<void> _move(List<String> ids) async {
    final name = await showDialog<String>(context: context, builder: (_) => _DeckDialog(names: [..._decks.values]));
    if (name == null || name.trim().isEmpty || !mounted) return;
    await widget.cards.learning.setDeck(ids, await widget.cards.handDeck(name));
    if (!mounted) return;
    setState(_selected.clear);
    _load();
  }

  Widget _tile(_Line l) {
    final scheme = Theme.of(context).colorScheme;
    final id = l.card.id;
    return ListTile(
      key: ValueKey('card-$id'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      selected: _selected.contains(id),
      leading: Checkbox(
        key: ValueKey('card-select-$id'),
        value: _selected.contains(id),
        onChanged: (v) => setState(() => v == true ? _selected.add(id) : _selected.remove(id)),
      ),
      title: Text.verbatim(l.question, maxLines: 1, overflow: TextOverflow.ellipsis, style: l.suspended ? TextStyle(color: scheme.onSurfaceVariant) : null),
      subtitle: Text.verbatim(
        [if (l.suspended) tr('Suspended'), l.deck, if (l.page != null) tr('page {n}', {'n': l.page! + 1})].join(' · '),
        key: ValueKey('card-line-$id'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: PopupMenuButton<String>(
        key: ValueKey('card-menu-$id'),
        tooltip: tr('More'),
        onSelected: (v) => switch (v) {
          'edit' => _edit(l),
          'open' => _open(l),
          'suspend' => _suspend([id], !l.suspended),
          'move' => _move([id]),
          _ => _delete([id]),
        },
        itemBuilder: (_) => [
          const PopupMenuItem(key: ValueKey('card-edit'), value: 'edit', child: Text('Edit')),
          if (l.note != null && widget.onOpenNoteAt != null) const PopupMenuItem(key: ValueKey('card-open'), value: 'open', child: Text('Open note')),
          PopupMenuItem(key: const ValueKey('card-suspend'), value: 'suspend', child: Text(l.suspended ? 'Unsuspend' : 'Suspend')),
          if (l.lost) const PopupMenuItem(key: ValueKey('card-move'), value: 'move', child: Text('Move to a deck…')),
          const PopupMenuItem(key: ValueKey('card-delete'), value: 'delete', child: Text('Delete')),
        ],
      ),
      onTap: () => _selected.isEmpty ? _edit(l) : setState(() => _selected.contains(id) ? _selected.remove(id) : _selected.add(id)),
      onLongPress: () => setState(() => _selected.add(id)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lines = _lines;
    final shown = _shown;
    final chosen = [for (final l in lines ?? const <_Line>[]) if (_selected.contains(l.card.id)) l];
    final ids = [for (final l in chosen) l.card.id];
    final allSuspended = chosen.isNotEmpty && chosen.every((l) => l.suspended);
    // the decks there are, by name
    final decks = {for (final l in lines ?? const <_Line>[]) if (!l.lost) l.group: l.deck}.entries.toList()..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    final hasLost = lines?.any((l) => l.lost) ?? false;
    final deckValue = _deck == null || (_deck == CardBrowser.deletedNotes ? hasLost : decks.any((d) => d.key == _deck)) ? _deck : null;
    return Scaffold(
      appBar: AppBar(
        leading: _selected.isEmpty ? null : IconButton(key: const ValueKey('browser-unselect'), tooltip: tr('Cancel'), icon: const Icon(Symbols.close), onPressed: () => setState(_selected.clear)),
        title: Text.verbatim(_selected.isEmpty ? tr('All cards') : tr('{n} selected', {'n': _selected.length}), overflow: TextOverflow.ellipsis),
        actions: [
          if (_selected.isEmpty) IconButton(key: const ValueKey('browser-new-card'), tooltip: tr('New card'), icon: const Icon(Symbols.add), onPressed: _new),
          IconButton(
              key: const ValueKey('browser-select-all'),
              tooltip: tr('Select all'),
              icon: const Icon(Symbols.select_all),
              onPressed: shown.isEmpty ? null : () => setState(() => _selected.addAll([for (final l in shown) l.card.id]))),
          if (_selected.isNotEmpty) ...[
            IconButton(
                key: const ValueKey('browser-suspend'),
                tooltip: allSuspended ? tr('Unsuspend') : tr('Suspend'),
                icon: Icon(allSuspended ? Symbols.play_circle : Symbols.pause_circle),
                onPressed: () => _suspend(ids, !allSuspended)),
            if (chosen.every((l) => l.lost)) IconButton(key: const ValueKey('browser-move'), tooltip: tr('Move to a deck…'), icon: const Icon(Symbols.drive_file_move), onPressed: () => _move(ids)),
            IconButton(key: const ValueKey('browser-delete'), tooltip: tr('Delete'), icon: const Icon(Symbols.delete), onPressed: () => _delete(ids)),
          ],
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(builder: (context, box) {
          final side = box.maxWidth > HubList.maxWidth + 32 ? (box.maxWidth - HubList.maxWidth) / 2 : 16.0;
          return Column(children: [
            Padding(
              padding: EdgeInsets.fromLTRB(side, 8, side, 0),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                TextField(
                  key: const ValueKey('browser-search'),
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(prefixIcon: const Icon(Symbols.search), hintText: tr('Search'), border: const OutlineInputBorder(), isDense: true),
                ),
                DropdownButton<String?>(
                  key: const ValueKey('browser-deck'),
                  isExpanded: true,
                  value: deckValue,
                  items: [
                    const DropdownMenuItem(value: null, child: Text('All decks')),
                    for (final d in decks) DropdownMenuItem(value: d.key, child: Text.verbatim(d.value, overflow: TextOverflow.ellipsis)),
                    if (hasLost) const DropdownMenuItem(value: CardBrowser.deletedNotes, child: Text('Deleted notes')),
                  ],
                  onChanged: (v) => setState(() {
                    _deck = v;
                    _selected.clear(); // (what is not shown is not acted on)
                  }),
                ),
              ]),
            ),
            Expanded(
              child: lines == null
                  ? const Center(child: CircularProgressIndicator.adaptive())
                  : shown.isEmpty
                      ? Center(child: HubQuiet(lines.isEmpty ? tr('No cards yet.') : tr('Nothing matches')))
                      : ListView.builder(
                          key: const ValueKey('browser-list'),
                          padding: EdgeInsets.fromLTRB(side, 0, side, 32),
                          // (every line is as high as this one: thousands of cards scroll without being measured)
                          prototypeItem: const ListTile(leading: Checkbox(value: false, onChanged: null), title: Text.verbatim('M', maxLines: 1), subtitle: Text.verbatim('M', maxLines: 1)),
                          itemCount: shown.length,
                          itemBuilder: (context, i) => _tile(shown[i]),
                        ),
            ),
          ]);
        }),
      ),
    );
  }
}

/// Asks for a deck made by hand: one there is, or the name of a new one. The answer is its name.
class _DeckDialog extends StatefulWidget {
  final List<String> names;
  const _DeckDialog({required this.names});

  @override
  State<_DeckDialog> createState() => _DeckDialogState();
}

class _DeckDialogState extends State<_DeckDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: const Text('Move to a deck…'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final n in widget.names) TextButton(key: ValueKey('move-deck-$n'), onPressed: () => Navigator.pop(context, n), child: Text.verbatim(n)),
            TextField(key: const ValueKey('move-deck-name'), controller: _name, decoration: InputDecoration(labelText: tr('Name of the new deck'))),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('move-deck-confirm'), onPressed: () => Navigator.pop(context, _name.text), child: const Text('Move')),
        ],
      );
}
