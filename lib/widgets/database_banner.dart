import 'package:flutter/material.dart' hide Text;

import '../l10n/text.dart';
import '../style/paper_tokens.dart';
import 'paper.dart';

/// A note above the page when the check of the database that runs after the start found it damaged (see `AppDatabase.open`). The next
/// start checks before it opens and does not get past a damaged file, so the person is told to make a backup now.
class DatabaseBanner extends StatelessWidget {
  /// Set when the check failed; false again once the note was dismissed.
  static final damaged = ValueNotifier<bool>(false);

  const DatabaseBanner({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: damaged,
        builder: (context, show, _) {
          if (!show) return const SizedBox.shrink();
          return SafeArea(child: Material(color: Theme.of(context).colorScheme.surface, child: Padding(
            padding: const EdgeInsets.all(Paper.gapM),
            child: PaperPanel(
              key: const ValueKey('database-banner'),
              padding: const EdgeInsets.symmetric(horizontal: Paper.gapL, vertical: Paper.gapM),
              child: Wrap(
                spacing: Paper.gapM,
                runSpacing: Paper.gapS,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('Your notes database is damaged. Export a backup before you close Notation: it may not start again.'),
                  TextButton(key: const ValueKey('database-dismiss'), onPressed: () => damaged.value = false, child: Text('Dismiss')),
                ],
              ),
            ),
          )));
        },
      );
}
