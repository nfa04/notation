import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../ink/ink_looks.dart';
import '../l10n/language.dart' show tr;
import '../l10n/text.dart';
import 'margin_marks.dart';

/// "Changed since": the mark of handwriting that was shown as text and has changed, so that its ink is drawn again.
class ChangedLookMarks implements MarginProvider {
  /// The looks whose writing changed, with their page.
  final Iterable<(int, PlacedLook)> Function() changed;

  /// Shows the writing as it is now as text.
  final void Function(int page, PlacedLook look) again;

  /// The ink stays: the look is switched off (and the mark goes).
  final void Function(int page, PlacedLook look) keepInk;

  ChangedLookMarks({required this.changed, required this.again, required this.keepInk});

  @override
  String get kind => 'changed';

  @override
  bool get hasLens => false;

  @override
  List<LensItem> lens() => const [];

  @override
  List<MarginMark> marks() => [
        for (final (page, p) in changed())
          MarginMark(
            kind: kind,
            id: 'changed:${p.look.id}',
            page: page,
            block: 'changed:${p.look.id}',
            bounds: p.bounds,
            icon: Symbols.edit_note,
            tone: MarkTone.warn,
            label: tr('Changed since it was shown as text'),
            attention: true,
            body: (context, close) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('The writing changed since it was shown as text, so the ink is shown.'), style: Theme.of(context).textTheme.bodyMedium),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: [
                TextButton(
                  key: const ValueKey('look-again'),
                  style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                  onPressed: () {
                    close();
                    again(page, p);
                  },
                  child: Text(tr('Show as text')),
                ),
                TextButton(
                  key: const ValueKey('look-keep-ink'),
                  style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                  onPressed: () {
                    close();
                    keepInk(page, p);
                  },
                  child: Text(tr('Keep the ink')),
                ),
              ]),
            ]),
          ),
      ];
}
