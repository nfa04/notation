import 'package:flutter/material.dart' hide Text;

import '../l10n/text.dart';
import '../style/paper_tokens.dart';
import 'paper.dart';

/// Notes above the page about the database: that it is being rewritten (see `DatabaseCleanup`), and that the check that runs after the
/// start found it damaged (see `AppDatabase.open`). The next start checks before it opens and does not get past a damaged file, so the
/// person is told to make a backup now.
class DatabaseBanner extends StatelessWidget {
  /// Set when the check failed; false again once the note was dismissed.
  static final damaged = ValueNotifier<bool>(false);

  /// Set while the database is being rewritten.
  static final tidying = ValueNotifier<bool>(false);

  const DatabaseBanner({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([damaged, tidying]),
        builder: (context, _) {
          if (!damaged.value && !tidying.value) return const SizedBox.shrink();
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
                  if (tidying.value) Text('Tidying the notes database, this once. Opening and saving notes may wait until it is done.'),
                  if (damaged.value) ...[
                    Text('Your notes database is damaged. Export a backup before you close Notation: it may not start again.'),
                    TextButton(key: const ValueKey('database-dismiss'), onPressed: () => damaged.value = false, child: Text('Dismiss')),
                  ],
                ],
              ),
            ),
          )));
        },
      );
}
