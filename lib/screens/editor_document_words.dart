part of 'fixed_page_note_editor.dart';

/// The written document while it is read (Select): its text is selected, copied, looked up and marked as the text of a PDF page is. The
/// words of the page are those of the document as it is laid out (see [DocumentWordReader]); a highlight is a look of the text it is on
/// (it stays with the words when the text is changed), and a comment is the document's own.
extension _EditorDocumentWords on _FixedPageNoteEditorState {
  /// Reads the words of the document again when it, or the way it is laid out, has changed. Not while it is written, and not on a canvas.
  void _readDocumentWords() {
    final at = _documentAt;
    if (at == null || _mode != CanvasInteractionMode.selectText || _infinite || !_hasDocument) return;
    final signature = Object.hash(
      Object.hashAll([for (final p in _readPieces.shown) identityHashCode(p)]),
      Object.hashAll(_docBreaks),
      _paperWidth,
      _documentController.text.length,
    );
    final notifier = _wordsNotifier(at);
    if (signature == _docWordsSignature && notifier.value != null) return;
    _docWordsSignature = signature;
    final run = ++_docWordsRun;
    void step() {
      if (!mounted || run != _docWordsRun) return;
      final context = _documentMeasureKey.currentContext, box = context?.findRenderObject();
      if (context == null || box is! RenderBox || !box.hasSize) return;
      final words = _docWordReader.read(
        view: box,
        context: context,
        edges: [0.0, ..._docBreaks],
        origin: Offset(_marginLeft, _marginTop),
        step: basePageHeight + _FixedPageNoteEditorState._sheetGap,
        pageWidth: _paperWidth,
        pageHeight: _shownPageHeight(at),
        budget: const Duration(milliseconds: 6),
      );
      if (words != null) {
        notifier.value = words;
      } else if (_docWordReader.unfinished) {
        // (a long document is read a little at a time: the page goes on being drawn)
        WidgetsBinding.instance.addPostFrameCallback((_) => step());
        WidgetsBinding.instance.ensureVisualUpdate();
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => step());
  }

  /// Which stretches of the document text the selection on [pageIndex] covers (a stretch for each line; those that only a space apart
  /// are one). [text] is what was selected, empty when there is none.
  List<(int, int)> _selectedDocumentRanges(int pageIndex, String? text) {
    final words = _wordsOf[pageIndex]?.value;
    if (words == null || text == null || text.trim().isEmpty) return const [];
    final spans = _selectedSpans(pageIndex, words, text);
    final ranges = <(int, int)>[
      for (final (line, from, to) in spans ?? const <(PdfTextLine, int, int)>[])
        if (line is DocumentTextLine && to > from) line.documentRange(from, to),
    ];
    final merged = <(int, int)>[];
    final all = _documentController.text;
    for (final r in ranges) {
      if (merged.isNotEmpty && r.$1 >= merged.last.$2 && all.substring(merged.last.$2, r.$1).trim().isEmpty) {
        merged[merged.length - 1] = (merged.last.$1, r.$2);
      } else {
        merged.add(r);
      }
    }
    return merged;
  }

  /// The place in the document text of the character under [at] (a place on the page), or null when no word is there.
  int? _documentOffsetAt(int pageIndex, Offset at) {
    final words = _wordsOf[pageIndex]?.value;
    if (words == null) return null;
    for (final line in words.lines) {
      if (line is! DocumentTextLine || at.dy < line.yMin || at.dy > line.yMax || at.dx < line.xMin || at.dx > line.xMax) continue;
      for (final w in line.words) {
        if (at.dx >= w.xMin && at.dx <= w.xMax) {
          final f = w.xMax > w.xMin ? (at.dx - w.xMin) / (w.xMax - w.xMin) : 0.0;
          final c = (w.startIndex + ((w.endIndex - w.startIndex) * f).floor()).clamp(w.startIndex, w.endIndex - 1);
          return line.at[c];
        }
      }
    }
    return null;
  }

  /// The highlights (looks of the text, and `==marked==` text) that touch the stretches [ranges].
  bool _documentHighlighted(List<(int, int)> ranges) {
    final c = _documentController;
    for (final (a, b) in ranges) {
      if (c.attributes.any((x) => x.type == AttributeType.highlight && x.end > a && x.start < b)) return true;
      if (_markedPairs(a, b).isNotEmpty) return true;
    }
    return false;
  }

  /// The `==marks==` of the text that reach into [from] to [to].
  List<MdMarkup> _markedPairs(int from, int to) => [
        for (final b in parsedMarkdown(_documentController))
          for (final m in b.markup)
            if (m.kind == MdMarkupKind.pair && m.innerStart - m.start == 2 && _documentController.text.startsWith('==', m.start) && m.innerEnd > from && m.innerStart < to) m,
      ];

  /// Marks the selected text of the document in the colour for highlights, or comments on it.
  Future<void> _markDocumentSelection(int pageIndex, String? text, {required bool comment}) async {
    final ranges = _selectedDocumentRanges(pageIndex, text);
    if (ranges.isEmpty) return;
    final c = _documentController;
    if (comment) {
      final said = await showCommentDialog(context);
      if (said == null || said.isEmpty || !mounted) return;
      final (a, b) = (ranges.first.$1, ranges.last.$2);
      if (b > c.text.length) return;
      c.setDirectly(addComment(TextEditingValue(text: c.text, selection: TextSelection(baseOffset: a, extentOffset: b)), said));
      return;
    }
    // (on paper: the colour the PDF's mark shows through its own lightness)
    final colour = TextSpanAttribute.hexOf(Color.alphaBlend(_highlightColor, Colors.white));
    for (final (a, b) in ranges) {
      c.selection = TextSelection(baseOffset: a, extentOffset: b);
      c.setAttribute(AttributeType.highlight, colour);
    }
    c.selection = TextSelection.collapsed(offset: ranges.last.$2);
    _scheduleSave();
  }

  /// Takes the highlights off the selected text of the document.
  void _removeDocumentHighlight(int pageIndex, String? text) {
    final ranges = _selectedDocumentRanges(pageIndex, text);
    if (ranges.isEmpty) return;
    _unmarkDocument(ranges);
  }

  void _unmarkDocument(List<(int, int)> ranges) {
    final c = _documentController;
    final pairs = <MdMarkup>{};
    for (final (a, b) in ranges) {
      pairs.addAll(_markedPairs(a, b));
      if (c.attributes.any((x) => x.type == AttributeType.highlight && x.end > a && x.start < b)) {
        c.selection = TextSelection(baseOffset: a, extentOffset: b);
        c.setAttribute(AttributeType.highlight, null);
      }
    }
    if (pairs.isNotEmpty) {
      final list = pairs.toList()..sort((x, y) => x.start.compareTo(y.start));
      c.replaceRanges([
        for (final m in list) ...[
          (start: m.start, end: m.innerStart, text: ''),
          (start: m.innerEnd, end: m.end, text: ''),
        ],
      ]);
    }
    _scheduleSave();
  }

  /// A tap on a highlight of the document: offers the other colours and taking it away. Returns whether there was a highlight under [at].
  bool _editDocumentHighlightAt(int pageIndex, Offset at, Offset globalAt) {
    final offset = _documentOffsetAt(pageIndex, at);
    if (offset == null) return false;
    final c = _documentController;
    final look = c.attributes.where((x) => x.type == AttributeType.highlight && x.start <= offset && x.end > offset).lastOrNull;
    final pair = _markedPairs(offset, offset + 1).where((m) => m.innerStart <= offset && offset < m.innerEnd).firstOrNull;
    if (look == null && pair == null) return false;
    final size = MediaQuery.sizeOf(context);
    showMenu<Color?>(
      context: context,
      position: RelativeRect.fromLTRB(globalAt.dx, globalAt.dy, size.width - globalAt.dx, size.height - globalAt.dy),
      items: [
        if (look != null)
          for (final (name, color) in highlightColors)
            PopupMenuItem(value: color, child: Row(children: [Icon(Symbols.circle, color: color.withValues(alpha: 1), size: 16), const SizedBox(width: 8), Text(tr(name))])),
        PopupMenuItem(value: Colors.transparent, child: Row(children: [const Icon(Symbols.format_color_reset, size: 16), const SizedBox(width: 8), Text(tr('Remove highlight'))])),
      ],
    ).then((picked) {
      if (picked == null || !mounted) return;
      if (picked == Colors.transparent) {
        _unmarkDocument([(look?.start ?? pair!.innerStart, look?.end ?? pair!.innerEnd)]);
        return;
      }
      // (the colour is the next highlights' too, as for a PDF)
      setState(() => _highlightColor = picked);
      c.selection = TextSelection(baseOffset: look!.start, extentOffset: look.end);
      c.setAttribute(AttributeType.highlight, TextSpanAttribute.hexOf(Color.alphaBlend(picked, Colors.white)));
      c.selection = TextSelection.collapsed(offset: look.end);
      _scheduleSave();
    });
    return true;
  }
}
