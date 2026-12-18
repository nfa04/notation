part of 'fixed_page_note_editor.dart';

/// "You wrote about this before": while a text is written, a small note names the other notes whose facts (those of the graph view) have
/// the same terms; with a sentence model also the notes that say something similar in other words. A moment after the writing stops.
extension _EditorEchoes on _FixedPageNoteEditorState {
  bool get _echoesOn => _on(Feature.echoes) && (widget.onOpenNote != null || widget.onOpenNoteAt != null);

  /// A moment after the text [text] (read when the moment comes) was changed: look for notes that say the same.
  void _echoesSoon(String Function() text) {
    if (!_loaded || !_echoesOn) return;
    _echoText = text;
    _echoTimer?.cancel();
    _echoTimer = Timer(Duration(milliseconds: _echoPrefs.delayMs), _lookForEchoes);
  }

  /// The view moved (scrolled, or panned on a canvas without pages): look again, for what is in it now, a moment after it rests.
  void _echoesOnView() => _echoesSoon(_visibleEchoText);

  /// The text that is on the screen now: the text boxes and the read handwriting inside the view (of the pages that are on screen,
  /// or of the window of an endless canvas), and the written document when its page is. What is out of view is not looked for: an
  /// echo names what the person is looking at, and goes when that has been scrolled away.
  String _visibleEchoText() {
    final infinite = _infinite;
    final (first, last) = infinite ? (0, 0) : _screenPages();
    final window = infinite ? _viewCorner & Size(_viewportW / _pageScale, _viewportH / _pageScale) : null;
    bool seen(int page, Rect r) => page >= first && page <= last && (window == null || window.overlaps(r));
    final parts = <String>[
      if (!infinite && _hasDocument && _documentAt! >= first && _documentAt! <= last) withoutParagraphFormats(_documentEditor.currentState?.visibleText() ?? _documentController.text),
      for (var page = first; page <= last; page++)
        for (final b in _textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[])
          if (b.text.trim().isNotEmpty && seen(page, b.position & b.size)) b.text.trim(),
      // the text of the PDF pages on screen (as far as it has been read for the text layer: when a page's words arrive, the look is made again)
      if (!infinite)
        for (var page = first; page <= last; page++)
          if (!_isDocumentPage(page) && _wordsOf[page]?.value != null) _wordsOf[page]!.value!.lines.map((l) => l.text.trim()).where((t) => t.isNotEmpty).join('\n'),
      for (final r in _ink?.readings() ?? const <({InkCluster block, String? text, String? latex})>[])
        if ((r.text ?? '').trim().isNotEmpty && seen(r.block.page, r.block.bounds)) r.text!.trim(),
    ];
    return parts.join('\n');
  }

  Future<void> _lookForEchoes() async {
    final read = _echoText;
    if (!mounted || read == null || !_echoesOn) return;
    // (what the person chose is read at each look: a change in the settings counts at once)
    try {
      final prefs = EchoPrefs.parse(await widget.repository.settings.get(EchoPrefs.settingKey));
      if (prefs != _echoPrefs) _echoLooked = null;
      _echoPrefs = prefs;
    } catch (_) {
      // (the standard stays)
    }
    if (!mounted) return;
    final prefs = _echoPrefs;
    // (the facts are read when first needed and again after a few minutes: a graph that was made meanwhile counts)
    final now = DateTime.now();
    if (_echoIndex == null || _echoIndexAt == null || now.difference(_echoIndexAt!) > const Duration(minutes: 5)) {
      try {
        _echoIndex = EchoIndex(await widget.repository.knowledge.allFacts());
        _echoIndexAt = now;
      } catch (_) {
        return;
      }
    }
    if (!mounted) return;
    final text = read();
    // (notes the person called not related, and those the text already links to, are left out)
    if (_echoDismissed == null) {
      try {
        _echoDismissed = {for (final v in jsonDecode(await widget.repository.settings.get(_echoDismissedKey) ?? '[]') as List) v as String};
      } catch (_) {
        _echoDismissed = {};
      }
      if (!mounted) return;
    }
    final linked = prefs.skipLinked ? linkedNoteIds(text) : const <String>{};
    bool left(String id) => !_echoDismissed!.contains('${widget.noteId}>$id') && !linked.contains(id);
    final found = [if (prefs.words) ..._echoIndex!.find(text, exceptNote: widget.noteId, max: prefs.max + 5).where((e) => left(e.noteId)).take(prefs.max)];
    // notes that say the same in other words (when a sentence model is there): after the ones that share words, up to the number chosen in all
    final knowledge = widget.knowledge;
    if (knowledge != null && prefs.meaning && found.length < prefs.max) {
      unawaited(knowledge.indexMissing()); // (idle reading of notes without vectors; does nothing while running)
      try {
        for (final s in await knowledge.similarPassages(text, exceptNote: widget.noteId, max: prefs.max + 5, from: prefs.similarFrom)) {
          if (found.length < prefs.max && left(s.noteId) && !found.any((e) => e.noteId == s.noteId)) found.add(Echo(s.noteId, const [], s.page, similarity: s.score, snippet: s.snippet));
        }
      } catch (_) {
        // (a model that fails leaves the echoes of words)
      }
      if (!mounted) return;
    }
    final key = found.map((e) => e.noteId).join(',');
    if (key == _echoLooked) return; // the same notes as before: a person who closed the note does not see it come back
    _echoLooked = key;
    final titles = <String, String>{};
    for (final e in found) {
      final info = await widget.repository.noteInfo(e.noteId);
      if (info != null) titles[e.noteId] = info.title;
    }
    if (!mounted) return;
    setState(() {
      _echoHidden = false;
      _echoes = [for (final e in found) if (titles.containsKey(e.noteId)) e];
      _echoTitles = titles;
    });
  }

