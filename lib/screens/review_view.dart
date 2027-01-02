import 'package:material_symbols_icons/symbols.dart';
import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'study_card.dart';

import '../ai/flashcards.dart';
import '../core/spaced_repetition.dart';
import '../data/card_repository.dart';
import '../data/note_repository.dart';
import '../data/picture_refs.dart';
import '../ink/pad_reading.dart';
import '../review/study_planner.dart';
import '../review/vocabulary.dart';
import 'card_editor.dart';
import 'card_picture.dart';
import 'occlusion_editor.dart';
import 'review_export.dart';
import 'written_answer.dart';
import '../style/platform_dialog.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';

/// A round of review: the cards that are due, one at a time. After the answer is shown the person says how well it was
/// remembered, and the card comes back when its schedule says. A card answered "again" comes back in this round too.
class ReviewScreen extends StatefulWidget {
  final CardRepository cards;

  /// Reviews only the cards of this source (a note); null: all of them.
  final String? source;

  /// Reviews only the cards of these sources (a study plan's notes); null: as [source] says.
  final Set<String>? sources;

  /// Reviews the cards that are in these decks now (see `CardRepository.groupOf`).
  final Set<String>? decks;

  /// Reviews only the cards with these ids (cards just made, say) that are due; takes the place of [source] and [sources].
  final Set<String>? cardIds;

  /// Tells what time it is (tests move it); null: the clock.
  final DateTime Function()? clock;

  /// The plans for exams: a button in the bar opens them; null: not offered.
  final StudyPlanner? planner;
  final NoteRepository? repository;

  /// Opens a note at a page (from the study plans); null: the plans cannot open notes.
  final void Function(String noteId, int? page)? onOpenNoteAt;

  /// How many new cards of a source are shown today, in place of the setting (a study plan close to its exam needs more); null: the
  /// setting ([CardRepository.newPerDay]).
  final int? newLimit;

  /// What reads answers written on the pad; null: the readers of the app.
  final PadReader? reader;

  const ReviewScreen({super.key, required this.cards, this.source, this.sources, this.decks, this.cardIds, this.clock, this.planner, this.repository, this.onOpenNoteAt, this.newLimit, this.reader});

