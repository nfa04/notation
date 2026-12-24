import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../editor/board_controller.dart';

/// A note card on a board: the title of the note, a few words from its start and the colour (and name) of its folder. A card whose
/// note is gone says so, and offers [onRemove]. [info] is null while the note is being read.
class BoardCardView extends StatelessWidget {
  final BoardCardInfo? info;
  final double width;
  final double minHeight;
  final bool selected;

  /// Takes a card of a deleted note off the board; null: no button (an export).
  final VoidCallback? onRemove;

  const BoardCardView({super.key, required this.info, required this.width, required this.minHeight, this.selected = false, this.onRemove});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final i = info;
    final gone = i != null && !i.exists;
    final stripe = i == null || gone ? scheme.outline : i.colour;
    final title = i == null ? '' : (gone ? tr('Note deleted') : i.title);
    final body = Container(
      width: width,
      constraints: BoxConstraints(minHeight: minHeight),
      decoration: BoxDecoration(
        color: gone ? scheme.surfaceContainerHighest : scheme.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: selected ? scheme.primary : scheme.outlineVariant, width: selected ? 2.5 : 1),
        boxShadow: [BoxShadow(color: scheme.shadow.withValues(alpha: selected ? 0.22 : 0.10), blurRadius: selected ? 8 : 4, offset: const Offset(0, 1))],
      ),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(width: 6, color: stripe),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  Icon(gone ? Symbols.link_off : (i?.locked ?? false ? Symbols.lock : (i?.isPdf ?? false ? Symbols.picture_as_pdf : Symbols.note_alt)), size: 16, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text.verbatim(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleMedium?.copyWith(fontWeight: FontWeight.w600, color: gone ? scheme.onSurfaceVariant : scheme.onSurface, fontStyle: gone ? FontStyle.italic : FontStyle.normal),
                    ),
                  ),
                ]),
                if (!gone && i != null && i.preview.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text.verbatim(i.preview, maxLines: 3, overflow: TextOverflow.ellipsis, style: text.bodySmall?.copyWith(height: 1.3, color: scheme.onSurfaceVariant)),
                ],
                if (!gone && i?.folder != null) ...[
                  const SizedBox(height: 6),
                  Text.verbatim(i!.folder!, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.labelSmall?.copyWith(color: i.colour)),
                ],
                if (gone && onRemove != null) ...[
                  const SizedBox(height: 4),
                  TextButton.icon(
                    key: const ValueKey('remove-note-card'),
                    onPressed: onRemove,
                    icon: const Icon(Symbols.delete, size: 16),
                    label: const Text('Remove the card'),
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: EdgeInsets.zero, alignment: AlignmentDirectional.centerStart),
                  ),
                ],
              ]),
            ),
          ),
        ]),
      ),
    );
    return Semantics(label: title, button: !gone, child: body);
  }
}
