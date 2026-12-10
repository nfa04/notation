import 'package:flutter/material.dart' hide Text;

import '../../data/card_repository.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';

/// The setting of how well the cards are to be known: the chance of remembering a card at which it comes back. More means more
/// reviews a day and less forgotten.
Future<void> askRetention(BuildContext context, CardRepository cards) async {
  var r = (await cards.scheduler()).retention;
  var fresh = (await cards.newPerDay()).clamp(5, 60);
  if (!context.mounted) return;
  final chosen = await showDialog<double>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final scheme = Theme.of(context).colorScheme;
        final percent = (r * 100).round();
        return AlertDialog(
          title: const Text('How often cards come back'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('A card comes back when you are this likely to still remember it. Higher means more reviews each day and less forgotten; lower means fewer reviews and more forgotten.',
                style: TextStyle(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 16),
            Text.verbatim(tr('Remembered: {n} %', {'n': percent}), key: const ValueKey('retention-value'), style: Theme.of(context).textTheme.titleMedium),
            Slider.adaptive(
              key: const ValueKey('retention-slider'),
              value: r,
              min: CardRepository.minRetention,
              max: CardRepository.maxRetention,
              divisions: ((CardRepository.maxRetention - CardRepository.minRetention) * 100).round(),
              label: '$percent %',
              onChanged: (v) => setState(() => r = (v * 100).round() / 100),
            ),
            Text(percent > 93 ? 'Many reviews: worth it in the last weeks before an exam.' : (percent < 85 ? 'Few reviews: for cards you only want to keep in mind.' : 'The usual choice (90 %).'),
                key: const ValueKey('retention-hint'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 20),
            Text.verbatim(tr('New cards a day: {n}', {'n': fresh}), key: const ValueKey('new-per-day-value'), style: Theme.of(context).textTheme.titleMedium),
            Slider.adaptive(
              key: const ValueKey('new-per-day-slider'),
              value: fresh.toDouble(),
              min: 5,
              max: 60,
              divisions: 11,
              label: '$fresh',
              onChanged: (v) => setState(() => fresh = v.round()),
            ),
            Text('Of each deck. A big deck is learnt in pieces: the rest of its new cards come on the next days.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(key: const ValueKey('retention-save'), onPressed: () => Navigator.pop(context, r), child: const Text('Save')),
          ],
        );
      },
    ),
  );
  if (chosen == null) return;
  await cards.setRetention(chosen);
  await cards.setNewPerDay(fresh);
}
