part of 'fixed_page_note_editor.dart';

/// One place the search found in the open note.
class _FindMatch {
  final int page;
  final SearchPlace place;

  /// The text box it is in, or the line of the PDF page (-1: neither).
  final String? boxId;
  final int line;
  final int start, end;

  /// Where the writing lies that was found in handwriting.
  final Rect? area;

  /// The words around the match (the text before it and after it, on one line), for the list of matches beside the note.
  final String before, word, after;
  const _FindMatch(this.page, this.place, this.start, this.end, {this.boxId, this.line = -1, this.area, this.before = '', this.word = '', this.after = ''});
}

/// Draws the rectangles of the places a search found on a page.
class _FindPainter extends CustomPainter {
  final List<Rect> others;
  final List<Rect> current;
  const _FindPainter(this.others, this.current);

  @override
  void paint(Canvas canvas, Size size) {
    final soft = Paint()..color = const Color(0x66FFEB3B);
    final strong = Paint()..color = const Color(0xAAFF9800);
    for (final r in others) {
      canvas.drawRRect(RRect.fromRectAndRadius(r.inflate(1), const Radius.circular(2)), soft);
    }
    for (final r in current) {
      canvas.drawRRect(RRect.fromRectAndRadius(r.inflate(1), const Radius.circular(2)), strong);
    }
  }

  @override
  bool shouldRepaint(_FindPainter old) => !listEquals(old.others, others) || !listEquals(old.current, current);
}

/// Finding words in the open note: the written document, the text boxes, the text of the PDF and the handwriting (as far as it was read).
extension _EditorFind on _FixedPageNoteEditorState {
  /// Opens the bar for the search; [query] starts it (the search of all notes hands its words over), and the first match at or after
  /// [page] is the one shown.
  void _openFind({SearchQuery? query, int page = 0, bool replace = false, bool keepPanels = false}) {
    if (query != null) {
      _findQuery = query;
      _findField.text = query.text;
    } else {
      // text that is selected becomes the search
      final picked = _currentSelectedText?.trim() ?? '';
      if (picked.isNotEmpty && !picked.contains('\n')) {
        _findQuery = SearchQuery(picked, regex: _findQuery.regex, caseSensitive: _findQuery.caseSensitive, wholeWord: _findQuery.wholeWord);
        _findField.text = picked;
      }
    }
    setState(() {
      if (_panelActions.roomForSidePanel && !keepPanels) _panelActions.closeSidePanels();
      _findOpen = true;
      if (replace) _replaceOpen = true;
    });
    // (the person is reading an answer beside the note: the cursor stays where it was)
    if (keepPanels) {
      _runFind(fromPage: page);
      return;
    }
    // the words to replace them with are typed next once there is something to find
    if (replace && _findField.text.isNotEmpty) {
      _replaceFocus.requestFocus();
    } else {
      _findFocus.requestFocus();
      _findField.selection = TextSelection(baseOffset: 0, extentOffset: _findField.text.length);
    }
    _runFind(fromPage: page);
  }

  void _closeFind() {
    _findDebounce?.cancel();
    _findRun++;
    setState(() {
      _findOpen = false;
      _found = const [];
      _foundAt = -1;
    });
    _applyFoundMarks();
  }

  void _findChanged() {
    _findQuery = SearchQuery(_findField.text, regex: _findQuery.regex, caseSensitive: _findQuery.caseSensitive, wholeWord: _findQuery.wholeWord);
    _findDebounce?.cancel();
    _findDebounce = Timer(const Duration(milliseconds: 200), _runFind);
    setState(() {});
  }

