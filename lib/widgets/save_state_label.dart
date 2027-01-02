import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../models/note_save_state.dart';

export '../models/note_save_state.dart';

/// A quiet word beside the title of a note that says whether what is on screen is saved: "Saving…" while a change waits
/// to be written, "Saved" once it is, "Not saved" when writing failed. Only this widget is built again when the state
/// changes, never the editor around it. [compact]: an icon with the word as its tooltip (a phone's title row).
class SaveStateLabel extends StatelessWidget {
  final ValueListenable<NoteSaveState> state;
  final bool compact;
  final VoidCallback? onRetry;

  const SaveStateLabel({super.key, required this.state, this.compact = false, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<NoteSaveState>(
      valueListenable: state,
      builder: (context, s, _) {
        final (word, icon, color) = switch (s) {
          NoteSaveState.saved => (tr('Saved'), Symbols.check_circle, scheme.onSurfaceVariant),
          NoteSaveState.saving => (tr('Saving...'), Symbols.sync, scheme.onSurfaceVariant),
          NoteSaveState.failed => (tr('Not saved'), Symbols.error, scheme.error),
        };
        final retry = s == NoteSaveState.failed ? onRetry : null;
        final tip = retry != null ? tr('Not saved. Tap to try again.') : word;
        final inner = compact
            ? Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: Icon(icon, size: 16, color: color))
            : Text.verbatim(word, maxLines: 1, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color));
        return Semantics(
          key: const ValueKey('save-state'),
          liveRegion: s == NoteSaveState.failed,
          button: retry != null,
          label: tip,
          excludeSemantics: true,
          child: Tooltip(
            message: tip,
            child: retry != null
                ? InkWell(
                    borderRadius: BorderRadius.circular(4),
                    onTap: retry,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      child: compact
                          ? Icon(icon, size: 16, color: color)
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(icon, size: 14, color: color),
                                const SizedBox(width: 4),
                                Text.verbatim(word, maxLines: 1, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color)),
                              ],
                            ),
                    ),
                  )
                : inner,
          ),
        );
      },
    );
  }
}
