part of 'fixed_page_note_editor.dart';

/// Where the selected text is in a text that can be changed, for "Replace".
typedef _TextPlace = ({RichInlineTextController text, int start, int end});

/// Where a card goes, in the coordinates of the page area.
typedef _CardAnchor = Rect? Function(RenderBox area);

/// The card that is open.
class _OpenCard {
  final SelectionCardController controller;
  final _CardAnchor anchor;

  /// The lock of the note when it was opened: the card goes when that changes.
  final LockMode lockMode;
  StreamSubscription<RepoChange>? locks;

  _OpenCard(this.controller, this.anchor, this.lockMode);

  void dispose() {
    locks?.cancel();
    controller.dispose();
  }
}

/// The helpers on a selection (Explain, Hint, Quiz me and the others) as a card beside it, see [SelectionCard]; this wires it to the note.
extension _EditorSelectionCard on _FixedPageNoteEditorState {
  bool get _cardsKept => widget.cards != null && _on(Feature.flashcards);

  /// The anchor of something on a page, which moves with the page.
  _CardAnchor _onPage(int? page, Rect? rect) => (area) {
        final tile = page == null ? null : _tileKeys[page]?.currentContext?.findRenderObject();
        if (rect == null || tile is! RenderBox || !tile.attached || !tile.hasSize) return null;
        return MatrixUtils.transformRect(tile.getTransformTo(area), rect);
      };

  /// The anchor of selected words, from where their menu was ([above] and [below] them, on the screen): as wide as a few words.
  _CardAnchor _atMenu(Offset above, [Offset? below]) => (area) {
        final top = area.globalToLocal(above);
        final bottom = below == null ? top.dy + 28 : math.max(top.dy + 20, area.globalToLocal(below).dy);
        return Rect.fromLTRB(top.dx - 160, top.dy, top.dx + 160, bottom);
      };

  /// The anchor of selected words of the written document or a text box: where they stand now, so that the card moves with the page.
  /// [fallback] while they were never found (nothing of them is built).
  _CardAnchor _onWords(RichInlineTextController text, int start, int end, _CardAnchor fallback) {
    var found = false;
    return (area) {
      final rect = _wordsRect(text, start, end, area);
      if (rect != null) found = true;
      return found ? rect : fallback(area);
    };
  }

  Rect? _wordsRect(RichInlineTextController text, int start, int end, RenderBox area) {
    final from = start.clamp(0, text.text.length), to = end.clamp(from, text.text.length);
    Rect? union(List<Rect> rows) => rows.isEmpty ? null : rows.reduce((a, b) => a.expandToInclude(b));
    if (identical(text, _documentController)) return union(_documentRows(from, to, area) ?? const []);
    final box = _textBoxesPerPage.values.expand((l) => l).where((b) => identical(b.controller, text)).firstOrNull;
    final render = box == null ? null : _boxKeys[box.id]?.currentContext?.findRenderObject();
    if (render is! RenderBox || !render.attached || !render.hasSize) return null;
    // (a box of a chain shows only a part of the text: the box stands for its words)
    return (box!.inChain ? null : union(_fieldRows(render, from, to, area))) ?? MatrixUtils.transformRect(render.getTransformTo(area), Offset.zero & render.size);
  }

  /// The anchor of the words selected in the text layer of page [page] (PDF text, and the written document while it is read); null:
  /// their place cannot be told.
  _CardAnchor? _onPageText(int page) {
    final layer = _layerOf(page);
    final selection = layer?.selection;
    final tile = _tileKeys[page]?.currentContext?.findRenderObject();
    if (layer == null || selection == null || tile is! RenderBox || !layer.hasSize) return null;
    final rows = layer.model.rectsOf(selection.$1, selection.$2);
    if (rows.isEmpty) return null;
    return _onPage(page, MatrixUtils.transformRect(layer.getTransformTo(tile), rows.reduce((a, b) => a.expandToInclude(b))));
  }