  /// Finds again. The match shown is the first at or after [fromPage], or, after a replacement, the one that follows it: the one
  /// that is [resume] (its place in the list before) unless that is still in [past] before the end of what was put there.
  Future<void> _runFind({int fromPage = 0, int? resume, ({_FindMatch match, int end})? past}) async {
    final run = ++_findRun;
    final query = _findQuery;
    if (query.isEmpty || query.problem != null) {
      setState(() {
        _found = const [];
        _foundAt = -1;
        _findNote = null;
      });
      _applyFoundMarks();
      return;
    }
    // every piece of text there is, with where it is
    final pdf = await _readPdfPageTexts();
    if (!mounted || run != _findRun) return;
    final pieces = <_FindMatch>[];
    final texts = <String>[];
    for (var page = 0; page < _pageCount; page++) {
      final lines = pdf != null && page < pdf.length ? pdf[page].split('\n') : const <String>[];
      for (var l = 0; l < lines.length; l++) {
        if (lines[l].isEmpty) continue;
        pieces.add(_FindMatch(page, SearchPlace.pdfText, 0, 0, line: l));
        texts.add(lines[l]);
      }
      if (_isDocumentPage(page)) {
        pieces.add(_FindMatch(page, SearchPlace.document, 0, 0));
        texts.add(_documentController.text);
      }
      for (final box in _textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[]) {
        if (box.controller.text.isEmpty) continue;
        pieces.add(_FindMatch(page, SearchPlace.textBox, 0, 0, boxId: box.id));
        texts.add(box.controller.text);
      }
    }
    for (final t in [...await widget.repository.text.inkTexts(widget.noteId), ...await widget.repository.text.typedLookTexts(widget.noteId)]) {
      if (t.text.isEmpty || t.page >= _pageCount) continue;
      pieces.add(_FindMatch(t.page, SearchPlace.handwriting, 0, 0, area: t.bounds));
      texts.add(t.text);
    }
    if (!mounted || run != _findRun) return;
    List<List<MatchRange>> ranges;
    try {
      ranges = await findInTexts(query, texts);
    } catch (e) {
      if (!mounted || run != _findRun) return;
      setState(() {
        _found = const [];
        _foundAt = -1;
        _findNote = e is SearchTooSlow ? tr('That pattern takes too long to try.') : tr('The search failed.');
      });
      _applyFoundMarks();
      return;
    }
    if (!mounted || run != _findRun) return;
    final found = <_FindMatch>[
      for (var i = 0; i < pieces.length; i++)
        for (final r in ranges[i])
          _FindMatch(pieces[i].page, pieces[i].place, r.start, r.end,
              boxId: pieces[i].boxId, line: pieces[i].line, area: pieces[i].area, before: _around(texts[i], math.max(0, r.start - 28), r.start), word: _around(texts[i], r.start, math.min(texts[i].length, r.end)), after: _around(texts[i], r.end, math.min(texts[i].length, r.end + 40))),
    ];
    // the match the person is at stays the one shown while they type; else the first one at or after the page asked for
    var at = found.isEmpty ? -1 : found.indexWhere((m) => m.page >= fromPage);
    if (found.isNotEmpty && at < 0) at = 0;
    if (resume != null && found.isNotEmpty) {
      at = resume.clamp(0, found.length - 1);
      if (past != null) {
        bool same(_FindMatch m) => m.page == past.match.page && m.place == past.match.place && m.boxId == past.match.boxId && m.line == past.match.line;
        while (at < found.length - 1 && same(found[at]) && found[at].start < past.end) {
          at++;
        }
      }
    }
    setState(() {
      _found = found;
      _foundAt = at;
      _findNote = null;
    });
    _showFoundMatch();
  }

  /// [from] to [to] of [text] on one line (a line break becomes a space).
  String _around(String text, int from, int to) => from >= to ? '' : text.substring(from, to).replaceAll(RegExp(r'\s+'), ' ');

  /// Can the words of this match be changed? (Those in the PDF and in handwriting cannot.)
  bool _replaceable(_FindMatch m) => m.place == SearchPlace.document || m.place == SearchPlace.textBox;

  RichInlineTextController? _controllerOf(_FindMatch m) {
    if (m.place == SearchPlace.document) return _documentController;
    return (_textBoxesPerPage[m.page] ?? const <TextBoxWidgetModel>[]).where((b) => b.id == m.boxId).firstOrNull?.controller;
  }

