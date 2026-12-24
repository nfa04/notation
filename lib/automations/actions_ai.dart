import '../ai/ai_prompt.dart' show AiTask;
import '../ai/flashcards.dart';
import '../ai/translation.dart';
import '../l10n/language.dart';
import '../search/ink_indexer.dart';
import 'automation_hub.dart';

/// The actions that ask the assistant: a summary, an outline or a translation in a text box, flashcards of a note.
class AiActions {
  final AutomationHub _hub;
  AiActions(this._hub);

  /// The handwriting of the note that is not read yet (the lines written just before it was closed) is read first, so that what is
  /// made of the note does not leave it out. Behind the other readings, one at a time; not with reading switched off.
  Future<void> _readRest(String noteId) async {
    final read = _hub.readInk;
    if (read == null || !(_hub.inkReady?.call() ?? false)) return;
    if (await _hub.notes.settings.get(inkIndexSetting) == '0') return;
    final done = _hub.work.ink.then((_) => InkIndexer(_hub.notes, read).run(only: [noteId]));
    _hub.work.ink = done.then((_) {}, onError: (Object _) {});
    try {
      await done;
    } catch (_) {
      // (what cannot be read is left out; what was read before is there)
    }
  }

  Future<String> summarize(String noteId) async {
    final ai = _hub.ai!;
    await _readRest(noteId);
    final text = await _hub.noteActions.bodyOf(noteId, ai.readLimit);
    if (text == null) return tr('Too little text to summarise');
    final summary = (await ai.summarize(text)).trim();
    if (summary.isEmpty) return tr('The model wrote no summary');
    return _hub.noteActions.writeBox(noteId, 'auto-summary', '**${tr('Summary')}**\n$summary');
  }

  Future<String> outline(String noteId) async {
    final ai = _hub.ai!;
    await _readRest(noteId);
    final text = await _hub.noteActions.bodyOf(noteId, ai.contextChars);
    if (text == null) return tr('Too little text to outline');
    final outline = (await ai.generate(
      AiTask.outline.template.fill({'text': text},
          format: 'Answer with the outline only: lines that start with "- " for topics and "  - " for points. No introduction, no closing remarks.'),
      maxTokens: 900,
    ))
        .trim();
    if (outline.isEmpty) return tr('The model wrote no outline');
    return _hub.noteActions.writeBox(noteId, 'auto-outline', '**${tr('Outline')}**\n$outline');
  }

  Future<String> translate(String noteId, String code) async {
    final language = translationTargets[code];
    if (language == null) return tr('That language is not known');
    await _readRest(noteId);
    final text = await _hub.noteActions.bodyOf(noteId, 6000);
    if (text == null) return tr('Too little text to translate');
    final ai = _hub.ai!;
    final translator = NoteTranslator((prompt, {cancel}) => ai.generate(prompt, cancel: cancel, maxTokens: (prompt.user.length * 3 ~/ 4).clamp(400, 4000)));
    final translated = (await translator.translate(text, language)).trim();
    if (translated.isEmpty) return tr('The model wrote no translation');
    return _hub.noteActions.writeBox(noteId, 'auto-translation-$code', '**$language**\n$translated');
  }

  Future<String> flashcardsOf(String noteId, int count) async {
    final ai = _hub.ai!;
    final cardsRepo = _hub.cards!;
    await _readRest(noteId);
    final text = await _hub.notes.text.noteText(noteId, limit: ai.readLimit);
    if (text.trim().length < 80) return tr('Too little text to make flashcards from');
    final answer = await ai.flashcards(text, count);
    final cards = parseFlashcards(answer);
    if (cards.isEmpty) return tr('The model did not make any flashcards');
    final before = {for (final c in await cardsRepo.due(now: DateTime(9999), source: noteId, allNew: true)) c.id};
    final added = await cardsRepo.addAll(noteId, cards.length > count ? cards.sublist(0, count) : cards, now: _hub.now());
    final fresh = [for (final c in await cardsRepo.due(now: DateTime(9999), source: noteId, allNew: true)) if (!before.contains(c.id)) c.id];
    if (fresh.isNotEmpty) _hub.log.willUndo('cards', {'ids': fresh});
    return added == 0 ? tr('The cards of this note are kept already') : trCount(added, 'Kept 1 new flashcard', 'Kept {n} new flashcards');
  }
}
