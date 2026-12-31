part of 'fixed_page_note_editor.dart';

/// Paints nothing: it only tells a screen reader what a page holds (see [_EditorSemantics]). [build] is asked for only when
/// semantics are on, so a page that nobody reads out costs nothing.
class _PageSemanticsPainter extends CustomPainter {
  final List<CustomPainterSemantics> Function(Size size) build;

  const _PageSemanticsPainter(this.build);

  @override
  void paint(Canvas canvas, Size size) {}

  @override
  bool shouldRepaint(_PageSemanticsPainter old) => false;

  @override
  SemanticsBuilderCallback get semanticsBuilder => build;

  @override
  bool shouldRebuildSemantics(_PageSemanticsPainter old) => true;

  @override
  bool? hitTest(Offset position) => false;
}

/// What a screen reader says of a page of the editor: the page (its number, how many lines and the text of it, written as read and
/// typed), what is selected (with kind and place, as a live region so that a change is announced) and the connectors.
extension _EditorSemantics on _FixedPageNoteEditorState {
  /// The longest text of a page that is read out (the rest is a swipe away in the text boxes themselves).
  static const _semanticsTextLimit = 300;

  /// The layer of [pageIndex] that carries its semantics. Built again when the lines of the page change (not the editor: that is all that
  /// listens), and when the editor is built.
  Widget _pageSemanticsLayer(int pageIndex, double pageHeight) => Positioned.fill(
        // (nothing to touch: the painter takes no hit, so no IgnorePointer, which would leave the semantics out as well)
        child: ListenableBuilder(
          // (the lines of the page, what is selected, the boxes and what they say, and the readings: any of them changes what is said)
          listenable: Listenable.merge([
            _inkRevisionOf(pageIndex),
            _sel,
            _boxes,
            _inkView,
            for (final b in _textBoxesPerPage[pageIndex] ?? const <TextBoxWidgetModel>[])
              if (b.hasController) b.controller,
          ]),
          builder: (context, _) {
            final direction = Directionality.of(context);
            return CustomPaint(painter: _PageSemanticsPainter((size) => _pageSemantics(pageIndex, size, direction)), size: Size(_paperWidth, pageHeight));
          },
        ),
      );

  List<CustomPainterSemantics> _pageSemantics(int pageIndex, Size size, TextDirection direction) {
    final whole = Offset.zero & size;
    final selected = _selectionLabel(pageIndex, size);
    return [
      CustomPainterSemantics(key: ValueKey('page-semantics-$pageIndex'), rect: whole, properties: SemanticsProperties(textDirection: direction, label: _pageLabel(pageIndex))),
      if (selected != null) CustomPainterSemantics(key: ValueKey('selection-semantics-$pageIndex'), rect: whole, properties: SemanticsProperties(textDirection: direction, label: selected, liveRegion: true)),
      for (final s in (_strokesPerPage[pageIndex] ?? const <DrawingStroke>[]).where((s) => s.link != null && s.points.isNotEmpty).take(100))
        CustomPainterSemantics(key: ValueKey('connector-semantics-${s.id}'), rect: _boundsOf(s).intersect(whole), properties: SemanticsProperties(textDirection: direction, label: _connectorLabel(s.link!))),
    ];
  }

  /// "Page 2, 14 strokes, text: ..." (the writing as far as it has been read, and the text boxes). Nothing is read here: what the ink
  /// reader has is used, and when it has not started there is no text of handwriting.
  String _pageLabel(int pageIndex) {
    final strokes = (_strokesPerPage[pageIndex] ?? const <DrawingStroke>[]).length;
    final text = [
      for (final r in _inkFeatures.ink?.readings() ?? const <({InkCluster block, String? text, String? latex})>[])
        if (r.block.page == pageIndex && (r.text ?? r.latex) != null) (r.text ?? r.latex)!,
      for (final b in _textBoxesPerPage[pageIndex] ?? const <TextBoxWidgetModel>[])
        if (b.text.trim().isNotEmpty) b.text.trim(),
    ].join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    final shortText = text.length <= _semanticsTextLimit ? text : '${text.substring(0, _semanticsTextLimit)}...';
    return '${tr('Page {n}', {'n': pageIndex + 1})}, ${trCount(strokes, '{n} stroke', '{n} strokes')}${shortText.isEmpty ? '' : ', ${tr('text: {text}', {'text': shortText})}'}';
  }

