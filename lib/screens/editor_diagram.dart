part of 'fixed_page_note_editor.dart';

/// Mind maps and flowcharts: a text becomes boxes (text boxes) and lines (strokes) on the page in view, as one step to take back.
extension _EditorDiagram on _FixedPageNoteEditorState {
  /// The prompt that asks the assistant for an outline of [text], which [parseOutline] reads.
  static AiPrompt _outlinePrompt(String text) => AiTask.mindMap.template.fill({'text': text},
      format: 'Answer with a nested bullet list only: "- " for each entry, two spaces of indentation for each level, at most three '
          'levels, at most seven entries at the top level and a few words for each entry. No introduction.');

  Future<void> _insertDiagram() async {
    final ai = widget.ai;
    final title = _titleController.text.trim();
    final selected = _currentSelectedText?.trim() ?? '';
    final request = await askDiagram(
      context,
      initial: selected.contains('\n') || selected.contains('->') ? selected : '',
      rootTitle: title,
      draft: ai == null || ai.provider?.state != ProviderState.ready
          ? null
          : () async {
              final index = await _documentIndex();
              var all = index.chunks.map((c) => c.text).join('\n').trim();
              if (all.length > ai.contextChars) all = all.substring(0, ai.contextChars);
              if (all.isEmpty) throw StateError(tr('There is nothing in the note to make an outline of yet.'));
              return ai.generate(_outlinePrompt(all), maxTokens: 500);
            },
    );
    if (request == null || !mounted) return;
    final DiagramLayout made;
    if (request.mode == DiagramMode.simple) {
      final diagram = parseDiagram(request.text, rootTitle: title);
      if (diagram.isEmpty) return;
      made = layoutDiagram(diagram);
    } else {
      // (a state diagram, a tree or a graph)
      final advanced = buildAdvanced(request.mode, request.text, options: request.options);
      if (advanced.isEmpty) return;
      made = advanced.layout;
    }
    _placeDiagram(made, source: DiagramSource(request.mode, request.text, options: request.options, rootTitle: title));
  }

  /// The group of the diagram that anything in the selection belongs to, or null if the selection is no diagram's.
  String? _selectedDiagramGroup() {
    for (final g in [for (final s in _selection) s.group, for (final b in [..._groupBoxes, ?_activeSelectedBox]) b.group]) {
      if (DiagramSource.keyOf(g) != null) return g;
    }
    return null;
  }

  /// The text the diagram of [group] was made from: inside the group id (older notes) or in the note's store; null if it is not there (a
  /// note that came from another device before its text did).
  Future<DiagramSource?> _diagramSource(String group) async {
    final inside = DiagramSource.fromGroupId(group);
    if (inside != null) return inside;
    final key = DiagramSource.keyOf(group);
    if (key == null) return null;
    final row = await widget.repository.ai.get(widget.noteId, DiagramSource.kind, key);
    return row == null ? null : DiagramSource.fromJson(row.content);
  }

  /// Keeps [source] with the note under the group [group] (written by hand: the person's, so that the sync carries it).
  Future<void> _keepDiagramSource(String group, DiagramSource source) async {
    final key = DiagramSource.keyOf(group);
    if (key == null) return;
    await widget.repository.keepAi(NoteAiRow(noteId: widget.noteId, kind: DiagramSource.kind, key: key, content: source.toJson(), model: NoteAiRow.handModel, createdAt: DateTime.now()));
    await _adoptStamp();
  }