  @override
  State<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends State<ReviewScreen> {
  DateTime _now() => (widget.clock ?? DateTime.now)();

  List<ReviewCard>? _queue;
  int _total = 0, _done = 0, _waiting = 0;
  bool _flipped = false;

  /// Whether vocabulary cards are answered by typing, and whether accents count when that is checked (see `vocabulary.dart`).
  bool _typedVocabulary = true, _typedAccents = false;

  /// Counts every change of the card in front.
  int _turn = 0;
  final _answers = <Recall, int>{for (final r in Recall.values) r: 0};

  // ---- answers written by hand, remembered per deck on this device
  static const _writeKey = 'card_write:';

  /// The deck of each card of the round (by card id), and the decks answered by hand.
  final _groups = <String, String>{};
  final _handDecks = <String>{};

  /// The pad of the card in front, and the [_turn] it was made for.
  PadAnswer? _pad;
  int _padTurn = -1;
  late final PadReader _reader = widget.reader ?? padReaderOf(context);

  PadAnswer _padNow() {
    if (_padTurn != _turn || _pad == null) {
      final old = _pad;
      if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      _pad = PadAnswer(_reader);
      _padTurn = _turn;
    }
    return _pad!;
  }

  /// The [_turn] whose kept writing was read ahead.
  int _readAhead = -1;

  String _groupOf(ReviewCard c) => _groups[c.id] ?? c.source;

  Future<void> _loadDecks(List<ReviewCard> due) async {
    final meta = await widget.cards.learning.allCardMeta();
    final hand = await widget.cards.handDecks();
    for (final c in due) {
      _groups[c.id] = CardRepository.groupOf(c, meta, hand);
    }
    for (final group in {..._groups.values}) {
      if (await widget.cards.settings?.get('$_writeKey$group') == '1') _handDecks.add(group);
    }
  }

  void _setWrite(ReviewCard card, bool write) {
    final group = _groupOf(card);
    setState(() => write ? _handDecks.add(group) : _handDecks.remove(group));
    unawaited(widget.cards.settings?.set('$_writeKey$group', write ? '1' : '0'));
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _pad?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final settings = widget.cards.settings;
    if (settings != null) {
      final typed = await settings.get(typedVocabularySetting), accents = await settings.get(typedAccentsSetting);
      _typedVocabulary = typed != '0';
      _typedAccents = accents == '1';
    }
    await widget.cards.scheduler(); // (the buttons say when a card comes back at the retention set now)
    final ids = widget.cardIds;
    final due = ids != null
        ? await widget.cards.dueIds(ids, now: _now(), newLimit: widget.newLimit)
        : await widget.cards.due(now: _now(), source: widget.source, sources: widget.sources, decks: widget.decks, newLimit: widget.newLimit);
    // (the new cards that wait for the next days, said when the round is over)
    final waiting = ids != null ? 0 : await widget.cards.newWaiting(now: _now(), source: widget.source, sources: widget.sources, decks: widget.decks, newLimit: widget.newLimit);
    // (only where the choice to write is remembered: without it every card goes by its source)
    if (settings != null) await _loadDecks(due);
    if (!mounted) return;
    setState(() {
      _queue = [...due];
      _total = due.length;
      _waiting = waiting;
    });
  }

  /// The arrows go to the next card and the one before, without answering.
  void _move(int dir) {
    final queue = _queue!;
    if (_answering || queue.length < 2) return;
    setState(() {
      dir > 0 ? queue.add(queue.removeAt(0)) : queue.insert(0, queue.removeLast());
      _flipped = false;
      _turn++;
    });
  }

  bool _answering = false; // (a rating is being saved: the keys wait, so the queue is the one that was answered)

  Future<void> _answer(Recall recall) async {
    if (_answering) return;
    final queue = _queue!;
    if (queue.isEmpty) return;
    final card = queue.first;
    _answering = true;
    final CardSchedule next;
    try {
      next = await widget.cards.review(card, recall, now: _now());
    } catch (_) {
      _answering = false;
      rethrow;
    }
    _answering = false;
    if (!mounted) return;
    setState(() {
      queue.remove(card);
      _answers[recall] = _answers[recall]! + 1;
      if (recall == Recall.again) {
        // seen again before the round ends
        queue.add(ReviewCard(id: card.id, source: card.source, card: card.card, schedule: next));
        _total++;
      }
      _done++;
      _flipped = false;
      _turn++;
    });
  }

  /// Deletes [card] (after asking) and goes on with the next one.
  Future<void> _deleteCard(ReviewCard card) async {
    if (_answering) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text('Delete this card?'),
        content: Text.verbatim(card.card.faces.$1, maxLines: 4, overflow: TextOverflow.ellipsis),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancel')),
          FilledButton(key: const ValueKey('review-delete-confirm'), onPressed: () => Navigator.pop(context, true), child: Text('Delete')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await widget.cards.remove(card.id);
    if (!mounted) return;
    setState(() {
      final before = _queue!.length;
      _queue!.removeWhere((c) => c.id == card.id);
      _total -= before - _queue!.length;
      _flipped = false;
      _turn++;
    });
  }

  /// Edits the text of [card] and shows it as it is now (a cloze number that was taken away takes its card out of the round).
  Future<void> _editCard(ReviewCard card) async {
    if (_answering || !await openCardEditor(context, widget.cards, repository: widget.repository, existing: card) || !mounted) return;
    final now = await widget.cards.byIds([for (final c in _queue!) c.id]);
    if (!mounted) return;
    setState(() {
      final before = _queue!.length;
      _queue = [for (final c in _queue!) ?now[c.id]];
      _total -= before - _queue!.length;
      _turn++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final queue = _queue;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Review cards'),
        actions: [
          if (queue != null && widget.cards.settings != null && queue.any((c) => isVocabularyCard(c.card))) _typedMenu(),
          if (queue != null && queue.isNotEmpty && RegionCard.of(queue.first.card) != null)
            IconButton(
              key: const ValueKey('edit-occlusion'),
              tooltip: tr('Add boxes...'),
              icon: const Icon(Symbols.select),
              onPressed: () async {
                final c = queue.first;
                final edited = await openOcclusionEditor(context, widget.cards, source: c.source, existing: RegionCard.of(c.card));
                if (edited != null && mounted) _load();
              },
            ),
          if (queue != null && queue.isNotEmpty && RegionCard.of(queue.first.card) == null)
            IconButton(
              key: const ValueKey('review-edit-card'),
              tooltip: tr('Edit this card'),
              icon: const Icon(Symbols.edit),
              onPressed: () => _editCard(queue.first),
            ),
          if (queue != null && queue.isNotEmpty)
            IconButton(
              key: const ValueKey('review-delete-card'),
              tooltip: tr('Delete this card'),
              icon: const Icon(Symbols.delete),
              onPressed: () => _deleteCard(queue.first),
            ),
          IconButton(
            key: const ValueKey('import-anki'),
            tooltip: tr('Import from Anki'),
            icon: const Icon(Symbols.file_download),
            onPressed: () async {
              if (await importCardsFromAnki(context, widget.cards) != null && mounted) _load();
            },
          ),
          IconButton(
            key: const ValueKey('export-anki'),
            tooltip: tr('Export to Anki'),
            icon: const Icon(Symbols.ios_share),
            onPressed: () => exportCardsToAnki(context, widget.cards, repository: widget.repository, source: widget.source, decks: widget.decks),
          ),
        ],
      ),
      body: SafeArea(
        child: queue == null
            ? const Center(child: CircularProgressIndicator.adaptive())
            : queue.isEmpty
                ? _finished(context)
                : _card(context, queue.first),
      ),
    );
  }

  /// The choices for vocabulary cards: answer by typing, and whether accents have to be right.
  Widget _typedMenu() => PopupMenuButton<String>(
        key: const ValueKey('review-typed-menu'),
        tooltip: tr('Typing the answers of vocabulary cards'),
        icon: const Icon(Symbols.keyboard),
        onSelected: (what) {
          setState(() {
            if (what == 'typed') _typedVocabulary = !_typedVocabulary;
            if (what == 'accents') _typedAccents = !_typedAccents;
          });
          final settings = widget.cards.settings;
          if (what == 'typed') unawaited(settings?.set(typedVocabularySetting, _typedVocabulary ? '1' : '0'));
          if (what == 'accents') unawaited(settings?.set(typedAccentsSetting, _typedAccents ? '1' : '0'));
        },
        itemBuilder: (_) => [
          CheckedPopupMenuItem(key: const ValueKey('review-typed'), value: 'typed', checked: _typedVocabulary, child: Text(tr('Type the answer'))),
          CheckedPopupMenuItem(key: const ValueKey('review-typed-accents'), value: 'accents', checked: _typedAccents, enabled: _typedVocabulary, child: Text(tr('Accents have to be right'))),
        ],
      );

  Widget _card(BuildContext context, ReviewCard review) {
    final scheme = Theme.of(context).colorScheme;
    final now = _now();
    final region = RegionCard.of(review.card);
    final write = _handDecks.contains(_groupOf(review));
    final pad = write ? _padNow() : null;
    final flipped = _flipped;
    final written = review.card.media?[inkMediaKey];
    // (the picture is read while the question is up, so that it stands under the answer as soon as the card is turned)
    if (written is String && _readAhead != _turn) {
      _readAhead = _turn;
      widget.cards.picture(written).ignore(); // (a picture that cannot be read is simply not shown)
    }
    return StudyCard(
      cardKey: _turn,
      front: review.card.faces.$1,
      back: review.card.faces.$2,
      // (a card of a part of a page: its picture on the question, unless the picture is the answer, and on the answer)
      picture: region == null ? null : (front) => front && region.reverse ? null : CardPicture(cards: widget.cards, region: region, front: front),
      flipped: _flipped,
      writing: pad == null
          ? null
          : StudyWriting(answer: pad, pad: WrittenAnswer(key: ValueKey('written-$_turn'), answer: pad, writable: !flipped, editable: !flipped, small: true, settings: widget.cards.settings)),
      // (what was written when the card was got wrong in a quiz or a practice exam stands under its answer)
      under: written is! String ? null : (front) => front ? null : KeptInkPicture(cards: widget.cards, id: written),
      onFlip: () => setState(() => _flipped = !_flipped),
      typedCheck: _typedVocabulary && isVocabularyCard(review.card) ? (typed) => answersMatch(typed, review.card.back, accents: _typedAccents) : null,
      onMove: _move,
      ratings: [
        for (final r in Recall.values)
          StudyRating(key: ValueKey('review-${r.name}'), label: r.label, hint: review.schedule.previewLabel(r, now, fsrs: widget.cards.fsrs), primary: r == Recall.good),
      ],
      onRate: (i) => _answer(Recall.values[i]),
      progress: _total == 0 ? 0 : _done / _total,
      autofocus: true,
      // (a Wrap: on a phone, and with large text, the switch goes under the line instead of squeezing it)
      header: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
        Text.verbatim(tr('{n} left', {'n': _queue!.length}), key: const ValueKey('review-left'), style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        TypeWriteSwitch(write: write, onChanged: flipped ? null : (v) => _setWrite(review, v)),
      ]),
    );
  }

  Widget _finished(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(padding: const EdgeInsets.all(24), children: [
      Icon(Symbols.task_alt, size: 28, color: scheme.onSurfaceVariant),
      const SizedBox(height: 12),
      Text(_done == 0 ? 'No cards are due.' : 'All done for now.', key: const ValueKey('review-done'), style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 4),
      if (_done > 0)
        Text.verbatim(
          tr('{n} reviewed: {again} again, {hard} hard, {good} good, {easy} easy', {
            'n': _done,
            'again': _answers[Recall.again]!,
            'hard': _answers[Recall.hard]!,
            'good': _answers[Recall.good]!,
            'easy': _answers[Recall.easy]!,
          }),
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      if (_waiting > 0)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text.verbatim(trCount(_waiting, '{n} new card comes on the next days: a big set is learnt in pieces.', '{n} new cards come on the next days: a big set is learnt in pieces.'),
              key: const ValueKey('review-new-waiting'), style: TextStyle(color: scheme.onSurfaceVariant)),
        ),
      const SizedBox(height: 16),
      Align(alignment: AlignmentDirectional.centerStart, child: FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))),
    ]);
  }
}