  /// Puts the replacement in place of the match being looked at, and goes on to the next one.
  Future<void> _replaceOne() async {
    if (_found.isEmpty) return;
    final at = _foundAt < 0 ? 0 : _foundAt;
    final m = _found[at];
    if (!_replaceable(m)) {
      // this one is in a place that cannot be changed: on to the one that can
      final next = [for (var k = 1; k <= _found.length; k++) (at + k) % _found.length].where((i) => _replaceable(_found[i])).firstOrNull;
      if (next == null) return;
      setState(() => _foundAt = next);
      _showFoundMatch();
      return;
    }
    final c = _controllerOf(m);
    final text = _replaceField.text;
    final now = c == null ? null : _findQuery.replacement(text, c.text, MatchRange(m.start, m.end));
    if (c == null || now == null) {
      // the text has changed since this was found
      await _runFind();
      return;
    }
    c.replaceRanges([(start: m.start, end: m.end, text: now)]);
    await _runFind(resume: at, past: (match: m, end: m.start + now.length));
  }

  /// Puts the replacement in place of every match in the note's own texts.
  Future<void> _replaceAll() async {
    final text = _replaceField.text;
    final byText = <RichInlineTextController, List<MatchRange>>{};
    for (final m in _found) {
      if (!_replaceable(m)) continue;
      final c = _controllerOf(m);
      if (c != null) (byText[c] ??= []).add(MatchRange(m.start, m.end));
    }
    var count = 0;
    for (final e in byText.entries) {
      final edits = <({int start, int end, String text})>[];
      for (final r in e.value) {
        final now = _findQuery.replacement(text, e.key.text, r);
        if (now != null) edits.add((start: r.start, end: r.end, text: now));
      }
      e.key.replaceRanges(edits);
      count += edits.length;
    }
    await _runFind();
    if (!mounted) return;
    setState(() => _findNote = trCount(count, '1 replaced', '{n} replaced'));
  }

  void _findStep(int direction) {
    if (_found.isEmpty) return;
    setState(() => _foundAt = (_foundAt + direction) % _found.length);
    if (_foundAt < 0) _foundAt += _found.length;
    _showFoundMatch();
  }

  /// The marks in the texts that are written (the document and the boxes).
  void _applyFoundMarks() {
    List<({int start, int end})> inText(bool Function(_FindMatch) pick, {required int now}) =>
        [for (final m in _found) if (pick(m)) (start: m.start, end: m.end)];
    int nowIn(bool Function(_FindMatch) pick) {
      var k = 0;
      for (var i = 0; i < _found.length; i++) {
        if (!pick(_found[i])) continue;
        if (i == _foundAt) return k;
        k++;
      }
      return -1;
    }

    bool doc(_FindMatch m) => m.place == SearchPlace.document;
    _documentController.showFound(inText(doc, now: 0), nowIn(doc));
    for (final boxes in _textBoxesPerPage.values) {
      for (final box in boxes) {
        bool mine(_FindMatch m) => m.place == SearchPlace.textBox && m.boxId == box.id;
        box.controller.showFound(inText(mine, now: 0), nowIn(mine));
      }
    }
  }

