part of 'fixed_page_note_editor.dart';

/// The margin beside the pages: marks of what the reader was unsure of, of other notes that say the same, of recall, and the lens that
/// draws the readings under the ink (see lib/margin/). The marks come from providers registered here; the margin is made again when
/// readings, echoes, recall or the settings change (not on a stroke or a scroll: where it is drawn follows the scrolling by itself).
extension _EditorMargin on _FixedPageNoteEditorState {
  void _initMargin() {
    _marginRegistry
      ..register(ReadMarks(
        readings: () => _ink?.readings() ?? const [],
        unsureOf: (key) => _ink?.unsureOf(key) ?? const <String>{},
        couldNotRead: (key) => _ink?.couldNotRead(key) ?? false,
        alternatives: (word) => widget.spell != null && widget.spell!.active ? widget.spell!.checker.suggestions(word, max: 4) : const [],
        correct: (key, text) {
          if (_ink?.correctText(key, text) ?? false) {
            _refreshInkSpelling();
            _reader.sendCorrection(key);
          }
          _margin.refreshSoon();
        },
        edit: _correctReading,
        ask: widget.ai != null && _assistant != null ? (key, text) => _askAboutReading(text) : null,
      ))
      ..register(EchoMarks(
        echoes: () => _echoes,
        titles: () => _echoTitles,
        hidden: () => _echoHidden,
        page: () => _textView ? _marginDocPage : _screenPages().$1,
        open: (e) => widget.onOpenNoteAt != null ? widget.onOpenNoteAt!(e.noteId, e.page) : widget.onOpenNote?.call(e.noteId),
        more: (e, at) => unawaited(_echoMenu(e, at)),
        hide: () {
          _echoHidden = true;
          _margin.refresh();
        },
      ))
      ..register(RecallMarks(
        noteId: widget.noteId,
        pageCount: () => _pageCount,
        index: () => widget.mastery?.index,
        practise: widget.cards == null || widget.mastery == null
            ? null
            : (page) => unawaited(practisePlaces(context, places: [Place(widget.noteId, page)], index: widget.mastery!.index, cards: widget.cards!)),
      ))
      ..register(QuestionMarks(enabled: () => _questionMarksOn, strokes: _questionStrokes, ask: (mark, page) => unawaited(_askAboutQuestion(mark, page))));
    widget.stylus?.addListener(_margin.refreshSoon);
    _inkView.addListener(_margin.refreshSoon);
    _reader.pending.addListener(_margin.refreshSoon);
    widget.mastery?.addListener(_margin.refreshSoon);
    unawaited(_loadMarginPrefs());
    _marginPrefsSub = widget.repository.settings.changedBySync.listen((k) {
      if (k == MarginPrefs.settingKey) unawaited(_loadMarginPrefs());
    });
  }

  void _marginWidgetUpdated(FixedPageNoteEditor old) {
    if (!identical(old.stylus, widget.stylus)) {
      old.stylus?.removeListener(_margin.refreshSoon);
      widget.stylus?.addListener(_margin.refreshSoon);
      _margin.refreshSoon();
    }
    if (!identical(old.mastery, widget.mastery)) {
      old.mastery?.removeListener(_margin.refreshSoon);
      widget.mastery?.addListener(_margin.refreshSoon);
      _margin.refreshSoon();
    }
  }

  void _disposeMargin() {
    _marginPrefsSub?.cancel();
    _inkView.removeListener(_margin.refreshSoon);
    _reader.pending.removeListener(_margin.refreshSoon);
    widget.mastery?.removeListener(_margin.refreshSoon);
    widget.stylus?.removeListener(_margin.refreshSoon);
    _docPlaces.dispose();
    _margin.dispose();
  }

