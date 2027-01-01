part of 'fixed_page_note_editor.dart';

/// What the assistant changed in the open note is marked there until the person keeps it or takes it back: a line under the words,
/// one beside them in the margin, the old words of the one looked at, and the bar over the toolbar ([ReviewBar]). The marks are drawn
/// over the page: nothing of them is in the text, the layout, what is saved, exported or read. See [AgentChanges] for the changes.

/// The open changes of an editor, for the tests.
@visibleForTesting
AgentChanges? debugAgentChanges(State state) => state is _FixedPageNoteEditorState ? state._agentChanges : null;

typedef _BoxAt = ({int page, int index, Offset position, double width});

/// What of the note is not text, as it was before a step of the assistant.
class _AgentSeen {
  final String title;
  final (PageFormat, bool, PageBackground, double, double, double, double) paper;
  final Map<TextBoxWidgetModel, _BoxAt> boxes;
  final Map<ImageItem, _BoxAt> images;
  final Set<DrawingStroke> strokes;
  final int pages;
  final int mark;

  /// The boxes the assistant added earlier that are as it left them: what it writes in one now is part of adding it.
  final Set<TextBoxWidgetModel> added;

  const _AgentSeen({required this.title, required this.paper, required this.boxes, required this.images, required this.strokes, required this.pages, required this.mark, required this.added});
}

extension _EditorAgentChanges on _FixedPageNoteEditorState {
  (PageFormat, bool, PageBackground, double, double, double, double) get _agentPaper => (_pageFormat, _landscape, _background, _marginLeft, _marginRight, _marginTop, _marginBottom);

  Map<TextBoxWidgetModel, _BoxAt> _agentBoxes() => {
        for (final e in _textBoxesPerPage.entries)
          for (var i = 0; i < e.value.length; i++) e.value[i]: (page: e.key, index: i, position: e.value[i].position, width: e.value[i].size.width),
      };

  Map<ImageItem, _BoxAt> _agentImages() => {
        for (final e in _imagesPerPage.entries)
          for (var i = 0; i < e.value.length; i++) e.value[i]: (page: e.key, index: i, position: e.value[i].position, width: e.value[i].size.width),
      };

  /// What is on which page (not where on it): another one once pages were added, taken out or moved.
  int _agentPageSignature() => Object.hashAll([
        _pageCount,
        for (var i = 0; i < _pageCount; i++)
          Object.hashAll([
            _nativePages.contains(i),
            for (final s in _strokesPerPage[i] ?? const <DrawingStroke>[]) identityHashCode(s),
            for (final b in _textBoxesPerPage[i] ?? const <TextBoxWidgetModel>[]) identityHashCode(b),
            for (final m in _imagesPerPage[i] ?? const <ImageItem>[]) identityHashCode(m),
          ]),
      ]);

  void _beginAgentStep() {
    if (!mounted) return;
    _flushMeta();
    _agentPages = false;
    _agentSeen = _AgentSeen(
      title: _titleController.text,
      paper: _agentPaper,
      boxes: _agentBoxes(),
      images: _agentImages(),
      strokes: Set.identity()..addAll(_strokesPerPage.values.expand((l) => l)),
      pages: _agentPageSignature(),
      mark: _undoStack.mark,
      added: {
        for (final c in _agentChanges.open)
          if (c is AgentOtherChange && c.target is TextBoxWidgetModel && _agentBoxText[c.target as TextBoxWidgetModel] == (c.target as TextBoxWidgetModel).text) c.target as TextBoxWidgetModel,
      },
    );
    _agentChanges
      ..turn = _assistant?.turnCancel
      ..begin(_agentTexts());
  }

