part of 'fixed_page_note_editor.dart';

/// The margin beside the pages: marks of what the reader was unsure of, of other notes that say the same, of recall, and the lens that
/// draws the readings under the ink (see lib/margin/). The marks come from providers registered here; the margin is made again when
/// readings, echoes, recall or the settings change (not on a stroke or a scroll: where it is drawn follows the scrolling by itself).
extension _EditorMargin on _FixedPageNoteEditorState {
  void _initMargin() {
    _marginRegistry
      ..register(ReadMarks(
        readings: () => _inkFeatures.ink?.readings() ?? const [],
        unsureOf: (key) => _inkFeatures.ink?.unsureOf(key) ?? const <String>{},
        couldNotRead: (key) => _inkFeatures.ink?.couldNotRead(key) ?? false,
        alternatives: (word) => widget.spell != null && widget.spell!.active ? widget.spell!.checker.suggestions(word, max: 4) : const [],
        correct: (key, text) {
          if (_inkFeatures.ink?.correctText(key, text) ?? false) {
            _inkFeatures.refreshInkSpelling();
            _reader.sendCorrection(key);
          }
          _margin.refreshSoon();
        },
        edit: _inkFeatures.correctReading,
        showAsText: (key, text) {
          final found = (_inkFeatures.ink?.readings() ?? const []).where((r) => r.block.key == key).firstOrNull;
          if (found != null) unawaited(_inkFeatures.showAsText(found.block.page, found.block.strokes));
        },
        ask: widget.ai != null && _assistant != null ? (key, text) => _askAboutReading(text) : null,
      ))
      ..register(AiMarks(_aiSpans))
      ..register(ChangedLookMarks(
        changed: _inkFeatures.changedLooks,
        again: (page, p) {
          // the writing as it is now: the blocks the strokes of the look are part of
          final ids = p.look.ids.toSet();
          final strokes = [
            for (final c in clusterStrokes(page, _strokesPerPage[page] ?? const <DrawingStroke>[]))
              if (c.ids.any(ids.contains)) ...c.strokes,
          ];
          unawaited(_inkFeatures.showAsText(page, strokes.isEmpty ? p.strokes : strokes));
        },
        keepInk: (page, p) => _inkFeatures.showInk(p.look),
      ))
      ..register(EchoMarks(
        echoes: () => _refs.echoes,
        titles: () => _refs.echoTitles,
        hidden: () => _refs.echoHidden,
        page: () => _textView ? _marginDocPage : _screenPages().$1,
        open: (e) => widget.onOpenNoteAt != null ? widget.onOpenNoteAt!(e.noteId, e.page) : widget.onOpenNote?.call(e.noteId),
        more: (e, at) => unawaited(_refs.echoMenu(e, at)),
        hide: () {
          _refs.hideEchoes();
          _margin.refresh();
        },
      ))
      ..register(RecallMarks(
        noteId: widget.noteId,
        pageCount: () => _pageCount,
        index: () => widget.mastery?.index,
        practise: widget.cards == null ? null : (page) => unawaited(_studyTools.practisePage(page)),
      ))
      ..register(CardOfferMarks(
        offered: _studyTools.offeredCards,
        choose: () => unawaited(_studyTools.chooseCards(_studyTools.offeredCards())),
        putAway: () => unawaited(_studyTools.putAwayCards(_studyTools.offeredCards())),
      ))
      ..register(UsedMarks(
        entries: () => _usedIn,
        blocks: () => [for (final r in _inkFeatures.ink?.readings() ?? const []) (key: r.block.key, page: r.block.page, bounds: r.block.bounds, ids: r.block.ids.toSet())],
        strokes: (page) => _strokesPerPage[page] ?? const [],
        pageCount: () => _pageCount,
        open: (item) => unawaited(_openUsedIn(item)),
        writtenAt: _media.writtenAt,
      ))
      ..register(SaidMarks(
        recordings: () => _lockMode == LockMode.none ? _heard : const [],
        blocks: _media.saidBlocks,
        play: (audioId, ms) => unawaited(_media.playMoment(audioId, ms)),
      ))
      ..register(_math.workMarks)
      ..register(QuestionMarks(enabled: () => _questionMarksOn, strokes: _questionStrokes, ask: (mark, page) => unawaited(_askAboutQuestion(mark, page))));
    for (final changes in [widget.repository.cited.changes, LearningRepository(widget.repository.database).changes, ?widget.cards?.changes]) {
      _usedSubs.add(changes.listen((_) => unawaited(_loadUsedIn())));
    }
    // (another note that is locked is no longer named; this one is told of at every save, which changes nothing here)
    _usedSubs.add(RepoChanges.shared.stream.listen((c) {
      if (c.kind == RepoKind.note && _usedIn.any((u) => u.owner != widget.noteId && c.ids.contains(u.owner))) unawaited(_loadUsedIn());
    }));
    unawaited(_loadUsedIn());
    if (widget.audio case final audio?) _usedSubs.add(audio.changes.listen((_) => unawaited(_media.loadSaid())));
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
    for (final s in _usedSubs) {
      s.cancel();
    }
    _inkView.removeListener(_margin.refreshSoon);
    _reader.pending.removeListener(_margin.refreshSoon);
    widget.mastery?.removeListener(_margin.refreshSoon);
    widget.stylus?.removeListener(_margin.refreshSoon);
    _docPlaces.dispose();
    _margin.dispose();
  }

