import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/language.dart';

/// The bar over the bottom toolbar while the assistant's changes are open: how many there are, stepping through them, and keeping or
/// taking back all of them. On a [phone] it also has the new and old words of the one looked at, and Keep and Undo for it.
class ReviewBar extends StatelessWidget {
  final int count, index;
  final bool phone;

  /// What the step of the current change did, and its words (empty: none to show).
  final String summary, newWords, oldWords;

  /// The current change has nothing on the page: its [summary] and its own Keep and Undo are in the bar.
  final bool unmarked;
  final VoidCallback onPrevious, onNext, onKeep, onKeepAll;

  /// Null: nothing can be taken back now (the note is being read).
  final VoidCallback? onUndo, onUndoAll;

  const ReviewBar({
    super.key,
    required this.count,
    required this.index,
    required this.phone,
    required this.summary,
    this.newWords = '',
    this.oldWords = '',
    this.unmarked = false,
    required this.onPrevious,
    required this.onNext,
    required this.onKeep,
    required this.onUndo,
    required this.onKeepAll,
    required this.onUndoAll,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final muted = theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant);
    final undoAll = OutlinedButton(key: const ValueKey('review-undo-all'), onPressed: onUndoAll, child: Text(tr('Undo all'), textAlign: TextAlign.center));
    final keepAll = FilledButton(key: const ValueKey('review-keep-all'), onPressed: onKeepAll, child: Text(tr('Keep all'), textAlign: TextAlign.center));
    final stepping = [
      IconButton(key: const ValueKey('review-previous'), tooltip: tr('Previous change'), onPressed: onPrevious, icon: Icon(Symbols.chevron_left, size: 20, color: scheme.onSurfaceVariant)),
      Text(tr('{at} of {n}', {'at': index + 1, 'n': count}), style: muted?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
      IconButton(key: const ValueKey('review-next'), tooltip: tr('Next change'), onPressed: onNext, icon: Icon(Symbols.chevron_right, size: 20, color: scheme.onSurfaceVariant)),
    ];
    final old = oldWords.isEmpty ? null : Text(oldWords, key: const ValueKey('review-old'), maxLines: 3, overflow: TextOverflow.ellipsis, style: muted?.copyWith(decoration: TextDecoration.lineThrough));

    if (!phone) {
      return TextFieldTapRegion(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Center(
            heightFactor: 1,
            child: Container(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 7, 8, 7),
              decoration: BoxDecoration(color: scheme.surface, border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(8)),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Wrap(crossAxisAlignment: WrapCrossAlignment.center, alignment: WrapAlignment.center, spacing: 8, runSpacing: 4, children: [
                  Text(count == 1 ? tr('The assistant changed 1 place') : tr('The assistant changed {n} places', {'n': count}), style: theme.textTheme.bodyMedium),
                  Row(mainAxisSize: MainAxisSize.min, children: stepping),
                  undoAll,
                  keepAll,
                ]),
                if (old != null) Padding(padding: const EdgeInsets.only(top: 4), child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 520), child: old)),
                if (unmarked)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
                      Text(summary, style: muted),
                      TextButton(key: const ValueKey('review-keep'), onPressed: onKeep, child: Text(tr('Keep'))),
                      TextButton(key: const ValueKey('review-undo'), onPressed: onUndo, child: Text(tr('Undo'))),
                    ]),
                  ),
              ]),
            ),
          ),
        ),
      );
    }

    Widget one(Key key, IconData icon, String label, VoidCallback? onPressed) => TextButton.icon(
          key: key,
          style: TextButton.styleFrom(foregroundColor: scheme.onSurface, minimumSize: const Size(44, 40), padding: const EdgeInsets.symmetric(horizontal: 8)),
          onPressed: onPressed,
          icon: Icon(icon, size: 18, color: scheme.onSurfaceVariant),
          label: Text(label),
        );
    return TextFieldTapRegion(
      child: DecoratedBox(
        decoration: BoxDecoration(color: scheme.surface, border: Border(top: BorderSide(color: scheme.outlineVariant))),
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.45),
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 4, 0),
                  child: Row(children: [
                    Expanded(child: Text(count == 1 ? tr('1 change') : tr('{n} changes', {'n': count}), style: theme.textTheme.bodyMedium)),
                    ...stepping,
                  ]),
                ),
                // (with the keyboard up there is little room: the words are on the page)
                if (!keyboard)
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 16, 6),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      if (newWords.isEmpty && old == null) Text(summary, maxLines: 3, overflow: TextOverflow.ellipsis),
                      if (newWords.isNotEmpty) Text(newWords, key: const ValueKey('review-new'), maxLines: 3, overflow: TextOverflow.ellipsis),
                      ?old,
                    ]),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Wrap(children: [
                    one(const ValueKey('review-keep'), Symbols.check, tr('Keep this'), onKeep),
                    one(const ValueKey('review-undo'), Symbols.close, tr('Undo this'), onUndo),
                  ]),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(children: [Expanded(child: undoAll), const SizedBox(width: 8), Expanded(child: keepAll)]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Keep and Undo beside the change that is looked at.
class ReviewChip extends StatelessWidget {
  final VoidCallback onKeep;
  final VoidCallback? onUndo;
  const ReviewChip({super.key, required this.onKeep, required this.onUndo});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = TextButton.styleFrom(foregroundColor: scheme.onSurface, minimumSize: const Size(44, 40), padding: const EdgeInsets.symmetric(horizontal: 12), shape: const RoundedRectangleBorder());
    return TextFieldTapRegion(
      child: Material(
        color: scheme.surface,
        shape: RoundedRectangleBorder(side: BorderSide(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(6)),
        clipBehavior: Clip.antiAlias,
        child: IntrinsicHeight(
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            TextButton(key: const ValueKey('review-chip-keep'), style: style, onPressed: onKeep, child: Text(tr('Keep'))),
            VerticalDivider(width: 1, indent: 8, endIndent: 8, color: scheme.outlineVariant),
            TextButton(key: const ValueKey('review-chip-undo'), style: style, onPressed: onUndo, child: Text(tr('Undo'))),
          ]),
        ),
      ),
    );
  }
}