  void _endAgentStep(String summary) {
    final seen = _agentSeen;
    _agentSeen = null;
    if (!mounted || seen == null) return;
    _flushMeta();
    if (_agentPages) {
      // (the pages moved under everything on them: it is taken back as the note takes it back, or not)
      final before = seen.pages, after = _agentPageSignature(), mark = _undoStack.mark;
      _agentChanges.record(summary, const [], others: [
        if (mark != seen.mark && before != after)
          AgentOtherChange(summary,
              kind: AgentChangeKind.page,
              byNoteUndo: true,
              applied: () => _undoStack.mark == mark && _agentPageSignature() == after,
              reverted: () => _agentPageSignature() == before,
              revert: () {
                _clearSelection();
                _undoStack.undo();
                _undo.base = _captureMeta();
              }),
      ]);
      return;
    }
    // a box the assistant added earlier and writes in again is still one new box
    for (final box in seen.added) {
      _agentBoxText[box] = box.text;
    }
    final skip = {for (final b in seen.added) b.controller};
    _agentChanges.record(summary, [for (final c in _agentTexts()) if (!skip.contains(c)) c], others: _agentOthers(summary, seen));
  }

  /// What a step changed that is not words in a text there already was.
  List<AgentOtherChange> _agentOthers(String summary, _AgentSeen seen) {
    final out = <AgentOtherChange>[];
    final title = _titleController.text, was = seen.title;
    if (title != was) {
      out.add(AgentOtherChange(summary, kind: AgentChangeKind.title, key: 'title', applied: () => _titleController.text == title, reverted: () => _titleController.text == was, revert: () => _titleController.text = was));
    }
    final paper = _agentPaper, old = seen.paper;
    if (paper != old) {
      out.add(AgentOtherChange(summary,
          kind: AgentChangeKind.page,
          key: 'paper',
          applied: () => _agentPaper == paper,
          reverted: () => _agentPaper == old,
          revert: () {
            _pageFormat = old.$1;
            _landscape = old.$2;
            _background = old.$3;
            _marginLeft = old.$4;
            _marginRight = old.$5;
            _marginTop = old.$6;
            _marginBottom = old.$7;
          }));
    }
    _agentThings(summary, out, seen.boxes, _agentBoxes(), _textBoxesPerPage, (box, at) {
      box.position = at.position;
      box.size = Size(at.width, box.size.height);
    }, (box) => (position: box.position, width: box.size.width), added: (box) => _agentBoxText[box] = box.text, unchanged: (box) => box.text == _agentBoxText[box]);
    _agentThings(summary, out, seen.images, _agentImages(), _imagesPerPage, (image, at) {
      image.position = at.position;
      image.size = Size(at.width, at.width / image.aspect);
    }, (image) => (position: image.position, width: image.size.width), added: (_) {}, unchanged: (_) => true);
    for (final e in _strokesPerPage.entries) {
      final drawn = [for (final s in e.value) if (!seen.strokes.contains(s)) s];
      if (drawn.isEmpty) continue;
      final page = e.key;
      bool there(DrawingStroke s) => _strokesPerPage[page]?.contains(s) ?? false;
      out.add(AgentOtherChange(summary,
          kind: AgentChangeKind.drawing,
          page: page,
          target: drawn,
          applied: () => drawn.every(there),
          reverted: () => !drawn.any(there),
          revert: () {
            _clearSelection();
            _agentStrokeSteps.add((page: page, strokes: drawn));
          }));
    }
    return out;
  }