  Future<void> _showFoundMatch() async {
    _applyFoundMarks();
    if (_foundAt < 0 || _foundAt >= _found.length) return;
    final m = _found[_foundAt];
    double? y;
    switch (m.place) {
      case SearchPlace.textBox:
        final box = (_textBoxesPerPage[m.page] ?? const <TextBoxWidgetModel>[]).where((b) => b.id == m.boxId).firstOrNull;
        y = box?.position.dy;
        if (_infinite && box != null) _centerCanvasOn(box.position + Offset(box.size.width / 2, 20));
      case SearchPlace.document:
        _documentController.selection = TextSelection(baseOffset: m.start, extentOffset: m.end);
        final writing = _documentEditor.currentState;
        writing != null ? writing.show(m.start, above: 120) : _readHeading(m.start);
        return;
      case SearchPlace.pdfText:
        _scrollTo(m.page, 0);
        try {
          final data = await _pageWords(m.page, urgent: true);
          if (!mounted || _foundAt < 0 || _found[_foundAt] != m) return;
          if (m.line >= 0 && m.line < data.lines.length) y = data.lines[m.line].yMin * basePageWidth / data.pageWidth;
        } catch (_) {}
      case SearchPlace.handwriting:
        final area = m.area;
        if (area != null) {
          y = area.top;
          if (_infinite) _centerCanvasOn(area.center);
        }
      default:
        break;
    }
    _scrollTo(m.page, y ?? 0);
  }

  void _scrollTo(int page, double y) {
    if (_infinite || !_pageScroll.hasClients) return;
    final target = _pageTop(page) + _rulerExtent + y * _pageScale - 120;
    _pageScroll.jumpTo(target.clamp(0.0, _pageScroll.position.maxScrollExtent));
  }

  /// 0: nothing found in text box [id], 1: something, 2: the match being looked at.
  int _boxFound(String id) {
    if (!_findOpen) return 0;
    var any = false;
    for (var i = 0; i < _found.length; i++) {
      if (_found[i].place == SearchPlace.textBox && _found[i].boxId == id) {
        if (i == _foundAt) return 2;
        any = true;
      }
    }
    return any ? 1 : 0;
  }

  void _listenForCitations() {
    final nav = widget.navigation;
    if (nav == null) return;
    void take(Destination asked) {
      switch (asked) {
        case AtCitation():
          unawaited(_takeCitation());
        case AtFragment():
          unawaited(_refs.takeQuoteFragment());
        case AtCoach():
          unawaited(_takeCoach());
        case AtMoment():
          unawaited(_takeMoment());
        case AtRecordingOffer(): // (the media coordinator offers it)
          break;
      }
    }

    _destinationSub = nav.destinations.listen((d) {
      if (d.noteId == widget.noteId) take(d);
    });
    // (what was asked before this editor was there)
    for (final d in [nav.pending<AtCitation>(widget.noteId), nav.pending<AtFragment>(widget.noteId), nav.pending<AtCoach>(widget.noteId), nav.pending<AtMoment>(widget.noteId)].nonNulls) {
      take(d);
    }
  }

  Future<void> _takeCoach() async {
    final nav = widget.navigation;
    await _ready.future;
    final asked = nav?.pending<AtCoach>(widget.noteId);
    if (!mounted || asked == null) return;
    nav!.done(asked);
    await _openCoach(range: asked.range, focusTopic: asked.focusTopic, autoSkip: asked.autoSkip, back: asked.back);
  }

  Future<void> _takeMoment() async {
    final nav = widget.navigation;
    await _ready.future;
    final asked = nav?.pending<AtMoment>(widget.noteId);
    if (!mounted || asked == null) return;
    nav!.done(asked);
    await _media.playMoment(asked.audioId, asked.ms);
  }

  Future<void> _takeCitation() async {
    final nav = widget.navigation;
    await _ready.future;
    final asked = nav?.pending<AtCitation>(widget.noteId);
    if (!mounted || asked == null) return;
    nav!.done(asked);
    await _showCitation(asked.page, asked.quote, correct: asked.correct);
  }

