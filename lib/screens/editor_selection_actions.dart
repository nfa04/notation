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
      text: _inkFeatures.ink?.lookupText(strokes)?.trim() ?? '',
      latex: _inkFeatures.ink?.lookupMath(strokes)?.trim(),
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
  /// there is no assistant (no room for one) the card is opened to ask in.
  Future<void> _askAbout(SelectionReading r, {_CardAnchor? anchor, void Function(String)? place}) async {
    final ai = widget.ai;
    if (ai == null) return;
    final reading = r.kind == SelectionKind.ink && r.isEmpty ? await _inkReadingNow() : r;
    if (!mounted) return;
    if (reading.isEmpty) {
      _showAdded(tr('Nothing could be read from this.'));
      return;
    }
    if (_assistant == null) {
      _openCard(reading, null, anchor: anchor ?? _onPage(reading.page, reading.bounds), place: place);
      return;
    }
    _assistantQuote.value = reading;
    _assistantMade.value = false;
    if (_panelActions.roomForSidePanel) {
      if (!_assistantOpen) _panelActions.toggleSidePanel(SidePanel.assistant);
    } else {
      _toggleAssistant();
    }
  }

  /// Opens the card on [r] with [help]. [prepare] runs now, while the highlight is still there, and gives what puts the answer in the note.
  Future<void> _helpWith(
    SelectionReading r,
    SelectionHelp help, {
    FutureOr<void Function(String)> Function()? prepare,
    String around = '',
    int start = 0,
    int end = 0,
    _CardAnchor? anchor,
    _TextPlace? replace,
  }) async {
    final place = await prepare?.call();
    if (!mounted) return;
    final ai = widget.ai;
    _openCard(r, help,
        anchor: anchor ?? _onPage(r.page, r.bounds),
        place: place,
        background: ai == null ? null : _textBackground(around, start, end),
        replace: replace);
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
    _studyTools.offerMoreCards();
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
      builder: (context) => InkLinkDialog(notes: notes, current: null, pages: _pageCount, titleOf: (id) => notes.where((n) => n.id == id).firstOrNull?.shownTitle),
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
    _CardAnchor? anchor,
    _TextPlace? replace,
  }) {
    VoidCallback run(Future<void> Function() f) => () {
          hide?.call();
          unawaited(f());
        };
    VoidCallback help(SelectionHelp h) => run(() => _helpWith(r, h, prepare: prepare, around: around, start: start, end: end, anchor: anchor, replace: replace));
    return SharedHandlers(
      ask: _canAskAi ? run(() => _askAbout(r, anchor: anchor)) : null,
      explain: _canAskAi ? help(SelectionHelp.explain) : null,
      makeCards: !_cardsKept ? null : makeCards ?? help(SelectionHelp.makeCards),
      link: link ?? run(() => _linkText(r)),
      copy: run(() => _copyReading(r)),
      // (handwriting only: the reading is laid where the ink is)
      showAsText: r.kind == SelectionKind.ink && _selectedStrokePage >= 0 && _selection.any(isInkStroke) ? run(() => _inkFeatures.showAsText(_selectedStrokePage, List.of(_selection))) : null,
      keys: keys,
    );
  }

  /// The shared actions as items of a text selection's menu (the system toolbar), in their fixed order, then Simplify and Quiz me.
  List<ContextMenuButtonItem> _sharedMenuItems(SelectionReading r, VoidCallback hide,
      {FutureOr<void Function(String)> Function()? prepare, String around = '', int start = 0, int end = 0, _CardAnchor? anchor, _TextPlace? replace}) {
    final h = _sharedHandlers(r, hide: hide, prepare: prepare, around: around, start: start, end: end, anchor: anchor, replace: replace);
    return [
      for (final (_, i) in sharedItems(r, h)) ContextMenuButtonItem(label: i.label, onPressed: i.onPressed),
      if (_canAskAi && !r.isEmpty)
        for (final help in const [SelectionHelp.simplify, SelectionHelp.quiz])
          ContextMenuButtonItem(
            label: tr(help.label),
            onPressed: () {
              hide();
              unawaited(_helpWith(r, help, prepare: prepare, around: around, start: start, end: end, anchor: anchor, replace: replace));
            },
          ),
    ];
  }

  /// The first three helpers for the selected handwriting or figure and the rest, when a card has anything to offer for it.
  CardActions _inkCardActions(SelectionReading reading) {
    final ai = _canAskAi ? widget.ai : null;
    return cardActions(
      content: contentOf(reading, drawing: _selectionIsDrawing),
      ai: ai != null,
      small: ai?.smallModel ?? false,
      checkOn: _on(Feature.checkMaths) && (_selection.isNotEmpty),
      solveOn: _on(Feature.solve),
      cards: _cardsKept,
      own: ai?.ownActions ?? const [],
    );
  }

  /// Opens the card on the selected handwriting or figure.
  void _helpWithInk(SelectionHelp help) {
    final reading = _inkReading();
    _openCard(reading, help, anchor: _onPage(reading.page, reading.bounds));
  }

  // ---- the handwriting's pill (or sheet)

  /// The tools over lassoed handwriting: the shared actions, a rule, then what is handwriting's own, the rarely used behind "More".
  Widget _inkSelectionTools() {
    final reading = _inkReading();
    // (the card of this selection is open: it stands in the tools' place)
    if (!_sheetSelection && _cardOnSelection) return const SizedBox.shrink();
    final shared = sharedItems(
      reading,
      _sharedHandlers(
        reading,
        anchor: _onPage(reading.page, reading.bounds),
        makeCards: _studyTools.canMakeCards ? () => unawaited(_studyTools.makeCardsFromSelection()) : null,
        link: _selection.isEmpty ? null : () => unawaited(_inkFeatures.linkSelection()),
        keys: const {SharedAction.makeCards: ValueKey('make-cards-from-selection'), SharedAction.link: ValueKey('link-from-ink')},
      ),
    );
    final card = _inkCardActions(reading);
    final scheme = Theme.of(context).colorScheme;
    final own = <SelectionItem>[], more = <SelectionItem>[];
    void add(bool on, String key, Widget icon, String tip, VoidCallback f, {bool inMore = false}) {
      if (!on) return;
      (inMore ? more : own).add(SelectionItem(key: ValueKey(key), icon: icon, label: tr(tip), onPressed: f));
    }

    final hasSel = _selection.isNotEmpty;
    add(widget.handwriting != null && hasSel, 'convert-to-text', _inkFeatures.readyDot(Symbols.abc, math: false), 'Convert handwriting to text', () => _convertSelection(widget.handwriting!));
    add(hasSel && _inkFeatures.ink?.correctableKey(_selection) != null, 'correct-reading', const Icon(Symbols.edit), 'Correct what the handwriting says', () => unawaited(_inkFeatures.correctReading(_inkFeatures.ink!.correctableKey(_selection)!)));
    add(widget.math != null && hasSel, 'convert-to-math', _inkFeatures.readyDot(Symbols.functions, math: true), 'Convert a handwritten formula to LaTeX', () => _convertSelection(widget.math!, math: true));
    add(widget.math != null && hasSel && _on(Feature.checkMaths), 'check-selected-maths', const Icon(Symbols.rule), 'Check the maths in the selection', _math.checkSelectedMaths);
    add(_mayNeaten, 'neaten-selection', const Icon(Symbols.format_align_center), 'Neaten: level the lines of writing and even out words', _neatenSelection);
    add(hasSel, 'style-selection', const Icon(Symbols.palette), 'Style: colour, width, dashes and fill', _styleSelection);
    add(_mayTransform, 'transform-selection', const Icon(Symbols.transform), 'Transform: distort, perspective, skew, rotate, warp', _beginTransform);
    // (rarely used: behind "More")
    add(_selection.length >= 3 && _on(Feature.diagrams), 'diagram-from-drawing', const Icon(Symbols.account_tree), 'Make a state diagram, tree or graph of this drawing', () => unawaited(_studyTools.diagramFromDrawing()), inMore: true);
    add(_on(Feature.diagrams) && _studyTools.selectedDiagramGroup() != null, 'edit-diagram', const Icon(Symbols.edit_note), 'Edit diagram...', () => unawaited(_studyTools.editDiagram()), inMore: true);
    add(_inkFeatures.mayMakeTableFromInk, 'table-from-ink', const Icon(Symbols.table), 'Make a table', () => unawaited(_inkFeatures.tableFromInk()), inMore: true);
    add(_studyTools.mayMakeVocabularyFromInk, 'vocabulary-from-ink', const Icon(Symbols.translate), 'Make vocabulary cards of this list', () => unawaited(_inkFeatures.tableFromInk(vocabulary: true)), inMore: true);
    add(_canTapeSelection, 'tape-over-selection', const Icon(Symbols.layers_clear), 'Tape over this, to hide it', _tapeOverSelection, inMore: true);
    add(_studyTools.mayLabel, 'label-selection', Icon(Symbols.text_rotation_angleup, color: _selection.isEmpty || _selection.first.label == null ? null : scheme.primary), 'Text on the line or in the shape', _studyTools.editLabel, inMore: true);
    add(_mayEditCurve, 'edit-points', const Icon(Symbols.polyline), 'Edit the points of this line', _editCurve, inMore: true);
    add(hasSel && _on(Feature.stamps), 'save-stamp', const Icon(Symbols.bookmark_add), 'Save as a stamp', _panelActions.saveAsStamp, inMore: true);

    // (buttons of their own kinds, which are shown as they are)
    final extra = <Widget>[
      if (_media.soundPointOfSelection() != null) _media.playFromHereButton(),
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
            helps: [
              // (Explain is among the shared ones already)
              for (final a in card.primary)
                if (a.help != SelectionHelp.explain || !shared.any((s) => s.$1 == SharedAction.explain))
                  SelectionItem(key: ValueKey('selection-${a.id}'), icon: Icon(a.icon), label: a.label, onPressed: () => _helpWithInk(a.help)),
            ],
            shared: shared,
            moreLabel: tr('More for handwriting'),
            own: [...own, ...more, duplicate],
            extra: extra,
          )),
        ),
        button(delete),
      ]);
    }
    // nothing for a card to do: the tools as they are
    if (card.primary.isEmpty) {
      return SelectionPill(
        shared: shared,
        own: [for (final i in own) button(i), ...extra, button(duplicate), button(delete)],
        more: more,
      );
    }
    // the first three helpers with their names, then copy, style and delete; everything else is under "More"
    SelectionItem of(SharedAction a, SelectionItem i) => SelectionItem(key: i.key ?? ValueKey('selection-${a.name}'), icon: i.icon, label: i.label, onPressed: i.onPressed);
    final style = own.where((i) => i.key == const ValueKey('style-selection')).firstOrNull;
    return SelectionPill.words(
      words: [
        for (final a in card.primary) SelectionItem(key: ValueKey('selection-${a.id}'), icon: Icon(a.icon), label: a.label, onPressed: () => _helpWithInk(a.help)),
      ],
      own: [
        for (final (a, i) in shared)
          if (a == SharedAction.copy) button(i),
        if (style != null) button(style),
        ...extra,
        button(delete),
      ],
      more: [
        for (final (a, i) in shared)
          if (a != SharedAction.copy && !card.primary.any((p) => p.id == a.name)) of(a, i),
        for (final i in own)
          if (i != style) i,
        ...more,
        duplicate,
        for (final a in card.more)
          if (a.help != SelectionHelp.makeCards && !(a.help == SelectionHelp.explain && shared.any((s) => s.$1 == SharedAction.explain)))
            SelectionItem(key: ValueKey('selection-${a.id}'), icon: Icon(a.icon), label: a.label, onPressed: () => _openCard(reading, a.help, anchor: _onPage(reading.page, reading.bounds))),
      ],
    );
  }

  // ---- a text box's pill (or sheet)

  /// The tools over a selected text box: the shared actions on what it says, a rule, then its own [own] (bold, italic, ...).
  Widget _textBoxTools(TextBoxWidgetModel box, List<Widget> own) {
    final reading = _textBoxReading(box);
    final c = box.controller;
    final picked = c.selection.isValid && !c.selection.isCollapsed;
    // (a text that flows over several boxes is not rewritten here)
    final _TextPlace? place = !box.inChain && reading.text.isNotEmpty
        ? (text: c, start: picked ? c.selection.start : 0, end: picked ? c.selection.end : c.text.length)
        : null;
    final shared = sharedItems(reading, _sharedHandlers(reading, anchor: _onPage(reading.page, reading.bounds), replace: place));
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
            helps: [
              if (_canAskAi && !reading.isEmpty)
                for (final help in const [SelectionHelp.simplify, SelectionHelp.quiz])
                  SelectionItem(key: ValueKey('selection-${help.name}'), icon: Icon(help.icon), label: tr(help.label), onPressed: () => unawaited(_helpWith(reading, help, replace: place))),
            ],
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
