part of 'fixed_page_note_editor.dart';

/// Vocabulary lists (see `lib/review/vocabulary.dart`): the rows of the tables of a note, typed or read from handwriting, become two
/// cards each (the word asks for the meaning and the meaning asks for the word). Offered where the languages are (the use of that
/// name switches the tool on).
extension _EditorVocabulary on _FixedPageNoteEditorState {
  /// Whether vocabulary cards can be made here.
  bool get _canMakeVocabulary => widget.cards != null && _on(Feature.vocabulary);

  /// Whether the selected handwriting is a grid that can be read as a vocabulary list.
  bool get _mayMakeVocabularyFromInk => _canMakeVocabulary && _mayMakeTableFromInk;

  /// Makes cards of the tables in the written document and in the text boxes of the note.
  Future<void> _makeVocabularyCards() async {
    if (!_canMakeVocabulary) return;
    final entries = <VocabularyEntry>[...vocabularyEntries(_documentController.text)];
    for (final page in _textBoxesPerPage.keys.toList()..sort()) {
      for (final b in _textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[]) {
        entries.addAll(vocabularyEntries(b.controller.text));
      }
    }
    await _keepVocabulary(entries);
  }

  /// Keeps the two-way cards of [entries] for review and says how many were new.
  Future<void> _keepVocabulary(List<VocabularyEntry> entries, {int? page}) async {
    final cards = widget.cards;
    if (cards == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final made = vocabularyCards(entries, page: page);
    if (made.isEmpty) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('No vocabulary rows found: a table with the word in the first column and its meaning in the second.'))));
      return;
    }
    final added = await cards.addAll(widget.noteId, made);
    if (!mounted) return;
    messenger.showSnackBar(SnackBar(
      key: const ValueKey('vocabulary-cards-made'),
      content: Text.verbatim(added == 0 ? tr('These cards are kept for review already.') : trCount(added, '{n} card kept for review', '{n} cards kept for review')),
    ));
  }
}
