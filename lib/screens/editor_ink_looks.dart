part of 'fixed_page_note_editor.dart';

/// "Show as text" (see [InkLook]): which handwriting of the pages is shown as its reading now, the text laid where the ink is, and what
/// is done with it. Nothing is shown as text that the person did not ask for.
extension _EditorInkLooks on _FixedPageNoteEditorState {
  /// The looks of [page] as they stand now. A note with none costs nothing; otherwise it is worked out again only after the strokes, the
  /// looks, the layers or the selection changed. Nothing of it runs while the pen writes.
  PageLooks _looksOf(int page) {
    if (_inkLooks.isEmpty) return PageLooks.none;
    final strokes = _strokesPerPage[page];
    if (strokes == null || strokes.isEmpty) return PageLooks.none;
    final drawing = _currentActiveStroke ?? _penEditing;
    final selected = _selectedStrokePage == page ? _selection : const <DrawingStroke>[];
    var h = Object.hash(_layers.fingerprint, _lookPeek, Object.hashAll([for (final s in selected) identityHashCode(s)]));
    for (final s in strokes) {
      if (!identical(s, drawing)) h = Object.hash(h, identityHashCode(s), s.stamp);
    }
    h = Object.hash(h, Object.hashAll([for (final l in _inkLooks.values) identityHashCode(l)]));
    final kept = _lookCache[page];
    if (kept != null && kept.$1 == h) return kept.$2;
    final open = <String>{for (final s in selected) s.id};
    final peek = _lookPeek;
    if (peek != null) open.addAll(_inkLooks[peek]?.ids ?? const []);
    final found = pageLooks(_inkLooks, strokes, visible: (s) => _layers.byId(s.layer).visible, skip: drawing, open: open);
    _lookCache[page] = (h, found);
    final was = _lookCache.changedOn[page] ?? const <String>{};
    final now = {for (final p in found.changed) p.look.id};
    if (was.length != now.length || !was.containsAll(now)) {
      _lookCache.changedOn[page] = now;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _margin.refreshSoon();
      });
    }
    return found;
  }

  Set<DrawingStroke>? _inkHidden(int page) => _inkLooks.isEmpty ? null : _looksOf(page).hidden;

  /// The text of the shown looks of [page], each where its ink is.
  List<Widget> _shownTexts(int page) => [
        for (final p in _looksOf(page).shown)
          Positioned.fromRect(
            key: ValueKey('ink-look-${p.look.id}'),
            rect: p.bounds.inflate(2),
            child: ShownInkText(
              text: p.look.text,
              color: p.color,
              onOpen: () => _peekLook(p.look.id),
              onShowInk: () => _showInk(p.look),
              onEdit: () => unawaited(_editShownText(p.look, p.strokes)),
            ),
          ),
      ];

  /// [_shownTexts] as a layer of the page, built again with its lines.
  Widget _shownTextLayer(int page) => Positioned.fill(
        child: ValueListenableBuilder<int>(
          valueListenable: _inkRevisionOf(page),
          builder: (context, _, _) => _inkLooks.isEmpty ? const SizedBox.shrink() : Stack(clipBehavior: Clip.none, children: _shownTexts(page)),
        ),
      );

  /// Where a tap opens shown text on a page that otherwise takes no touches (the page of the written document, while it is typed on):
  /// only the box of the text itself, so that a tap beside it is the document's.
  Widget _shownTextTaps(int page) => Positioned.fill(
        child: ValueListenableBuilder<int>(
          valueListenable: _inkRevisionOf(page),
          builder: (context, _, _) => Stack(children: [
            for (final p in _looksOf(page).shown)
              Positioned.fromRect(
                rect: p.bounds.inflate(2),
                child: Semantics(
                  container: true,
                  button: true,
                  label: tr('Handwriting shown as text: {text}', {'text': p.look.text}),
                  onTap: () => _peekLook(p.look.id),
                  child: GestureDetector(key: ValueKey('ink-look-tap-${p.look.id}'), behavior: HitTestBehavior.opaque, excludeFromSemantics: true, onTap: () => _peekLook(p.look.id)),
                ),
              ),
          ]),
        ),
      );

  /// What can be done with the block whose ink is shown for a moment, above it.
  Widget? _lookPeekBar(int page) {
    final id = _lookPeek;
    final look = id == null ? null : _inkLooks[id];
    if (look == null) return null;
    final ids = look.ids.toSet();
    final strokes = [for (final s in _strokesPerPage[page] ?? const <DrawingStroke>[]) if (ids.contains(s.id)) s];
    if (strokes.isEmpty) return null;
    final bounds = strokes.map(strokeBounds).reduce((a, b) => a.expandToInclude(b));
    final scheme = Theme.of(context).colorScheme;
    Widget button(Key key, String label, VoidCallback on) => TextButton(key: key, style: TextButton.styleFrom(minimumSize: const Size(44, 44)), onPressed: on, child: Text(tr(label)));
    final scale = _pageScale; // (the bar is as big on the screen however far the page is zoomed out)
    return Positioned(
      left: math.max(0, math.min(bounds.left, _paperWidth - 220 / scale)),
      top: bounds.top >= 56 / scale ? bounds.top - 52 / scale : bounds.bottom + 8,
      child: Transform.scale(
        scale: 1 / scale,
        alignment: Alignment.topLeft,
        child: Material(
          key: const ValueKey('ink-look-bar'),
          color: scheme.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: scheme.outlineVariant)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            button(const ValueKey('ink-look-show-ink'), 'Show ink', () => _showInk(look)),
            button(const ValueKey('ink-look-edit'), 'Edit text', () => unawaited(_editShownText(look, strokes))),
          ]),
        ),
      ),
    );
  }

  /// The look whose text is tapped at [at] shows its ink for a moment; false when there is none there.
  bool _peekAt(int page, Offset at) {
    if (_inkLooks.isEmpty) return false;
    final hit = _looksOf(page).at(at, least: 44 / _pageScale); // (44 dp on the screen)
    if (hit == null) return false;
    _peekLook(hit.look.id);
    return true;
  }

  /// Whether the tap at [at] that began the line [tapped] was on writing shown as text: then the line is taken off the page (it is
  /// no dot) and the ink is shown.
  bool _tapOnShownText(int page, DrawingStroke tapped, Offset at) {
    if (_inkLooks.isEmpty) return false;
    final strokes = _strokesPerPage[page];
    if (strokes == null || !strokes.remove(tapped)) return false;
    if (_peekAt(page, at)) return true;
    strokes.add(tapped); // (it was the last: it is where it was)
    return false;
  }

  void _peekLook(String id) {
    _lookPeekTimer?.cancel();
    _lookPeekTimer = Timer(const Duration(seconds: 5), _endPeek);
    if (_lookPeek == id) return;
    setState(() => _lookPeek = id);
  }

  void _endPeek() {
    _lookPeekTimer?.cancel();
    _lookPeekTimer = null;
    if (!mounted || _lookPeek == null) return;
    setState(() => _lookPeek = null);
  }

  /// Sets the looks [after] (by id), as one step that can be taken back. A look is never removed, only switched off, and every choice (a
  /// taking back too) has the time it was made: of two devices the later one wins.
  void _setLooks(Map<String, InkLook> after) {
    if (after.isEmpty) return;
    final before = {for (final id in after.keys) id: _inkLooks[id]};
    void apply(Map<String, InkLook?> looks) {
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final e in looks.entries) {
        final look = e.value;
        _inkLooks[e.key] = look == null ? _inkLooks[e.key]!.copyWith(shown: false, at: now) : look.copyWith(at: now);
      }
    }

    setState(() {
      _inkLooks.addAll(after);
      _undoStack.push(UndoStep(() => apply(before), () => apply(after)));
    });
    _margin.refreshSoon();
    _scheduleSave();
  }

  /// "Show ink": the block is ink again, for good.
  void _showInk(InkLook look) {
    _endPeek();
    final now = _inkLooks[look.id];
    if (now != null) _setLooks({now.id: now.copyWith(shown: false, at: DateTime.now().millisecondsSinceEpoch)});
  }

  /// What [strokes] say: as read before, or read now; empty when there is no reader or it made nothing of them.
  Future<String> _textOfInk(List<DrawingStroke> strokes) async {
    final ready = _ink?.lookupText(strokes)?.trim();
    if (ready != null && ready.isNotEmpty) return ready;
    final latex = _ink?.lookupMath(strokes)?.trim();
    if (latex != null && latex.isNotEmpty) return '\$$latex\$';
    final reader = widget.handwriting;
    if (reader == null || reader.status != HandwritingStatus.installed) return '';
    try {
      final background = _reader.prefetcher;
      final text = (background == null ? await reader.recognize(strokes) : await background.exclusive(() => reader.recognize(strokes))).trim();
      if (mounted) _ink?.remember(strokes, text);
      return text;
    } catch (e) {
      debugPrint('reading the writing to show failed: $e');
      return '';
    }
  }

  /// "Show as text" for [chosen] strokes of [page]: one look for each whole block of writing among them, or one for them all when they are
  /// not whole blocks. [read] is a reading the person was just shown (the convert dialog), used for them all; [typed] when they changed
  /// it there, which is a correction of the reading.
  Future<void> _showAsText(int page, List<DrawingStroke> chosen, {String? read, bool typed = false}) async {
    final ink = [for (final s in chosen) if (isInkStroke(s) && _layers.editable(s)) s];
    if (page < 0 || ink.isEmpty) {
      _showAdded(tr('There is no handwriting here to show as text.'));
      return;
    }
    final reader = widget.handwriting;
    final ids = {for (final s in ink) s.id};
    final blocks = [
      for (final c in clusterStrokes(page, _strokesPerPage[page] ?? const <DrawingStroke>[]))
        if (c.ids.every(ids.contains)) c.strokes,
    ];
    final whole = blocks.fold<int>(0, (n, b) => n + b.length) == ink.length;
    final parts = read == null && whole && blocks.isNotEmpty ? blocks : [ink];
    // (nothing read yet and no model: the conversion asks to download it, and offers this afterwards)
    if (read == null && reader != null && reader.status != HandwritingStatus.installed && parts.every((p) => _ink?.lookupText(p) == null && _ink?.lookupMath(p) == null)) {
      setState(() {
        _selection = ink;
        _selectedStrokePage = page;
      });
      await _convertSelection(reader);
      return;
    }
    if (read == null && parts.any((p) => _ink?.lookupText(p) == null && _ink?.lookupMath(p) == null)) _showAdded(tr('Reading the {what}...', {'what': tr('handwriting')}));
    final texts = <String>[];
    for (final part in parts) {
      texts.add(read ?? await _textOfInk(part));
      if (!mounted) return;
    }
    // (what was chosen may have changed while it was read)
    final now = _strokesPerPage[page] ?? const <DrawingStroke>[];
    final here = Set<DrawingStroke>.identity()..addAll(now);
    final made = <String, InkLook>{};
    final at = DateTime.now().millisecondsSinceEpoch;
    for (var i = 0; i < parts.length; i++) {
      if (texts[i].trim().isEmpty || !parts[i].every(here.contains)) continue;
      var look = makeInkLook(parts[i], texts[i], now, at: at);
      if (typed) {
        final key = _ink?.correctableKey(parts[i]);
        if (key != null && key == look.print && (_ink?.correctText(key, texts[i]) ?? false)) {
          _refreshInkSpelling();
          _reader.sendCorrection(key);
        } else {
          look = look.copyWith(edited: true);
        }
      }
      final trial = Map.of(_inkLooks)..addAll(made);
      putInkLook(trial, look);
      for (final e in trial.entries) {
        if (!identical(e.value, _inkLooks[e.key])) made[e.key] = e.value;
      }
    }
    if (made.isEmpty) {
      _showAdded(tr('Nothing could be read from this.'));
      return;
    }
    _clearSelection();
    _lookPeek = null;
    _setLooks(made);
    _showAdded(tr('Shown as text. Tap it to see the ink.'));
  }

  /// The person edits the shown text: a correction of what was read (the same as in the margin), not a text box.
  Future<void> _editShownText(InkLook look, List<DrawingStroke> strokes) async {
    _endPeek();
    final field = TextEditingController(text: look.text);
    final text = await showDialog<String>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text(tr('Edit text')),
        content: SizedBox(width: 420, child: TextField(key: const ValueKey('ink-look-field'), controller: field, autofocus: true, minLines: 1, maxLines: 8)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(key: const ValueKey('ink-look-save'), onPressed: () => Navigator.pop(context, field.text), child: Text(tr('Save'))),
        ],
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => field.dispose());
    if (text == null || !mounted || text.trim() == look.text) return;
    final said = text.trim();
    if (said.isEmpty) return _showInk(look);
    final now = _inkLooks[look.id];
    if (now == null) return;
    // (a look over exactly one block has the block's key as its print: the correction is of that block's reading)
    final key = _ink?.correctableKey(strokes);
    final corrected = key != null && key == InkCluster.keyOf(strokes) && (_ink?.correctText(key, said) ?? false);
    if (corrected) {
      _refreshInkSpelling();
      _reader.sendCorrection(key);
    }
    final after = now.copyWith(text: said, edited: !corrected, at: DateTime.now().millisecondsSinceEpoch);
    // (not a block of writing: the words are kept with the look, and the search and the exports take them from there)
    if (!corrected) return _setLooks({now.id: after});
    // (a correction of the reading is not a step to take back, here as in the margin: the text would say it again at once)
    setState(() => _inkLooks[now.id] = after);
    _scheduleSave();
  }

  /// A reading the person corrected elsewhere (the margin, another device) is what the shown text says too. A machine reading again is
  /// not: what is shown changes only by the person.
  void _followCorrections() {
    final prefetcher = _ink;
    if (prefetcher == null || _inkLooks.isEmpty) return;
    var changed = false;
    for (final page in _strokesPerPage.keys.toList()) {
      for (final p in _looksOf(page).shown) {
        final key = prefetcher.correctableKey(p.strokes);
        if (key == null || key != InkCluster.keyOf(p.strokes) || !prefetcher.isCorrectedText(key)) continue;
        final said = prefetcher.textOfBlock(key)?.text.trim() ?? '';
        if (said.isEmpty || said == p.look.text) continue;
        _inkLooks[p.look.id] = p.look.copyWith(text: said, edited: false);
        _inkChanged(page);
        changed = true;
      }
    }
    if (changed) _scheduleSave();
  }

  /// The looks whose writing changed, for the margin.
  Iterable<(int, PlacedLook)> _changedLooks() sync* {
    if (_inkLooks.isEmpty) return;
    for (final page in _strokesPerPage.keys.toList()) {
      for (final p in _looksOf(page).changed) {
        yield (page, p);
      }
    }
  }

  /// The eraser is on [stroke], which is not drawn: its ink is shown and nothing of it is taken by this pass of the eraser, so that
  /// nothing is erased that was not seen. Also true for the other strokes of that block, until the eraser is lifted.
  bool _eraserKeeps(int page, DrawingStroke stroke) {
    if (_inkLooks.isEmpty) return false;
    if (_eraseKept.contains(stroke)) return true;
    final look = _looksOf(page).of(stroke);
    if (look == null) return false;
    _eraseKept.addAll(look.strokes);
    _peekLook(look.look.id);
    return true;
  }
}

/// The looks of the pages as last worked out (by what they were worked out from), and which of them had changed writing.
class _LookCache {
  final Map<int, (int, PageLooks)> _pages = {};
  final Map<int, Set<String>> changedOn = {};

  (int, PageLooks)? operator [](int page) => _pages[page];
  void operator []=(int page, (int, PageLooks) found) => _pages[page] = found;
  void clear() {
    _pages.clear();
    changedOn.clear();
  }
}