  /// The boxes or pictures a step added, took out or moved.
  void _agentThings<T extends Object>(
    String summary,
    List<AgentOtherChange> out,
    Map<T, _BoxAt> before,
    Map<T, _BoxAt> after,
    Map<int, List<T>> pages,
    void Function(T thing, _BoxAt at) place,
    ({Offset position, double width}) Function(T thing) look, {
    required void Function(T thing) added,
    required bool Function(T thing) unchanged,
  }) {
    int? pageOf(T thing) => pages.entries.where((e) => e.value.contains(thing)).firstOrNull?.key;
    bool at(T thing, _BoxAt spot) => pageOf(thing) == spot.page && look(thing).position == spot.position && look(thing).width == spot.width;
    void takeOut(T thing) {
      for (final list in pages.values) {
        list.remove(thing);
      }
      if (identical(_activeSelectedBox, thing)) _activeSelectedBox = null;
      if (identical(_selectedImage, thing)) _selectedImage = null;
    }

    void putIn(T thing, _BoxAt spot) {
      final list = pages.putIfAbsent(spot.page, () => []);
      list.insert(spot.index.clamp(0, list.length), thing);
    }

    final kind = T == TextBoxWidgetModel ? AgentChangeKind.box : AgentChangeKind.drawing;
    for (final MapEntry(key: thing, value: now) in after.entries) {
      final was = before[thing];
      if (was == null) {
        added(thing);
        out.add(AgentOtherChange(summary, kind: kind, page: now.page, target: thing, key: thing, applied: () => at(thing, now) && unchanged(thing), reverted: () => pageOf(thing) == null, revert: () => takeOut(thing)));
      } else if (was.page != now.page || was.position != now.position || was.width != now.width) {
        out.add(AgentOtherChange(summary, kind: kind, page: now.page, target: thing, key: thing, applied: () => at(thing, now), reverted: () => at(thing, was), revert: () {
          takeOut(thing);
          place(thing, was);
          putIn(thing, was);
        }));
      }
    }
    for (final MapEntry(key: thing, value: was) in before.entries) {
      if (after.containsKey(thing)) continue;
      out.add(AgentOtherChange(summary, kind: kind, page: was.page, key: thing, applied: () => pageOf(thing) == null, reverted: () => pageOf(thing) != null, revert: () => putIn(thing, was)));
    }
  }

  // ---- keeping and taking back

  /// Does [take] to the note as one step of its undo.
  R _agentTake<R>(R Function() take) {
    _flushMeta();
    final mark = _undoStack.mark;
    late R result;
    setState(() {
      result = take();
      _boxes.layouts.clear();
      _boxes.reflowAll();
    });
    _recordMeta();
    // (drawings after the rest: a step of theirs takes what else is different into itself)
    for (final (:page, :strokes) in _agentStrokeSteps) {
      void remove() => _strokesPerPage[page]?.removeWhere(strokes.contains);
      void putBack() => _strokesPerPage.putIfAbsent(page, () => []).addAll(strokes);
      setState(remove);
      _undoStack.push(UndoStep(putBack, remove));
    }
    _agentStrokeSteps.clear();
    _undoStack.joinSince(mark);
    _originChanged();
    _undoTick.value++;
    _scheduleSave();
    return result;
  }

  bool get _agentCanUndo => !_documentController.readingView;

  void _undoAgentChange(AgentChange change) {
    if (!_agentCanUndo) return;
    switch (_agentTake(() => _agentChanges.undo(change))) {
      case AgentUndo.changed:
        _showAdded(tr('You changed this since. It stays as it is.'));
      case AgentUndo.impossible:
        _showAdded(tr('This cannot be taken back on its own. Use the undo button of the note.'));
      case AgentUndo.done:
    }
  }

  /// Takes back what the last request to the assistant changed. (This is a step of the assistant too, but none to be marked.)
  ({int undone, int stay, int mixed}) _undoLastAgentTurn({bool all = false}) {
    _agentSeen = null;
    _agentChanges.abandon();
    return _agentTake(all ? _agentChanges.undoEverything : _agentChanges.undoLast);
  }

  void _undoAllAgentChanges() {
    if (!_agentCanUndo) return;
    final stay = _agentTake(_agentChanges.undoAll);
    if (stay == 1) _showAdded(tr('One change stays as it is: you changed the note since.'));
    if (stay > 1) _showAdded(tr('{n} changes stay as they are: you changed the note since.', {'n': stay}));
  }

  // ---- where they are

