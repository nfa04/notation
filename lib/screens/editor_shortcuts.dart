part of 'fixed_page_note_editor.dart';

/// What the keyboard shortcuts do in the editor (which keys do what is set in the settings: see [ShortcutService]).
extension _EditorShortcuts on _FixedPageNoteEditorState {
  ShortcutService get _shortcuts => widget.shortcuts ?? ShortcutService.fallback;

  /// The line widths of the pen and of the highlighter that the thinner and thicker keys step through.
  static final _penWidths = [for (final (width, _) in _penWidthOptions) width];
  static final _eraserSizes = [for (final (size, _) in _eraserSizeOptions) size];
  static final _highlighterWidths = [for (final (width, _) in _highlighterWidthOptions) width];

  /// Whether the note's own undo (or redo) takes the key while a text box or the document editor is being typed in: a frame of a
  /// chain, or a field whose own undo history has nothing left to undo (redo).
  bool _noteUndoesTyping(bool redo) {
    final doc = _documentEditor.currentState;
    if (doc != null && doc.widget.focusNode.hasFocus) {
      final history = _documentUndo.value;
      return !(redo ? history.canRedo : history.canUndo);
    }
    final box = _activeSelectedBox;
    if (box == null || !box.focusNode.hasFocus) return false;
    if (box.inChain) return true;
    if (!box.hasUndoHistory) return true;
    final history = box.undoHistory.value;
    return !(redo ? history.canRedo : history.canUndo);
  }

