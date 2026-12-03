part of 'fixed_page_note_editor.dart';

/// Text boxes that run on from page to page: making a chain of frames, deleting a frame, and following the caret into the next frame.
/// The text of a chain, where it is cut and how it is kept are in `text_chain.dart` and `TextBoxController`.
extension _EditorTextChains on _FixedPageNoteEditorState {
  /// Whether [box] can run on to the next page: it is on a page of a notebook or a PDF (not a canvas, where there are no pages), and
  /// it is text (not a table, not a card of a board, not a comment's box).
  bool _mayChain(TextBoxWidgetModel box) {
    if (_infinite || _isBoard || _inGutter(box)) return false;
    final page = _pageOfBox(box);
    if (page == null || _isDocumentPage(page)) return false;
    final text = box.text;
    return noteCardId(text) == null && !isTableText(text);
  }

  /// Whether [box] is the last frame of its chain, or alone (a frame that has another after it already continues there).
  bool _isLastFrame(TextBoxWidgetModel box) {
    final id = box.chainId;
    return id == null || identical(chainFrames(_textBoxesPerPage, id).last, box);
  }

  /// Makes the text of [box] run on to the next page: the box keeps the height it has (at most to the page's end) and a box after it,
  /// on the next page, takes what does not fit. Makes the next page when there is none (in a PDF; a notebook always has one after the
  /// page that has something on it). [fill]: the box is to reach the page's end (it was pulled past it); [overshoot] is how far past.
  Future<void> _continueOnNextPage(TextBoxWidgetModel box, {bool fill = false, double overshoot = 0}) async {
    if (!_mayChain(box) || !_isLastFrame(box)) return;
    final page = _pageOfBox(box)!;
    final next = page + 1;
    if (!_isBlank && next >= _pageCount) {
      if (!_canShapePages) {
        _clipboardProblem(tr('There is no page after this one to continue the text on.'));
        return;
      }
      await _insertPage(_pageCount);
      if (!mounted || _pageOfBox(box) != page) return;
    }
    _flushMeta(); // (what was typed before is a step of its own)
    final pageHeight = _heightOf(page);
    final room = math.max(48.0, pageHeight - box.position.dy);
    final shown = _laidOutHeight(box) ?? box.size.height;
    final own = fill ? room : math.min(room, math.max(box.size.height, shown));
    final id = box.chainId ?? 'chain-${box.id}';
    final order = box.chainId == null ? 0 : box.chainOrder;
    final nextTop = math.min(_marginTop, math.max(0.0, _heightOf(next) - 120));
    final content = math.max(120.0, _heightOf(next) - nextTop - _marginBottom);
    final height = (overshoot >= 80 ? overshoot : math.max(160.0, shown - own)).clamp(120.0, content);
    final frame = TextBoxWidgetModel(
      id: '${box.id}-c${order + 1}-${DateTime.now().microsecondsSinceEpoch}',
      position: Offset(box.position.dx, nextTop),
      size: Size(box.size.width, height),
      fontSize: box.fontSize,
      style: box.style,
      author: _authorship.current,
      layer: box.layer,
      chainId: id,
      chainOrder: order + 1,
    );
    _attachBox(frame);
    setState(() {
      for (final f in chainFrames(_textBoxesPerPage, id)) {
        if (f.chainOrder > order) f.chainOrder++;
      }
      box
        ..chainId = id
        ..chainOrder = order
        ..size = Size(box.size.width, own);
      frame.chainOrder = order + 1;
      _textBoxesPerPage.putIfAbsent(next, () => []).add(frame);
      _boxes.reflow(id);
    });
    _scheduleSave();
  }

  /// A box was pulled bigger: if its bottom edge is past the end of its page, it is split into a pair of frames there; a frame that has
  /// a next one is held to the page instead.
  void _splitIfPastPageEnd(TextBoxWidgetModel box) {
    final page = _pageOfBox(box);
    if (page == null || _infinite) return;
    final height = math.max(box.size.height, _laidOutHeight(box) ?? 0);
    final bottom = box.position.dy + height;
    final end = _heightOf(page);
    if (bottom <= end + 1) return;
    if (!_isLastFrame(box)) {
      setState(() => box.size = Size(box.size.width, math.max(48.0, end - box.position.dy)));
      if (box.chainId != null) _boxes.reflow(box.chainId!);
      return;
    }
    unawaited(_continueOnNextPage(box, fill: true, overshoot: bottom - end));
  }

  /// Takes [box] out of its chain when it is deleted: the frames after it are counted again and its text flows into the next one. Deleting
  /// the first frame makes the next one the first (the whole text moves into it); a chain left with one frame is a plain box again.
  /// False when [box] is in no chain (the caller deletes it as any box).
  bool _deleteChainFrame(TextBoxWidgetModel box) {
    final id = box.chainId;
    if (id == null) return false;
    final frames = chainFrames(_textBoxesPerPage, id);
    if (frames.length < 2) {
      box.chainId = null;
      box.chainOrder = 0;
      _boxes.layouts.remove(id);
      return false;
    }
    final text = frames.first.controller.text;
    final spans = [for (final a in frames.first.controller.attributes) a.copy()];
    final wasFirst = identical(frames.first, box);
    for (final list in _textBoxesPerPage.values) {
      list.remove(box);
    }
    final rest = chainFrames(_textBoxesPerPage, id);
    for (var i = 0; i < rest.length; i++) {
      rest[i].chainOrder = i;
    }
    if (wasFirst) {
      // (set last, with the chain in order: the text then flows through the frames that are left)
      final head = rest.first;
      head.controller.attributes
        ..clear()
        ..addAll(spans);
      head.controller.value = TextEditingValue(text: text, selection: const TextSelection.collapsed(offset: 0));
    }
    if (rest.length == 1) {
      rest.first
        ..chainId = null
        ..chainOrder = 0;
      _boxes.layouts.remove(id);
    } else {
      _boxes.layouts.remove(id);
      _boxes.reflow(id);
    }
    return true;
  }

  /// The text a person types flowed into [frame]: the caret goes there, at [offset] of the frame's part.
  void _caretToFrame(TextBoxWidgetModel frame, int offset) {
    if (!mounted) return;
    frame.slice.selection = TextSelection.collapsed(offset: offset.clamp(0, frame.slice.text.length));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pageOfBox(frame) == null) return;
      setState(() => _activeSelectedBox = frame);
      frame.focusNode.requestFocus();
    });
  }
}
