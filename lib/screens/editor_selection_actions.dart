part of 'fixed_page_note_editor.dart';

/// The actions every selection has (Ask about this, Explain, Make cards, Link to, Copy), built on what the selection says
/// ([SelectionReading]): the same for handwriting, the written document, text boxes and the text of a PDF.
extension _EditorSelectionActions on _FixedPageNoteEditorState {
  /// A phone's width: the selection's actions are a bottom sheet there, not a pill.
  bool get _sheetSelection => MediaQuery.sizeOf(context).width < 600;

  bool get _canAskAi => widget.ai != null && widget.ai!.canSummarize;

  // ---- what a selection says

  /// The handwriting that is selected, as far as it is read already (the text, and the formula when it was read as one).
  SelectionReading _inkReading() {
    final strokes = List.of(_selection);
    return SelectionReading(
      kind: SelectionKind.ink,
      text: _ink?.lookupText(strokes)?.trim() ?? '',
      latex: _ink?.lookupMath(strokes)?.trim(),
      noteId: widget.noteId,
      page: _selectedStrokePage < 0 ? null : _selectedStrokePage,
      bounds: _selectionBounds(),
      strokeIds: [for (final s in strokes) s.id],
    );
  }

  /// [_inkReading], and when nothing is read yet the handwriting is read now (when a reader is there).
  Future<SelectionReading> _inkReadingNow() async {
    final now = _inkReading();
    final reader = widget.handwriting;
    if (!now.isEmpty || reader == null || reader.status != HandwritingStatus.installed || _selection.isEmpty) return now;
    try {
      final text = (await reader.recognize(List.of(_selection))).trim();
      return SelectionReading(kind: SelectionKind.ink, text: text, noteId: now.noteId, page: now.page, bounds: now.bounds, strokeIds: now.strokeIds);
    } catch (e) {
      debugPrint('reading the selection failed: $e');
      return now;
    }
  }

  SelectionReading _textBoxReading(TextBoxWidgetModel box) {
    final c = box.inChain ? box.slice : box.controller;
    final sel = c.selection;
    final all = c.text;
    final text = sel.isValid && !sel.isCollapsed ? sel.textInside(all) : all;
    return SelectionReading(kind: SelectionKind.textBox, text: text.trim(), noteId: widget.noteId, page: _pageOfBox(box), bounds: box.position & box.size);
  }

  // ---- the actions

  /// "Ask about this": the assistant opens with [r] quoted above its field, to be asked about like anything else in the conversation. Where
  /// there is no assistant (no room for one) a question about it is asked in a dialog.
  Future<void> _askAbout(SelectionReading r) async {
    final ai = widget.ai;
    if (ai == null) return;
    final reading = r.kind == SelectionKind.ink && r.isEmpty ? await _inkReadingNow() : r;
    if (!mounted) return;
    if (reading.isEmpty) {
      _showAdded(tr('Nothing could be read from this.'));
      return;
    }
    if (_assistant == null) {
      final background = aiContextFor(title: noteTitle, around: '', start: 0, end: 0, reach: ai.aroundChars);
      final answer = await showDialog<String>(context: context, barrierDismissible: false, builder: (_) => AiSummaryDialog(ai: ai, text: reading.quote, task: AiTask.ask, context: background));
      if (answer != null && mounted) _placeText(reading, answer);
      return;
    }
    _assistantQuote.value = reading;
    _assistantMade.value = false;
    if (_roomForSidePanel) {
      if (!_assistantOpen) _toggleSidePanel(SidePanel.assistant);
    } else {
      _toggleAssistant();
    }
  }

  /// "Explain": the AI explains [r]; what the person keeps is put in the note by [_placeText].
  Future<void> _explainReading(SelectionReading r, {FutureOr<void Function(String)> Function()? prepare, String around = '', int start = 0, int end = 0}) async {
    final ai = widget.ai;
    if (ai == null) return;
    final reading = r.kind == SelectionKind.ink && r.isEmpty ? await _inkReadingNow() : r;
    if (!mounted) return;
    if (reading.isEmpty) {
      _showAdded(tr('Nothing could be read from this.'));
      return;
    }
    final place = await prepare?.call();
    if (!mounted) return;
    final background = aiContextFor(title: noteTitle, around: around, start: start, end: end, reach: ai.aroundChars);
    final answer = await showDialog<String>(context: context, barrierDismissible: false, builder: (_) => AiSummaryDialog(ai: ai, text: reading.quote, task: AiTask.explain, context: background));
    if (answer == null || !mounted) return;
    if (place != null) {
      place(answer);
    } else {
      _placeText(reading, answer);
    }
  }

