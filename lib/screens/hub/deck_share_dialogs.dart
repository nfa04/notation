import 'dart:async';

import 'package:flutter/material.dart' hide Text;

import '../../data/note_repository.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../nativeshare/native_share_service.dart';
import '../../nativeshare/share_model.dart';
import '../../review/deck_share.dart';
import '../../style/platform_dialog.dart';
import '../share_people.dart';

/// What to say about a deck that is shared, on its line in the list: whose it is and that the progress is private.
String deckShareLine(FollowedDeck? followed, {required bool published}) {
  if (followed != null) {
    return followed.owner.isEmpty ? tr('Shared deck · your progress is private') : tr('Shared by {owner} · your progress is private', {'owner': followed.owner});
  }
  return published ? tr('Shared by you · people get the cards, never your progress') : '';
}

/// Asks where to share the deck [group] ([name]): into a folder that is shared with people already, or into a new folder that is then
/// shared with people. The answer is true when something changed.
Future<bool> showShareDeck(
  BuildContext context, {
  required NativeShareService service,
  required NoteRepository repository,
  required DeckShare decks,
  required String group,
  required String name,
}) async {
  final published = await decks.publishedFolderOf(group);
  final folders = {for (final f in await repository.listFolders()) f.id: f.name};
  final shared = [for (final s in service.given) if (s.kind == ShareKind.folder && s.state == ShareState.active && folders.containsKey(s.rootId)) s];
  if (!context.mounted) return false;
  final choice = await showDialog<Object>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text.verbatim(tr('Share the deck "{name}"', {'name': name})),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
          child: Text(tr('The people you share it with get the cards, and you stay the owner. What you answered, your schedule and your progress stay private on your own devices, and so does theirs.')),
        ),
        for (final s in shared)
          SimpleDialogOption(
            key: ValueKey('share-deck-into-${s.rootId}'),
            onPressed: () => Navigator.pop(context, s),
            child: Text.verbatim(tr('Into the shared folder "{name}"', {'name': folders[s.rootId]!})),
          ),
        SimpleDialogOption(key: const ValueKey('share-deck-people'), onPressed: () => Navigator.pop(context, 'people'), child: Text(tr('With people...'))),
        if (published != null) SimpleDialogOption(key: const ValueKey('share-deck-stop'), onPressed: () => Navigator.pop(context, 'stop'), child: Text(tr('Stop sharing the deck'))),
      ],
    ),
  );
  if (choice == null) return false;
  if (choice == 'stop') {
    await decks.unpublish(group);
    return true;
  }
  if (choice is NativeShare) {
    await decks.publish(group, choice.rootId);
    unawaited(service.syncNow());
    return true;
  }
  // with people: a folder of its own for the deck, shared with them the way any folder is
  final folderId = await repository.createFolder(tr('{name} (shared deck)', {'name': name}));
  await decks.publish(group, folderId);
  if (!context.mounted) return true;
  await showShareFolder(context, service, folderId: folderId, name: name);
  return true;
}

/// Asks for the name of a private copy of a shared deck; null: not wanted.
Future<String?> askPrivateCopy(BuildContext context, {required String name}) => showDialog<String>(
      context: context,
      builder: (context) {
        final controller = TextEditingController(text: tr('{name} (copy)', {'name': name}));
        return PlatformAlertDialog(
          title: Text(tr('Make a private copy')),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(tr('The copy is yours alone: nobody else can change it, and it does not follow the owner. It starts unanswered.')),
            TextField(key: const ValueKey('deck-copy-name'), controller: controller, decoration: InputDecoration(labelText: tr('Name of the deck'))),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
            FilledButton(key: const ValueKey('deck-copy-confirm'), onPressed: () => Navigator.pop(context, controller.text.trim().isEmpty ? null : controller.text.trim()), child: Text(tr('Make a copy'))),
          ],
        );
      },
    );
