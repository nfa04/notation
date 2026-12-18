import 'package:material_symbols_icons/symbols.dart';
import '../style/favourite_star.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:file_picker/file_picker.dart';
import 'dart:async' show unawaited;
import 'dart:io' show Directory;

import '../data/note_repository.dart';
import '../export/bulk_export.dart';
import '../export/note_export_service.dart' show BulkExportResult;
import '../l10n/language.dart';
import '../l10n/text.dart';
import 'folder_picker.dart';
import '../style/platform_dialog.dart';

/// Whether a click should add to a selection instead of opening (a Ctrl or Cmd click, as in a file manager).
bool get selectModifierPressed => HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;

/// Asks where [ids] should go and moves them there, and says so ("3 notes moved to Maths") with an Undo that puts each back where it was.
/// Returns whether they were moved. [onUndone] runs when the Undo is used (for a list to read again).
Future<bool> moveNotesTo(BuildContext context, NoteRepository repository, List<String> ids, {String? current, VoidCallback? onUndone}) async {
  final folders = await repository.listFolders();
  if (!context.mounted) return false;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final target = await pickFolder(
    context,
    folders: folders,
    title: trCount(ids.length, 'Move 1 note to', 'Move {n} notes to'),
    current: current,
  );
  if (target == null) return false;
  final before = {for (final n in await repository.listNotesPage(onlyIds: ids.toSet(), limit: ids.length)) n.id: n.folderId};
  for (final id in ids) {
    await repository.moveNote(id, target.$1);
  }
  final name = target.$1 == null ? tr('No folder') : (folders.where((f) => f.id == target.$1).firstOrNull?.name ?? '');
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      duration: const Duration(seconds: 8),
      content: Text.verbatim(tr(ids.length == 1 ? '1 note moved to {folder}' : '{n} notes moved to {folder}', {'n': ids.length, 'folder': name})),
      action: SnackBarAction(
        key: const ValueKey('undo-move-notes'),
        label: tr('Undo'),
        onPressed: () async {
          for (final id in ids) {
            if (before.containsKey(id)) await repository.moveNote(id, before[id]);
          }
          onUndone?.call();
        },
      ),
    ));
  return true;
}

/// Stars or unstars [ids], and says so with an Undo that puts each note's star back as it was. [onUndone] runs when the Undo is used.
Future<void> favoriteNotes(BuildContext context, NoteRepository repository, List<String> ids, bool value, {VoidCallback? onUndone}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final before = {for (final n in await repository.listNotesPage(onlyIds: ids.toSet(), limit: ids.length)) n.id: n.favorite};
  for (final id in ids) {
    await repository.setFavorite(id, value);
  }
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      duration: const Duration(seconds: 8),
      content: Text.verbatim(tr(value ? (ids.length == 1 ? '1 note added to the favourites' : '{n} notes added to the favourites') : (ids.length == 1 ? '1 note removed from the favourites' : '{n} notes removed from the favourites'), {'n': ids.length})),
      action: SnackBarAction(
        key: const ValueKey('undo-favorite-notes'),
        label: tr('Undo'),
        onPressed: () async {
          for (final id in ids) {
            if (before.containsKey(id)) await repository.setFavorite(id, before[id]!);
          }
          onUndone?.call();
        },
      ),
    ));
}

/// What the export menus offer: the value each gives, and its words.
const exportKinds = <(String, String)>[
  ('pdf', 'Export as PDF...'),
  ('pdf-one', 'Export as one PDF...'),
  ('markdown', 'Export as Markdown...'),
  ('notation', 'Export as Notation files (.notation)...'),
];

/// The format and whether it is one combined PDF, for a choice of [exportKinds].
(BulkFormat, bool) exportKindOf(String kind) => switch (kind) {
  'pdf-one' => (BulkFormat.pdf, true),
  'markdown' => (BulkFormat.markdown, false),
  'notation' => (BulkFormat.notation, false),
  _ => (BulkFormat.pdf, false),
};

