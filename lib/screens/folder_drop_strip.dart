import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';

import 'package:notation_content/data/note_data.dart';
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/paper_tokens.dart';

/// One place a note can be put on the strip: a folder, or "no folder" ([id] null).
class DropPlace {
  final String? id;
  final String label;
  final int? count;
  final IconData icon;
  const DropPlace(this.id, this.label, {this.count, this.icon = Symbols.folder});

  factory DropPlace.of(FolderEntry f) => DropPlace(f.id, f.name, count: f.noteCount);
}

/// The folders on a phone, always in sight above the notes: a row of flat tiles a finger can tap (to open the folder) and a note that is
/// being dragged can be dropped on (the tile lights up under it). Where a mouse has the folder tree beside the notes this is not shown.
class FolderDropStrip<T extends Object> extends StatelessWidget {
  final List<DropPlace> places;

  /// Whether the dragged thing may be dropped on the place.
  final bool Function(T item, String? folderId) canDrop;
  final void Function(T item, String? folderId) onDrop;

  /// A tap on a place and a long press on it; null: the tile only takes drops.
  final void Function(DropPlace place)? onOpen;
  final void Function(DropPlace place)? onActions;

  const FolderDropStrip({super.key, required this.places, required this.canDrop, required this.onDrop, this.onOpen, this.onActions});

  @override
  Widget build(BuildContext context) {
    if (places.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 64,
      child: ListView.separated(
        key: const ValueKey('folder-strip'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        itemCount: places.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) => _tile(context, places[i]),
      ),
    );
  }

  Widget _tile(BuildContext context, DropPlace place) {
    final scheme = Theme.of(context).colorScheme;
    return DragTarget<T>(
      onWillAcceptWithDetails: (d) => canDrop(d.data, place.id),
      onAcceptWithDetails: (d) => onDrop(d.data, place.id),
      builder: (context, candidates, _) {
        final over = candidates.isNotEmpty;
        return Semantics(
          button: true,
          label: place.label,
          excludeSemantics: true,
          child: Material(
            key: ValueKey('folder-drop-${place.id ?? 'none'}'),
            color: over ? scheme.primaryContainer : Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(Paper.radius),
              side: BorderSide(color: over ? scheme.primary : scheme.outlineVariant, width: over ? 2 : 1),
            ),
            child: InkWell(
              customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Paper.radius)),
              onTap: onOpen == null ? null : () => onOpen!(place),
              onLongPress: onActions == null ? null : () => onActions!(place),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: kMinInteractiveDimension, maxWidth: 220),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(place.icon, size: 20, color: scheme.primary),
                    const SizedBox(width: 8),
                    Flexible(child: Text.verbatim(place.label, overflow: TextOverflow.ellipsis, maxLines: 1)),
                    if (place.count != null) ...[
                      const SizedBox(width: 8),
                      Text.verbatim('${place.count}', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                    ],
                  ]),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Moves a note into a folder (null: out of all folders) through the repository, and tells it with an Undo that puts it back.
Future<void> moveNoteWithUndo(BuildContext context, NoteRepository repository, {required String noteId, required String? from, required String? to, required String title, required String toName}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  await repository.moveNote(noteId, to);
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      duration: const Duration(seconds: 6),
      content: Text.verbatim(tr('"{name}" moved to {folder}', {'name': title, 'folder': toName})),
      action: SnackBarAction(key: const ValueKey('undo-move'), label: tr('Undo'), onPressed: () => repository.moveNote(noteId, from)),
    ));
}

/// What follows a finger while a note is dragged: its title on a small flat sheet with a hairline.
class DraggedNoteChip extends StatelessWidget {
  final String label;
  final IconData icon;
  const DraggedNoteChip({super.key, required this.label, this.icon = Symbols.edit_note_rounded});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Paper.radius), side: BorderSide(color: scheme.primary)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 240),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 18),
            const SizedBox(width: 8),
            Flexible(child: Text.verbatim(label, overflow: TextOverflow.ellipsis)),
          ]),
        ),
      ),
    );
  }
}