  /// Does the action [id] if this note is the one the keyboard is for and the action applies; false when it is not for the editor
  /// (or cannot be done now), so that the key goes on to whoever else may want it.
  bool _onShortcut(String id) {
    if (!mounted || !(widget.paneActive?.call() ?? true)) return false; // the shortcuts are for the note that was last used
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    // a text that is being typed in has its own undo, caret movement and paste
    final typing = shortcutTextFocused();
    if (id.startsWith('ext.')) {
      // a command that is for notes runs inside this note; the others are left to the frame of the app
      final service = widget.extensions;
      final entry = service?.commands(CommandPlace.noteMenu).where((c) => 'ext.${c.extension.id}/${c.command.id}' == id).firstOrNull;
      if (service == null || entry == null) return false;
      unawaited(runExtensionCommand(context, service, entry, _EditorCommandApi(this, entry.extension.manifest.name), extra: {
        'note': {'id': widget.noteId, 'title': _titleController.text},
      }));
      return true;
    }
    final onSelection = _keyboardSelection(id, typing: typing);
    if (onSelection != null) return onSelection;
    if (id.startsWith('shape.')) return _chooseShape(ShapeTool.values.byName(id.substring(6)));
    if (id.startsWith('color.') && id != 'color.custom') return _chooseColor(int.parse(id.substring(6)) - 1);
    switch (id) {
      case 'edit.undo' || 'edit.redo':
        // a text that is being typed in has its own undo for what was typed in it; the note's undo takes over where the text has
        // nothing to take back (the typing of a box that was begun with: the field's history starts after it) and for a frame of a
        // text that runs on from page to page (the field only has a part of the text)
        if (typing && !_noteUndoesTyping(id == 'edit.redo')) return false;
        id == 'edit.redo' ? _redoDrawing() : _undoDrawing();
      case 'edit.paste':
        if (typing) {
          // a text field pastes text by itself, and cannot take a picture: when only a picture
          // is on the clipboard (a screenshot), it goes onto the page
          _paste(onlyPicture: true);
          return false;
        }
        _paste();
      case 'edit.delete':
        // (a text that is being typed in keeps its Delete and Backspace)
        if (typing || _mode == CanvasInteractionMode.document) return false;
        if (_hasSelection) {
          _deleteSelectedStroke();
        } else if (_activeSelectedBox != null) {
          _deleteTextBox(_activeSelectedBox!);
        } else if (_selectedImage != null) {
          _deleteImage(_selectedImage!);
        } else {
          return false;
        }
      case 'edit.clearPage':
        _clearPage();
      case 'find.open':
        _openFind();
      case 'find.replace':
        _openFind(replace: true);
      case 'find.next' || 'find.previous':
        if (!_findOpen) return false;
        _findStep(id == 'find.next' ? 1 : -1);

      case 'note.save':
        unawaited(_saveNow());
      case 'note.favorite':
        if (!_on(Feature.favorites)) return false;
        _toggleFavorite();
      case 'note.present':
        if (_infinite || !_on(Feature.present)) return false;
        unawaited(_panelActions.present());
      case 'note.history':
        if (widget.history == null || !_on(Feature.history)) return false;
        _panelActions.openHistory();
      case 'note.assistant':
        if (widget.ai == null || !_on(Feature.assistant)) return false;
        _toggleAssistant();
      case 'note.outline':
        if (!_on(Feature.outline) || (widget.bookmarks == null && widget.links == null)) return false;
        unawaited(_panelActions.openOutline());
      case 'note.bookmark':
        if (widget.bookmarks == null || _infinite) return false;
        unawaited(_panelActions.toggleBookmark(_visiblePage().$1));
      case 'note.importPdf':
        if (!_on(Feature.pdf) || _infinite || _isLoadingPdf || _importedPdfName != null) return false;
        unawaited(_pickAndLoadPdfFile());
      case 'note.exportPdf':
        if (!_on(Feature.pdf) || _infinite || _isLoadingPdf) return false;
        unawaited(_exportPdf());
      case 'note.dictate':
        if (widget.speech == null || !_on(Feature.audio)) return false;
        unawaited(_dictate());
      case 'note.readAloud':
        if (widget.readAloud == null || !_on(Feature.audio)) return false;
        unawaited(_readAloud());
      case 'note.translate':
        if (widget.ai == null || !_on(Feature.translate)) return false;
        unawaited(_refs.translateNote());
      case 'note.transcript':
        if (!_mayAddTranscript) return false;
        unawaited(_addTranscript());
      case 'note.remind':
        if (widget.reminders == null || !_on(Feature.reminders)) return false;
        unawaited(_remindAboutNote());
      case 'note.beside':
        if (widget.onCloseSplit != null) {
          widget.onCloseSplit!();
        } else if (widget.onOpenBeside != null) {
          unawaited(_panelActions.chooseNoteBeside());
        } else {
          return false;
        }

      case 'mode.select':
        if (typing) return false;
        _selectMode(CanvasInteractionMode.selectText);
      case 'mode.draw':
        if (typing) return false;
        _selectMode(CanvasInteractionMode.draw);
      case 'mode.document':
        if (typing || !(_isBlank && !_infinite || _pdfEditable)) return false;
        _selectMode(CanvasInteractionMode.document);
      case 'tool.pen':
        _chooseTool();
      case 'tool.highlighter':
        if (!_on(Feature.highlighter)) return false;
        _chooseTool(highlighter: !_highlighter);
      case 'tool.eraser':
        _chooseTool(erase: !_erasing);
      case 'tool.lasso':
        if (!_on(Feature.lasso)) return false;
        _chooseTool(lasso: !_lassoing);
      case 'tool.eyedropper':
        if (!_on(Feature.colorPicker)) return false;
        _toggleEyedropper();
      case 'tool.zoomBox':
        if (_infinite) return false;
        _toggleZoomBox();
      case 'tool.fillBucket':
        if (!_on(Feature.fillBucket)) return false;
        _toggleBucket();
      case 'tool.insertSpace':
        if (!_on(Feature.insertSpace)) return false;
        _toggleGapTool();
      case 'tool.coach':
        if (!_canCoach) return false;
        unawaited(_openCoach());
      case 'tool.studyTape':
        if (!_on(Feature.studyTape)) return false;
        _toggleTapeTool();
      case 'tape.hideAll' || 'tape.showAll':
        if (!_on(Feature.studyTape)) return false;
        _setAllTape(peel: id == 'tape.showAll');
      case 'vocabulary.makeCards':
        if (!_studyTools.canMakeVocabulary) return false;
        unawaited(_studyTools.makeVocabularyCards());
      case 'tool.straighten':
        if (!_on(Feature.shapes)) return false;
        setState(() => _straighten = !_straighten);
        widget.repository.settings.set('straighten_lines', _straighten ? '1' : '0');
      case 'tool.plot':
        if (!_on(Feature.plots)) return false;
        unawaited(_addEmptyPlot());

      case 'color.custom':
        if (_mode != CanvasInteractionMode.draw) return false;
        unawaited(_addCustomColor());
      case 'size.thinner' || 'size.thicker':
        if (_mode != CanvasInteractionMode.draw) return false;
        _stepStrokeWidth(id == 'size.thicker' ? 1 : -1);

      case 'insert.textBox':
        _addTextBoxHere();
      case 'insert.table':
        if (!_on(Feature.tables)) return false;
        unawaited(_insertTable());
      case 'insert.diagram':
        if (!_on(Feature.diagrams)) return false;
        unawaited(_studyTools.insertDiagram());
      case 'insert.editDiagram':
        if (!_on(Feature.diagrams) || _studyTools.selectedDiagramGroup() == null) return false;
        unawaited(_studyTools.editDiagram());
      case 'insert.image':
        if (!_on(Feature.images)) return false;
        unawaited(_addImage());

      case 'zoom.in' || 'zoom.out' || 'zoom.reset':
        if (_zoomLocked) return false;
        final middle = Offset(_viewportW / 2, _viewportH / 2);
        _setZoom(id == 'zoom.reset' ? 1.0 : id == 'zoom.in' ? _zoom * 1.25 : _zoom / 1.25, middle);
      case 'toolbar.nextProfile' || 'toolbar.previousProfile':
        if (typing || _toolbarProfiles.length < 2) return false;
        unawaited(_stepToolbarProfile(id == 'toolbar.nextProfile' ? 1 : -1));
      case 'zoom.fit':
        if (!_infinite) return false;
        _fitCanvas();
      case 'view.turnLeft' || 'view.turnRight' || 'view.straighten':
        if (!_infinite || _zoomLocked) return false;
        // (in steps of 15 degrees, from the nearest step: a turn made with fingers comes onto them)
        const step = math.pi / 12;
        final turn = id == 'view.straighten' ? 0.0 : ((_viewTurn / step).round() + (id == 'view.turnRight' ? 1 : -1)) * step;
        _turnCanvas(turn, _viewMiddle);
      case 'page.next' || 'page.previous' || 'page.first' || 'page.last':
        if (typing || _infinite || _pageCount == 0) return false;
        final at = _visiblePage().$1;
        _jumpToPage(switch (id) {
          'page.next' => (at + 1).clamp(0, _pageCount - 1),
          'page.previous' => (at - 1).clamp(0, _pageCount - 1),
          'page.first' => 0,
          _ => _pageCount - 1,
        });
      default:
        return false; // (for the frame of the app)
    }
    return true;
  }

