import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../core/cloze.dart';
import '../ai/flashcards.dart';
import '../data/card_repository.dart';
import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/platform_dialog.dart';
import '../widgets/note_picker_dialog.dart';
import 'occlusion_editor.dart';
import 'review_export.dart' show ankiSourcePrefix;
import 'study_card.dart';

/// Writes a new card (without [existing]) or changes [existing]: a card of a part of a picture opens the [OcclusionEditor], the others
/// the [CardEditor]. [source] is where a new card goes when it is not chosen (a note, or `hand:<deck>`). True when something was saved.
Future<bool> openCardEditor(BuildContext context, CardRepository cards, {NoteRepository? repository, ReviewCard? existing, String? source, String? course}) async {
  final region = existing == null ? null : RegionCard.of(existing.card);
  if (region != null) return await openOcclusionEditor(context, cards, source: existing!.source, existing: region) != null;
  return await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => CardEditor(cards: cards, repository: repository, existing: existing, source: source, course: course))) ?? false;
}

/// Writes a question for a practice exam, or changes one that is no card yet ([draft]): nothing is saved here, the answer is the cards
/// it makes (one for each hidden part of a cloze text); null: given up.
Future<List<Flashcard>?> writeQuestion(BuildContext context, CardRepository cards, {Flashcard? draft}) =>
    Navigator.push<List<Flashcard>>(context, MaterialPageRoute(builder: (_) => CardEditor(cards: cards, draftOnly: true, draft: draft)));

/// A question and an answer, or a text with hidden parts, in Markdown with `$...$` formulas, beside the card as it is studied.
class CardEditor extends StatefulWidget {
  final CardRepository cards;

  /// To name notes and to choose one for a new card; null: new cards go to decks made by hand only.
  final NoteRepository? repository;

  /// The card that is changed (its kind and deck stay); null: a new one.
  final ReviewCard? existing;

  /// Where a new card goes at first.
  final String? source;

  /// The course a deck made here is given to; null: none.
  final String? course;

  /// Only the words are written (no deck, nothing saved): the cards are given back. [draft] is what there is already.
  final bool draftOnly;
  final Flashcard? draft;

  const CardEditor({super.key, required this.cards, this.repository, this.existing, this.source, this.course, this.draftOnly = false, this.draft});

  @override
  State<CardEditor> createState() => _CardEditorState();
}

/// The choices of the deck list that are not decks.
const _newDeck = 'new', _aNote = 'note';

class _CardEditorState extends State<CardEditor> {
  late final Flashcard? _initial = widget.existing?.card ?? widget.draft;
  late String _kind = _initial?.kind ?? CardKind.basic;
  late final _front = TextEditingController(text: _initial?.front ?? '');
  late final _back = TextEditingController(text: _initial?.back ?? '');
  final _name = TextEditingController();

  /// The deck a new card goes to: a source, [_newDeck], or null while the decks are read.
  late String? _target = widget.source;
  Map<String, String> _decks = const {};

  /// What was given to decks, by group.
  Map<String, DeckInfo> _info = const {};
  List<NoteSummary> _notes = const [];

  /// Which hidden part the preview asks for.
  late int _number = widget.existing?.card.clozeNumber ?? 1;
  bool _saving = false;

  bool get _cloze => _kind == CardKind.cloze;

  bool get _dirty {
    final card = _initial;
    return _front.text != (card?.front ?? '') || _back.text != (card?.back ?? '');
  }

  bool get _ready =>
      !_saving &&
      (_cloze ? hasCloze(_front.text) : _front.text.trim().isNotEmpty && _back.text.trim().isNotEmpty) &&
      (widget.existing != null || widget.draftOnly || (_target == _newDeck ? _name.text.trim().isNotEmpty : _target != null));

