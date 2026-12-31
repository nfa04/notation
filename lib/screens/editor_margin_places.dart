part of 'fixed_page_note_editor.dart';

/// Where marks stand that are not beside handwriting: at a block of the written document (see [DocBlock]; the margin asks the document's
/// layout for the place), and the question marks written with the pen, with what a tap on one asks about.
extension _EditorMarginPlaces on _FixedPageNoteEditorState {
  bool get _questionMarksOn => widget.stylus?.questionMark ?? false;

  /// The page the written document is on (the first, where there is no other).
  int get _marginDocPage => _documentAt ?? 0;

  /// The strokes a question mark is looked for in: those that are shown (none on an infinite canvas, which has no margin).
  Map<int, Iterable<DrawingStroke>> _questionStrokes() {
    if (_infinite) return const {};
    final hidden = {for (var i = 0; i < _layers.layers.length; i++) if (!_layers.isShown(i)) _layers.layers[i].id};
    return {for (final e in _strokesPerPage.entries) e.key: hidden.isEmpty ? e.value : e.value.where((s) => !hidden.contains(s.layer))};
  }

  // ---- the blocks of the written document

  /// The insets of the text on the sheet as it is shown: the page's margins, or those of the phone's text view.
  (double, double, double) get _documentInsets => _textView ? (16, 12, _margin.prefs.hidden ? 16 : 30) : (_marginLeft, _marginTop, _marginRight);

  /// The place in the text of [block]; null: it is not in the document (any more).
  int? _docOffsetOf(DocBlock block) {
    final text = _documentController.text;
    if (block.offset != null) return block.offset! <= text.length ? block.offset : null;
    if (!identical(text, _docAnchorsOf)) {
      _docAnchorsOf = text;
      _docAnchors.clear();
    }
    return _docAnchors.putIfAbsent(block.anchor!, () => offsetOfFragment(text, '^${block.anchor}'));
  }

  /// Where the line of the text at [offset] is, down from the top of the sheet (of the first one), and how tall it is: by the block
  /// editor while the text is written, by the pieces it is shown in while it is read; null: it cannot be told yet.
  ({double top, double height})? _docPlaceAt(int offset) {
    final top = _documentInsets.$2;
    final writing = _documentEditor.currentState;
    if (writing != null) {
      final place = writing.placeOf(offset);
      return place == null ? null : (top: top + place.top, height: place.height);
    }
    final y = _readTextY(offset);
    if (y == null) return null;
    return (top: _documentSheets <= 1 ? top + y : _documentY(y), height: DocumentSheet.fontSize * 1.5);
  }

  /// The place in the text that is shown at [y] down from the top of the sheet; null: it cannot be told.
  int? _docOffsetAtY(double y) {
    final top = _documentInsets.$2;
    final writing = _documentEditor.currentState;
    if (writing != null) return writing.offsetAtHeight(y - top);
    var inText = y - top;
    if (_documentSheets > 1) {
      final step = basePageHeight + _FixedPageNoteEditorState._sheetGap;
      final sheet = math.max(0, (y / step).floor()).clamp(0, _docBreaks.length);
      inText = (sheet == 0 ? 0.0 : _docBreaks[sheet - 1]) + (y - sheet * step - top);
    }
    var found = 0;
    for (final (from, paragraph, at) in _readParagraphs()) {
      if (at > inText) break;
      found = from + paragraph.getPositionForOffset(Offset(0, inText - at)).offset;
    }
    return found;
  }

  /// Where [block] is on the screen, on the sheet [page] (which is where the document is shown); null: it is not there.
  Rect? _docBlockRect(DocBlock block, Rect page) {
    final offset = _docOffsetOf(block);
    final place = offset == null ? null : _docPlaceAt(offset);
    if (place == null) return null;
    final (left, _, right) = _documentInsets;
    final scale = _textView ? 1.0 : _pageScale;
    final width = _textView ? _viewportW : _paperWidth;
    return Rect.fromLTWH(page.left + left * scale, page.top + place.top * scale, (width - left - right) * scale, place.height * scale);
  }

  /// The lines of the document were laid out: the margin is drawn again when a block it has a mark at has moved.
  void _documentLaidOut() {
    if (!_agentChanges.isEmpty) _agentLaidOut.value++; // (the marks under what the assistant changed follow the lines)
    final anchored = [for (final m in _margin.marks) ?m.docBlock];
    if (anchored.isEmpty) return;
    final now = Object.hashAll([for (final b in anchored) switch (_docOffsetOf(b)) { final at? => _docPlaceAt(at), null => null }]);
    if (now == _docPlacesSeen) return;
    _docPlacesSeen = now;
    _docPlaces.value++;
  }

  // ---- the question marks

  Future<void> _askAboutQuestion(QuestionMark mark, int page) async {
    if (!_canAskAi) {
      _showAdded(tr('To ask about it, set up the AI in the settings.'));
      return;
    }
    final reading = await _besideQuestion(mark, page);
    if (reading != null && mounted) await _askAbout(reading);
  }

