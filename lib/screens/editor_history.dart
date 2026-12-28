part of 'fixed_page_note_editor.dart';

/// Earlier versions of the note: looking at them, comparing, and going back to one.
extension _EditorHistory on _FixedPageNoteEditorState {
  /// The history beside the note on a wide screen (resizable, like the web pages), else as a page over it.
  void _openHistory() {
    if (_roomForSidePanel) {
      _toggleSidePanel(SidePanel.history);
      return;
    }
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (context) => Scaffold(body: SafeArea(child: _historyPanel(onClose: () => Navigator.pop(context)))),
    ));
  }

  Widget _historyPanel({required VoidCallback onClose}) => HistoryPanel(
        history: widget.history!,
        noteId: widget.noteId,
        current: () async {
          await _saveNow();
          // (nothing is done with a history that has not got the note as it is on screen)
          if (_saveFailures > 0) throw NotSaved();
          return _snapshot();
        },
        restore: _restoreVersion,
        apply: _applyVersion,
        applyChanges: _applyChanges,
        applyPages: (changes, pages) => _applyChanges(changes, pages: pages),
        keepPages: _keepMergedPages,
        onClose: onClose,
      );

  /// Gives what writes down where pages went by changes taken from another line of the history, once they are in (the move is of the
  /// pages there are now, before).
  VoidCallback _keepMergedPages(Map<int, int> oursPages) {
    final count = _pageCount;
    return () => unawaited(PageMoveStore(widget.repository.database).record(widget.noteId, count, pageMapOf(oursPages)));
  }

  /// Makes the note what it was in [version]. The note as it is now is kept as a version first. In a live session
  /// the others get the change like any other.
  Future<void> _restoreVersion(NoteVersion version) async {
    await _saveNow();
    if (_saveFailures > 0) throw NotSaved();
    await widget.history!.safetySnapshot(widget.noteId, reason: VersionReason.restore);
    await _applyVersion(version);
  }

  /// Makes the note what it was in [version], without keeping the note as it is (the caller did, as on switching branch).
  Future<void> _applyVersion(NoteVersion version) async {
    final history = widget.history!;
    await _saveNow();
    final plan = await history.restorePlan(version, _snapshot());
    await _applyChanges(plan.changes, pages: plan.pages);
    // (the pages are what they were then: what is kept by page number too)
    if (plan.changes.isNotEmpty || plan.pages != null) await PageMoveStore(widget.repository.database).reverseSince(widget.noteId, version.at);
  }

  /// Puts changes into the note (a restored version, a merged branch). In a live session the others get them like any other change.
  Future<void> _applyChanges(List<CollabOp> changes, {PdfPagesChange? pages}) async {
    final history = widget.history!;
    if (changes.isEmpty && pages == null) return;
    if (!mounted) throw StateError('the note was closed');
    final live = _live;
    final inSession = live != null && live.state != SessionState.ended && live.hasScreen;
    if (inSession && pages != null) {
      throw StateError(tr('Leave the live session first: the PDF pages cannot be changed from history while it is on.'));
    }
    if (inSession) {
      live.applyExternal(changes);
    } else {
      final saver = await history.pictureSaver();
      if (!mounted) throw StateError('the note was closed');
      // (the pages first: the changes are numbered for them. No save comes between, nothing here waits after it)
      if (pages != null) await _takeHistoryPages(pages);
      if (!mounted) throw StateError('the note was closed');
      final raw = Replica('restore');
      setState(() {
        final note = _liveNote();
        for (final op in changes) {
          raw.apply(note, op,
              ownPictures: true,
              makeBox: (id) {
                final b = TextBoxWidgetModel(id: id, position: Offset.zero);
                _attachBox(b);
                return b;
              },
              saveImage: saver,
              onNoteField: _takeNoteField);
        }
      });
      _live?.localChanged();
    }
    await _saveNow();
    if (_saveFailures > 0) throw NotSaved();
  }
}
