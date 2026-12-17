import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../../ai/ai_service.dart';
import '../../data/card_repository.dart';
import '../../data/note_repository.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../nativeshare/native_share_service.dart';
import '../../nativeshare/share_model.dart';
import '../../review/deck_share.dart';
import '../../review/course.dart';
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
import 'deck_dialogs.dart';
import 'deck_share_dialogs.dart';
import 'make_cards.dart';

/// The cards kept for review by where they came from. Needs no AI.
class HubCardsTab extends StatefulWidget {
  final NoteRepository repository;
  final CardRepository cards;
  final MasteryService? mastery;
  final HubScope scope;

  /// The assistant that writes cards from a note ("Make cards from a note..."); null: it is not there (or switched off).
  final AiService? ai;

  /// The courses a deck can be given to; null: none.
  final CourseRepository? courses;
  final DateTime Function()? clock;

  /// Opens a note at a page (from the card browser); null: not offered.
  final void Function(String noteId, int? page)? onOpenNoteAt;

  /// Sharing with people (decks can be shared through it); null: not offered.
  final NativeShareService? shares;

  const HubCardsTab({super.key, required this.repository, required this.cards, required this.scope, this.courses, this.mastery, this.clock, this.onOpenNoteAt, this.shares, this.ai});

  @override
  State<HubCardsTab> createState() => _HubCardsTabState();
}