  /// Reads again what cites this note (the margin itself only looks at what is in memory).
  Future<void> _loadUsedIn() async {
    List<UsedIn> used;
    try {
      used = await usedInOf(widget.repository, widget.noteId);
    } catch (e) {
      debugPrint('what cites the note could not be read: $e');
      return;
    }
    if (!mounted) return;
    _usedIn = used;
    _margin.refreshSoon();
  }

  /// Opens what a "Used in" mark names: what is kept with this note in the "Made" tab, anything else to read here.
  Future<void> _openUsedIn(UsedIn item) async {
    if (item.madeKind == CitedPlacesRepository.ai && item.owner == widget.noteId) {
      return item.madeId.split('/')[1] == NoteAiRow.originKind ? _showOrigin(item.madeId.split('/').sublist(2).join('/')) : _showMade();
    }
    final other = item.owner.isNotEmpty && item.owner != widget.noteId;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        key: const ValueKey('used-in-item'),
        title: Text(tr(item.what)),
        content: SizedBox(width: 420, child: SingleChildScrollView(child: ChatText(item.content, color: Theme.of(context).colorScheme.onSurface))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Close'))),
          if (other) FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('Open note'))),
        ],
      ),
    );
    if (go != true || !mounted) return;
    widget.onOpenNote?.call(item.owner);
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
    if (!echoWas && prefs.shows('echo')) _refs.echoesOnView(); // (the notes are looked for again now that they are shown)
  }

  /// Keeps what the person chose for the margin (on this device).
  void _setMarginPrefs(MarginPrefs prefs) {
    _margin.prefs = prefs;
    unawaited(widget.repository.settings.set(MarginPrefs.settingKey, prefs.encode()));
    if (prefs.shows('echo')) _refs.echoesOnView();
  }

  Future<void> _askAboutReading(String text) async {
    if (!_assistantOpen || !_panelActions.roomForSidePanel) _toggleAssistant();
    await _assistant?.ask(tr('Explain what I wrote: “{text}”', {'text': text}));
  }

  /// Where the pages are on the screen now.
  MarginSnapshot _marginSnapshot() {
    final area = Size(_viewportW, _viewportH);
    final rects = <int, Rect>{};
    var right = _viewportW - 40; // (the page scrollbar is there)
    if (_textView) {
      // the written document as text, the width of the screen: it is the one "page", and there is no scrollbar beside it
      final v = _textScroll.hasClients ? _textScroll.offset : 0.0;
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
      leftRoom: _textView ? 0 : _pagesLeft,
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
