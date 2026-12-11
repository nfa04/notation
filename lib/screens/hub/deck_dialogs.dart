import 'package:flutter/material.dart' hide Text;

import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../style/platform_dialog.dart';

/// A deck cards can be moved or merged into: its group (see `CardRepository.groupOf`) and its name.
typedef DeckChoice = ({String group, String name});

/// Asks for the name of a deck; [taken] are the names (in small letters) the other decks have. Null: not given.
Future<String?> askDeckName(BuildContext context, {required String title, required String confirm, String initial = '', Set<String> taken = const {}}) =>
    showDialog<String>(context: context, builder: (_) => _NameDialog(title: title, confirm: confirm, initial: initial, taken: taken));

class _NameDialog extends StatefulWidget {
  final String title, confirm, initial;
  final Set<String> taken;

  const _NameDialog({required this.title, required this.confirm, required this.initial, required this.taken});

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = _name.text.trim();
    final used = widget.taken.contains(name.toLowerCase());
    final ready = name.isNotEmpty && !used;
    return PlatformAlertDialog(
      title: Text.verbatim(widget.title),
      content: TextField(
        key: const ValueKey('deck-name'),
        controller: _name,
        autofocus: true,
        decoration: InputDecoration(labelText: tr('Name of the deck'), errorText: used ? tr('There is a deck with this name already') : null, errorMaxLines: 3),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => ready ? Navigator.pop(context, name) : null,
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
        FilledButton(key: const ValueKey('deck-name-confirm'), onPressed: ready ? () => Navigator.pop(context, name) : null, child: Text.verbatim(widget.confirm)),
      ],
    );
  }
}

/// Asks for one of [decks], or (with [offerNew]) the name of a new one. The answer has the group chosen, or the new name.
Future<({String? group, String? name})?> pickDeck(BuildContext context, {required String title, required List<DeckChoice> decks, String? explain, bool offerNew = false}) =>
    showDialog<({String? group, String? name})>(context: context, builder: (_) => _PickDialog(title: title, decks: decks, explain: explain, offerNew: offerNew));

class _PickDialog extends StatefulWidget {
  final String title;
  final List<DeckChoice> decks;
  final String? explain;
  final bool offerNew;

  const _PickDialog({required this.title, required this.decks, required this.explain, required this.offerNew});

  @override
  State<_PickDialog> createState() => _PickDialogState();
}

class _PickDialogState extends State<_PickDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // (two decks may be called the same: a note's title and a deck made by hand)
    final seen = <String>{};
    return PlatformAlertDialog(
      title: Text.verbatim(widget.title),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (widget.explain != null) Text.verbatim(widget.explain!),
          for (final d in widget.decks)
            TextButton(
                key: ValueKey(seen.add(d.name) ? 'move-deck-${d.name}' : 'move-deck-${d.group}'),
                onPressed: () => Navigator.pop(context, (group: d.group, name: null)),
                child: Text.verbatim(d.name)),
          if (widget.offerNew) TextField(key: const ValueKey('move-deck-name'), controller: _name, decoration: InputDecoration(labelText: tr('Name of the new deck'))),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
        if (widget.offerNew)
          FilledButton(
              key: const ValueKey('move-deck-confirm'),
              onPressed: () => Navigator.pop(context, _name.text.trim().isEmpty ? null : (group: null, name: _name.text.trim())),
              child: Text(tr('Move'))),
      ],
    );
  }
}

/// Asks which course a deck belongs to; [none] is what the choice of no course says. The answer has the course's folder (or null for
/// none); null: nothing was chosen.
Future<({String? course})?> askDeckCourse(BuildContext context, {required List<({String id, String name})> courses, required String none, String? current}) => showDialog<({String? course})>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(tr('Course of the deck')),
        children: [
          for (final (:id, :name) in [(id: '', name: none), for (final c in courses) (id: c.id, name: c.name)])
            SimpleDialogOption(
              key: ValueKey('deck-course-${id.isEmpty ? 'none' : id}'),
              onPressed: () => Navigator.pop(context, (course: id.isEmpty ? null : id)),
              child: Text.verbatim(name, style: id == (current ?? '') ? TextStyle(color: Theme.of(context).colorScheme.primary) : null),
            ),
        ],
      ),
    );