  /// Takes the reader to what an answer cites: handwriting is outlined where it lies for a moment, other text is found and lit up.
  Future<void> _showCitation(int? page, String quote, {bool correct = false}) async {
    if (page != null && page < _pageCount) _jumpToPage(page);
    final row = citedInk(await widget.repository.text.inkTexts(widget.noteId), page, quote);
    if (!mounted) return;
    if (row == null || row.page >= _pageCount) {
      if (quote.isNotEmpty) _openFind(query: quoteQuery(quote), page: page ?? 0, keepPanels: true);
      return;
    }
    _citedTimer?.cancel();
    setState(() => _cited = (page: row.page, area: row.bounds));
    _citedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _cited = null);
    });
    if (_infinite) {
      _centerCanvasOn(row.bounds.center);
    } else {
      _scrollTo(row.page, row.bounds.top);
    }
    if (correct) await _correctCited(row);
  }

  /// Asks what the writing of [row] says: the same correction as in the margin. The reader may still be starting.
  Future<void> _correctCited(InkText row) async {
    for (var tries = 0; tries < 20 && mounted; tries++) {
      final ink = _inkFeatures.ink;
      if (ink == null) return;
      String? key;
      var most = 0.0;
      for (final r in ink.readings()) {
        if (r.block.page != row.page) continue;
        final shared = r.block.bounds.intersect(row.bounds);
        final area = shared.width > 0 && shared.height > 0 ? shared.width * shared.height : 0.0;
        if (area > most && ink.textOfBlock(r.block.key) != null) {
          most = area;
          key = r.block.key;
        }
      }
      if (key != null) return _inkFeatures.correctReading(key);
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }

  /// "What the AI read" for a citation: in this note from the panel beside it, in another from there.
  Future<void> _showReading(String? noteId, int? page, String quote) async {
    final id = noteId ?? widget.noteId, here = id == widget.noteId;
    final edit = await showWhatAiRead(context, repository: widget.repository, noteId: id, page: page, quote: quote, strokes: here ? (p) => _strokesPerPage[p] : null, canEdit: here ? _inkFeatures.ink != null : widget.onOpenCited != null);
    if (!mounted || edit == null) return;
    if (here) {
      await _correctCited(edit);
    } else {
      widget.onOpenCited!(id, edit.page, quote: quote, correct: true);
    }
  }

  /// The outline of the handwriting an answer cites.
  Widget _citedOutline(int pageIndex) {
    final cited = _cited;
    if (cited == null || cited.page != pageIndex) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Positioned.fromRect(
      rect: cited.area.inflate(6),
      child: IgnorePointer(
        child: Container(key: const ValueKey('cited-outline'), decoration: BoxDecoration(border: Border.all(color: scheme.primary, width: 2), borderRadius: BorderRadius.circular(8))),
      ),
    );
  }

  /// The handwriting that was found on a page, marked where it lies.
  Widget _inkFindOverlay(int pageIndex) {
    if (!_findOpen || _found.isEmpty) return const SizedBox.shrink();
    final others = <Rect>[], current = <Rect>[];
    for (var i = 0; i < _found.length; i++) {
      final m = _found[i];
      if (m.page != pageIndex || m.place != SearchPlace.handwriting || m.area == null) continue;
      (i == _foundAt ? current : others).add(m.area!);
    }
    if (others.isEmpty && current.isEmpty) return const SizedBox.shrink();
    return Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _FindPainter(others, current))));
  }

  /// What is found on a page of the PDF, drawn over it.
  Widget _findOverlay(int pageIndex, PdfPageWords page) {
    if (!_findOpen || _found.isEmpty) return const SizedBox.shrink();
    final k = basePageWidth / page.pageWidth;
    final others = <Rect>[], current = <Rect>[];
    for (var i = 0; i < _found.length; i++) {
      final m = _found[i];
      if (m.page != pageIndex || m.place != SearchPlace.pdfText || m.line < 0 || m.line >= page.lines.length) continue;
      final line = page.lines[m.line];
      for (final w in line.words) {
        if (w.endIndex <= m.start || w.startIndex >= m.end) continue;
        final length = w.endIndex - w.startIndex;
        if (length <= 0) continue;
        final from = (math.max(m.start, w.startIndex) - w.startIndex) / length;
        final to = (math.min(m.end, w.endIndex) - w.startIndex) / length;
        final width = w.xMax - w.xMin;
        (i == _foundAt ? current : others).add(Rect.fromLTRB((w.xMin + width * from) * k, w.yMin * k, (w.xMin + width * to) * k, w.yMax * k));
      }
    }
    if (others.isEmpty && current.isEmpty) return const SizedBox.shrink();
    return IgnorePointer(child: CustomPaint(painter: _FindPainter(others, current), size: Size(basePageWidth, basePageWidth * page.pageHeight / page.pageWidth)));
  }

  Widget _toggleChip(String key, String label, String tip, bool on, SearchQuery Function(bool) change) => Tooltip(
        message: tr(tip),
        child: FilterChip(
          key: ValueKey(key),
          label: Text.verbatim(label),
          selected: on,
          showCheckmark: false,
          visualDensity: VisualDensity.compact,
          onSelected: (v) {
            _findQuery = change(v);
            _runFind();
          },
        ),
      );

  /// The bar at the top of the note: the words, the switches, where the match is, and the arrows between matches. Where one row has no
  /// room for all of it (a phone, a tablet held upright), the switches and the arrows get a row of their own.
  Widget _findBar() {
    final q = _findQuery;
    final problem = q.problem;
    final label = q.isEmpty
        ? ''
        : (_findNote ?? (problem != null ? tr('Not a valid expression') : (_found.isEmpty ? tr('No matches') : '${_foundAt + 1} / ${_found.length}')));
    final canReplace = _found.any(_replaceable);
    KeyEventResult escape(FocusNode _, KeyEvent e) {
      if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
        _closeFind();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    final replaceMin = touchMin(context, mouse: 26);
    final toggleReplace = IconButton(
      key: const ValueKey('find-toggle-replace'),
      tooltip: tr('Replace'),
      visualDensity: compactForMouse(context),
      padding: EdgeInsets.zero,
      constraints: BoxConstraints.tightFor(width: replaceMin, height: replaceMin),
      iconSize: 18,
      icon: Icon(_replaceOpen ? Symbols.expand_more : Symbols.chevron_right),
      onPressed: () {
        setState(() => _replaceOpen = !_replaceOpen);
        (_replaceOpen ? _replaceFocus : _findFocus).requestFocus();
      },
    );
    final field = Focus(
      onKeyEvent: escape,
      child: TextField(
        key: const ValueKey('find-field'),
        enableIMEPersonalizedLearning: _keyboardLearns,
        controller: _findField,
        focusNode: _findFocus,
        autofocus: true,
        decoration: InputDecoration(isDense: true, border: const OutlineInputBorder(), hintText: tr('Find in this note'), errorText: problem == null ? null : ' '),
        onChanged: (_) => _findChanged(),
        onSubmitted: (_) {
          _findStep(HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
          _findFocus.requestFocus();
        },
      ),
    );
    final switches = <Widget>[
      _toggleChip('find-case', 'Aa', 'Match the case', q.caseSensitive, (v) => SearchQuery(q.text, regex: q.regex, caseSensitive: v, wholeWord: q.wholeWord)),
      const SizedBox(width: 4),
      _toggleChip('find-word', 'ab', 'Whole words only', q.wholeWord, (v) => SearchQuery(q.text, regex: q.regex, caseSensitive: q.caseSensitive, wholeWord: v)),
      const SizedBox(width: 4),
      _toggleChip('find-regex', '.*', 'Regular expression', q.regex, (v) => SearchQuery(q.text, regex: v, caseSensitive: q.caseSensitive, wholeWord: q.wholeWord)),
    ];
    final count = Text.verbatim(label, key: const ValueKey('find-count'), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12));
    final arrows = <Widget>[
      IconButton(key: const ValueKey('find-prev'), tooltip: tr('Previous match'), icon: const Icon(Symbols.keyboard_arrow_up), onPressed: _found.isEmpty ? null : () => _findStep(-1)),
      IconButton(key: const ValueKey('find-next'), tooltip: tr('Next match'), icon: const Icon(Symbols.keyboard_arrow_down), onPressed: _found.isEmpty ? null : () => _findStep(1)),
    ];
    final close = IconButton(key: const ValueKey('find-close'), tooltip: tr('Close'), icon: const Icon(Symbols.close), onPressed: _closeFind);
    final replaceField = Focus(
      onKeyEvent: escape,
      child: TextField(
        key: const ValueKey('replace-field'),
        enableIMEPersonalizedLearning: _keyboardLearns,
        controller: _replaceField,
        focusNode: _replaceFocus,
        decoration: InputDecoration(isDense: true, border: const OutlineInputBorder(), hintText: tr('Replace with')),
        onSubmitted: (_) {
          if (canReplace) _replaceOne();
          _replaceFocus.requestFocus();
        },
      ),
    );
    final replaceButtons = <Widget>[
      TextButton(key: const ValueKey('replace-one'), onPressed: canReplace ? _replaceOne : null, child: Text(tr('Replace'))),
      TextButton(key: const ValueKey('replace-all'), onPressed: canReplace ? _replaceAll : null, child: Text(tr('Replace all'))),
    ];

    return Material(
      elevation: toolBarElevation(context, 2),
      shape: flatBars(context) ? Border(bottom: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: LayoutBuilder(builder: (context, room) {
          // (what one row takes with a label of a few words; larger text needs more)
          if (room.maxWidth < 720 * MediaQuery.textScalerOf(context).scale(14) / 14) {
            return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [toggleReplace, const SizedBox(width: 8), Expanded(child: field), close]),
              const SizedBox(height: 4),
              Row(children: [
                ...switches,
                const SizedBox(width: 8),
                Expanded(child: Align(alignment: AlignmentDirectional.centerEnd, child: count)),
                ...arrows,
              ]),
              if (_replaceOpen) ...[
                const SizedBox(height: 6),
                replaceField,
                OverflowBar(alignment: MainAxisAlignment.end, overflowAlignment: OverflowBarAlignment.end, children: replaceButtons),
              ],
            ]);
          }
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              toggleReplace,
              const SizedBox(width: 8),
              SizedBox(width: 260, child: field),
              const SizedBox(width: 8),
              ...switches,
              const SizedBox(width: 12),
              Expanded(child: Row(children: [Flexible(child: count), ...arrows])),
              close,
            ]),
            if (_replaceOpen)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(children: [const SizedBox(width: 34), SizedBox(width: 260, child: replaceField), const SizedBox(width: 8), ...replaceButtons]),
              ),
          ]);
        }),
      ),
    );
  }

  /// Shuts the search when another panel is to stand beside the note in its place (call it before the setState that opens the other).
  void _closeFindForPanel() {
    if (_findOpen && _panelActions.roomForSidePanel) _closeFind();
  }

  /// The search beside the note on a wide screen: the same words, switches and replacing as the bar, and the list of what was found
  /// with the words around each match (a tap goes to it).
  Widget _findPanel() {
    final q = _findQuery;
    final problem = q.problem;
    final scheme = Theme.of(context).colorScheme;
    final label = q.isEmpty
        ? ''
        : (_findNote ?? (problem != null ? tr('Not a valid expression') : (_found.isEmpty ? tr('No matches') : '${_foundAt + 1} / ${_found.length}')));
    final canReplace = _found.any(_replaceable);
    KeyEventResult escape(FocusNode _, KeyEvent e) {
      if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
        _closeFind();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    return Material(
      key: const ValueKey('find-panel'),
      color: scheme.surface,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 4, 0),
          child: Row(children: [
            Expanded(child: Text(tr('Find'), style: Theme.of(context).textTheme.titleMedium)),
            IconButton(key: const ValueKey('find-close'), tooltip: tr('Close'), icon: const Icon(Symbols.close), onPressed: _closeFind),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
          child: Focus(
            onKeyEvent: escape,
            child: TextField(
              key: const ValueKey('find-field'),
              enableIMEPersonalizedLearning: _keyboardLearns,
              controller: _findField,
              focusNode: _findFocus,
              autofocus: true,
              decoration: InputDecoration(isDense: true, border: const OutlineInputBorder(), hintText: tr('Find in this note'), errorText: problem == null ? null : ' '),
              onChanged: (_) => _findChanged(),
              onSubmitted: (_) {
                _findStep(HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
                _findFocus.requestFocus();
              },
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 4, 0),
          child: Wrap(
            spacing: 4,
            runSpacing: 4,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 4,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _toggleChip('find-case', 'Aa', 'Match the case', q.caseSensitive, (v) => SearchQuery(q.text, regex: q.regex, caseSensitive: v, wholeWord: q.wholeWord)),
                  _toggleChip('find-word', 'ab', 'Whole words only', q.wholeWord, (v) => SearchQuery(q.text, regex: q.regex, caseSensitive: q.caseSensitive, wholeWord: v)),
                  _toggleChip('find-regex', '.*', 'Regular expression', q.regex, (v) => SearchQuery(q.text, regex: v, caseSensitive: q.caseSensitive, wholeWord: q.wholeWord)),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(child: Text.verbatim(label, key: const ValueKey('find-count'), overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12))),
                  IconButton(key: const ValueKey('find-prev'), tooltip: tr('Previous match'), icon: const Icon(Symbols.keyboard_arrow_up), onPressed: _found.isEmpty ? null : () => _findStep(-1)),
                  IconButton(key: const ValueKey('find-next'), tooltip: tr('Next match'), icon: const Icon(Symbols.keyboard_arrow_down), onPressed: _found.isEmpty ? null : () => _findStep(1)),
                ],
              ),
            ],
          ),
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: const ValueKey('find-toggle-replace'),
            icon: Icon(_replaceOpen ? Symbols.expand_more : Symbols.chevron_right, size: 18),
            label: Text(tr('Replace')),
            onPressed: () {
              setState(() => _replaceOpen = !_replaceOpen);
              (_replaceOpen ? _replaceFocus : _findFocus).requestFocus();
            },
          ),
        ),
        if (_replaceOpen)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Focus(
                onKeyEvent: escape,
                child: TextField(
                  key: const ValueKey('replace-field'),
                  enableIMEPersonalizedLearning: _keyboardLearns,
                  controller: _replaceField,
                  focusNode: _replaceFocus,
                  decoration: InputDecoration(isDense: true, border: const OutlineInputBorder(), hintText: tr('Replace with')),
                  onSubmitted: (_) {
                    if (canReplace) _replaceOne();
                    _replaceFocus.requestFocus();
                  },
                ),
              ),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                TextButton(key: const ValueKey('replace-one'), onPressed: canReplace ? _replaceOne : null, child: Text(tr('Replace'))),
                TextButton(key: const ValueKey('replace-all'), onPressed: canReplace ? _replaceAll : null, child: Text(tr('Replace all'))),
              ]),
            ]),
          ),
        const Divider(height: 1),
        Expanded(
          child: ListView.builder(
            key: const ValueKey('find-results'),
            itemCount: _found.length,
            itemBuilder: (context, i) {
              final m = _found[i];
              final now = i == _foundAt;
              return InkWell(
                key: ValueKey('find-result-$i'),
                onTap: () {
                  setState(() => _foundAt = i);
                  _showFoundMatch();
                },
                child: Container(
                  color: now ? scheme.secondaryContainer : null,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 30, child: Text.verbatim('${m.page + 1}', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant))),
                    Expanded(
                      child: Text.rich(
                        TextSpan(children: [
                          TextSpan(text: m.before),
                          TextSpan(text: m.word, style: TextStyle(fontWeight: FontWeight.w500, backgroundColor: scheme.tertiaryContainer)),
                          TextSpan(text: m.after),
                        ]),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  ]),
                ),
              );
            },
          ),
        ),
      ]),
    );
  }
}
