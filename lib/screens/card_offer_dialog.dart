import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;

import '../l10n/language.dart' show tr;
import '../l10n/text.dart';
import '../review/card_worthy.dart';
import '../style/platform_dialog.dart';
import 'quiz_editor.dart' show QuizText;

/// Lists the blocks that could become cards, all ticked, so that single ones can be taken out. The answer is those to make cards of; an
/// empty set: put the whole offer away; null: nothing was decided.
Future<Set<CardCandidate>?> showCardOffer(BuildContext context, List<CardCandidate> candidates) =>
    showDialog<Set<CardCandidate>>(context: context, builder: (_) => _CardOfferDialog(candidates));

class _CardOfferDialog extends StatefulWidget {
  final List<CardCandidate> candidates;
  const _CardOfferDialog(this.candidates);

  @override
  State<_CardOfferDialog> createState() => _CardOfferDialogState();
}

class _CardOfferDialogState extends State<_CardOfferDialog> {
  late final _chosen = {...widget.candidates};

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall!.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return PlatformAlertDialog(
      key: const ValueKey('card-offer'),
      title: Text.verbatim(worthySentence(widget.candidates)),
      content: SizedBox(
        width: math.min(480, MediaQuery.sizeOf(context).width - 32),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Each ticked one becomes a card: handwriting as a picture of your own ink.', style: muted),
            for (final (i, c) in widget.candidates.indexed)
              CheckboxListTile(
                key: ValueKey('card-offer-$i'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _chosen.contains(c),
                onChanged: (on) => setState(() => on == true ? _chosen.add(c) : _chosen.remove(c)),
                title: c.worthy.kind == WorthyKind.formula ? QuizText('\$${c.worthy.text}\$') : Text.verbatim(c.worthy.term),
                subtitle: Text.verbatim(
                    [
                      if (c.worthy.kind == WorthyKind.definition) c.worthy.text,
                      tr(c.worthy.kind == WorthyKind.definition ? 'Definition on page {n}' : 'Formula on page {n}', {'n': c.page + 1}),
                    ].join('\n'),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: muted),
              ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        TextButton(key: const ValueKey('card-offer-away'), onPressed: () => Navigator.pop(context, <CardCandidate>{}), child: const Text('Put away')),
        FilledButton(
          key: const ValueKey('card-offer-make'),
          onPressed: _chosen.isEmpty ? null : () => Navigator.pop(context, _chosen),
          child: Text.verbatim(_chosen.length <= 1 ? tr('Make the card') : tr('Make {n} cards', {'n': _chosen.length})),
        ),
      ],
    );
  }
}
