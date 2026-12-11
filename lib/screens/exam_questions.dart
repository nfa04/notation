import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../data/card_repository.dart';
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../review/mock_exam.dart';
import '../style/platform_dialog.dart';
import 'card_browser.dart';
import 'card_editor.dart';
import 'hub/common.dart';
import 'hub/deck_dialogs.dart' show DeckChoice;

/// Asks for the title of an exam; null: not changed.
Future<String?> askExamTitle(BuildContext context, String current) => showDialog<String>(context: context, builder: (_) => _TitleDialog(current));

class _TitleDialog extends StatefulWidget {
  final String current;

  const _TitleDialog(this.current);

  @override
  State<_TitleDialog> createState() => _TitleDialogState();
}

class _TitleDialogState extends State<_TitleDialog> {
  late final _title = TextEditingController(text: widget.current);

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = _title.text.trim();
    return PlatformAlertDialog(
      title: const Text('Rename the practice exam'),
      content: TextField(
        key: const ValueKey('exam-title'),
        controller: _title,
        autofocus: true,
        decoration: InputDecoration(labelText: tr('Title')),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => title.isNotEmpty ? Navigator.pop(context, title) : null,
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const ValueKey('exam-title-confirm'), onPressed: title.isEmpty ? null : () => Navigator.pop(context, title), child: const Text('Save')),
      ],
    );
  }
}

/// Asks which decks a practice exam draws from; null: given up.
Future<Set<String>?> pickExamDecks(BuildContext context, List<DeckChoice> decks) {
  final chosen = <String>{};
  return showDialog<Set<String>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('Which decks?'),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final d in decks)
            CheckboxListTile(
              key: ValueKey('exam-deck-${d.group}'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: chosen.contains(d.group),
              onChanged: (v) => setState(() => v == true ? chosen.add(d.group) : chosen.remove(d.group)),
              title: Text.verbatim(d.name),
            ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('exam-decks-confirm'), onPressed: chosen.isEmpty ? null : () => Navigator.pop(context, chosen), child: const Text('Continue')),
        ],
      ),
    ),
  );
}

/// The questions of a practice exam, chosen by hand: cards picked in the card browser and questions written in the card editor. Gives
/// back the questions and the time, or nothing; nothing is saved here but what is changed on a card that is already there.
class ExamQuestionsScreen extends StatefulWidget {
  final NoteRepository repository;
  final CardRepository cards;
  final List<ExamPick> picks;

  /// The time of the exam as it is; null: it goes by the number of questions.
  final int? minutes;

  /// Whether saving starts a new exam.
  final bool start;

  const ExamQuestionsScreen({super.key, required this.repository, required this.cards, required this.picks, this.minutes, required this.start});

  @override
  State<ExamQuestionsScreen> createState() => _ExamQuestionsScreenState();
}

class _ExamQuestionsScreenState extends State<ExamQuestionsScreen> {
  late final List<ExamPick> _picks = [...widget.picks];
  late int? _minutes = widget.minutes;
  bool _changed = false;

  int get _time => _minutes ?? (_picks.length * 2).clamp(1, 180);

  Future<void> _pickCards() async {
    final here = await widget.cards.byIds([for (final p in _picks) ?p.id]);
    if (!mounted) return;
    final chosen = await Navigator.push<Set<String>>(
        context, MaterialPageRoute(builder: (_) => CardBrowser(repository: widget.repository, cards: widget.cards, scope: HubScope(), picking: {...here.keys})));
    if (chosen == null) return;
    final found = await widget.cards.byIds(chosen);
    if (!mounted) return;
    setState(() {
      _changed = true;
      // (what was not in the browser to be ticked stays: questions not made yet, and those whose card is gone)
      _picks.removeWhere((p) => p.id != null && here.containsKey(p.id) && !found.containsKey(p.id));
      final had = {for (final p in _picks) ?p.id};
      _picks.addAll([for (final c in found.values) if (!had.contains(c.id)) (id: c.id, card: c.card)]);
    });
  }