  TextBoxWidgetModel? _agentBoxOf(AgentChange change) => switch (change) {
        AgentTextChange c when !identical(c.text, _documentController) => _textBoxesPerPage.values.expand((l) => l).where((b) => identical(b.controller, c.text)).firstOrNull,
        AgentOtherChange(target: final TextBoxWidgetModel box) => box,
        _ => null,
      };

  /// The page a change is on and how far down it: the order they are stepped through.
  (int, double) _agentPlace(AgentChange change) {
    if (change case AgentTextChange c when identical(c.text, _documentController)) return (_documentAt ?? 0, c.start.toDouble());
    if (_agentBoxOf(change) case final box?) return (_pageOfBox(box) ?? 0, box.position.dy);
    return switch (change) {
      AgentOtherChange(target: final ImageItem image, :final page) => (page, image.position.dy),
      AgentOtherChange(:final page) => (page, 0),
      _ => (0, 0),
    };
  }

  bool _agentHas(RichInlineTextController text) => identical(text, _documentController) || _textBoxesPerPage.values.any((l) => l.any((b) => identical(b.controller, text)));

  int _compareAgentChanges(AgentChange a, AgentChange b) {
    final (p, y) = _agentPlace(a);
    final (q, z) = _agentPlace(b);
    return p != q ? p.compareTo(q) : y.compareTo(z);
  }

  /// Goes to the change that is looked at, or with [summary] to the one the step of that name made.
  void _showAgentChange({String? summary}) {
    if (summary != null) {
      final made = _agentChanges.open.where((c) => c.steps.contains(summary)).firstOrNull;
      if (made == null) return;
      _agentChanges.show(made);
    }
    final change = _agentChanges.now;
    if (change == null) return;
    if (change case AgentTextChange c when identical(c.text, _documentController)) {
      final writing = _documentEditor.currentState;
      writing != null ? writing.show(c.start, above: 120) : _readHeading(c.start);
      return;
    }
    final (page, y) = _agentPlace(change);
    if (page < 0 || page >= _pageCount) return;
    if (_infinite) {
      if (_agentBoxOf(change) case final box?) _centerCanvasOn(box.position + Offset(box.size.width / 2, 20));
    } else if (change is AgentOtherChange && change.kind == AgentChangeKind.page) {
      _jumpToPage(page);
    } else {
      _scrollTo(page, y);
    }
  }

  void _stepAgentChange(int by) {
    _agentChanges.step(by);
    _showAgentChange();
  }

  // ---- drawing them

  /// The rows of the words from [start] to [end] of [paragraph] (a paragraph or the text of a field), in its own coordinates.
  List<Rect> _agentRows(RenderBox paragraph, int start, int end) {
    final selection = TextSelection(baseOffset: start, extentOffset: end);
    final boxes = switch (paragraph) {
      RenderParagraph p => p.getBoxesForSelection(selection),
      RenderEditable e => e.getBoxesForSelection(selection),
      _ => const <TextBox>[],
    };
    final rows = <Rect>[];
    for (final box in boxes) {
      final x = box.toRect();
      if (x.width <= 0) continue;
      final at = rows.indexWhere((y) => x.center.dy >= y.top && x.center.dy <= y.bottom);
      at < 0 ? rows.add(x) : rows[at] = rows[at].expandToInclude(x);
    }
    return rows;
  }

  /// The rows of the words from [start] to [end] of the written document, in the coordinates of [over] (see also the card beside a
  /// selection); null: its page is not there.
  List<Rect>? _documentRows(int start, int end, RenderBox over) {
    final writing = _documentEditor.currentState;
    if (writing != null) return [for (final r in writing.screenRectsOf(TextRange(start: start, end: end))) Rect.fromPoints(over.globalToLocal(r.topLeft), over.globalToLocal(r.bottomRight))];
    final page = _marginSnapshot().pageRect(_marginDocPage);
    if (page == null) return null;
    final scale = _textView ? 1.0 : _pageScale;
    final (left, top, _) = _documentInsets;
    return [
      for (final (from, paragraph, at) in _readParagraphs())
        if (end > from && start < from + paragraph.text.toPlainText(includeSemanticsLabels: false).length)
          for (final r in _agentRows(paragraph, math.max(0, start - from), end - from))
            () {
              final y = _documentSheets <= 1 ? top + at + r.top : _documentY(at + r.top);
              return Rect.fromLTWH(page.left + (left + r.left) * scale, page.top + y * scale, r.width * scale, r.height * scale);
            }(),
    ];
  }