  /// What stands beside [mark] on [page]: the nearest block of handwriting, text box, block of the written document or paragraph of the
  /// PDF. Null when there is nothing, or nothing that can be read (which is said).
  Future<SelectionReading?> _besideQuestion(QuestionMark mark, int page) async {
    final at = mark.bounds.center;
    final reach = math.max(60.0, mark.bounds.height * 2);
    ({double far, Future<SelectionReading?> Function() read})? best;
    void offer(Rect r, Future<SelectionReading?> Function() read) {
      final down = math.max(0.0, math.max(r.top - at.dy, at.dy - r.bottom));
      if (down > reach) return;
      final along = math.max(0.0, math.max(r.left - mark.bounds.right, mark.bounds.left - r.right));
      final far = down * 3 + along;
      if (best == null || far < best!.far) best = (far: far, read: read);
    }

    // handwriting, without the question marks themselves
    final asking = {for (final m in findQuestionMarks(_questionStrokes()[page] ?? const [])) for (final s in m.strokes) s};
    final written = [for (final s in _questionStrokes()[page] ?? const <DrawingStroke>[]) if (!asking.contains(s)) s];
    for (final cluster in clusterStrokes(page, written)) {
      offer(cluster.bounds, () => _readBeside(cluster));
    }
    for (final box in _textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[]) {
      final text = box.text.trim();
      if (text.isNotEmpty) offer(box.position & box.size, () async => SelectionReading(kind: SelectionKind.textBox, text: text, noteId: widget.noteId, page: page, bounds: box.position & box.size));
    }
    // the block of the written document that is level with the mark (or the last one above it)
    if (_hasDocument && page == _documentAt) {
      final blocks = parsedMarkdown(_documentController);
      final offset = _docOffsetAtY(at.dy);
      if (offset != null && blocks.isNotEmpty) {
        var i = blockAt(blocks, offset.clamp(0, _documentController.text.length));
        String textOf(int i) => withoutParagraphFormats(_documentController.text.substring(blocks[i].start, blocks[i].end)).trim();
        while (i > 0 && textOf(i).isEmpty) {
          i--;
        }
        final text = textOf(i), place = _docPlaceAt(blocks[i].start);
        if (text.isNotEmpty && place != null) {
          offer(Rect.fromLTWH(_marginLeft, place.top, _paperWidth - _marginLeft - _marginRight, place.height),
              () async => SelectionReading(kind: SelectionKind.documentText, text: text, noteId: widget.noteId, page: page, blockId: anchorOf(text)));
        }
      }
    }
    // the paragraph of the PDF page's own text
    final words = _wordsOf[page]?.value;
    if (words != null && words.pageWidth > 0 && !_isDocumentPage(page)) {
      final scale = _paperWidth / words.pageWidth;
      for (final (rect, text) in _paragraphsOf(words.lines, scale)) {
        offer(rect, () async => SelectionReading(kind: SelectionKind.pdfText, text: text, noteId: widget.noteId, page: page, bounds: rect));
      }
    }
    if (best == null) {
      _showAdded(tr('There is nothing beside this question mark to ask about.'));
      return null;
    }
    return best!.read();
  }

  /// The lines of a PDF page put together into paragraphs (lines that follow each other closely, one under the other).
  List<(Rect, String)> _paragraphsOf(List<PdfTextLine> lines, double scale) {
    final out = <(Rect, String)>[];
    for (final l in lines) {
      final r = Rect.fromLTRB(l.xMin * scale, l.yMin * scale, l.xMax * scale, l.yMax * scale);
      final last = out.isEmpty ? null : out.last.$1;
      if (last != null && r.top - last.bottom < r.height * 0.6 && r.top >= last.top && r.left < last.right && r.right > last.left) {
        out.last = (last.expandToInclude(r), '${out.last.$2} ${l.text.trim()}');
      } else if (l.text.trim().isNotEmpty) {
        out.add((r, l.text.trim()));
      }
    }
    return out;
  }

  /// The handwriting of [cluster] as a selection says it: what was read of it, or read now.
  Future<SelectionReading?> _readBeside(InkCluster cluster) async {
    var text = _inkFeatures.ink?.lookupText(cluster.strokes)?.trim() ?? '';
    final latex = _inkFeatures.ink?.lookupMath(cluster.strokes)?.trim();
    final reader = widget.handwriting;
    final ready = reader != null && reader.status == HandwritingStatus.installed;
    if (text.isEmpty && (latex ?? '').isEmpty && ready) {
      try {
        text = (await reader.recognize(cluster.strokes)).trim();
      } catch (e) {
        debugPrint('reading beside a question mark failed: $e');
      }
    }
    if (!mounted) return null;
    if (text.isEmpty && (latex ?? '').isEmpty) {
      _showAdded(ready ? tr('Nothing could be read from this.') : tr('The writing beside it has not been read. Install the handwriting reader in the settings to ask about handwriting.'));
      return null;
    }
    return SelectionReading(kind: SelectionKind.ink, text: text, latex: latex, noteId: widget.noteId, page: cluster.page, bounds: cluster.bounds, strokeIds: [for (final s in cluster.strokes) s.id]);
  }
}
