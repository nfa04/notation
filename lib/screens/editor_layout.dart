part of 'fixed_page_note_editor.dart';

/// What the editor is made of on the screen: the buttons of the top bar and the scrolling pages (the rest of the frame is in `build`).
extension _EditorLayout on _FixedPageNoteEditorState {
  /// Goes to select, draw or document mode.
  /// Opens the note in the mode it was left in; a note never opened before starts in Draw when a pen has been used on this device
  /// (and the note is not a PDF, which is read first), else in Select. Done once, when both the note and the settings are read.
  void _applyStartMode() {
    if (_startModeDone || !_loaded || !_modeSettingsRead) return;
    _startModeDone = true;
    if (_mode != CanvasInteractionMode.selectText) return;
    final draw = _savedMode == null ? _penSeen && _isBlank && !_hasDocument : _savedMode == 'draw';
    if (draw) _mode = CanvasInteractionMode.draw;
  }

  /// The first touch of a pen on this device: from now on blank notes open in Draw, and this one does so now.
  void _noticePen(PointerDownEvent e) {
    if (_penSeen || (e.kind != PointerDeviceKind.stylus && e.kind != PointerDeviceKind.invertedStylus)) return;
    _penSeen = true;
    if (mounted) showPenTip(context);
    if (_mode == CanvasInteractionMode.selectText && _isBlank && !_hasDocument && _savedMode == null) _selectMode(CanvasInteractionMode.draw);
  }

  /// Writes down the mode this note was left in and that a pen was used, when they changed: with the note, as it is saved (a write of
  /// its own would be one more thing to wait for, and a note that is only looked at writes nothing).
  bool get _modeSettingsChanged => (_savedMode != null && _savedMode != _modeWritten) || (_penSeen && !_penSeenWritten);

  Future<void> _writeModeSettings() async {
    final settings = widget.repository.settings;
    final mode = _savedMode;
    if (mode != null && mode != _modeWritten) {
      _modeWritten = mode;
      await settings.set('note_mode_${widget.noteId}', mode);
    }
    if (_penSeen && !_penSeenWritten) {
      _penSeenWritten = true;
      await settings.set('pen_seen', '1');
    }
  }

  void _selectMode(CanvasInteractionMode mode) {
    if (_startModeDone && mode != CanvasInteractionMode.document) _savedMode = mode == CanvasInteractionMode.draw ? 'draw' : 'select';
    setState(() {
      _mode = mode;
      // boxes are not editable in document mode: show them rendered
      if (_mode == CanvasInteractionMode.document) {
        _activeSelectedBox = null;
        _documentToViewedPage();
        if (!_isBlank && !_infinite) _onWrittenPages = _nativePages.contains(_visiblePage().$1);
        if (_pdfEditable) unawaited(_openPdfEditor());
      }
    });
    // (after the change: the edit still being typed is made, which sets state itself)
    if (_mode != CanvasInteractionMode.document) _leavePdfEdit();
  }

