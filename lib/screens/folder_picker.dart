import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart' hide Text;

import 'package:notation_content/data/note_data.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';

/// What [pickFolder] answers when "New folder" was chosen (see its `offerNew`): the caller makes the folder.
const newFolderChoice = '\u0000new';

/// Lets the person pick a folder (or "no folder"). The result is wrapped, so that "no folder" (null inside) can be told apart from
/// cancelling (null outside). [exclude] are folders that cannot be chosen (and what is below them); [current] is marked; [offerTopLevel] false leaves
/// out the "no folder" row; [offerNew] adds a "New folder" row, answered with [newFolderChoice].
Future<(String?,)?> pickFolder(
  BuildContext context, {
  required List<FolderEntry> folders,
  required String title,
  Set<String> exclude = const {},
  String? current,
  bool offerTopLevel = true,
  bool offerNew = false,
}) {
  // (the dialog's own context closes it: the caller's may be in a nested navigator, where a pop would close the caller's page instead)
  Widget tile(BuildContext dialog, String? id, String name, int depth) => ListTile(
        key: ValueKey('pick-folder-${id ?? ''}'),
        dense: true,
        contentPadding: EdgeInsetsDirectional.only(start: 16.0 + depth * 20, end: 16),
        leading: Icon(id == null ? Symbols.home : Symbols.folder, size: 20),
        title: Text.verbatim(id == null ? tr(name) : name),
        selected: id == current,
        onTap: () => Navigator.pop(dialog, (id,)),
      );

  List<Widget> branch(BuildContext dialog, String? parent, int depth) => [
        for (final f in folders.where((f) => f.parentId == parent))
          if (!exclude.contains(f.id)) ...[tile(dialog, f.id, f.name, depth), ...branch(dialog, f.id, depth + 1)],
      ];

  return showDialog<(String?,)>(
    context: context,
    builder: (dialog) => SimpleDialog(
      title: Text.verbatim(title),
      children: [
        SizedBox(
          width: 360,
          height: 360,
          child: ListView(children: [
            if (offerNew)
              ListTile(key: const ValueKey('pick-folder-new'), dense: true, leading: const Icon(Symbols.create_new_folder, size: 20), title: Text.verbatim(tr('New folder')), onTap: () => Navigator.pop(dialog, (newFolderChoice,))),
            if (offerTopLevel) tile(dialog, null, 'No folder (top level)', 0),
            ...branch(dialog, null, offerTopLevel ? 1 : 0),
          ]),
        ),
      ],
    ),
  );
}