  Future<void> _write() async {
    final cards = await writeQuestion(context, widget.cards);
    if (cards == null || !mounted) return;
    setState(() {
      _changed = true;
      _picks.addAll([for (final c in cards) (id: null, card: c)]);
    });
  }

  Future<void> _edit(int i) async {
    final pick = _picks[i];
    final id = pick.id;
    final card = id == null ? null : (await widget.cards.byIds([id]))[id];
    if (!mounted) return;
    if (card == null) {
      // (a question that is no card yet, or no longer)
      if (id != null) return;
      final written = await writeQuestion(context, widget.cards, draft: pick.card);
      if (written == null || !mounted) return;
      setState(() {
        _changed = true;
        _picks.replaceRange(i, i + 1, [for (final c in written) (id: null, card: c)]);
      });
      return;
    }
    if (!await openCardEditor(context, widget.cards, repository: widget.repository, existing: card)) return;
    final after = (await widget.cards.byIds([card.id]))[card.id];
    if (!mounted) return;
    setState(() {
      if (after == null) {
        _picks.removeAt(i);
      } else {
        _picks[i] = (id: after.id, card: after.card);
      }
    });
  }

  static String _words(ExamPick p) {
    final text = p.card.faces.$1.replaceAll(RegExp(r'[*_`]'), '').trim();
    return text.isEmpty ? tr('Picture card') : text;
  }

  Future<void> _giveUp() async {
    final navigator = Navigator.of(context);
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: const Text('Discard the changes to the questions?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('exam-questions-discard'), onPressed: () => Navigator.pop(context, true), child: const Text('Discard')),
        ],
      ),
    );
    if (discard == true) navigator.pop();
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_changed,
        onPopInvokedWithResult: (popped, _) async {
          if (!popped) await _giveUp();
        },
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Questions', overflow: TextOverflow.ellipsis),
            actions: [
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 8),
                child: FilledButton(
                  key: const ValueKey('exam-questions-save'),
                  onPressed: _picks.isEmpty ? null : () => Navigator.pop(context, (picks: _picks, minutes: _time)),
                  child: Text(widget.start ? 'Start' : 'Save'),
                ),
              ),
            ],
          ),
          body: SafeArea(
            child: HubList(children: [
              Wrap(spacing: 8, runSpacing: 8, children: [
                OutlinedButton.icon(key: const ValueKey('exam-pick-cards'), onPressed: _pickCards, icon: const Icon(Symbols.checklist), label: const Text('Pick cards')),
                OutlinedButton.icon(key: const ValueKey('exam-write-question'), onPressed: _write, icon: const Icon(Symbols.edit), label: const Text('Write a question')),
              ]),
              const SizedBox(height: 8),
              Text.verbatim(tr('Time: {n} minutes', {'n': _time})),
              Slider.adaptive(
                key: const ValueKey('exam-minutes'),
                value: _time.clamp(1, 180).toDouble(),
                min: 1,
                max: 180,
                onChanged: (v) => setState(() {
                  _changed = true;
                  _minutes = v.round();
                }),
              ),
              if (_picks.isEmpty) HubQuiet(tr('No questions yet.')) else Text.verbatim(tr('Questions: {n}', {'n': _picks.length})),
              for (final (i, p) in _picks.indexed)
                ListTile(
                  key: ValueKey('exam-pick-$i'),
                  contentPadding: EdgeInsets.zero,
                  title: Text.verbatim(_words(p), maxLines: 2, overflow: TextOverflow.ellipsis),
                  trailing: IconButton(
                    key: ValueKey('exam-pick-remove-$i'),
                    tooltip: tr('Remove'),
                    icon: const Icon(Symbols.close),
                    onPressed: () => setState(() {
                      _changed = true;
                      _picks.removeAt(i);
                    }),
                  ),
                  onTap: () => _edit(i),
                ),
            ]),
          ),
        ),
      );
}