  Future<void> _loadMarginPrefs() async {
    MarginPrefs prefs;
    try {
      prefs = MarginPrefs.parse(await widget.repository.settings.get(MarginPrefs.settingKey));
    } catch (_) {
      return;
    }
    if (!mounted) return;
    final echoWas = _margin.prefs.shows('echo');
    _margin.prefs = prefs;
    if (!echoWas && prefs.shows('echo')) _echoesOnView(); // (the notes are looked for again now that they are shown)
  }

  /// Keeps what the person chose for the margin (on this device).
  void _setMarginPrefs(MarginPrefs prefs) {
    _margin.prefs = prefs;
    unawaited(widget.repository.settings.set(MarginPrefs.settingKey, prefs.encode()));
    if (prefs.shows('echo')) _echoesOnView();
  }

  Future<void> _askAboutReading(String text) async {
    if (!_assistantOpen || !_roomForSidePanel) _toggleAssistant();
    await _assistant?.ask(tr('Explain what I wrote: “{text}”', {'text': text}));
  }

  /// Where the pages are on the screen now.
  MarginSnapshot _marginSnapshot() {
    final area = Size(_viewportW, _viewportH);
    final rects = <int, Rect>{};
    var right = _viewportW - 40; // (the page scrollbar is there)
    if (_textView) {
      // the written document as text, the width of the screen: it is the one "page", and there is no scrollbar beside it
      final v = _pageScroll.hasClients ? _pageScroll.offset : 0.0;
      rects[_marginDocPage] = Rect.fromLTWH(0, -v, _viewportW, v + _viewportH);
      right = _viewportW;
    } else if (_pageScroll.hasClients && !_infinite) {
      final scale = _pageScale;
      final v = _pageScroll.offset, h = _hScroll.hasClients ? _hScroll.offset : 0.0;
      final (first, last) = _screenPages();
      for (var p = first; p <= last && p < _pageCount; p++) {
        final r = Rect.fromLTWH(_pagesLeft - h, _pageTop(p) + _rulerExtent - v, _paperWidth * scale, _shownPageHeight(p) * scale);
        if (r.bottom > 0 && r.top < area.height) rects[p] = r;
      }
    }
    final docPage = _marginDocPage;
    final document = _hasDocument ? rects[docPage] : null;
    return MarginSnapshot(
      area: area,
      scale: _textView ? 1 : _pageScale,
      pageRect: (p) => rects[p],
      pages: rects.keys,
      rightLimit: right,
      docPage: docPage,
      blockRect: document == null ? null : (block) => _docBlockRect(block, document),
    );
  }

  Widget _marginOverlay() => Positioned.fill(
        child: MarginOverlay(
          model: _margin,
          view: _marginView,
          snapshot: _marginSnapshot,
          onLens: () => _setMarginPrefs(_margin.prefs.copyWith(lens: !_margin.prefs.lens)),
        ),
      );

  /// The menu of the margin (with the zoom buttons): shown or hidden, the lens, the quiet preset.
  Widget _marginMenu() {
    final prefs = _margin.prefs;
    return PopupMenuButton<String>(
      key: const ValueKey('margin-menu'),
      tooltip: tr('Margin'),
      iconSize: 18,
      icon: const Icon(Symbols.right_panel_open),
      onSelected: (v) {
        final p = _margin.prefs;
        _setMarginPrefs(switch (v) {
          'show' => p.copyWith(hidden: !p.hidden),
          'lens' => p.copyWith(lens: !p.lens),
          _ => p.copyWith(quiet: !p.quiet),
        });
      },
      itemBuilder: (_) => [
        CheckedPopupMenuItem(key: const ValueKey('margin-show'), value: 'show', checked: !prefs.hidden, child: Text(tr('Show the margin'))),
        CheckedPopupMenuItem(key: const ValueKey('margin-lens-item'), value: 'lens', checked: prefs.lens, child: Text(tr('Reading lens'))),
        CheckedPopupMenuItem(key: const ValueKey('margin-quiet'), value: 'quiet', checked: prefs.quiet, child: Text(tr('Quiet margin'))),
      ],
    );
  }
}