  /// Chooses what the pen does: draws (no argument), erases, selects with the lasso or highlights. The drawing mode is gone to if needed.
  void _chooseTool({bool erase = false, bool lasso = false, bool highlighter = false}) {
    if (_mode != CanvasInteractionMode.draw) _selectMode(CanvasInteractionMode.draw);
    // (the editor is built only if what goes with the tools has something to change: a shape or a tool of an extension that is let go...)
    if (_picking || _bucket || _gapTool || _chosenDrawTool != null || (!lasso && _lassoPath != null) || (!(erase || lasso || highlighter) && _shape != ShapeTool.freehand)) {
      setState(() {
        _picking = false;
        _bucket = false;
        _gapTool = false;
        _tapeTool = false;
        _chosenDrawTool = null;
        if (!lasso) _lassoPath = null;
        if (!(erase || lasso || highlighter)) _shape = ShapeTool.freehand;
      });
    }
    _tools.choose(erase: erase, lasso: lasso, highlighter: highlighter);
  }

  /// Chooses what a drag with the pen draws, like the shape button does.
  bool _chooseShape(ShapeTool tool) {
    if (!_on(Feature.shapes)) return false;
    if (_mode != CanvasInteractionMode.draw) _selectMode(CanvasInteractionMode.draw);
    setState(() {
      _shape = tool;
      _picking = false;
      _bucket = false;
      _gapTool = false;
      _tapeTool = false;
      _chosenDrawTool = null;
      _erasing = false;
      _lassoing = false;
      _lassoPath = null;
    });
    return true;
  }

  /// Chooses the [index]th color of the drawing bar for the pen (while drawing).
  bool _chooseColor(int index) {
    if (_mode != CanvasInteractionMode.draw || index < 0 || index >= drawColors.length) return false;
    _tools.useColor(drawColors[index]);
    return true;
  }

  /// The next thicker ([by] 1) or thinner (-1) of the line widths the width menu has, for the pen or the highlighter.
  void _stepStrokeWidth(int by) {
    final widths = _erasing ? _eraserSizes : _highlighter ? _highlighterWidths : _penWidths;
    final now = _tools.widthInUse;
    // (the width in use may be none of them: the closest one counts)
    var at = 0;
    for (var i = 1; i < widths.length; i++) {
      if ((widths[i] - now).abs() < (widths[at] - now).abs()) at = i;
    }
    final to = widths[(at + by).clamp(0, widths.length - 1)];
    _tools.widthInUse = to;
  }
}