  /// What the words of [around] say near the passage, and the heading it stands under.
  String _textBackground(String around, int start, int end) {
    final reach = widget.ai!.aroundChars;
    final heading = start > 0 && start <= around.length ? RegExp(r'^#{1,6}\s+(.+)$', multiLine: true).allMatches(around.substring(0, start)).lastOrNull?.group(1)?.trim() : null;
    return [aiContextFor(title: noteTitle, around: around, start: start, end: end, reach: reach), if (heading != null) 'Nearest heading: $heading'].where((t) => t.isNotEmpty).join('\n');
  }

  /// What is on the page of handwriting or a figure besides it (not the handwriting of a locked note, as for the assistant).
  Future<String> _pageBackground(int page, Set<String> selected) async {
    final parts = <String>[
      if (_isDocumentPage(page)) _documentController.text,
      for (final b in _textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[]) b.controller.text,
      if (_pdfPageTexts != null && page < _pdfPageTexts!.length) _pdfPageTexts![page],
      if (_lockMode == LockMode.none && _inkFeatures.ink != null)
        for (final c in clusterStrokes(page, _strokesPerPage[page] ?? const <DrawingStroke>[]))
          if (!c.strokes.any((s) => selected.contains(s.id))) _inkFeatures.ink!.lookupText(c.strokes) ?? '',
    ].where((t) => t.trim().isNotEmpty).join('\n');
    final most = widget.ai!.aroundChars * 2;
    return [
      if (noteTitle.isNotEmpty) 'Note: $noteTitle',
      if (parts.isNotEmpty) 'Text on the same page: ${parts.length > most ? '${parts.substring(0, most)}...' : parts}',
    ].join('\n');
  }

  /// What the card needs for the selected handwriting and figures.
  SelectionCardHost _inkCardHost(SelectionReading reading) {
    final strokes = List.of(_selection);
    final ids = {for (final s in strokes) s.id};
    final page = _selectedStrokePage;
    final bounds = reading.bounds;
    final math_ = widget.math;
    final ai = widget.ai;
    return SelectionCardHost(
      read: strokes.isEmpty
          ? null
          : () async {
              final read = await _inkFeatures.textOfInk(strokes);
              final formula = RegExp(r'^\$(.*)\$$', dotAll: true).firstMatch(read)?.group(1);
              return SelectionReading(kind: SelectionKind.ink, text: formula == null ? read : '', latex: formula, noteId: reading.noteId, page: reading.page, bounds: bounds, strokeIds: reading.strokeIds);
            },
      readMaths: strokes.isEmpty || math_ == null || math_.status != HandwritingStatus.installed
          ? null
          : () async {
              final known = _inkFeatures.ink?.lookupMath(strokes)?.trim();
              if (known != null && known.isNotEmpty) return mathLines(known);
              final rows = [...clusterStrokes(page, strokes, rows: true)]..sort((a, b) => a.bounds.top.compareTo(b.bounds.top));
              final lines = <String>[];
              for (final row in rows) {
                Future<String> read() => math_.recognize(row.strokes);
                lines.add((await (_inkFeatures.ink?.exclusive(read) ?? read())).trim());
                if (!mounted) return const [];
              }
              return [for (final l in lines) if (l.isNotEmpty) l];
            },
      picture: page < 0 || bounds == null
          ? null
          : () async {
              var area = bounds.inflate(12);
              if (!_infinite) area = area.intersect(Offset.zero & Size(_paperWidth, _heightOf(page)));
              if (!mounted || area.width < 4 || area.height < 4) return null;
              final png = await _picturePage(page, ImagePreset.web, seeThrough: false, area: area, across: (area.width * 3).clamp(64.0, 1024.0));
              return prepareAiImage(png, label: tr('Page {n}', {'n': page + 1}));
            },
      background: ai == null ? null : () => _pageBackground(page, ids),
      pictureCards: _studyTools.canMakeCards
          ? () {
              // (only of what is still selected: that is what the picture is made of)
              if (_selection.length != strokes.length || !_selection.every(strokes.contains)) return;
              _closeCard();
              unawaited(_studyTools.makeCardsFromSelection());
            }
          : null,
      corrected: (text, {required bool maths}) {
        final key = _inkFeatures.ink?.correctableKey(strokes);
        if (key == null) return;
        if (maths) {
          _inkFeatures.ink?.correct(key, text);
          _math.refreshMarks();
        } else if (_inkFeatures.ink?.correctText(key, text) ?? false) {
          _inkFeatures.refreshInkSpelling();
          _reader.sendCorrection(key);
        }
      },
      solutionShown: () => unawaited(_math.recordHintMastery('card/${reading.strokeIds.join(',')}', page < 0 ? 0 : page)),
    );
  }