/// Asks which kind of export (the choices of [exportKinds]); null when the person gives up.
Future<String?> pickExportKind(BuildContext context, {bool files = true}) => showDialog<String>(
  context: context,
  builder: (context) => SimpleDialog(
    title: Text(tr('Export')),
    children: [
      for (final (kind, label) in exportKinds)
        if (files || kind != 'notation') SimpleDialogOption(key: ValueKey('export-kind-$kind'), onPressed: () => Navigator.pop(context, kind), child: Text(tr(label))),
    ],
  ),
);

/// Asks for a folder and exports the notes [items] (made when the folder is chosen) into it, one file each or one PDF, with a progress
/// window that can be cancelled. Locked notes are skipped; what was done, what was skipped and what failed is told when it is over.
/// Returns what the export came to; null when the person chose no folder.
Future<BulkExportResult?> exportNotesTo(
  BuildContext context,
  BulkExporter exporter,
  Future<List<BulkItem>> Function() items,
  String kind, {
  String? folder,
  String combinedName = 'Notes',
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final navigator = Navigator.of(context, rootNavigator: true);
  final dir = folder ?? await FilePicker.getDirectoryPath(dialogTitle: tr('Export notes'));
  if (dir == null || !context.mounted) return null;
  final (format, combined) = exportKindOf(kind);
  final list = await items();
  if (!context.mounted) return null;
  final progress = ValueNotifier<(int, int)>((0, list.length));
  var cancelled = false;
  var shown = true;
  unawaited(showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PlatformAlertDialog(
      title: Text(tr('Export notes')),
      content: ValueListenableBuilder<(int, int)>(
        valueListenable: progress,
        builder: (context, p, _) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text.verbatim(tr('Exporting {done} of {total}', {'done': '${p.$1}', 'total': '${p.$2}'})),
          const SizedBox(height: 12),
          LinearProgressIndicator(value: p.$2 == 0 ? null : p.$1 / p.$2),
        ]),
      ),
      actions: [TextButton(key: const ValueKey('export-cancel'), onPressed: () => cancelled = true, child: Text(tr('Cancel')))],
    ),
  ).whenComplete(() => shown = false));
  BulkExportResult? result;
  try {
    result = await exporter.run(list, format, Directory(dir), combined: combined, combinedName: combinedName, progress: (done, total) => progress.value = (done, total), cancelled: () => cancelled);
  } finally {
    if (shown && navigator.mounted) navigator.pop();
    progress.dispose();
  }
  if (result.lockedTitles.isNotEmpty || result.failed.isNotEmpty) {
    if (context.mounted) await _showReport(context, result);
  } else {
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text.verbatim(result.message)));
  }
  return result;
}

Future<void> _showReport(BuildContext context, BulkExportResult result) => showDialog<void>(
  context: context,
  builder: (context) => PlatformAlertDialog(
    title: Text(tr('Export notes')),
    scrollable: true,
    content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text.verbatim(result.message),
      if (result.lockedTitles.isNotEmpty) ...[
        const SizedBox(height: 12),
        Text(tr('Locked notes (left out)')),
        for (final t in result.lockedTitles) Text.verbatim('- $t'),
      ],
      if (result.failed.isNotEmpty) ...[
        const SizedBox(height: 12),
        Text(tr('Could not be exported')),
        for (final t in result.failed) Text.verbatim('- $t'),
      ],
    ]),
    actions: [TextButton(key: const ValueKey('export-report-close'), onPressed: () => Navigator.pop(context), child: Text(tr('Close')))],
  ),
);

/// Moves notes to the trash at once and says so, with an Undo that brings them back: the trash keeps them for 30 days, so there is
/// nothing to ask first. [onRestored] runs when they are brought back (for a list to read again).
Future<bool> trashNotes(BuildContext context, NoteRepository repository, List<String> ids, {VoidCallback? onRestored}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  for (final id in ids) {
    await repository.trashNote(id);
  }
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      duration: const Duration(seconds: 8),
      content: Text.verbatim(trCount(ids.length, 'Moved to the trash', '{n} notes moved to the trash')),
      action: SnackBarAction(
        key: const ValueKey('undo-trash'),
        label: tr('Undo'),
        onPressed: () async {
          for (final id in ids) {
            await repository.restoreNote(id);
          }
          onRestored?.call();
        },
      ),
    ));
  return true;
}