  /// The rows of the words from [start] to [end] of the text shown inside [render] (a text box), in the coordinates of [over].
  List<Rect> _fieldRows(RenderObject render, int start, int end, RenderBox over) {
    final rows = <Rect>[];
    var from = 0;
    void look(RenderObject o) {
      if (o is RenderParagraph || o is RenderEditable) {
        final length = o is RenderParagraph ? o.text.toPlainText(includeSemanticsLabels: false).length : (o as RenderEditable).plainText.length;
        if (end > from && start < from + length) {
          final box = o as RenderBox;
          rows.addAll([
            for (final r in _agentRows(box, math.max(0, start - from), math.min(length, end - from)))
              Rect.fromPoints(over.globalToLocal(box.localToGlobal(r.topLeft)), over.globalToLocal(box.localToGlobal(r.bottomRight))),
          ]);
        }
        from += length + 1;
        return;
      }
      o.visitChildren(look);
    }

    look(render);
    return rows;
  }

  /// Where a change is on the screen, in the coordinates of [over]: the rows of its words (or the thing), and how far left the line
  /// beside it goes. Null: it is not there to be seen.
  ({List<Rect> rows, double beside, bool underline})? _agentShape(AgentChange change, RenderBox over) {
    Rect local(RenderBox box, Rect r) => Rect.fromPoints(over.globalToLocal(box.localToGlobal(r.topLeft)), over.globalToLocal(box.localToGlobal(r.bottomRight)));
    if (change case AgentTextChange c) {
      final length = c.text.text.length;
      var start = c.start.clamp(0, length), end = c.end.clamp(start, length);
      // (where words went there is only the place: the letters next to it say where that is)
      final underline = end > start;
      if (!underline) {
        start = math.max(0, start - 1);
        end = math.min(length, end + 1);
      }
      if (identical(c.text, _documentController)) {
        final rows = _documentRows(start, end, over);
        if (rows == null) return null;
        final page = _marginSnapshot().pageRect(_marginDocPage);
        final scale = _textView ? 1.0 : _pageScale;
        final (left, _, _) = _documentInsets;
        if (rows.isEmpty) return null;
        final edge = page == null ? rows.map((r) => r.left).reduce(math.min) : page.left + left * scale;
        return (rows: rows, beside: edge - 16 * scale, underline: underline);
      }
    }
    final box = _agentBoxOf(change);
    if (box != null) {
      final render = _boxKeys[box.id]?.currentContext?.findRenderObject();
      if (render is! RenderBox || !render.attached || !render.hasSize) return null;
      final whole = local(render, Offset.zero & render.size);
      final rows = change is AgentTextChange && !box.inChain ? _fieldRows(render, change.start, change.end, over) : const <Rect>[];
      return rows.isEmpty ? (rows: [whole], beside: whole.left - 6, underline: change is AgentOtherChange) : (rows: rows, beside: whole.left - 6, underline: true);
    }
    if (change case AgentOtherChange o when !_infinite && o.target != null) {
      final page = _marginSnapshot().pageRect(o.page);
      if (page == null) return null;
      final scale = _pageScale;
      final bounds = switch (o.target) {
        ImageItem image => image.position & image.size,
        List<DrawingStroke> strokes => strokes.expand((s) => s.points).fold<Rect?>(null, (r, p) => r == null ? Rect.fromPoints(p, p) : r.expandToInclude(Rect.fromPoints(p, p))),
        _ => null,
      };
      if (bounds == null) return null;
      final r = Rect.fromPoints(page.topLeft + bounds.topLeft * scale, page.topLeft + bounds.bottomRight * scale);
      return (rows: [r], beside: r.left - 6, underline: false);
    }
    return null;
  }

