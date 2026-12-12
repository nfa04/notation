part of 'fixed_page_note_editor.dart';

/// Neaten: the selected handwriting is levelled and evened out (see `neaten_ink.dart`), as one step to take back.
extension _EditorNeaten on _FixedPageNoteEditorState {
  bool get _mayNeaten => _on(Feature.neaten) && _selection.any((s) => s.link == null && s.points.length >= 2);

  void _neatenSelection() {
    final strokes = [for (final s in _selection) if (s.link == null && s.points.length >= 2) s];
    final result = neatenStrokes(strokes);
    final changed = [for (var i = 0; i < strokes.length; i++) if (result[i] != null) i];
    if (changed.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Nothing to neaten'))));
      return;
    }
    final target = [for (final i in changed) strokes[i]];
    final before = [for (final s in target) List.of(s.points)];
    final after = [for (final i in changed) result[i]!];
    final page = _selectedStrokePage;
    void put(List<List<Offset>> points) {
      setState(() {
        for (var i = 0; i < target.length; i++) {
          target[i].points
            ..clear()
            ..addAll(points[i]);
        }
      });
      _sel.changed(page);
      _scheduleSave();
    }

    put(after);
    _undoStack.push(UndoStep(() => put(before), () => put(after)));
  }
}