  /// Puts [text] in the note under [r]: a text box just below it.
  void _placeText(SelectionReading r, String text) {
    final page = r.page ?? _visiblePage().$1;
    final b = r.bounds;
    _addTextBoxAt(page, b == null ? const Offset(40, 40) : Offset(b.left, b.bottom + 12), initialText: text, width: 320, textSize: 12, runOnPages: true);
  }

  /// "Copy as text" (as LaTeX for a formula).
  Future<void> _copyReading(SelectionReading r) async {
    final reading = r.kind == SelectionKind.ink && r.isEmpty ? await _inkReadingNow() : r;
    if (reading.isEmpty) {
      if (mounted) _showAdded(tr('Nothing could be read from this.'));
      return;
    }
    await Clipboard.setData(ClipboardData(text: reading.copyable));
    if (mounted) _showAdded(reading.copiesLatex ? tr('Copied as LaTeX') : tr('Copied as text'));
  }

  /// "Make cards" of text: the words are the answer, the question is written by the person.
  Future<void> _cardsFromText(SelectionReading r) async {
    final cards = widget.cards;
    if (cards == null || r.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    final made = await writeQuestion(context, cards, draft: Flashcard('', r.quote, page: r.page));
    if (made == null || made.isEmpty || !mounted) return;
    // (of something that was said, the card rests on the moment)
    final added = await cards.addAll(widget.noteId, made, anchor: r.at != null ? CitedPlace.momentAnchor(r.audioId, r.at!) : (r.strokeIds.toList()..sort()).join(','));
    if (!mounted) return;
    _offerMoreCards();
    messenger.showSnackBar(SnackBar(
      key: const ValueKey('cards-made'),
      content: Text.verbatim(added == 0 ? tr('These cards are kept for review already.') : trCount(added, '{n} card kept for review', '{n} cards kept for review')),
    ));
  }

  /// "Link to..." for text: asks where to, and copies the link (Markdown, with the selected words) to paste in a text.
  Future<void> _linkText(SelectionReading r) async {
    if (r.isEmpty) return;
    final notes = [for (final n in await widget.repository.listNotes()) if (n.id != widget.noteId && !n.locked) n];
    if (!mounted) return;
    final answer = await showDialog<({InkLink? link, bool remove})>(
      context: context,
      builder: (context) => _InkLinkDialog(notes: notes, current: null, pages: _pageCount, titleOf: (id) => notes.where((n) => n.id == id).firstOrNull?.shownTitle),
    );
    final link = answer?.link;
    if (link == null || !mounted) return;
    final target = switch (link.kind) {
      InkLinkKind.note => 'note:${link.noteId}',
      InkLinkKind.web => link.url!,
      InkLinkKind.page => 'note:${widget.noteId}',
    };
    final label = r.quote.replaceAll(RegExp(r'\s+'), ' ').replaceAll('[', '(').replaceAll(']', ')');
    await Clipboard.setData(ClipboardData(text: '[$label]($target)'));
    if (mounted) _showAdded(tr('Link copied'));
  }

  /// The handlers of the shared actions for [r]. [explain] is how Explain puts its answer in the note (null: under the selection).
  SharedHandlers _sharedHandlers(
    SelectionReading r, {
    VoidCallback? hide,
    FutureOr<void Function(String)> Function()? prepare,
    String around = '',
    int start = 0,
    int end = 0,
    VoidCallback? makeCards,
    VoidCallback? link,
    Map<SharedAction, Key> keys = const {},
  }) {
    VoidCallback run(Future<void> Function() f) => () {
          hide?.call();
          unawaited(f());
        };
    final cardsOn = widget.cards != null && _on(Feature.flashcards);
    return SharedHandlers(
      ask: _canAskAi ? run(() => _askAbout(r)) : null,
      explain: _canAskAi ? run(() => _explainReading(r, prepare: prepare, around: around, start: start, end: end)) : null,
      makeCards: !cardsOn ? null : makeCards ?? run(() => _cardsFromText(r)),
      link: link ?? run(() => _linkText(r)),
      copy: run(() => _copyReading(r)),
      // (handwriting only: the reading is laid where the ink is)
      showAsText: r.kind == SelectionKind.ink && _selectedStrokePage >= 0 && _selection.any(isInkStroke) ? run(() => _showAsText(_selectedStrokePage, List.of(_selection))) : null,
      keys: keys,
    );
  }

  /// The shared actions as items of a text selection's menu (the system toolbar), in their fixed order.
  List<ContextMenuButtonItem> _sharedMenuItems(SelectionReading r, VoidCallback hide, {FutureOr<void Function(String)> Function()? prepare, String around = '', int start = 0, int end = 0}) {
    final h = _sharedHandlers(r, hide: hide, prepare: prepare, around: around, start: start, end: end);
    return [
      for (final (_, i) in sharedItems(r, h)) ContextMenuButtonItem(label: i.label, onPressed: i.onPressed),
    ];
  }

  // ---- the handwriting's pill (or sheet)

  /// The tools over lassoed handwriting: the shared actions, a rule, then what is handwriting's own, the rarely used behind "More".
  Widget _inkSelectionTools() {
    final reading = _inkReading();
    final shared = sharedItems(
      reading,
      _sharedHandlers(
        reading,
        prepare: () => (text) => _placeText(_inkReading(), text),
        makeCards: _canMakeCards ? () => unawaited(_makeCardsFromSelection()) : null,
        link: _selection.isEmpty ? null : () => unawaited(_linkSelection()),
        keys: const {SharedAction.makeCards: ValueKey('make-cards-from-selection'), SharedAction.link: ValueKey('link-from-ink')},
      ),
    );
    final scheme = Theme.of(context).colorScheme;
    final own = <SelectionItem>[], more = <SelectionItem>[];
    void add(bool on, String key, Widget icon, String tip, VoidCallback f, {bool inMore = false}) {
      if (!on) return;
      (inMore ? more : own).add(SelectionItem(key: ValueKey(key), icon: icon, label: tr(tip), onPressed: f));
    }

    final hasSel = _selection.isNotEmpty;
    add(widget.handwriting != null && hasSel, 'convert-to-text', _readyDot(Symbols.abc, math: false), 'Convert handwriting to text', () => _convertSelection(widget.handwriting!));
    add(hasSel && _ink?.correctableKey(_selection) != null, 'correct-reading', const Icon(Symbols.edit), 'Correct what the handwriting says', () => unawaited(_correctReading(_ink!.correctableKey(_selection)!)));
    add(widget.math != null && hasSel, 'convert-to-math', _readyDot(Symbols.functions, math: true), 'Convert a handwritten formula to LaTeX', () => _convertSelection(widget.math!, math: true));
    add(widget.math != null && hasSel && _on(Feature.checkMaths), 'check-selected-maths', const Icon(Symbols.rule), 'Check the maths in the selection', _checkSelectedMaths);
    add(_mayNeaten, 'neaten-selection', const Icon(Symbols.format_align_center), 'Neaten: level the lines of writing and even out words', _neatenSelection);
    add(hasSel, 'style-selection', const Icon(Symbols.palette), 'Style: colour, width, dashes and fill', _styleSelection);
    add(_mayTransform, 'transform-selection', const Icon(Symbols.transform), 'Transform: distort, perspective, skew, rotate, warp', _beginTransform);
    // (rarely used: behind "More")
    add(_selection.length >= 3 && _on(Feature.diagrams), 'diagram-from-drawing', const Icon(Symbols.account_tree), 'Make a state diagram, tree or graph of this drawing', () => unawaited(_diagramFromDrawing()), inMore: true);
    add(_on(Feature.diagrams) && _selectedDiagramGroup() != null, 'edit-diagram', const Icon(Symbols.edit_note), 'Edit diagram...', () => unawaited(_editDiagram()), inMore: true);
    add(_mayMakeTableFromInk, 'table-from-ink', const Icon(Symbols.table), 'Make a table', () => unawaited(_tableFromInk()), inMore: true);
    add(_mayMakeVocabularyFromInk, 'vocabulary-from-ink', const Icon(Symbols.translate), 'Make vocabulary cards of this list', () => unawaited(_tableFromInk(vocabulary: true)), inMore: true);
    add(_canTapeSelection, 'tape-over-selection', const Icon(Symbols.layers_clear), 'Tape over this, to hide it', _tapeOverSelection, inMore: true);
    add(_mayLabel, 'label-selection', Icon(Symbols.text_rotation_angleup, color: _selection.isEmpty || _selection.first.label == null ? null : scheme.primary), 'Text on the line or in the shape', _editLabel, inMore: true);
    add(_mayEditCurve, 'edit-points', const Icon(Symbols.polyline), 'Edit the points of this line', _editCurve, inMore: true);
    add(hasSel && _on(Feature.stamps), 'save-stamp', const Icon(Symbols.bookmark_add), 'Save as a stamp', _saveAsStamp, inMore: true);

    // (buttons of their own kinds, which are shown as they are)
    final extra = <Widget>[
      if (_soundPointOfSelection() != null) _playFromHereButton(),
      if (_selection.any((s) => s.link != null)) _routeButton(forSelection: true),
      if (_mayArrange) _arrangeButton(),
      ..._groupButtons(),
      if (_mayCombine) _combineButton(),
    ];
    final duplicate = SelectionItem(
      key: const ValueKey('duplicate-selection'),
      icon: const Icon(Symbols.copy_all),
      label: tr(_groupBoxes.isEmpty && _groupImages.isEmpty ? 'Duplicate drawing' : 'Duplicate the selection'),
      onPressed: _duplicateSelection,
    );
    final delete = SelectionItem(
      key: const ValueKey('delete-selection'),
      icon: Icon(Symbols.delete_outline, color: scheme.error),
      label: tr(_groupBoxes.isEmpty && _groupImages.isEmpty ? 'Delete drawing' : 'Delete the selection'),
      onPressed: _deleteSelectedStroke,
    );
    IconButton button(SelectionItem i) => IconButton(key: i.key, icon: i.icon, tooltip: i.label, visualDensity: VisualDensity.compact, onPressed: i.onPressed);

    if (_sheetSelection) {
      // a phone: one button opens the sheet; the trash stays where a finger finds it
      return SelectionPill.bare([
        IconButton(
          key: const ValueKey('selection-sheet-open'),
          icon: const Icon(Symbols.more_horiz),
          tooltip: tr('Actions for the selection'),
          onPressed: () => unawaited(showSelectionSheet(
            context,
            title: tr('Handwriting'),
            reading: reading,
            shared: shared,
            moreLabel: tr('More for handwriting'),
            own: [...own, ...more, duplicate],
            extra: extra,
          )),
        ),
        button(delete),
      ]);
    }
    return SelectionPill(
      shared: shared,
      own: [for (final i in own) button(i), ...extra, button(duplicate), button(delete)],
      more: more,
    );
  }

  // ---- a text box's pill (or sheet)

  /// The tools over a selected text box: the shared actions on what it says, a rule, then its own [own] (bold, italic, ...).
  Widget _textBoxTools(TextBoxWidgetModel box, List<Widget> own) {
    final reading = _textBoxReading(box);
    final shared = sharedItems(reading, _sharedHandlers(reading, prepare: () => (text) => _placeText(_textBoxReading(box), text)));
    if (_sheetSelection) {
      final scheme = Theme.of(context).colorScheme;
      return SelectionPill.bare([
        IconButton(
          key: const ValueKey('selection-sheet-open'),
          icon: const Icon(Symbols.more_horiz),
          tooltip: tr('Actions for the selection'),
          onPressed: () => unawaited(showSelectionSheet(
            context,
            title: tr('Text'),
            reading: reading,
            shared: shared,
            moreLabel: tr('More for text'),
            extra: own,
          )),
        ),
        IconButton(
          key: const ValueKey('delete-text-box'),
          icon: Icon(Symbols.delete_outline, color: scheme.error),
          tooltip: tr('Delete text box'),
          visualDensity: VisualDensity.compact,
          onPressed: () => _deleteTextBox(box),
        ),
      ]);
    }
    return SelectionPill(shared: shared, own: own);
  }
}