  static const _echoDismissedKey = 'echo_dismissed';

  /// The notes the person says are not related to this one are not named again.
  void _dismissEcho(Echo e) {
    _echoDismissed = {...?_echoDismissed, '${widget.noteId}>${e.noteId}'};
    unawaited(widget.repository.settings.set(_echoDismissedKey, jsonEncode(_echoDismissed!.toList())));
    setState(() => _echoes = [for (final o in _echoes) if (o.noteId != e.noteId) o]);
  }

  /// Writes a link to the note of [e] into the text being edited: at the cursor in the written document or in the selected text
  /// box, else as a text box of its own on the page on screen.
  void _linkEcho(Echo e) {
    final link = noteLink(e.noteId, _echoTitles[e.noteId] ?? '');
    final into = _mode == CanvasInteractionMode.document ? _documentController : _activeSelectedBox?.controller;
    if (into != null) {
      final v = into.value;
      final at = v.selection.isValid ? v.selection.end.clamp(0, v.text.length) : v.text.length;
      into.value = TextEditingValue(text: v.text.replaceRange(at, at, '$link '), selection: TextSelection.collapsed(offset: at + link.length + 1));
      setState(() {});
    } else {
      final (page, scrolled) = _visiblePage();
      _addTextBoxAt(page, Offset(_visibleLeft + 40, scrolled + 40), initialText: link, width: 220);
    }
  }

  /// The more of a note named: where it is said, and what to do with it (opened beside, linked here, or called not related).
  Future<void> _echoMenu(Echo e, Offset at) async {
    final screen = MediaQuery.sizeOf(context);
    final picked = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, screen.width - at.dx, screen.height - at.dy),
      items: [
        if (widget.onOpenBeside != null) PopupMenuItem(value: 'beside', child: Text(tr('Open beside'))),
        PopupMenuItem(value: 'link', child: Text(tr('Link here'))),
        PopupMenuItem(value: 'not', child: Text(tr('Not related'))),
      ],
    );
    if (!mounted) return;
    switch (picked) {
      case 'beside':
        widget.onOpenBeside?.call(e.noteId);
      case 'link':
        _linkEcho(e);
      case 'not':
        _dismissEcho(e);
    }
  }

  Widget _echoChip() {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: AlignmentDirectional.bottomStart,
      child: Material(
        key: const ValueKey('echoes'),
        elevation: 2,
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Symbols.hub, size: 16, color: scheme.onSecondaryContainer),
            const SizedBox(width: 6),
            Flexible(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(tr('Also in'), style: TextStyle(color: scheme.onSecondaryContainer)),
                  for (final e in _echoes)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: 6),
                      child: GestureDetector(
                        onLongPressStart: (d) => unawaited(_echoMenu(e, d.globalPosition)),
                        onSecondaryTapDown: (d) => unawaited(_echoMenu(e, d.globalPosition)),
                        child: ActionChip(
                          key: ValueKey('echo-${e.noteId}'),
                          visualDensity: VisualDensity.compact,
                          label: Text.verbatim(_echoTitles[e.noteId]!.isEmpty ? tr('Untitled') : _echoTitles[e.noteId]!),
                          tooltip: [
                            if ((e.snippet ?? '').isNotEmpty) '“${e.snippet}”',
                            e.terms.isEmpty ? tr('Says something similar') : tr('Both have: {terms}', {'terms': e.terms.join(', ')}),
                            tr('Hold for more'),
                          ].join('\n'),
                          onPressed: () => widget.onOpenNoteAt != null ? widget.onOpenNoteAt!(e.noteId, e.page) : widget.onOpenNote?.call(e.noteId),
                        ),
                      ),
                    ),
                ]),
              ),
            ),
            IconButton(
              key: const ValueKey('echoes-close'),
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              tooltip: tr('Hide'),
              icon: const Icon(Symbols.close),
              onPressed: () => setState(() => _echoHidden = true),
            ),
          ]),
        ),
      ),
    );
  }
}
