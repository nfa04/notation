import 'package:flutter/material.dart' hide Text;

import '../../ai/ai_service.dart';
import '../../app/app_services.dart';
import '../../ai/flashcards.dart';
import '../../ai/text_provider.dart';
import '../../data/card_repository.dart';
import '../../data/note_repository.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../review/note_cards.dart';
import '../../style/platform_dialog.dart';
import '../card_editor.dart';
import '../../widgets/note_picker_dialog.dart';
import '../quiz_launch.dart' show runQuizWork;

/// "Make cards from a note...": the person picks a note; the assistant (when it is there) writes cards from the note's text, kept for review
/// with the note as their source (as the assistant's Flashcards and the automation do); without the assistant it says plainly that this needs
/// it and offers the card editor for that note. Returns whether cards were kept or written.
Future<bool> makeCardsFromNote(BuildContext context, {required NoteRepository repository, required CardRepository cards, String? course, AiService? ai, DateTime Function()? clock}) async {
  final notes = [for (final n in await repository.listNotes()) if (!n.locked) n];
  if (!context.mounted) return false;
  final picked = await showDialog<String>(context: context, builder: (_) => NotePickerDialog(notes: notes, title: 'Make cards from which note?'));
  final note = notes.where((n) => n.id == picked).firstOrNull;
  if (note == null || !context.mounted) return false;
  final ai0 = ai;
  // (right after the start the assistant may only not be read yet: it is waited for, not said to be missing)
  final loading = AppScope.maybeOf(context)?.loadingOf(ai0?.provider);
  if (ai0?.provider?.state != ProviderState.ready && loading != null && !loading.isDone) {
    await loading.done.timeout(const Duration(seconds: 8), onTimeout: () {});
    if (!context.mounted) return false;
  }
  if (ai0?.provider?.state != ProviderState.ready) {
    final by = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text('Making cards needs the assistant'),
        content: Text.verbatim(tr('The assistant is not set up, so it cannot write cards from "{note}". You can write a card for this note yourself.', {'note': note.shownTitle})),
        actions: [
          TextButton(key: const ValueKey('make-cards-cancel'), onPressed: () => Navigator.pop(context, false), child: Text('Cancel')),
          FilledButton(key: const ValueKey('make-cards-by-hand'), onPressed: () => Navigator.pop(context, true), child: Text('Write a card')),
        ],
      ),
    );
    if (by != true || !context.mounted) return false;
    return openCardEditor(context, cards, repository: repository, source: note.id, course: course);
  }
  final text = await repository.text.noteText(note.id, limit: ai0!.readLimit);
  if (!context.mounted) return false;
  String message;
  if (text.trim().length < 80) {
    message = tr('Too little text to make flashcards from');
  } else {
    final made = await runQuizWork<List<Flashcard>>(context, (cancel) async {
      final made = await cardsFromText(ai0, text, cardsFromNoteCount, cancel);
      if (cancel.cancelled) throw StateError(tr('(stopped)'));
      if (made.isEmpty) throw StateError(tr('The model did not make any flashcards. Try again.'));
      return made;
    });
    if (made == null) return false;
    final added = await cards.addAll(note.id, made, now: clock?.call());
    message = added == 0 ? tr('The cards of this note are kept already') : trCount(added, 'Kept 1 new flashcard', 'Kept {n} new flashcards');
    if (!context.mounted) return added > 0;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(message)));
    return added > 0;
  }
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(message)));
  return false;
}
