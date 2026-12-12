import 'package:flutter/material.dart' hide Text;

import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/platform_dialog.dart';
import '../util/user_message.dart';

/// The one rule for taking something away, everywhere in the app (see docs/glossary.md):
///
/// * What can be brought back is taken away at once, with no question, and a snackbar says so with an **Undo** button
///   ([deleteWithUndo]).
/// * What cannot be brought back asks first, in a dialog whose button is the verb ("Delete folder", "Stop sharing"), never a bare
///   "OK" ([confirmDelete]).

/// Runs [remove] now and shows [message] with an Undo button that runs [restore]. The snackbar stays long enough to be read and
/// acted on; a failure of either is told in plain words.
Future<void> deleteWithUndo(BuildContext context, {required String message, required Future<void> Function() remove, required Future<void> Function() restore}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await remove();
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text.verbatim(userMessage(e))));
    return;
  }
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(SnackBar(
    content: Text.verbatim(message),
    duration: const Duration(seconds: 8),
    action: SnackBarAction(
      label: tr('Undo'),
      onPressed: () async {
        try {
          await restore();
        } catch (e) {
          messenger.showSnackBar(SnackBar(content: Text.verbatim(userMessage(e))));
        }
      },
    ),
  ));
}

/// Asks before something that cannot be taken back: [title] says what, [body] what follows from it, and the confirming button says
/// [verb] ("Delete folder"). True when the person went ahead.
Future<bool> confirmDelete(BuildContext context, {required String title, String? body, required String verb}) async {
  final yes = await showDialog<bool>(
    context: context,
    builder: (context) => PlatformAlertDialog(
      title: Text.verbatim(title),
      content: body == null ? null : Text.verbatim(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text.verbatim(tr('Cancel'))),
        FilledButton(key: const ValueKey('confirm-delete'), style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error, foregroundColor: Theme.of(context).colorScheme.onError), onPressed: () => Navigator.pop(context, true), child: Text.verbatim(verb)),
      ],
    ),
  );
  return yes ?? false;
}
