part of 'fixed_page_note_editor.dart';

/// Text boxes and tables: making, pasting, resizing and showing them.
extension _EditorTextBoxes on _FixedPageNoteEditorState {
  void _attachBox(TextBoxWidgetModel box) {
    box.controller.addListener(() {
      _scheduleSave();
      _echoesSoon(() => box.controller.text);
      // (the text of a chain is the text of its first frame: a change of it moves where the text is cut)
      final chain = box.chainId;
      if (chain != null) _boxes.reflow(chain);
    });
    // a new box starts empty (with only a hint): left without any text it is not worth keeping, nobody could see it to delete it
    box.focusNode.addListener(() {
      if (box.focusNode.hasFocus) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || box.focusNode.hasFocus || _activeSelectedBox?.id == box.id || box.controller.text.isNotEmpty || box.inChain || _inGutter(box)) return;
        if (_pageOfBox(box) != null) _deleteTextBox(box);
      });
    });
  }

  /// Counts the clicks of a mouse in about the same place, quick after each other;
  /// true on the third, which makes a text box. (A double click selects a word
  /// and a triple click a paragraph, so it takes three to mean "a box here".)
  /// Touch and pen are not counted: they keep the double tap and the long press. (The clicks are timed by when the pointer came
  /// down, not by when it was handled: a busy device would else take quick clicks for slow ones.)
  bool _tripleClick(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.mouse || (e.buttons & kPrimaryMouseButton) == 0) return false;
    return _boxes.click(e.localPosition, DateTime.fromMicrosecondsSinceEpoch(e.timeStamp.inMicroseconds));
  }

  // ---- pasting (the keys that ask for it are in editor_shortcuts.dart)

  /// Ctrl+V (Cmd+V): a picture on the clipboard becomes a picture on the page on
  /// screen, text becomes a text box there. While a text is being edited the
  /// paste belongs to that text instead.
  Future<void> _paste({bool onlyPicture = false}) async {
    final content = await (widget.readClipboard ?? () => readSystemClipboard(onProblem: _clipboardProblem))();
    if (!mounted) return;
    // with text on the clipboard too (copied from a web page), the field's own paste is the one
    if (onlyPicture && (content.text ?? '').trim().isNotEmpty) return;
    var bytes = content.image;
    var jpeg = false;
    if (bytes == null) {
      for (final path in content.files) {
        final lower = path.toLowerCase();
        if (!['.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp'].any(lower.endsWith)) continue;
        final file = File(path);
        if (!await file.exists()) continue; // (on a phone these are not paths)
        bytes = await file.readAsBytes();
        jpeg = lower.endsWith('.jpg') || lower.endsWith('.jpeg');
        break;
      }
    }
    if (bytes != null && bytes.isNotEmpty) {
      try {
        await _placeImage(bytes, isPng: !jpeg && _looksLikePng(bytes), isJpeg: jpeg);
        return;
      } catch (e) {
        debugPrint('pasting a picture failed: $e');
        _clipboardProblem(tr('The picture could not be added: {error}', {'error': userMessage(e)}));
      }
    }
    final text = content.text;
    if (!onlyPicture && text != null && text.trim().isNotEmpty) {
      final (page, scrolled) = _visiblePage();
      _addTextBoxAt(page, Offset(_visibleLeft + 40, scrolled + 40), initialText: text.trim());
    }
  }

  /// Says why pasting did nothing, instead of failing silently.
  void _clipboardProblem(String problem) {
    if (!mounted || problem == _lastClipboardProblem) return;
    _lastClipboardProblem = problem;
    Future<void>.delayed(const Duration(seconds: 30), () => _lastClipboardProblem = null);
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(problem), duration: const Duration(seconds: 8)));
  }

  /// A new text box at the top of the page on screen: the button for it in the top bar.
  void _addTextBoxHere() {
    final (page, scrolled) = _visiblePage();
    _addTextBoxAt(page, Offset(_visibleLeft + 40, scrolled + 40));
  }

  /// Asks for a size and puts a table there: into the text of the document being
  /// written, else onto the page on screen as an element of its own.
  Future<void> _insertTable() async {
    final size = await askTableSize(context);
    if (size == null || !mounted) return;
    if (_mode == CanvasInteractionMode.document) {
      _documentController.value = insertTable(_documentController.value, size.$1, size.$2);
      setState(() {}); // the preview shows it
      return;
    }
    final (page, scrolled) = _visiblePage();
    _addTextBoxAt(page, Offset(_visibleLeft + 40, scrolled + 40), initialText: emptyTable(size.$1, size.$2), width: 120.0 * size.$2.clamp(2, 5));
  }

  /// The tap or click that makes a text box ends a moment later: that end must not let go of the new box again.
  bool get _boxJustMade => DateTime.now().difference(_boxMadeAt) < const Duration(milliseconds: 600);

  void _addTextBoxAt(
    int pageIndex,
    Offset localPosition, {
    String initialText = '',
    String? id,
    double width = 260,
  }) {
    if (!_drawingLayer.editable) {
      _layerBlocked(); // (a box on a hidden or locked layer could not be reached)
      return;
    }
    setState(() {
      final newBox = TextBoxWidgetModel(
        id: id ?? DateTime.now().millisecondsSinceEpoch.toString(),
        position: Offset(
          localPosition.dx.clamp(0.0, math.max(0.0, _paperWidth - width)),
          localPosition.dy.clamp(
            0.0,
            math.max(0.0, _heightOf(pageIndex) - 120),
          ),
        ),
        initialText: initialText,
        size: Size(width, 0),
        author: _authorship.current,
        layer: _drawingLayer.id,
      );
      _attachBox(newBox);
      _textBoxesPerPage.putIfAbsent(pageIndex, () => []).add(newBox);
      // a comment's box is beside the page, in its own card: it has no tools above it to select it for
      _activeSelectedBox = _inGutter(newBox) ? null : newBox;
      _boxMadeAt = DateTime.now();
      newBox.focusNode.requestFocus();
    });
  }

  /// The height of [box] as the editor shows it, or null if it is not on screen
  /// (or being edited, when it is a little taller than it will be).
  double? _shownHeight(TextBoxWidgetModel box) {
    if (_activeSelectedBox?.id == box.id) return null;
    return _laidOutHeight(box);
  }

  void _resizeBox(TextBoxWidgetModel box, Offset delta) {
    final shown = _laidOutHeight(box) ?? box.size.height;
    final height = (_resizeFrom ?? shown) + delta.dy;
    _resizeFrom = height;
    // (no build of the editor: the boxes listen to the controller and the lines that join boxes are painted again)
    box.size = Size(
      (box.size.width + delta.dx).clamp(_minBoxWidth, math.max(_minBoxWidth, _paperWidth - box.position.dx)),
      math.max(0.0, height),
    );
    if (box.chainId != null) _boxes.reflow(box.chainId!); // (the text is cut again for the new size)
    _boxes.resized();
    _inkTick.value++;
    _scheduleSave();
  }

  Widget _buildFloatingTextBox(TextBoxWidgetModel box) {
    final isSelected = _activeSelectedBox?.id == box.id;
    final layer = _layers.byId(box.layer);
    if (!layer.visible) return SizedBox.shrink(key: ValueKey('floating-box-${box.id}')); // (a hidden layer shows nothing)

    return Positioned(
      // (by the box: boxes come and go in the list of what the page shows, and a box must not be taken for the one that stood in
      // its place - its text field, with the key of its own, would be moved to another place in the tree and its accessibility node
      // with it, which Flutter's checks of the semantics tree do not stand)
      key: ValueKey('floating-box-${box.id}'),
      left: box.position.dx,
      top: box.position.dy,
      // (with the connector tool the pen draws over the boxes, from one to the other, instead of moving them; a locked layer's boxes
      // are only to be seen)
      child: Opacity(
        opacity: layer.opacity,
        child: IgnorePointer(
        // (in draw mode the pen draws over a box - a table too - that lies on a layer below the one it draws on, as the layers say; on
        // its own layer a box is still moved by a drag, and a selected one always takes its touches)
        ignoring: _connecting || layer.locked || (_mode == CanvasInteractionMode.draw && !isSelected && _layers.indexOf(_drawingLayer.id) > _layers.indexOf(box.layer)),
        child: ElementDragDetector(
        onTap: () => setState(() {
          // Shift adds the box to what is selected (or takes it out); on the box that is being edited and nothing else it is the
          // text's own, which extends its selection
          final page = _pageOfBox(box);
          if (_addingToSelection && page != null && !(isSelected && !_hasSelection && _selectedImage == null)) {
            _toggleInSelection(page, box: box);
            return;
          }
          _activeSelectedBox = box;
          box.focusNode.requestFocus();
        }),
        onDragStart: (global) {
          // a box in a group is pulled with the rest of the group
          if (!_groupBoxes.contains(box) && !_selectGroupOf(box: box)) return _startDrag(box, box.position, global);
          setState(() {});
          _startStrokeDrag(global);
        },
        child: Stack(
          children: [
            _floatingTextBoxBody(box, isSelected),
            if (isSelected)
              // pull the corner to make the box wider or taller
              Positioned(
                right: 0,
                bottom: 0,
                child: ElementDragDetector(
                  key: ValueKey('resize-box-${box.id}'),
                  onDragUpdate: (delta) => _resizeBox(box, delta),
                  onDragEnd: () {
                    _resizeFrom = null;
                    setState(() {}); // (what else shows the box's size is built once, at the end)
                    _splitIfPastPageEnd(box); // (pulled past the end of the page: the text goes on on the next one)
                  },
                  child: MouseRegion(
                    cursor: SystemMouseCursors.resizeDownRight,
                    child: SizedBox(
                      width: 26,
                      height: 26,
                      child: Align(
                        alignment: Alignment.bottomRight,
                        child: Padding(
                          padding: const EdgeInsets.all(3),
                          child: Icon(Symbols.south_east_rounded, size: 16, color: Theme.of(context).colorScheme.primary),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        ),
        ),
      ),
    );
  }

  Widget _floatingTextBoxBody(TextBoxWidgetModel box, bool isSelected) {
    final card = _boardCardBody(box, isSelected);
    if (card != null) return card;
    // a frame of a text that runs on from page to page shows (and is edited through) its own part of the text
    final chained = box.inChain;
    final cut = chained && !_isLastFrame(box); // (a frame with another after it is as tall as it was made; the last one grows)
    final text = chained ? box.slice : box.controller;
    if (chained && isSelected) _boxes.followSlice(box);
    if (isSelected) {
      text.useSpelling(widget.spell); // (the lines under misspelled words show while it is edited)
      text.layoutWidth = LiveMarkdownView.textWidth(box.size.width - 16); // (what a table in the text is laid out to)
    }
    return ListenableBuilder(
      listenable: _boxes,
      builder: (context, _) {
        return Container(
          key: _boxKeys.putIfAbsent(box.id, () => GlobalKey()),
          width: box.size.width,
          constraints: cut ? BoxConstraints.tightFor(height: box.size.height) : BoxConstraints(minHeight: box.size.height),
          clipBehavior: cut ? Clip.hardEdge : Clip.none,
          padding: const EdgeInsets.all(boxPadding),
          decoration: BoxDecoration(
            color: box.style.fill,
            borderRadius: BorderRadius.circular(box.style.radius),
            // a box without a border still shows a thin one while it is selected
            border: isSelected
                ? Border.all(color: Theme.of(context).colorScheme.primary, width: math.max(2.0, box.style.borderWidth))
                : _boxFound(box.id) > 0
                    ? Border.all(color: _boxFound(box.id) == 2 ? const Color(0xFFFF9800) : const Color(0xFFFFEB3B), width: 3)
                    : (box.style.borderWidth > 0
                    ? Border.all(color: box.style.borderColor, width: box.style.borderWidth)
                    : null),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.2),
                      blurRadius: 8,
                    ),
                  ]
                : [],
          ),
          child: _CutOff(
            cut: cut,
            child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isSelected && !chained)
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Icon(
                      Symbols.drag_indicator_rounded,
                      size: 16,
                      color: Colors.grey.shade600,
                    ),
                    Text(
                      '${box.fontSize.toInt()}pt',
                      style: TextStyle(
                        fontSize: 10,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
              // selected = editing, otherwise reading: the one live renderer draws the Markdown in both (the marks show only around the caret)
              if (isSelected && isTableText(text.text))
                TableEditor(source: text, fontSize: box.fontSize, textColor: box.style.textColor)
              else if (isSelected)
                SpellTapRegion(
                  controller: text,
                  service: widget.spell,
                  // (the keys of the written document: bold, italic, underline, headings, lists, Tab)
                  child: CallbackShortcuts(
                  bindings: writingShortcuts(text),
                  child: TextField(
                  controller: text,
                  // (a frame of a chain is undone by the note's own undo, which knows the whole text)
                  undoController: chained ? null : box.undoHistory,
                  focusNode: box.focusNode,
                  autofocus: true,
                  maxLines: null,
                  contextMenuBuilder: (context, state) => _calculateMenu(_MenuOn.field(state), text),
                  selectionControls: selectionControlsAtZoom(() => _pageScale),
                  onTap: () => setState(() => _activeSelectedBox = box),
                  // (the style the read view has, so that a box does not change as it is picked up)
                  style: documentTextStyle(box.fontSize, color: box.style.textColor),
                  cursorColor: box.style.textColor,
                  decoration: InputDecoration(
                    hintText: tr('Type text...'),
                    filled: false, border: InputBorder.none,
                    isDense: true,
                    contentPadding: EdgeInsets.zero,
                  ),
                  ),
                  ),
                )
              else
                ListenableBuilder(
                  listenable: text,
                  builder: (_, _) => MarkdownView(
                    controller: text,
                    fontSize: box.fontSize,
                    onLink: _openLink,
                    onCitation: (run) => _editCitation(text, run),
                    textColor: box.style.textColor,
                  ),
                ),
            ],
          ),
          ),
        );
      },
    );
  }
}

/// Lays out [child] as tall as it is and cuts it off at the box's own height when [cut]: a frame of a text that runs on from page to
/// page shows no more than it holds (the rest is in the frame after it).
class _CutOff extends StatelessWidget {
  final bool cut;
  final Widget child;
  const _CutOff({required this.cut, required this.child});

  @override
  Widget build(BuildContext context) =>
      cut ? ClipRect(child: OverflowBox(alignment: AlignmentDirectional.topStart, minHeight: 0, maxHeight: double.infinity, child: child)) : child;
}