  /// Whether the old words of [change] can stand under it on the page: they are short, and nothing is written right below.
  bool _agentRoomBelow(AgentChange change) {
    if (change is! AgentTextChange || change.before.trim().isEmpty || change.before.trim().contains('\n') || change.before.length > 90) return false;
    final rest = change.text.text.substring(change.end.clamp(0, change.text.text.length));
    return identical(change.text, _documentController) && (rest.trim().isEmpty || rest.startsWith('\n\n'));
  }

  static String _agentWords(String text) => text.replaceAll(RegExp(r'\*\*|__|~~|==|`|^#{1,6} |^\s*[-*+] ', multiLine: true), '').trim();

  Widget _agentMarks() => ListenableBuilder(
        listenable: _agentChanges,
        builder: (context, _) {
          if (_agentChanges.isEmpty || _presenting) return const SizedBox.shrink();
          return _AgentMarks(this);
        },
      );

  Widget _agentReviewBar() => ListenableBuilder(
        listenable: _agentChanges,
        builder: (context, _) {
          final change = _agentChanges.now;
          if (change == null || _presenting) return const SizedBox.shrink();
          final phone = MediaQuery.sizeOf(context).width < 600;
          final text = change is AgentTextChange ? change : null;
          // (the title and the pages have nothing on the page to mark: the bar says which it is, and takes Keep and Undo for it)
          final unmarked = change is AgentOtherChange && change.target == null;
          return ValueListenableBuilder(
            valueListenable: _penDownNote,
            // (hidden while the pen writes, but its room is kept: the page must not move under the pen)
            builder: (context, down, bar) => Visibility(visible: !down, maintainSize: true, maintainAnimation: true, maintainState: true, child: bar!),
            child: ReviewBar(
              key: const ValueKey('review-bar'),
              count: _agentChanges.open.length,
              index: _agentChanges.current,
              phone: phone,
              summary: change.summary,
              unmarked: unmarked,
              newWords: phone && text != null ? _agentWords(text.after) : '',
              oldWords: text != null && (phone || !_agentRoomBelow(text)) ? _agentWords(text.before) : '',
              onPrevious: () => _stepAgentChange(-1),
              onNext: () => _stepAgentChange(1),
              onKeep: () => _agentChanges.keep(change),
              onUndo: _agentCanUndo ? () => _undoAgentChange(change) : null,
              onKeepAll: _agentChanges.keepAll,
              onUndoAll: _agentCanUndo ? _undoAllAgentChanges : null,
            ),
          );
        },
      );
}

/// The marks over the page, and Keep and Undo beside the change that is looked at (not on a phone, where the bar has them).
class _AgentMarks extends StatefulWidget {
  final _FixedPageNoteEditorState editor;
  const _AgentMarks(this.editor);

  @override
  State<_AgentMarks> createState() => _AgentMarksState();
}

class _AgentMarksState extends State<_AgentMarks> {
  final GlobalKey _paintKey = GlobalKey();

  /// Where Keep and Undo stand; null: the change is not on screen.
  final ValueNotifier<Offset?> _chip = ValueNotifier(null);
  Offset? _wanted;