  /// Undo and redo for the last change of any kind, not only drawings. They sit in the title bar beside the arrange button, outside
  /// the buttons that scroll and outside what can be hidden: while drawing they are the ones most often needed.
  Widget _undoRedoButtons() => ValueListenableBuilder<int>(
        valueListenable: _undoTick,
        builder: (context, _, _) => Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
            key: const ValueKey('undo-any'),
            tooltip: tr('Undo'),
            visualDensity: _barDensity,
            icon: const Icon(Symbols.undo_rounded, size: 20),
            onPressed: _undoStack.canUndo ? _undoDrawing : null,
          ),
          IconButton(
            key: const ValueKey('redo-any'),
            tooltip: tr('Redo'),
            visualDensity: _barDensity,
            icon: const Icon(Symbols.redo_rounded, size: 20),
            onPressed: _undoStack.canRedo ? _redoDrawing : null,
          ),
        ]),
      );

  /// Shows another note beside this one (below it in a tall narrow window). It sits in the title bar beside undo and redo, outside the
  /// buttons that scroll sideways and outside what can be hidden, so that it is on screen wherever opening a second note is possible
  /// (the pane that is the second one has its close button in the shell's strip, which does not scroll either).
  Widget? _openBesideButton() {
    if (widget.onCloseSplit != null || widget.onOpenBeside == null) return null;
    final below = widget.splitBelow;
    return IconButton(
      key: const ValueKey('open-beside'),
      tooltip: below ? tr('Open another note below this one') : tr('Open another note beside this one'),
      visualDensity: _barDensity,
      icon: Icon(below ? Symbols.horizontal_split : Symbols.vertical_split, size: 20),
      onPressed: _chooseNoteBeside,
    );
  }

  void _toggleFavorite() {
    widget.repository.setFavorite(widget.noteId, !_favorite);
    setState(() => _favorite = !_favorite);
  }

  /// Moves this note to the trash (it can be brought back from the Undo that follows, or from the trash) and closes it.
  Future<void> _trashThisNote() async {
    final leave = widget.onLeave;
    await trashNotes(context, widget.repository, [widget.noteId]);
    leave?.call();
  }

  Future<void> _remindAboutNote() => showRemindDialog(context, widget.reminders!, kind: ReminderKind.note, refId: widget.noteId, title: _titleController.text.trim().isEmpty ? tr('Untitled') : _titleController.text.trim());

  /// The buttons of the top bar, left to right: the view, undo, the mode, what can be put on the page, the page itself,
  /// speech and the assistant, history and live work, and the files.
  List<Widget> _toolbarButtons(BuildContext context, {bool bottom = false}) {
    final sections = <String, List<Widget>>{
      'more': [
      if (!_infinite && _on(Feature.flipbook)) _flipbookButton(),
      if (_on(Feature.tables))
      IconButton(
        key: const ValueKey('add-truth-table'),
        tooltip: tr('Make the truth table of a formula'),
        icon: const Icon(Symbols.grid_on, size: 20),
        onPressed: _insertTruthTable,
      ),
      if (_on(Feature.images))
      IconButton(
        key: const ValueKey('add-collage'),
        tooltip: tr('Add several pictures as a mood board'),
        icon: const Icon(Symbols.dashboard, size: 20),
        onPressed: _addCollage,
      ),
      if (_on(Feature.stamps))
      IconButton(
        key: const ValueKey('stamps'),
        tooltip: tr('Stamps: drawings kept to put on a page again'),
        icon: Icon(Symbols.approval, size: 20, color: _stampsOpen ? Theme.of(context).colorScheme.primary : null),
        onPressed: _openStamps,
      ),

      if (_on(Feature.themeImages) && !_infinite)
      IconButton(
        tooltip: tr(_bannerImage == null
            ? 'Set a theme image for this note'
            : 'Change the theme image'),
        icon: const Icon(Symbols.wallpaper, size: 20),
        onPressed: _pickThemeImage,
      ),
      if (widget.ai != null && _on(Feature.ideas))
        IconButton(
          key: const ValueKey('ideas-button'),
          tooltip: tr('Ideas from the assistant: colours, drawing prompts, characters, stories'),
          icon: const Icon(Symbols.lightbulb_outline, size: 20),
          onPressed: _openIdeas,
        ),
      if (widget.ai != null && _on(Feature.assistant))
        IconButton(
          key: const ValueKey('generated-button'),
          tooltip: tr('What the AI made of this note'),
          icon: Icon(Symbols.auto_fix_high, size: 20, color: _generatedOpen ? Theme.of(context).colorScheme.primary : null),
          onPressed: _toggleGenerated,
        ),
      ],
      'note': [
      if (_canShapePages) _pagesMenu() else IconButton(key: const ValueKey('replay-writing'), tooltip: tr('Replay writing'), icon: const Icon(Symbols.replay, size: 20), onPressed: _replayWriting),
      if (_on(Feature.outline) && (widget.bookmarks != null || widget.links != null)) _outlineButton(),
      if (!_infinite && _on(Feature.present)) _presentButton(),
      if (widget.audio != null && _on(Feature.audio)) _audioButton(),
      if (widget.audio != null && _on(Feature.audio)) _lectureButton(),
      if (AppScope.maybeOf(context)?.focus case final focus?) FocusStartButton(focus: focus, placeNow: () => FocusPlace(noteId: widget.noteId, page: _infinite ? null : _penPage)),
      if (widget.ai != null && _on(Feature.translate)) _translateButton(),
      if (widget.reminders != null && _on(Feature.reminders))
        IconButton(
          key: const ValueKey('remind-note'),
          tooltip: tr('Remind me about this note'),
          visualDensity: _barDensity,
          icon: const Icon(Symbols.add_alert, size: 20),
          onPressed: _remindAboutNote,
        ),
      if (widget.locks != null && _on(Feature.lock)) _lockButton(),
      ?_extensionsMenu(),
      IconButton(
        key: const ValueKey('trash-note'),
        tooltip: tr('Move to trash'),
        visualDensity: _barDensity,
        icon: const Icon(Symbols.delete_outline, size: 20),
        onPressed: _trashThisNote,
      ),
      if (_on(Feature.favorites))
      IconButton(
        key: const ValueKey('favorite-note'),
        tooltip: tr(_favorite ? 'Remove from favourites' : 'Add to favourites'),
        visualDensity: _barDensity,
        icon: FavouriteStar(on: _favorite, size: 20),
        onPressed: _toggleFavorite,
      ),
      ],
      'mode': [
      SegmentedButton<CanvasInteractionMode>(
          showSelectedIcon: false,
        segments: [
          ButtonSegment(
            value: CanvasInteractionMode.selectText,
            // (a pointer: this is where things are picked up and moved, not "select all")
            icon: const Icon(Symbols.near_me, size: 16),
            label: const Text('Select'),
            tooltip: tr('Select and move what is on the page, and type in text boxes'),
          ),
          ButtonSegment(
            value: CanvasInteractionMode.draw,
            icon: const Icon(Symbols.edit, size: 16),
            label: const Text('Draw'),
            tooltip: tr('Write and draw with the pen'),
          ),
          // the notebook's own text; on an imported PDF it edits the PDF's text and pictures, which is a different thing and says so
          // (in a note from a PDF it follows the page in view: on the pages added after the PDF it is the written document's)
          ButtonSegment(
            value: CanvasInteractionMode.document,
            enabled: _isBlank && !_infinite || _pdfEditable || _onWrittenPages,
            icon: Icon(_isBlank || _onWrittenPages ? Symbols.article : Symbols.edit_document, size: 16),
            label: _isBlank || _onWrittenPages ? const Text('Document', key: ValueKey('mode-document-label')) : const Text('Edit PDF', key: ValueKey('mode-edit-pdf-label')),
            tooltip: _infinite
                ? tr('An infinite canvas has no typed text of its own: add a text box instead')
                : !_isBlank && !_onWrittenPages
                    ? (_pdfEditable ? tr('Change the text and pictures of the PDF itself') : tr('The text of a PDF cannot be changed on this device'))
                    : tr('Type the text of the note, as in a word processor (a text box can go anywhere on a page instead)'),
          ),
        ],
        selected: {_mode},
        onSelectionChanged: (newSelection) => _selectMode(newSelection.first),
      ),
      const SizedBox(width: 12),

      if (_mode == CanvasInteractionMode.document && !_isBlank && !_onWrittenPages) ...[
        IconButton(
          tooltip: tr('Undo the last change to the PDF'),
          icon: const Icon(Symbols.undo_rounded, size: 20),
          onPressed: _pdfEditUndo.isEmpty || _pdfEditBusy ? null : _undoPdfEdit,
        ),
        Text(tr('Tap text or a picture to change it'), style: const TextStyle(fontSize: 12)),
        const SizedBox(width: 8),
      ],
      ],
      'insert': [
      IconButton(
        key: const ValueKey('add-text-box'),
        tooltip: tr(_desktop
            ? 'Add a text box (or triple-click the page)'
            : 'Add a text box (or double-tap the page)'),
        icon: const Icon(Symbols.text_fields_rounded, size: 20),
        onPressed: _addTextBoxHere,
      ),
      if (_isBoard)
      IconButton(
        key: const ValueKey('add-note-card'),
        tooltip: tr('Add a note card'),
        icon: const Icon(Symbols.sticky_note_2, size: 20),
        onPressed: _addNoteCard,
      ),
      if (_on(Feature.tables))
      IconButton(
        key: const ValueKey('add-table'),
        tooltip: tr(_mode == CanvasInteractionMode.document ? 'Insert a table' : 'Add a table'),
        icon: const Icon(Symbols.table_chart, size: 20),
        onPressed: _insertTable,
      ),
      if (_on(Feature.diagrams))
      IconButton(
        key: const ValueKey('add-diagram'),
        tooltip: tr('Make a mind map or a flowchart from a text'),
        icon: const Icon(Symbols.account_tree, size: 20),
        onPressed: _insertDiagram,
      ),
      if (_on(Feature.images))
      PopupMenuButton<String>(
        key: const ValueKey('scan-menu'),
        tooltip: tr('Scan a page or read text from a picture'),
        icon: const Icon(Symbols.document_scanner, size: 20),
        onSelected: _scanAction,
        itemBuilder: (_) => [
          if (_hasCamera) PopupMenuItem(value: 'camera', child: Text('Scan a page with the camera')),
          PopupMenuItem(value: 'file', child: Text('Scan a page from a picture...')),
          PopupMenuItem(value: 'read', child: Text('Read text from a picture...')),
        ],
      ),
      if (_on(Feature.images))
      IconButton(
        tooltip: tr('Add a picture'),
        icon: const Icon(
          Symbols.add_photo_alternate,
          size: 20
        ),
        onPressed: _addImage,
      ),
      ],
      'page': [
      // (in a PDF it is the paper of the pages added to it)
        PopupMenuButton<PageBackground>(
          tooltip: tr('Page background'),
          initialValue: _background,
          onSelected: (b) => setState(() => _background = b),
          itemBuilder: (_) => [
            for (final b in PageBackground.values)
              if (!_infinite || b.fitsCanvas || b == _background)
                CheckedPopupMenuItem(
                  value: b,
                  checked: b == _background,
                  child: Text(tr(b.label)),
                ),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Symbols.grid_on_rounded, size: 16),
                const SizedBox(width: 4),
                Text(
                  tr(_background.label),
                  style: const TextStyle(fontSize: 12),
                ),
                const Icon(Symbols.arrow_drop_down, size: 16),
              ],
            ),
          ),
        ),
      if (_isBlank) ...[
        if (!_infinite) ...[
        PopupMenuButton<PageFormat>(
          tooltip: tr('Page size'),
          initialValue: _pageFormat,
          onSelected: (f) => f.isInfinite ? _makeCanvas() : setState(() => _pageFormat = f),
          itemBuilder: (_) => [
            for (final f in PageFormat.papers)
              CheckedPopupMenuItem(
                value: f,
                checked: f == _pageFormat,
                child: Text(f.label),
              ),
            const PopupMenuDivider(),
            PopupMenuItem(
              key: const ValueKey('page-size-infinite'),
              value: PageFormat.infinite,
              child: Text(PageFormat.infinite.label),
            ),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Symbols.crop_portrait_rounded, size: 16),
                const SizedBox(width: 4),
                Text(
                  _pageFormat.label,
                  style: const TextStyle(fontSize: 12),
                ),
                const Icon(Symbols.arrow_drop_down, size: 16),
              ],
            ),
          ),
        ),
        IconButton(
          tooltip: tr(_landscape
              ? 'Landscape (tap for portrait)'
              : 'Portrait (tap for landscape)'),
          visualDensity: _barDensity,
          icon: Icon(
            _landscape
                ? Symbols.crop_landscape_rounded
                : Symbols.crop_portrait_rounded,
            size: 18,
          ),
          onPressed: () => setState(() => _landscape = !_landscape),
        ),
        ],
      ],

      ],
      'tools': [
      if (widget.speech != null && _on(Feature.dictate))
        IconButton(
          key: const ValueKey('dictate'),
          tooltip: tr('Dictate: write down what is said'),
          icon: const Icon(Symbols.mic_none, size: 20),
          onPressed: _dictate,
        ),
      if (widget.readAloud != null && _on(Feature.readAloud))
        ListenableBuilder(
          listenable: widget.readAloud!,
          builder: (context, _) => IconButton(
            key: const ValueKey('read-aloud'),
            tooltip: tr(widget.readAloud!.preparing ? 'Getting the voice ready... (press to stop)' : widget.readAloud!.speaking ? 'Stop reading' : 'Read the note aloud'),
            icon: widget.readAloud!.preparing
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator.adaptive(key: ValueKey('read-aloud-preparing'), strokeWidth: 2))
                : Icon(widget.readAloud!.speaking ? Symbols.stop_circle : Symbols.volume_up, size: 20),
            onPressed: _readAloud,
          ),
        ),
      if (widget.ai != null && _on(Feature.assistant)) ...[
        IconButton(
          key: const ValueKey('assistant-button'),
          tooltip: tr('Ask about this document'),
          icon: Icon(Symbols.auto_awesome, size: 20, color: _assistantOpen ? Theme.of(context).colorScheme.primary : null),
          onPressed: _toggleAssistant,
        ),
      ],
      ],
      'history': [
      if (widget.history != null && _on(Feature.history))
        IconButton(
          key: const ValueKey('history-button'),
          tooltip: tr('History of this note'),
          icon: Icon(Symbols.history, size: 20, color: _historyOpen ? Theme.of(context).colorScheme.primary : null),
          onPressed: _openHistory,
        ),
      if (widget.collab != null && _on(Feature.live)) _liveButton(),
      ],
      'files': [
      ?_citationsButton(),
      ?_bibliographyButton(),
      // the file: the PDF it is made from and the one it makes
      if (_pdfTable != null) ...[
        _pdfFilesMenu(),
        const SizedBox(width: 8),
      ] else if (_importedPdfName != null) ...[
        Chip(
          avatar: const Icon(Symbols.picture_as_pdf, size: 16),
          label: Text(
            tr('{name} ({n} Pages)', {'name': _importedPdfName, 'n': _totalPages}),
            style: const TextStyle(fontSize: 12),
          ),
        ),
        const SizedBox(width: 8),
      ],
      // (only a note without a PDF: one that has one adds more with the button below, or rearranges them in the page dialog)
      if (_on(Feature.pdf) && !_infinite && _importedPdfName == null) ...[
      IconButton(
        key: const ValueKey('import-pdf-button'),
        tooltip: tr('Import PDF'),
        icon: _importingPdf
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator.adaptive(strokeWidth: 2),
              )
            : const Icon(Symbols.file_open, size: 20),
        onPressed: _isLoadingPdf ? null : _pickAndLoadPdfFile,
      ),
      const SizedBox(width: 8),
      ],
      if (_on(Feature.pdf) && !_infinite && _importedPdfName != null && _canShapePages) ...[
        IconButton(
          key: const ValueKey('add-pdfs-button'),
          tooltip: tr('Add PDFs: their pages come after the last page'),
          icon: const Icon(Symbols.note_add, size: 20),
          onPressed: _isLoadingPdf || _pdfEditBusy ? null : _addPdfs,
        ),
        const SizedBox(width: 8),
      ],
      if (widget.noteFiles != null && _on(Feature.noteFiles)) ...[
        IconButton(
          key: const ValueKey('save-note-file'),
          tooltip: tr('Save this note as a Notation file (.notation), to keep or to open on another device'),
          icon: const Icon(Symbols.save_alt_rounded, size: 20),
          onPressed: () => saveNoteAsFile(context, widget.noteFiles!, widget.noteId, _titleController.text, beforeExport: _saveNow),
        ),
        const SizedBox(width: 4),
      ],
      if (_on(Feature.exportImages))
        IconButton(
          key: const ValueKey('export-images-button'),
          tooltip: tr('Export as pictures'),
          icon: const Icon(Symbols.image, size: 20),
          onPressed: _isLoadingPdf ? null : _exportImages,
        ),
      if (_on(Feature.exportImages))
        IconButton(
          key: const ValueKey('export-svg-button'),
          tooltip: tr('Export as SVG (shapes for a vector program)'),
          icon: const Icon(Symbols.polyline, size: 20),
          onPressed: _isLoadingPdf ? null : _exportSvg,
        ),
      if (_on(Feature.exportImages))
        IconButton(
          key: const ValueKey('export-ora-button'),
          tooltip: tr('Export with layers (OpenRaster, for Krita or GIMP)'),
          icon: const Icon(Symbols.layers, size: 20),
          onPressed: _isLoadingPdf ? null : _exportOra,
        ),
      IconButton(
        key: const ValueKey('export-markdown-button'),
        tooltip: tr('Export the whole note as Markdown'),
        icon: const Icon(Symbols.article, size: 20),
        onPressed: _isLoadingPdf ? null : _exportNoteMarkdown,
      ),
      if (_hasDocument) _documentExportMenu(),
      // (a canvas has no pages to cut it into)
      if (_on(Feature.pdf) && !_infinite)
      IconButton(
        key: const ValueKey('export-pdf-button'),
        tooltip: tr('Export as PDF'),
        icon: const Icon(Symbols.picture_as_pdf, size: 20),
        onPressed: !_isLoadingPdf ? _exportPdf : null,
      ),
      // (a PDF with form fields: whether they are made part of the pages)
      if (_on(Feature.pdf) && !_infinite) _pdfFormExportOptions(),
      ],
    };
    final shown = <Widget>[];
    // (what is done with selected text is in the menu at the selection, not here: buttons coming and going would change the bar's
    // height while the finger is still selecting, move the page under it and select the line above)
    final ids = [for (final id in bottom ? _toolbarBottomIds() : _toolbarTopIds()) if (!_toolbarHidden.contains(id)) id];
    for (final id in ids) {
      final items = sections[id];
      if (items == null || items.isEmpty) continue;
      if (shown.isNotEmpty) shown.add(const VerticalDivider(width: 16, indent: 12, endIndent: 12));
      shown.addAll(items);
    }
    return shown;
  }

  /// The button that opens the arrangement of the toolbars. It sits in the app bar beside the title, outside the buttons that
  /// scroll, so it is never pushed out of sight when there are many tools.
  Widget _customizeToolbarButton() => IconButton(
        key: const ValueKey('customize-toolbar'),
        tooltip: tr('Arrange the toolbars'),
        visualDensity: _barDensity,
        icon: const Icon(Symbols.tune_rounded, size: 20),
        onPressed: _customizeToolbar,
      );

  /// The pages, scrolling down (and across when zoomed in), with what the fingers and the pen do on them.
  Widget _pagesArea(BoxConstraints box) {
    if (_viewportW != box.maxWidth) _scheduleHiRes(); // (a window much wider: sharper pictures of the pages)
    _viewportW = box.maxWidth;
    _devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    // while the note is presented its pages are shown by the presentation, which takes over their keys (see [_present])
    if (_presenting) return const ColoredBox(color: Colors.black);
    if (_textView) return _textViewArea(box);
    return Listener(
      onPointerDown: (e) {
        _noticePen(e);
        _lastPointerDown = e.pointer;
        _areaDownAt = e.position;
        _areaDownTime = DateTime.now();
        _areaTravel = 0;
        _onTouchDown(e);
      },
      onPointerMove: (e) {
        _areaTravel = math.max(_areaTravel, (e.position - _areaDownAt).distance);
        _onTouchMove(e);
        if (_drag != null && e.pointer == _drag!.pointer) {
          _dragTo(e.position);
        }
      },
      onPointerUp: (e) {
        _releasePen(e.pointer);
        _onTouchEnd(e);
        _tapOnNothing(e);
        if (_drag != null && e.pointer == _drag!.pointer) {
          _endDrag();
        }
      },
      onPointerCancel: (e) {
        _releasePen(e.pointer);
        _onTouchEnd(e);
        if (_drag != null && e.pointer == _drag!.pointer) {
          _endDrag();
        }
      },
      onPointerPanZoomStart: (_) => _panZoomStartZoom = _zoom,
      onPointerPanZoomUpdate: (e) {
        // (only a trackpad sends these: it is no finger on the page, so it pinches in every mode, the pen tool's too)
        if (!_zoomLocked && !_penDown) {
          _setZoom(
            _panZoomStartZoom * e.scale,
            _localInArea(e.position)
          );
        }
      },
      child: ScrollConfiguration(
        // the page scrollbar on the right is the one to use: the platform's would sit on top of it
        // (and while drawing the pen is for drawing: only fingers and the like scroll)
        behavior: ScrollConfiguration.of(context).copyWith(
          scrollbars: false,
          dragDevices: {
            for (final d in PointerDeviceKind.values)
              if (d != PointerDeviceKind.mouse &&
                  !(_mode == CanvasInteractionMode.draw && (d == PointerDeviceKind.stylus || d == PointerDeviceKind.invertedStylus)))
                d,
          },
        ),
        // (like the list below, it stands still while a line is being drawn: a finger that writes must not move the page sideways)
        // (the zoom builds this and what is in it, not the editor)
        child: ListenableBuilder(
        listenable: _view,
        builder: (context, _) => ValueListenableBuilder<bool>(
        valueListenable: _penDownNote,
        builder: (context, penDown, content) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        controller: _hScroll,
        physics: penDown || _pinching
            ? const NeverScrollableScrollPhysics()
            : null,
        child: content,
        ),
        child: SizedBox(
          width:
              _contentWidth, // the banner fills it; the pages are centred in it
          height: box.maxHeight,
          child: AnimatedBuilder(
            animation: _textChanges,
            // (a screen made shorter by the keyboard or a place the layout puts right are no scrolling: its listeners are not told)
            builder: (context, _) {
              final scale = _pageScale;
              final extents = [for (var i = 0; i < _pageCount; i++) _pageExtent(i, scale)];
              _shownPageCount = extents.length;
              final slivers = <Widget>[
                if (_bannerImage != null)
                  SliverToBoxAdapter(child: _buildBanner()),
                SliverPadding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 16
                  ),
                  sliver: PageList(
                    extents: extents,
                    // every page is drawn page-sized and scaled to the zoom (and as tall as it is: for the frame until the list is told, it may be taller)
                    itemBuilder: (context, index) => OverflowBox(
                      maxHeight: double.infinity,
                      alignment: Alignment.topCenter,
                      child: _pageItem(index),
                    ),
                  ),
                ),
              ];
              return NotificationListener<ScrollMetricsNotification>(
              onNotification: (_) {
                _lookForSheets();
                return false;
              },
              // (the pen going down or lifting builds only this, not the pages: the same slivers are given again)
              child: ValueListenableBuilder<bool>(
              valueListenable: _penDownNote,
              builder: (context, penDown, _) => CustomScrollView(
              controller: _pageScroll,
              physics: penDown || _pinching
                  ? const NeverScrollableScrollPhysics()
                  : null,
              // build well beyond the screen: a page takes a moment to appear
              scrollCacheExtent: ScrollCacheExtent.pixels(math.max(3000.0, box.maxHeight * 3)),
              slivers: slivers,
              ),
              ),
            );
            },
          ),
        ),
      ),
      ),
      ),
    );
  }

  /// Page [index]: page-sized, scaled to the zoom, with its comments beside it and who else is on it around it. While the document
  /// is written, the rulers for its margins are with every page: across above it, down along its side.
  Widget _pageItem(int index) {
    final ruler = _rulerExtent;
    final page = _presenceFramed(
      index,
      SizedBox(
        key: ValueKey('page-$index'),
        width: _paperWidth * _pageScale,
        child: FittedBox(
          fit: BoxFit.fitWidth,
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: _paperWidth,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 24.0),
              child: RepaintBoundary(child: _pageContent(index)),
            ),
          ),
        ),
      ),
    );
    final pageLeft = _pagesLeft;
    final room = _commentRoom;
    return _BuiltPage(
      index: index,
      onShown: _pageBuilt,
      child: Listener(
      onPointerSignal: _onPageSignal,
      child: _pageWithComments(
        index,
        Semantics(
          container: true,
          label: tr('Page {n} of {total}', {'n': index + 1, 'total': _pageCount}),
          child: Stack(children: [
            Padding(
              padding: EdgeInsets.only(left: room.left, right: room.right),
              child: Center(
                child: ruler == 0
                    ? page
                    : Column(mainAxisSize: MainAxisSize.min, children: [
                        SizedBox(
                          width: _paperWidth * _pageScale,
                          height: ruler,
                          child: MarginRuler(
                            pageWidth: _paperWidth,
                            left: _marginLeft,
                            right: _marginRight,
                            onChanged: (l, r) => setState(() {
                              _marginLeft = l;
                              _marginRight = r;
                            }),
                          ),
                        ),
                        page,
                      ]),
              ),
            ),
            if (ruler == 0 && _canShapePages) _pageSideControls(index, math.max(4.0, pageLeft - _pageSideWidth - 6)),
            if (ruler > 0)
              Positioned(
                left: math.max(0.0, pageLeft - VerticalMarginRuler.width),
                top: ruler,
                height: _shownPageHeight(index) * _pageScale,
                // (a long document has a long ruler: it is not drawn again when the page next to it is)
                child: RepaintBoundary(
                  child: VerticalMarginRuler(
                    pageHeight: _heightOf(index),
                    top: _marginTop,
                    bottom: _marginBottom,
                    onChanged: (t, b) => setState(() {
                      _marginTop = t;
                      _marginBottom = b;
                    }),
                  ),
                ),
              ),
          ]),
        ),
      ),
      ),
    );
  }

  /// Room above each page for its margin ruler: only while the document is written (screen pixels, the zoom does not change it).
  double get _rulerExtent => _mode == CanvasInteractionMode.document && !_infinite && !_textView ? MarginRuler.height : 0.0;

  /// Whether a phone shows the written document as text at its real size, the lines wrapped to the width of the screen, instead of as an
  /// A4 sheet shrunk to it (where the text would be 6 dp tall): while the sheet is wider than the screen and nothing lies over the text
  /// (no drawing, text box, picture or highlight, and no other page), which a re-wrapped text could not keep in its place. It is a view
  /// only: the sheets and the height of the document that the page view works out are not touched, and the person can go to the page view.
  bool get _textView =>
      _phoneBars &&
      !_pageViewChosen &&
      _writesDocument &&
      _isBlank &&
      !_infinite &&
      MediaQuery.sizeOf(context).width < _paperWidth * 0.85 &&
      _lastUsedBlankPage <= 0 &&
      (_strokesPerPage[0] ?? const []).isEmpty &&
      (_textBoxesPerPage[0] ?? const []).isEmpty &&
      (_highlightsPerPage[0] ?? const []).isEmpty &&
      (_imagesPerPage[0] ?? const []).isEmpty;

  /// The written document as text, the width of the screen, scrolling (see [_textView]).
  Widget _textViewArea(BoxConstraints box) {
    _viewportW = box.maxWidth;
    return ColoredBox(
      key: const ValueKey('text-view'),
      color: const Color(0xFFFFFFFF), // (the paper of the pages, which is white also in the dark theme),
      child: SingleChildScrollView(
        controller: _pageScroll,
        child: DocumentSheet(
          controller: _documentController,
          width: box.maxWidth,
          minHeight: box.maxHeight,
          background: PageBackground.blank,
          marginLeft: 16,
          marginRight: 16,
          marginTop: 12,
          marginBottom: 96,
          menuBuilder: (context, menu) => _calculateMenu(_MenuOn.blocks(menu), _documentController),
          onLink: _openLink,
          onCitation: (run) => _editCitation(_documentController, run),
          spell: widget.spell,
          blocksKey: _documentEditor,
          onContent: _insertKeyboardPicture,
        ),
      ),
    );
  }

  /// The tile of page [index] ([data] is its PDF page, null for a blank one), built again on its own while something on it is moved.
  Widget _scopedTile(int index, PdfPageData? data) => _SelectionScoped(index: index, controller: _sel, also: _tileExtras, build: () => _buildPageTile(index, data));

  /// What is on page [index], at the size of the paper.
  Widget _pageContent(int index) {
    // (a page added to a PDF is a notebook page: there is nothing of the file on it to edit; the first of those after the PDF has the
    // written document, which is typed there)
    if (_mode == CanvasInteractionMode.document && !_isBlank) {
      if (index == _documentAt) return _buildDocumentEditorPage(index);
      return _nativePages.contains(index) || !_pdfEditable ? IgnorePointer(child: _buildPageTile(index, null)) : _pdfEditPage(index);
    }
    if (_mode == CanvasInteractionMode.document) {
      // text editing: the pages stay visible but untouchable
      return index == 0 ? _buildDocumentEditorPage() : IgnorePointer(child: _buildPageTile(index, null));
    }
    if (_isBlank || _nativePages.contains(index)) return _scopedTile(index, null);
    return FutureBuilder<PdfPageData>(
      future: _getOrLoadPage(index),
      builder: (context, snapshot) => snapshot.hasData
          ? _scopedTile(index, snapshot.data!)
          : SizedBox(
              width: _paperWidth,
              height: _heightOf(index),
              child: _PageSpinner(label: tr('Loading Page {n}...', {'n': index + 1})),
            ),
    );
  }
}