/// The least size of a button in the bar: a finger needs 44 px.
const _target = BoxConstraints(minWidth: 44, minHeight: 44);

/// How many selection bars are showing; the phone's floating menu button steps aside while there is one, as it would cover the bar's close button.
final ValueNotifier<int> selectionBarsShowing = ValueNotifier(0);

/// The bar that replaces the title bar while notes are selected: how many, select all, and what can be done with them.
class SelectionBar extends StatefulWidget implements PreferredSizeWidget {
  final int count;
  final int total;
  final VoidCallback onClose;
  final VoidCallback onSelectAll;
  final VoidCallback onMove;
  final VoidCallback onDelete;

  /// Stars (true) or unstars (false) all the selected notes; the icon shows what a tap does.
  final ValueChanged<bool> onFavorite;
  final bool allFavorite;

  /// Exports the selected notes as files (told one of the [exportKinds]); null: not offered.
  final ValueChanged<String>? onExport;

  /// Whether the Notation file (`.notation`) is among the export choices.
  final bool exportFiles;

  const SelectionBar({
    super.key,
    required this.count,
    required this.total,
    required this.onClose,
    required this.onSelectAll,
    required this.onMove,
    required this.onDelete,
    required this.onFavorite,
    required this.allFavorite,
    this.onExport,
    this.exportFiles = true,
  });

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  State<SelectionBar> createState() => _SelectionBarState();
}

class _SelectionBarState extends State<SelectionBar> {
  @override
  void initState() {
    super.initState();
    // not during the build that mounts this bar: the shell listening to the count is building too
    WidgetsBinding.instance.addPostFrameCallback((_) => selectionBarsShowing.value++);
    _counted = true;
  }

  bool _counted = false;

  @override
  void dispose() {
    if (_counted) WidgetsBinding.instance.addPostFrameCallback((_) => selectionBarsShowing.value--);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.count, total = widget.total, onClose = widget.onClose, onSelectAll = widget.onSelectAll;
    final onMove = widget.onMove, onDelete = widget.onDelete, onFavorite = widget.onFavorite, allFavorite = widget.allFavorite;
    return AppBar(
      backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
      leading: IconButton(key: const ValueKey('selection-close'), tooltip: tr('Stop selecting'), icon: const Icon(Symbols.close), constraints: _target, onPressed: onClose),
      title: Text.verbatim(trCount(count, '1 note selected', '{n} notes selected'), key: const ValueKey('selection-count')),
      actions: [
        IconButton(
          key: const ValueKey('selection-all'),
          tooltip: tr('Select all'),
          icon: const Icon(Symbols.select_all),
          constraints: _target,
          onPressed: count == total ? null : onSelectAll,
        ),
        if (widget.onExport != null)
          PopupMenuButton<String>(
            key: const ValueKey('selection-export'),
            tooltip: tr('Export'),
            enabled: count != 0,
            icon: const Icon(Symbols.ios_share),
            onSelected: widget.onExport,
            itemBuilder: (context) => [
              for (final (kind, label) in exportKinds)
                if (widget.exportFiles || kind != 'notation') PopupMenuItem(key: ValueKey('selection-export-$kind'), value: kind, child: Text(tr(label))),
            ],
          ),
        IconButton(
          key: const ValueKey('selection-star'),
          tooltip: tr(allFavorite ? 'Remove from favourites' : 'Add to favourites'),
          icon: FavouriteStar(on: allFavorite),
          constraints: _target,
          onPressed: count == 0 ? null : () => onFavorite(!allFavorite),
        ),
        IconButton(key: const ValueKey('selection-move'), tooltip: tr('Move to...'), icon: const Icon(Symbols.drive_file_move_outline), constraints: _target, onPressed: count == 0 ? null : onMove),
        IconButton(key: const ValueKey('selection-delete'), tooltip: tr('Delete'), icon: const Icon(Symbols.delete_outline), constraints: _target, onPressed: count == 0 ? null : onDelete),
        const SizedBox(width: 8),
      ],
    );
  }
}