  @override
  void initState() {
    super.initState();
    for (final c in [_front, _back, _name]) {
      c.addListener(() => setState(() {}));
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _front.dispose();
    _back.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (widget.existing != null || widget.draftOnly) return;
    final decks = await widget.cards.handDecks();
    final info = await widget.cards.decks();
    final notes = await widget.repository?.listNotes() ?? const <NoteSummary>[];
    if (!mounted) return;
    setState(() {
      _decks = decks;
      _info = info;
      _notes = notes;
      _target ??= decks.isEmpty ? _newDeck : '${CardRepository.handPrefix}${decks.keys.first}';
    });
  }

  String _noteName(String id) => [for (final n in _notes) if (n.id == id) n.shownTitle].firstOrNull ?? tr('A deleted note');

  Future<void> _chooseNote() async {
    final note = await showDialog<NoteSummary>(context: context, builder: (_) => NotePickerDialog(notes: _notes, title: 'Choose a note'));
    if (note != null && mounted) setState(() => _target = note.id);
  }

  /// Hides what is selected in the text as the next cloze number.
  void _hide() {
    final selection = _front.selection;
    if (!selection.isValid) return;
    final text = hideAsCloze(_front.text, selection.start, selection.end);
    if (text == _front.text) return;
    _front.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: selection.end + text.length - _front.text.length));
  }

  Future<void> _save() async {
    if (!_ready) return;
    final existing = widget.existing;
    setState(() => _saving = true);
    final navigator = Navigator.of(context);
    if (widget.draftOnly) {
      navigator.pop(_cloze ? clozeCards(_front.text.trim(), extra: _back.text.trim()) : [Flashcard(_front.text.trim(), _back.text.trim())]);
      return;
    }
    if (existing != null && _cloze) {
      final numbers = clozeNumbers(_front.text);
      final gone = [for (final s in await widget.cards.clozeSiblings(existing)) if (!numbers.contains(s.card.clozeNumber)) s];
      if (!mounted) return;
      if (gone.isNotEmpty && !await _ask(trCount(gone.length, 'A hidden part was taken away: delete its card?', '{n} hidden parts were taken away: delete their cards?'), 'Delete')) {
        if (mounted) setState(() => _saving = false);
        return;
      }
    }
    if (existing == null) {
      final source = _target == _newDeck ? '${CardRepository.handPrefix}${await widget.cards.handDeck(_name.text, course: widget.course)}' : _target!;
      if (_cloze) {
        await widget.cards.createCloze(source, _front.text, extra: _back.text);
      } else {
        await widget.cards.createCard(source, _front.text, _back.text);
      }
    } else if (_cloze) {
      await widget.cards.editCloze(existing, _front.text, extra: _back.text);
    } else {
      await widget.cards.editCard(existing.id, _front.text, _back.text);
    }
    navigator.pop(true);
  }

  Future<bool> _ask(String question, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => PlatformAlertDialog(
          title: Text.verbatim(question),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(key: const ValueKey('card-editor-confirm'), onPressed: () => Navigator.pop(context, true), child: Text(yes)),
          ],
        ),
      ) ==
      true;

  Widget _deckField() {
    final target = _target;
    final isNote = target != null && target != _newDeck && !target.startsWith(CardRepository.handPrefix);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      InputDecorator(
        decoration: InputDecoration(labelText: tr('Deck'), border: const OutlineInputBorder(), isDense: true),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: const ValueKey('card-editor-deck'),
            isExpanded: true,
            isDense: true,
            value: target == null || (target.startsWith(CardRepository.handPrefix) && !_decks.containsKey(target.substring(CardRepository.handPrefix.length))) ? null : target,
            items: [
              for (final MapEntry(:key, :value) in _decks.entries) DropdownMenuItem(value: '${CardRepository.handPrefix}$key', child: Text.verbatim(value, overflow: TextOverflow.ellipsis)),
              if (isNote)
                DropdownMenuItem(
                  value: target,
                  child: Text.verbatim(
                      _info[target]?.name ?? (target.startsWith(ankiSourcePrefix) ? tr('Anki: {deck}', {'deck': target.substring(ankiSourcePrefix.length)}) : tr('Cards of "{name}"', {'name': _noteName(target)})),
                      overflow: TextOverflow.ellipsis),
                ),
              if (_notes.isNotEmpty) const DropdownMenuItem(value: _aNote, child: Text('Cards of a note...')),
              const DropdownMenuItem(value: _newDeck, child: Text('New deck...')),
            ],
            onChanged: (v) => v == _aNote ? unawaited(_chooseNote()) : setState(() => _target = v),
          ),
        ),
      ),
      if (target == _newDeck) ...[
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('card-editor-deck-name'),
          controller: _name,
          decoration: InputDecoration(labelText: tr('Name of the new deck'), border: const OutlineInputBorder(), isDense: true),
        ),
      ],
    ]);
  }

  Widget _field(String key, TextEditingController c, String label, {bool autofocus = false}) => TextField(
        key: ValueKey(key),
        controller: c,
        autofocus: autofocus,
        minLines: 3,
        maxLines: 10,
        keyboardType: TextInputType.multiline,
        decoration: InputDecoration(labelText: label, alignLabelWithHint: true, border: const OutlineInputBorder()),
      );

  List<Widget> _form(BuildContext context) {
    final quiet = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return [
      if (widget.existing == null) ...[
        SegmentedButton<String>(
          key: const ValueKey('card-editor-kind'),
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: CardKind.basic, label: Text('Question and answer', textAlign: TextAlign.center)),
            ButtonSegment(value: CardKind.cloze, label: Text('Hidden words', textAlign: TextAlign.center)),
          ],
          selected: {_kind},
          onSelectionChanged: (s) => setState(() => _kind = s.single),
        ),
        const SizedBox(height: 12),
        if (!widget.draftOnly) ...[_deckField(), const SizedBox(height: 12)],
      ],
      _field('card-editor-front', _front, _cloze ? tr('Text') : tr('Question'), autofocus: true),
      if (_cloze) ...[
        const SizedBox(height: 4),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(key: const ValueKey('card-editor-hide'), onPressed: _hide, icon: const Icon(Symbols.visibility_off), label: const Text('Hide the selection')),
        ),
        Text('Select the words to hide, then press the button. Each hidden part becomes a card.', style: quiet),
      ],
      const SizedBox(height: 12),
      _field('card-editor-back', _back, _cloze ? tr('Added to the answer (optional)') : tr('Answer')),
      const SizedBox(height: 4),
      Text(r'Markdown works, and formulas between $ signs.', style: quiet),
    ];
  }

  List<Widget> _preview(BuildContext context) {
    final numbers = _cloze ? clozeNumbers(_front.text) : const <int>[];
    final number = numbers.contains(_number) ? _number : numbers.firstOrNull ?? 1;
    final (front, back) = _cloze ? Flashcard.cloze(_front.text, number, extra: _back.text).faces : (_front.text, _back.text);
    return [
      Text('Preview', style: Theme.of(context).textTheme.titleSmall),
      if (numbers.length > 1)
        Wrap(spacing: 8, children: [
          for (final n in numbers)
            ChoiceChip(key: ValueKey('card-editor-number-$n'), label: Text.verbatim(tr('Card {n}', {'n': n})), selected: n == number, onSelected: (_) => setState(() => _number = n)),
        ]),
      const SizedBox(height: 8),
      // (a new face for new words: its Markdown is read when it is made)
      SizedBox(height: 220, child: CardFace(key: ValueKey('preview-front-$front'), front: true, text: front)),
      const SizedBox(height: 8),
      SizedBox(height: 220, child: CardFace(key: ValueKey('preview-back-$back'), front: false, text: back)),
    ];
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_dirty || _saving,
        onPopInvokedWithResult: (popped, _) async {
          if (popped) return;
          final navigator = Navigator.of(context);
          if (await _ask(tr('Discard what you wrote?'), 'Discard')) navigator.pop();
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(widget.draftOnly ? (widget.draft == null ? 'New question' : 'Edit question') : widget.existing == null ? 'New card' : 'Edit card', overflow: TextOverflow.ellipsis),
            actions: [
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 8),
                child: FilledButton(key: const ValueKey('card-editor-save'), onPressed: _ready ? () => unawaited(_save()) : null, child: const Text('Save')),
              ),
            ],
          ),
          body: SafeArea(
            child: LayoutBuilder(builder: (context, box) {
              Widget column(List<Widget> children) => Align(
                    alignment: Alignment.topCenter,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 720), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children)),
                    ),
                  );
              if (box.maxWidth < 900) return column([..._form(context), const SizedBox(height: 16), ..._preview(context)]);
              return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: column(_form(context))), Expanded(child: column(_preview(context)))]);
            }),
          ),
        ),
      );
}