  /// Opens the text the selected diagram was made from, and makes the diagram again from what it is changed to, where the old one was,
  /// as one step to take back. (Whatever was changed by hand on the old diagram is not kept: it is made again from its text.) The new
  /// diagram is a new group with its own row of text, so that taking the step back finds the old text for the old diagram.
  Future<void> _editDiagram() async {
    final group = _selectedDiagramGroup();
    if (group == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final source = await _diagramSource(group);
    if (!mounted) return;
    if (source == null) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('The text of this diagram is not on this device (yet).'))));
      return;
    }
    final page = _selection.isNotEmpty ? _selectedStrokePage : (_activeSelectedBox != null ? _pageOfBox(_activeSelectedBox!) : _groupBoxes.isNotEmpty ? _pageOfBox(_groupBoxes.first) : null);
    if (page == null) return;
    final oldStrokes = [for (final s in _strokesPerPage[page] ?? const <DrawingStroke>[]) if (s.group == group) s];
    final oldBoxes = [for (final b in _textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[]) if (b.group == group) b];
    if (oldStrokes.any((s) => !_layers.editable(s)) || oldBoxes.any((b) => !_boxEditable(b))) return;
    final request = await askDiagram(context, initial: source.text, mode: source.mode, options: source.options, rootTitle: source.rootTitle);
    if (request == null || !mounted) return;
    final DiagramLayout made;
    if (request.mode == DiagramMode.simple) {
      final diagram = parseDiagram(request.text, rootTitle: source.rootTitle);
      if (diagram.isEmpty) return;
      made = layoutDiagram(diagram);
    } else {
      final advanced = buildAdvanced(request.mode, request.text, options: request.options);
      if (advanced.isEmpty) return;
      made = advanced.layout;
    }
    // the new diagram starts where the top left of the old one was
    var left = double.infinity, top = double.infinity;
    for (final b in oldBoxes) {
      left = math.min(left, b.position.dx);
      top = math.min(top, b.position.dy);
    }
    for (final st in oldStrokes) {
      for (final pt in st.points) {
        left = math.min(left, pt.dx);
        top = math.min(top, pt.dy);
      }
    }
    _placeDiagram(
      made,
      source: DiagramSource(request.mode, request.text, options: request.options, rootTitle: source.rootTitle),
      replacing: oldStrokes,
      replacingBoxes: oldBoxes,
      replacingPage: page,
      topLeft: left.isFinite && top.isFinite ? Offset(left, top) : null,
    );
  }

  /// Reads the circles and lines of the selected drawing as a state diagram, a tree or a graph, shows what was made of it in the diagram
  /// dialog (the names are the handwriting model's reading, which can be put right there) and, when it is accepted, puts the clean diagram in
  /// place of the drawing, as one step to take back.
  Future<void> _diagramFromDrawing() async {
    final drawn = List.of(_selection);
    final page = _selectedStrokePage;
    if (drawn.length < 3) return;
    final messenger = ScaffoldMessenger.of(context);
    // (the formula reader: it reads a letter, a digit or a short name far better than the text reader, which takes everything for words)
    final reader = widget.math;
    final canRead = reader != null && reader.status == HandwritingStatus.installed;
    final reading = await readInkDiagram(drawn, (strokes) {
      if (!canRead) throw StateError('no formula model');
      return reader.recognize(strokes);
    });
    if (!mounted) return;
    if (reading.isEmpty) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('No circles joined by lines were found in the selection.'))));
      return;
    }
    final notes = [
      tr('Read from your drawing: {nodes} circles, {edges} lines. Check the names, then put it on the page; your drawing is replaced.', {'nodes': reading.nodes, 'edges': reading.edges}),
      if (!canRead) tr('The formula reader is not installed, so the circles are numbered: rename them here.'),
      for (final (text, params) in reading.notes) tr(text, params),
    ].join('\n');
    final request = await askDiagram(context, initial: reading.text, mode: reading.mode, note: notes, rootTitle: _titleController.text.trim());
    if (request == null || !mounted || request.mode == DiagramMode.simple) return;
    final advanced = buildAdvanced(request.mode, request.text, options: request.options);
    if (advanced.isEmpty) return;
    _placeDiagram(advanced.layout, replacing: drawn, replacingPage: page, source: DiagramSource(request.mode, request.text, options: request.options));
  }

  /// Puts [made] on the page in view (or, with [replacing], where the drawing it was read from was, which it takes the place of), all of
  /// it selected, as one step to take back.
  ///
  /// [source] is what it was made from: it is kept with the items (they are made one group that holds it) so that "Edit diagram" can open it
  /// again. [replacingBoxes] and [topLeft] are for making a diagram again from its text: the old boxes go too, and the new one starts at [topLeft].
  void _placeDiagram(DiagramLayout made, {List<DrawingStroke>? replacing, int? replacingPage, DiagramSource? source, List<TextBoxWidgetModel> replacingBoxes = const [], Offset? topLeft}) {
    final (visiblePage, visibleScrolled) = _visiblePage();
    final page = replacing == null ? visiblePage : replacingPage!;
    final scrolled = replacing == null ? visibleScrolled : 0.0;
    final gone = <(int, DrawingStroke)>[];
    Rect? over;
    if (replacing != null) {
      for (final st in replacing) {
        final b = strokeBounds(st);
        over = over == null ? b : over.expandToInclude(b);
      }
    }
    final room = math.max(200.0, _paperWidth - 80);
    var layout = made.fitted(room);
    // a diagram taller than the page is made smaller still
    final tall = _infinite ? double.infinity : math.max(200.0, _heightOf(page) - 80);
    if (layout.size.height > tall) layout = layout.fitted(math.max(100.0, layout.size.width * tall / layout.size.height), minScale: 0.3);
    final origin = Offset(
      math.max(0.0, _visibleLeft + (_paperWidth - layout.size.width) / 2).clamp(0.0, math.max(0.0, _paperWidth - layout.size.width)),
      _infinite ? scrolled + 40 : math.min(scrolled + 40, math.max(0.0, _heightOf(page) - layout.size.height - 20)),
    );
    // (over the drawing it was read from: in the middle of it)
    final at = topLeft != null
        ? Offset(topLeft.dx.clamp(0.0, math.max(0.0, _paperWidth - layout.size.width)), _infinite ? math.max(0.0, topLeft.dy) : topLeft.dy.clamp(0.0, math.max(0.0, _heightOf(page) - layout.size.height)))
        : over == null
        ? origin
        : Offset(
            (over.center.dx - layout.size.width / 2).clamp(0.0, math.max(0.0, _paperWidth - layout.size.width)),
            _infinite ? math.max(0.0, over.center.dy - layout.size.height / 2) : (over.center.dy - layout.size.height / 2).clamp(0.0, math.max(0.0, _heightOf(page) - layout.size.height)),
          );

    final placed = placeLayout(layout, at, author: _authorship.current, layer: _placeLayer);
    final boxes = placed.boxes, strokes = placed.strokes;
    if (source != null) {
      final group = DiagramSource.newGroupId();
      unawaited(_keepDiagramSource(group, source));
      for (final b in boxes) {
        b.group = group;
      }
      for (final st in strokes) {
        st.group = group;
      }
    }
    final goneBoxes = <(int, TextBoxWidgetModel)>[];
    for (final b in boxes) {
      _attachBox(b);
    }
    setState(() {
      final list = _strokesPerPage.putIfAbsent(page, () => []);
      if (replacing != null) {
        for (var i = 0; i < list.length; i++) {
          if (replacing.contains(list[i])) gone.add((i, list[i]));
        }
        list.removeWhere(replacing.contains);
      }
      final boxList = _textBoxesPerPage.putIfAbsent(page, () => []);
      for (var i = 0; i < boxList.length; i++) {
        if (replacingBoxes.contains(boxList[i])) goneBoxes.add((i, boxList[i]));
      }
      boxList.removeWhere(replacingBoxes.contains);
      list.addAll(strokes);
      _textBoxesPerPage.putIfAbsent(page, () => []).addAll(boxes);
      // all of it is selected, so that it can be moved as one
      _selection = strokes;
      _groupBoxes = boxes;
      _selectedStrokePage = page;
      _activeSelectedBox = null;
      _selectedImage = null;
      _undoStack.push(UndoStep(
        () {
          for (final s in strokes) {
            _strokesPerPage[page]?.remove(s);
          }
          for (final b in boxes) {
            _textBoxesPerPage[page]?.remove(b);
          }
          for (final (i, b) in goneBoxes) {
            final l = _textBoxesPerPage.putIfAbsent(page, () => []);
            l.insert(math.min(i, l.length), b);
          }
          // (the drawing comes back where it was in the order of the strokes)
          for (final (i, st) in gone) {
            final l = _strokesPerPage.putIfAbsent(page, () => []);
            l.insert(math.min(i, l.length), st);
          }
          _clearSelection();
        },
        () {
          _strokesPerPage[page]?.removeWhere(replacing?.contains ?? (_) => false);
          _textBoxesPerPage[page]?.removeWhere(replacingBoxes.contains);
          _strokesPerPage.putIfAbsent(page, () => []).addAll(strokes);
          _textBoxesPerPage.putIfAbsent(page, () => []).addAll(boxes);
        },
      ));
    });
    _scheduleSave();
  }
}