class _HubCardsTabState extends State<HubCardsTab> {
  List<HubDeck>? _decks;
  Map<String, DeckInfo> _info = const {};
  Map<String, FollowedDeck> _followed = const {};
  Map<String, String> _published = const {};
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
    final settings = widget.cards.settings;
    final share = settings == null ? null : DeckShare(widget.cards.database, settings);
    final followed = {for (final d in (await share?.followed())?.values ?? const <FollowedDeck>[]) d.group: d};
    final published = await share?.chosen() ?? const <String, String>{};
    if (mounted) {
      setState(() {
        _decks = loaded.decks;
        _info = loaded.info;
        _followed = followed;
        _published = published;
      });
    }
  }

  Future<void> _review(HubDeck deck) async {
    await Navigator.push(
        context, MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: widget.cards, decks: {deck.group}, repository: widget.repository, clock: widget.clock)));
    _load();
  }

  Future<void> _browse([String? deck]) async {
    await Navigator.push(
        context, MaterialPageRoute<void>(builder: (_) => CardBrowser(repository: widget.repository, cards: widget.cards, scope: widget.scope, deck: deck, onOpenNoteAt: widget.onOpenNoteAt, clock: widget.clock)));
    _load();
  }

  Future<void> _newCard() async {
    await openCardEditor(context, widget.cards, repository: widget.repository, course: widget.scope.courseId);
    _load();
  }

  String _name(String group) => deckName(group, widget.scope.noteTitles, _info);

  /// The decks cards can be moved into (those of deleted notes and deleted decks are none), by name.
  List<DeckChoice> get _targets => [
        for (final d in _decks ?? const <HubDeck>[])
          if (!isLostDeck(d.group, widget.scope.noteTitles, _info) && !_gone(d.group) && CardRepository.deckRowId(d.group) != null) (group: d.group, name: _name(d.group)),
      ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  /// A deck made by hand whose row was deleted while cards of it were left.
  bool _gone(String group) => group.startsWith(CardRepository.handPrefix) && !_info.containsKey(group);

  Set<String> _taken([String? but]) => {for (final d in _decks ?? const <HubDeck>[]) if (d.group != but) _name(d.group).toLowerCase()};

  List<({String id, String name})> get _courses => [
        for (final c in widget.courses?.courses.values ?? const <Course>[])
          if (widget.scope.folderNames[c.folderId] case final name?) (id: c.folderId, name: name),
      ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  /// Whether the deck goes to other people: it was published into a shared folder, or it is given to a course that is shared.
  bool _isPublished(String group) {
    if (_published.containsKey(group)) return true;
    final course = _info[group]?.course;
    return course != null && (widget.shares?.given.any((s) => s.kind == ShareKind.folder && s.rootId == course && s.state == ShareState.active) ?? false);
  }

  DeckShare? get _share => widget.cards.settings == null ? null : DeckShare(widget.cards.database, widget.cards.settings!);

  Future<void> _shareDeck(HubDeck deck, String name) async {
    final shares = widget.shares, share = _share;
    if (shares == null || share == null) return;
    await showShareDeck(context, service: shares, repository: widget.repository, decks: share, group: deck.group, name: name);
    if (mounted) _load();
  }

  Future<void> _copyDeck(HubDeck deck, String name) async {
    final share = _share;
    if (share == null) return;
    final copyName = await askPrivateCopy(context, name: name);
    if (copyName == null || !mounted) return;
    await share.privateCopy(deck.group, copyName, course: _info[deck.group]?.course);
    if (mounted) _load();
  }

  Future<void> _newDeck() async {
    final name = await askDeckName(context, title: tr('New deck'), confirm: tr('Create'), taken: _taken());
    if (name == null) return;
    await widget.cards.handDeck(name, course: widget.scope.courseId);
    if (mounted) _load();
  }

  Future<void> _rename(HubDeck deck) async {
    final name = await askDeckName(context, title: tr('Rename the deck'), confirm: tr('Rename'), initial: _gone(deck.group) ? '' : _name(deck.group), taken: _taken(deck.group));
    if (name == null) return;
    await widget.cards.renameDeck(deck.group, name);
    if (mounted) _load();
  }

  Future<void> _giveToCourse(HubDeck deck) async {
    final chosen = await askDeckCourse(context,
        courses: _courses, current: _info[deck.group]?.course, none: tr(MasteryIndex.isNoteSource(deck.group) ? "The note's course" : 'No course'));
    if (chosen == null) return;
    await widget.cards.setDeckCourse(deck.group, chosen.course);
    if (mounted) _load();
  }

  Future<void> _merge(HubDeck deck) async {
    final chosen = await pickDeck(context,
        title: tr('Merge "{name}" into...', {'name': _name(deck.group)}),
        explain: tr('The cards move into the deck you pick. They still count for the notes they come from.'),
        decks: [for (final t in _targets) if (t.group != deck.group) t]);
    if (chosen?.group == null) return;
    await widget.cards.mergeDecks(deck.group, chosen!.group!);
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    return HubList(children: [
      HubToolbar(
        name: 'cards',
        onSearch: (q) => setState(() => _query = q),
        newButton: HubNewButton(name: 'cards', ways: [
          (key: 'hub-new-card', icon: Symbols.edit, label: tr('New card'), onPressed: _newCard),
          (key: 'hub-new-deck', icon: Symbols.style, label: tr('New deck'), onPressed: _newDeck),
          (
            key: 'hub-cards-from-note',
            icon: Symbols.auto_awesome,
            label: tr('Make cards from a note...'),
            onPressed: () async {
              await makeCardsFromNote(context, repository: widget.repository, cards: widget.cards, course: widget.scope.courseId, ai: widget.ai, clock: widget.clock);
              _load();
            },
          ),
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
    final here = [for (final d in all) if (widget.scope.hasDeck(d.group, _info[d.group])) d];
    // the cards of notes that are gone are one line of their own; of the other decks, those with cards due come first, then by name
    final lost = [for (final d in here) if (isLostDeck(d.group, titles, _info)) d];
    final decks = [
      for (final d in here)
        if (!isLostDeck(d.group, titles, _info)) (deck: d, name: _name(d.group)),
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
          key: ValueKey('deck-${deck.group}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: Icon(iconOf(deck.group)),
          title: Text.verbatim(name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Builder(builder: (context) {
            final line = Text.verbatim(
                '${trCount(deck.count, '{n} card', '{n} cards')} · ${deck.due == 0 ? tr('none due') : tr('{n} due', {'n': deck.due})}${index != null && MasteryIndex.isNoteSource(deck.group) && index.forNote(deck.group, _now()).recall != null ? ' · ${tr('recall {r} %', {'r': (index.forNote(deck.group, _now()).recall! * 100).round()})}' : ''}',
                key: ValueKey('deck-line-${deck.group}'),
                style: TextStyle(color: deck.due > 0 ? scheme.primary : scheme.onSurfaceVariant));
            final shared = deckShareLine(_followed[deck.group], published: _isPublished(deck.group));
            if (shared.isEmpty) return line;
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.verbatim(shared, key: ValueKey('deck-share-line-${deck.group}'), style: TextStyle(color: scheme.onSurfaceVariant)),
              line,
            ]);
          }),
          trailing: PopupMenuButton<String>(
            key: ValueKey('deck-menu-${deck.group}'),
            tooltip: tr('More'),
            onSelected: (v) => switch (v) {
              'delete' => _deleteDeck(deck, name),
              'browse' => _browse(deck.group),
              'rename' => _rename(deck),
              'course' => _giveToCourse(deck),
              'merge' => _merge(deck),
              'share' => _shareDeck(deck, name),
              'copy' => _copyDeck(deck, name),
              _ => _review(deck),
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'review', child: Text('Review')),
              PopupMenuItem(key: ValueKey('deck-browse-${deck.group}'), value: 'browse', child: Text('Show the cards')),
              if (CardRepository.deckRowId(deck.group) != null) PopupMenuItem(key: ValueKey('deck-rename-${deck.group}'), value: 'rename', child: Text('Rename...')),
              if (_courses.isNotEmpty && !_gone(deck.group) && CardRepository.deckRowId(deck.group) != null)
                PopupMenuItem(key: ValueKey('deck-course-${deck.group}'), value: 'course', child: Text('Course...')),
              if (_targets.any((t) => t.group != deck.group)) PopupMenuItem(key: ValueKey('deck-merge-${deck.group}'), value: 'merge', child: Text('Merge into...')),
              if (widget.shares != null && widget.cards.settings != null && !_followed.containsKey(deck.group) && !DeckShare.isFollowedGroup(deck.group))
                PopupMenuItem(key: ValueKey('deck-share-${deck.group}'), value: 'share', child: Text('Share the deck...')),
              if (_followed.containsKey(deck.group)) PopupMenuItem(key: ValueKey('deck-copy-${deck.group}'), value: 'copy', child: Text('Make a private copy...')),
              PopupMenuItem(
                  key: ValueKey('deck-delete-${deck.group}'), value: 'delete', child: Text(deck.group.startsWith(CardRepository.handPrefix) ? 'Delete the deck' : 'Delete the cards')),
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

  /// Asks whether to delete a deck and the cards in it (with what was answered on them), and deletes them when the answer is yes.
  Future<void> _deleteDeck(HubDeck deck, String name) async {
    final count = deck.count;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text.verbatim(count == 0
            ? tr('Delete the deck "{name}"?', {'name': name})
            : trCount(count, 'Delete {n} card of "{name}"?', 'Delete the {n} cards of "{name}"?').replaceAll('{name}', name)),
        content: Text.verbatim(tr(count == 0
            ? 'The deck is deleted on all your devices.'
            : MasteryIndex.isNoteSource(deck.group)
                ? 'The cards and what you answered on them are deleted on all your devices. The note itself stays.'
                : 'The cards and what you answered on them are deleted on all your devices.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancel')),
          FilledButton(key: const ValueKey('deck-delete-confirm'), onPressed: () => Navigator.pop(context, true), child: Text('Delete')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await widget.cards.deleteDeck(deck.group);
    if (mounted) _load();
  }
}
