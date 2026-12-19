part of 'fixed_page_note_editor.dart';

bool _handProfileAsked = false;

/// "Write in my hand": the text of the selected text box written out below it in strokes that look like the person's own writing (see
/// `hand_synth.dart`). The strokes are marked synthetic, are in the pen the person writes with now, and are one step to take back. Not
/// offered for anything else: there is no signature field, and a signature must not be made this way.
///
/// What is not done: the box itself stays (the person deletes it if they want only the writing); text that is part of a chain of boxes is
/// taken from the one frame selected.
extension _EditorHandWrite on _FixedPageNoteEditorState {
  /// Reads the saved hand once (the first time a text box toolbar is built); the button is greyed until it is there.
  void _loadHandProfile() {
    if (_handProfileAsked) return;
    _handProfileAsked = true;
    unawaited(widget.repository.settings.get(HandProfile.settingsKey).then((t) => currentHandProfile.value = HandProfile.fromJsonText(t), onError: (Object _) {}));
  }

  Widget _handWriteButton(TextBoxWidgetModel box) {
    _loadHandProfile();
    return ValueListenableBuilder<HandProfile?>(
      valueListenable: currentHandProfile,
      builder: (context, profile, _) => IconButton(
        key: const ValueKey('write-in-my-hand'),
        icon: const Icon(Symbols.draw, size: 20),
        tooltip: profile?.usable == true
            ? tr('Write in my hand')
            : tr('Write in my hand: first write your letters on the sheet (Settings, Your handwriting)'),
        visualDensity: VisualDensity.compact,
        onPressed: profile?.usable == true ? () => _writeInMyHand(box, profile!) : null,
      ),
    );
  }

  void _writeInMyHand(TextBoxWidgetModel box, HandProfile profile) {
    final text = box.controller.text.trim();
    final page = _pageOfBox(box);
    if (text.isEmpty || page == null) return;
    if (!_drawingLayer.editable) {
      _layerBlocked();
      return;
    }
    final written = HandWriter(profile, seed: DateTime.now().microsecondsSinceEpoch & 0x7fffffff).write(text, width: box.size.width);
    final strokes = handStrokes(
      written,
      origin: Offset(box.position.dx, box.position.dy + box.size.height + 8),
      color: _selectedPenColor,
      penWidth: _strokeWidth,
      brush: _brush,
      layer: _placeLayer,
      author: _authorship.current,
    );
    if (strokes.isEmpty) return;
    setState(() => (_strokesPerPage.putIfAbsent(page, () => [])).addAll(strokes));
    _undoStack.push(UndoStep(
      () => _strokesPerPage[page]?.removeWhere(strokes.contains),
      () => (_strokesPerPage.putIfAbsent(page, () => [])).addAll(strokes),
    ));
    _scheduleSave();
    if (written.skipped.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Left out, because you have not written them yet: {characters}', {'characters': written.skipped.join(' ')}))));
    }
  }
}