  /// What is selected on this page and where: "Selected text box, top left of page 2" (null: nothing is, on this page).
  String? _selectionLabel(int pageIndex, Size size) {
    Rect? bounds;
    String? kind;
    void add(Rect r) => bounds = bounds == null ? r : bounds!.expandToInclude(r);
    final strokes = _selectedStrokePage == pageIndex ? _selection.where((s) => s.points.isNotEmpty).toList() : const <DrawingStroke>[];
    final boxes = <TextBoxWidgetModel>[
      if (_activeSelectedBox != null && (_textBoxesPerPage[pageIndex]?.contains(_activeSelectedBox) ?? false)) _activeSelectedBox!,
      if (_selectedStrokePage == pageIndex) ..._groupBoxes.where((b) => b != _activeSelectedBox),
    ];
    final images = <ImageItem>[
      if (_selectedImage != null && (_imagesPerPage[pageIndex]?.contains(_selectedImage) ?? false)) _selectedImage!,
      if (_selectedStrokePage == pageIndex) ..._groupImages.where((m) => m != _selectedImage),
    ];
    final count = strokes.length + boxes.length + images.length;
    if (count == 0) return null;
    for (final s in strokes) {
      add(_boundsOf(s));
    }
    for (final b in boxes) {
      add(b.position & b.size);
    }
    for (final m in images) {
      add(m.position & m.size);
    }
    if (count > 1) {
      kind = tr('{n} objects', {'n': count});
    } else if (boxes.isNotEmpty) {
      kind = tr('text box');
    } else if (images.isNotEmpty) {
      kind = tr('picture');
    } else {
      final s = strokes.single;
      kind = s.link != null ? tr('connector') : (s.isClosed ? tr('shape') : tr('drawing'));
    }
    if (_infinite) return tr('Selected {kind}', {'kind': kind});
    return tr('Selected {kind}, {where}', {'kind': kind, 'where': tr('{place} of page {n}', {'place': _placeOnPage(bounds!.center, size), 'n': pageIndex + 1})});
  }

  /// Where [at] is on a page of [size], in thirds: "top left", "centre", "bottom right".
  String _placeOnPage(Offset at, Size size) {
    final column = (at.dx / size.width * 3).floor().clamp(0, 2);
    final row = (at.dy / size.height * 3).floor().clamp(0, 2);
    return tr(const [
      ['top left', 'top centre', 'top right'],
      ['middle left', 'centre', 'middle right'],
      ['bottom left', 'bottom centre', 'bottom right'],
    ][row][column]);
  }

  /// "Connector from A to B": what the ends are fixed to, by the text of the box or as a picture or a shape.
  String _connectorLabel(StrokeLink link) => tr('Connector from {from} to {to}', {'from': _endName(link.from), 'to': _endName(link.to)});

  String _endName(LinkEnd end) {
    final id = end.item;
    if (id == null) return tr('free end');
    for (final boxes in _textBoxesPerPage.values) {
      for (final b in boxes) {
        if (b.id == id) {
          final t = b.text.trim().replaceAll(RegExp(r'\s+'), ' ');
          return t.isEmpty ? tr('text box') : (t.length > 40 ? '${t.substring(0, 40)}...' : t);
        }
      }
    }
    for (final images in _imagesPerPage.values) {
      if (images.any((m) => m.id == id)) return tr('picture');
    }
    return tr('shape');
  }
}