  void _place(Offset? at) {
    if (at == _wanted) return;
    _wanted = at;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _chip.value = _wanted;
    });
  }

  @override
  void dispose() {
    _chip.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.editor;
    final scheme = Theme.of(context).colorScheme;
    final texts = {for (final c in e._agentChanges.open) if (c is AgentTextChange) c.text};
    final chips = MediaQuery.sizeOf(context).width >= 600;
    return Stack(children: [
      Positioned.fill(
        child: IgnorePointer(
          child: RepaintBoundary(
            child: CustomPaint(
              key: _paintKey,
              painter: _AgentMarkPainter(this, scheme.primary, scheme.onSurfaceVariant, Theme.of(context).textTheme.bodyMedium ?? const TextStyle(), Listenable.merge([e._agentChanges, e._marginView, e._agentLaidOut, ...texts])),
            ),
          ),
        ),
      ),
      if (chips)
        ValueListenableBuilder(
          valueListenable: _chip,
          builder: (context, at, _) => at == null || e._card != null || e._activeSelectedBox != null || e._hasSelection
              ? const SizedBox.shrink()
              : Positioned(
                  left: at.dx,
                  top: at.dy,
                  child: ValueListenableBuilder(
                    valueListenable: e._penDownNote,
                    builder: (context, down, chip) => down ? const SizedBox.shrink() : chip!,
                    child: ReviewChip(
                      onKeep: () {
                        final now = e._agentChanges.now;
                        if (now != null) e._agentChanges.keep(now);
                      },
                      onUndo: e._agentCanUndo
                          ? () {
                              final now = e._agentChanges.now;
                              if (now != null) e._undoAgentChange(now);
                            }
                          : null,
                    ),
                  ),
                ),
        ),
    ]);
  }
}

class _AgentMarkPainter extends CustomPainter {
  final _AgentMarksState state;
  final Color accent, muted;
  final TextStyle words;
  _AgentMarkPainter(this.state, this.accent, this.muted, this.words, Listenable repaint) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    final e = state.widget.editor;
    final over = state._paintKey.currentContext?.findRenderObject();
    if (!e.mounted || over is! RenderBox || !over.attached) return;
    canvas.clipRect(Offset.zero & size);
    final line = Paint()
      ..color = accent
      ..strokeWidth = 1.5;
    final current = e._agentChanges.now;
    Offset? chip;
    for (final change in e._agentChanges.open) {
      final shape = e._agentShape(change, over);
      if (shape == null || shape.rows.isEmpty) continue;
      final top = shape.rows.map((r) => r.top).reduce(math.min), bottom = shape.rows.map((r) => r.bottom).reduce(math.max);
      if (bottom < 0 || top > size.height) continue;
      if (shape.underline) {
        for (final r in shape.rows) {
          canvas.drawLine(Offset(r.left, r.bottom - 0.5), Offset(r.right, r.bottom - 0.5), line);
        }
      }
      final now = identical(change, current);
      final x = math.max(2.0, shape.beside);
      canvas.drawRect(Rect.fromLTRB(x, top + 1, x + (now ? 3 : 2), bottom - 1), Paint()..color = accent);
      if (!now) continue;
      var below = bottom + 4;
      if (size.width >= 600 && change is AgentTextChange && e._agentRoomBelow(change)) {
        final old = TextPainter(
          text: TextSpan(text: _EditorAgentChanges._agentWords(change.before), style: words.copyWith(color: muted, decoration: TextDecoration.lineThrough)),
          // (as large as the words it stood among, at any zoom)
          textScaler: TextScaler.linear((shape.rows.last.height * 0.62).clamp(9.0, 20.0) / (words.fontSize ?? 14)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: math.max(40, size.width - shape.rows.last.left - 8));
        old.paint(canvas, Offset(shape.rows.map((r) => r.left).reduce(math.min), below - 2));
        below += old.height;
        old.dispose();
      }
      if (below < size.height - 40) chip = Offset((shape.rows.last.right - 60).clamp(64.0, math.max(64.0, size.width - 180)), below);
      // (never over the place being typed at)
      final caret = e._documentEditor.currentState?.caretOnScreen;
      if (chip != null && caret != null && (chip & const Size(140, 42)).overlaps(Rect.fromPoints(over.globalToLocal(caret.topLeft), over.globalToLocal(caret.bottomRight)))) chip = null;
    }
    state._place(chip);
  }

  @override
  bool shouldRepaint(_AgentMarkPainter old) => true;
}
