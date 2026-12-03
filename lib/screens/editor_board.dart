part of 'fixed_page_note_editor.dart';

/// A board: an infinite canvas whose items are note cards (see `note_card.dart`) and the connectors between them. A card is a text box
/// whose text is a link to a note; on a board such a box is drawn as a card of its note (read live, see [BoardController]) instead of
/// as text. Everything else - moving, resizing, connecting, labelling a connector, saving, syncing - is what text boxes already do.
extension _EditorBoard on _FixedPageNoteEditorState {
  /// The note is a board.
  bool get _isBoard => _pageFormat.isBoard && _isBlank;

  /// The card [box] is on a board, drawn as a card; null: it is not one (an ordinary text box, or not a board).
  Widget? _boardCardBody(TextBoxWidgetModel box, bool isSelected) {
    if (!_isBoard || box.inChain) return null; // (a card never runs on from page to page)
    final id = noteCardId(box.text);
    if (id == null) return null;
    return ListenableBuilder(
      listenable: _boardCards,
      builder: (context, _) {
        final info = _boardCards.infoOf(id);
        void open() => unawaited(_openLink('note:$id'));
        return Focus(
          focusNode: box.focusNode,
          onKeyEvent: (_, e) {
            if (e is! KeyDownEvent || info == null || !info.exists) return KeyEventResult.ignored;
            if (e.logicalKey != LogicalKeyboardKey.enter && e.logicalKey != LogicalKeyboardKey.numpadEnter) return KeyEventResult.ignored;
            open();
            return KeyEventResult.handled;
          },
          child: Listener(
            key: ValueKey('note-card-${box.id}'),
            behavior: HitTestBehavior.translucent,
            onPointerDown: (e) {
              if (_boardCards.tapped(box.id, DateTime.now()) && info != null && info.exists) open();
            },
            child: Container(
              key: _boxKeys.putIfAbsent(box.id, () => GlobalKey()),
              child: BoardCardView(
                info: info,
                width: box.size.width,
                minHeight: box.size.height,
                selected: isSelected,
                onRemove: () => _deleteTextBox(box),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Asks which note and puts a card of it on the part of the board in view (the button "Add a note card").
  Future<void> _addNoteCard() async {
    final notes = await widget.repository.listNotes();
    if (!mounted) return;
    final picked = await showDialog<String>(
      context: context,
      builder: (_) => NotePickerDialog(notes: [for (final n in notes) if (n.id != widget.noteId) n], title: tr('Add a note card')),
    );
    if (picked == null || !mounted) return;
    final note = notes.firstWhere((n) => n.id == picked);
    _putNoteCard(picked, note.shownTitle);
  }

  /// Puts a card of note [noteId] (called [title]) on the part of the board in view, one step further down and right for each card
  /// already there, and selects it.
  void _putNoteCard(String noteId, String title) {
    if (!_isBoard) return;
    final (page, scrolled) = _visiblePage();
    final boxes = _textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[];
    final count = boxes.where((b) => noteCardId(b.text) != null).length;
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    _addTextBoxAt(page, Offset(_visibleLeft + 40 + (count % 8) * 28, scrolled + 40 + (count % 8) * 28), initialText: noteCardText(noteId, title), id: id, width: noteCardWidth);
    final made = (_textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[]).where((b) => b.id == id).firstOrNull;
    if (made == null) return;
    setState(() => made.size = const Size(noteCardWidth, noteCardHeight));
    _scheduleSave();
  }
}