  /// Whether the selected strokes and pictures are a drawing rather than writing.
  bool get _selectionIsDrawing {
    if (_groupImages.isNotEmpty) return true;
    if (_selection.isEmpty) return false;
    if (_selection.where((s) => !isInkStroke(s)).length * 2 > _selection.length) return true;
    // (the reader looked and could make nothing of it)
    final key = _inkFeatures.ink?.correctableKey(_selection);
    return key != null && (_inkFeatures.ink?.couldNotRead(key) ?? false);
  }

  /// Puts a rewrite where [place] was, as one step that is marked as the AI's.
  Future<String?> _replaceText(_TextPlace place, String expected, String next) async {
    if (!mounted) return null;
    final c = place.text;
    if (_documentController.readingView) return tr('The note is shown for reading: it cannot be changed now.');
    if (!_agentTexts().contains(c) || place.end > c.text.length || c.text.substring(place.start, place.end) != expected) return tr('The text changed meanwhile: nothing was replaced.');
    final lead = RegExp(r'^\s*').stringMatch(expected)!, trail = RegExp(r'\s*$').stringMatch(expected)!;
    await _aiWrite(() async => setState(() => c.replaceRanges([(start: place.start, end: place.end, text: '$lead${next.trim()}$trail')])));
    if (mounted) {
      _recordMeta(); // (a text that only got shorter has no new words to mark)
      _scheduleSave();
    }
    return null;
  }

