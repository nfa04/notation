/// What the assistant asks about once text that somebody else may have written ([TextSource]) was in a conversation. Such text can
/// hold sentences that read like requests, and a model may take them for the person's. So what the person can see and take back in the
/// open note goes on as before, and what reaches further is asked about each time, whatever was allowed for the chat earlier. Web
/// pages read in the conversation itself have a stricter rule of their own (see `AssistantChat.webRead`).
library;

import '../core/text_source.dart';
import '../l10n/language.dart';

/// The tools that change the open note only, where its undo (and its history) takes it back. Deleting a page is not among them.
const changesKeptInNote = {
  'note.insertText', 'note.arrange', 'note.moveText', 'note.replaceText', 'note.deleteText', 'note.undo', 'note.format', 'note.setTitle', 'note.resolveChanges', //
  'textBoxes.add', 'textBoxes.move', 'textBoxes.delete', 'images.move', 'images.delete', 'draw.shape', 'draw.strokes', 'pages.add', 'pages.move', 'pages.setup',
};

/// The tools that write into a note that is not open, which they name by its `id`.
const writesInOtherNote = {'notes.addText', 'notes.replaceText'};

/// The tools that only add something new, which the answer names: study material and a new note.
const _onlyAdds = {'cards.add', 'notes.create'};

/// Whether a call of [tool] has to be asked about because of foreign text, whatever the other rules say. False means that those
/// rules decide. [directly]: the person's own message asked for a change; [openNote]: a note is open and worked on; [maker]: it
/// makes study material.
bool asksAfterForeignText(String tool, {required bool onlyReads, required bool directly, required bool openNote, bool maker = false}) {
  if (onlyReads || openNote && changesKeptInNote.contains(tool)) return false;
  return !(directly && (maker || _onlyAdds.contains(tool)));
}

/// What the approval card says of why it asks, about the text that was read.
String foreignTextReason(Set<TextSource> read) {
  if (read.isEmpty) return '';
  final what = read.contains(TextSource.web)
      ? tr('This chat has read text saved from the web.')
      : read.contains(TextSource.shared)
          ? tr('This chat has read text that others can write in.')
          : read.contains(TextSource.imported)
              ? tr('This chat has read a PDF or another file that you imported.')
              : tr('This chat has read text of unknown origin.');
  return '$what ${tr('So it asks before it does this.')}';
}
