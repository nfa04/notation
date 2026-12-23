import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/text.dart';
import '../review/card_worthy.dart';
import 'margin_marks.dart';

/// The offer of cards: on each page that has definitions or formulas worth a card, one mark that says how many; its popover leads to the
/// list to choose from, or puts the whole offer away. Nothing is made without a tap. When it offers anything at all is the editor's
/// business (a lecture note, or after "Make cards").
class CardOfferMarks implements MarginProvider {
  /// The blocks that are offered now (all pages).
  final List<CardCandidate> Function() offered;

  /// Opens the list to choose from.
  final VoidCallback choose;

  /// Puts the offer away: these blocks are not offered again.
  final VoidCallback putAway;

  CardOfferMarks({required this.offered, required this.choose, required this.putAway});

  @override
  String get kind => 'cards';

  @override
  bool get hasLens => false;

  @override
  List<LensItem> lens() => const [];

  @override
  List<MarginMark> marks() {
    final pages = <int, List<CardCandidate>>{};
    for (final c in offered()) {
      pages.putIfAbsent(c.page, () => []).add(c);
    }
    return [
      for (final e in pages.entries)
        MarginMark(
          kind: kind,
          id: 'cards:${e.key}',
          page: e.key,
          icon: Symbols.style,
          count: e.value.length,
          tone: MarkTone.active,
          label: worthySentence(e.value),
          body: (context, close) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text.verbatim(worthySentence(e.value), style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 4, children: [
              OutlinedButton(
                key: const ValueKey('margin-cards-choose'),
                style: OutlinedButton.styleFrom(minimumSize: const Size(44, 44)),
                onPressed: () {
                  close();
                  choose();
                },
                child: const Text('Choose cards'),
              ),
              TextButton(
                key: const ValueKey('margin-cards-away'),
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                onPressed: () {
                  close();
                  putAway();
                },
                child: const Text('Put away'),
              ),
            ]),
          ]),
        ),
    ];
  }
}