  /// Opens the card on [reading] with [help] shown (null: only the field to ask in). [place] puts an answer in the note, [replace] is where
  /// the selected text is, when it can be changed.
  void _openCard(
    SelectionReading reading,
    SelectionHelp? help, {
    required _CardAnchor anchor,
    void Function(String text)? place,
    String? background,
    _TextPlace? replace,
  }) {
    final ai = widget.ai;
    final ink = reading.kind == SelectionKind.ink;
    final readOnly = _documentController.readingView;
    final base = ink ? _inkCardHost(reading) : null;
    final replaced = replace == null || readOnly || !_agentTexts().contains(replace.text) ? null : replace.text.text.substring(replace.start, replace.end);
    final chat = _assistant;
    final host = SelectionCardHost(
      read: base?.read,
      readMaths: base?.readMaths,
      picture: base?.picture,
      background: base?.background ?? (ai == null ? null : () async => background ?? (noteTitle.isEmpty ? '' : 'Note: $noteTitle')),
      pictureCards: base?.pictureCards,
      corrected: base?.corrected,
      solutionShown: base?.solutionShown,
      add: readOnly
          ? null
          : (text) async => _aiWrite(() async {
                if (!mounted) return;
                if (place != null) {
                  place(text);
                } else {
                  _placeText(reading, text);
                }
              }),
      replace: replaced == null ? null : (text) => _replaceText(replace!, replaced, text),
      keepCard: !_cardsKept ? null : (r, question, answer) => _keepCard(r, Flashcard(question, answer, page: r.page)),
      openChat: chat == null || ai == null ? null : (r, said) => _openInChat(r, said),
    );
    final controller = SelectionCardController(
      ai: ai != null && ai.canSummarize ? ai : null,
      reading: reading,
      host: host,
      cardsOn: _cardsKept,
      checkOn: _on(Feature.checkMaths),
      solveOn: _on(Feature.solve),
      drawing: ink && _selectionIsDrawing,
      language: _refs.translateTo,
    );
    // (from a sheet or a page over the note: the card stands on the note)
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) Navigator.of(context).popUntil((r) => r == route);
    final open = _OpenCard(controller, anchor, _lockMode);
    open.locks = RepoChanges.shared.stream.listen((change) async {
      if (change.kind != RepoKind.note || !change.ids.contains(widget.noteId)) return;
      final mode = await widget.locks?.modeOf(widget.noteId);
      if (mounted && mode != null && mode != open.lockMode && _card == open) _closeCard();
    });
    setState(() {
      _card?.dispose();
      _card = open;
    });
    if (help == null) return;
    if (help == SelectionHelp.makeCards) {
      unawaited(controller.showCardMaker());
      return;
    }
    final all = [...controller.actions.primary, ...controller.actions.more];
    unawaited(controller.show(all.where((a) => a.help == help).firstOrNull ?? CardAction(help)));
  }

  void _closeCard() {
    final open = _card;
    if (open == null || !mounted) return;
    setState(() => _card = null);
    open.dispose();
  }

  /// Whether the card open is the one of what is selected (its tools are not shown over it then).
  bool get _cardOnSelection {
    final open = _card;
    if (open == null || _selection.isEmpty) return false;
    final ids = open.controller.reading.strokeIds.toSet();
    return ids.length == _selection.length && _selection.every((s) => ids.contains(s.id));
  }

  Widget _selectionCardLayer() {
    final open = _card;
    if (open == null) return const SizedBox.shrink();
    if (open.lockMode != _lockMode || _sealedAway) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_card == open) _closeCard();
      });
      return const SizedBox.shrink();
    }
    return SelectionCardLayer(
      controller: open.controller,
      onClose: _closeCard,
      sheet: _sheetSelection,
      anchor: open.anchor,
      moves: Listenable.merge([_pageScroll, _hScroll, _viewTick, _textChanges]),
    );
  }

  Future<void> _keepCard(SelectionReading r, Flashcard card) async {
    final cards = widget.cards;
    if (cards == null) return;
    final messenger = ScaffoldMessenger.of(context);
    // (of something that was said, the card rests on the moment)
    final added = await cards.addAll(widget.noteId, [card], anchor: r.at != null ? CitedPlace.momentAnchor(r.audioId, r.at!) : (r.strokeIds.toList()..sort()).join(','));
    if (!mounted) return;
    _studyTools.offerMoreCards();
    messenger.showSnackBar(SnackBar(
      key: const ValueKey('cards-made'),
      content: Text.verbatim(added == 0 ? tr('These cards are kept for review already.') : trCount(added, '{n} card kept for review', '{n} cards kept for review')),
    ));
  }

  /// "Open in chat": the assistant opens with the selection quoted and what was said in the card already in it.
  void _openInChat(SelectionReading r, List<({String question, String answer})> said) {
    final chat = _assistant;
    if (chat == null) return;
    for (final (i, s) in said.indexed) {
      if (!chat.adopt(question: s.question, answer: s.answer, quote: i == 0 ? r : null, drew: {widget.noteId})) {
        _showAdded(tr('The assistant is busy. Try again when it is done.'));
        return;
      }
    }
    _closeCard();
    if (chat.cardMode) chat.openFlashcards(false);
    if (!r.isEmpty) _assistantQuote.value = r;
    _assistantMade.value = false;
    if (_panelActions.roomForSidePanel) {
      if (!_assistantOpen) _panelActions.toggleSidePanel(SidePanel.assistant);
    } else {
      _toggleAssistant();
    }
  }
}
