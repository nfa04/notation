part of 'fixed_page_note_editor.dart';

/// The work surface as a place the keyboard can be in: a focus stop of its own (so that Tab reaches it from the toolbars, and the arrow
/// keys, Tab and Escape then work on the selection), and a press anywhere on it takes the focus there.
class _CanvasKeyboardArea extends StatefulWidget {
  final Widget child;

  const _CanvasKeyboardArea({required this.child});

  @override
  State<_CanvasKeyboardArea> createState() => _CanvasKeyboardAreaState();
}

class _CanvasKeyboardAreaState extends State<_CanvasKeyboardArea> {
  final FocusNode _focus = FocusNode(debugLabel: 'canvas');

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.translucent,
        // (a text that is tapped takes the focus itself a moment later; a tap on the page lets go of the text that was being typed in)
        onPointerDown: (_) {
          if (!_focus.hasFocus) _focus.requestFocus();
        },
        // (what is on the page is not a stop of Tab: Tab walks through the objects once the surface has the focus)
        child: Focus(focusNode: _focus, child: ExcludeFocusTraversal(child: widget.child)),
      );
}

/// What Tab walks through on a page: drawings, text boxes and pictures that are picked as one, and where they are.
typedef _PageObject = ({List<DrawingStroke> strokes, List<TextBoxWidgetModel> boxes, List<ImageItem> images, Rect rect});

/// Moving, deleting and walking through what is on a page with the keys (which keys: see `shortcutActions`).
extension _EditorKeyboard on _FixedPageNoteEditorState {
  /// How far an arrow key moves the selection, in page units, and how far with Shift.
  static const _nudgeStep = 1.0;
  static const _nudgeStepBig = 10.0;

  /// [child] as a place of its own for Tab: it is walked through whole before the next one, and [order] says which comes when (the
  /// toolbars at the top, the drawing bar, the work surface, the panels beside it, the bar at the bottom).
  Widget _focusGroup(double order, Widget child) => FocusTraversalOrder(order: NumericFocusOrder(order), child: FocusTraversalGroup(child: child));

  /// Whether the focus is on the work surface (reached with Tab, or pressed on).
  bool get _canvasFocused => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<_CanvasKeyboardArea>() != null;

  /// Whether nothing in particular has the focus (a toolbar button that has it keeps the arrow keys: they move the focus between buttons).
  bool get _focusFree {
    final focused = FocusManager.instance.primaryFocus;
    return focused == null || focused is FocusScopeNode;
  }

  /// Whether the keys that act on the selection are for the work surface now.
  bool get _canvasOwnsKeys => _focusFree || _canvasFocused;

  bool get _somethingSelected => _hasSelection || _activeSelectedBox != null || _selectedImage != null;

  bool get _busyWithPointer => _drag != null || _currentActiveStroke != null || _sel.resize != null || _xform != null || _strokeDragStart != null;

  void _moveFocusOut({required bool forward}) {
    final current = FocusManager.instance.primaryFocus;
    final area = current?.context?.findAncestorStateOfType<_CanvasKeyboardAreaState>();
    if (area != null) {
      if (current != area._focus) area._focus.requestFocus();
      forward ? area._focus.nextFocus() : area._focus.previousFocus();
      return;
    }
    final target = current != null && current is! FocusScopeNode ? current : FocusScope.of(context);
    forward ? target.nextFocus() : target.previousFocus();
  }

  /// What the shortcut [id] does if it is one of the keyboard actions of the selection; null when it is not one of them.
  bool? _keyboardSelection(String id, {required bool typing}) {
    final nudge = switch (id) {
      'edit.nudgeLeft' => const Offset(-_nudgeStep, 0),
      'edit.nudgeRight' => const Offset(_nudgeStep, 0),
      'edit.nudgeUp' => const Offset(0, -_nudgeStep),
      'edit.nudgeDown' => const Offset(0, _nudgeStep),
      'edit.nudgeLeftBig' => const Offset(-_nudgeStepBig, 0),
      'edit.nudgeRightBig' => const Offset(_nudgeStepBig, 0),
      'edit.nudgeUpBig' => const Offset(0, -_nudgeStepBig),
      'edit.nudgeDownBig' => const Offset(0, _nudgeStepBig),
      _ => null,
    };
    if (nudge == null && id != 'edit.nextObject' && id != 'edit.previousObject' && id != 'edit.deselect') return null;
    // (a text that is being typed in keeps these keys, and so does the document being written)
    if (typing || _mode == CanvasInteractionMode.document || !_loaded) return false;
    if (nudge != null) return _canvasOwnsKeys && _nudgeSelection(nudge);
    if (id == 'edit.deselect') {
      if (!_canvasOwnsKeys) return false;
      if (_somethingSelected) {
        setState(() {
          _clearSelection();
          _activeSelectedBox = null;
          _selectedImage = null;
        });
        return true;
      }
      // (nothing to let go of: Escape leaves the work surface to the next focusable control)
      if (!_canvasFocused) return false;
      _moveFocusOut(forward: true);
      return true;
    }
    // Tab walks through the objects when the work surface has the focus, or something is selected and no button has it
    if (!(_canvasFocused || (_somethingSelected && _focusFree))) return false;
    return _selectNextObject(id == 'edit.nextObject' ? 1 : -1);
  }

  /// Moves what is selected by [delta]. A group of drawings (with the boxes and pictures the lasso took) goes the way a drag of it does
  /// (one step to take back for every press); a text box or picture on its own is noticed with the other changes that are not strokes, so
  /// that a run of presses is one step to take back. The editor is not built: the page is, and the editor a moment after the last press.
  bool _nudgeSelection(Offset delta) {
    if (_busyWithPointer) return false;
    int page;
    if (_hasSelection) {
      page = _selectedStrokePage;
      _strokeDragStart = (
        strokes: List.of(_selection),
        points: [for (final st in _selection) List.of(st.points)],
        boxes: List.of(_groupBoxes),
        boxAt: [for (final b in _groupBoxes) b.position],
        images: List.of(_groupImages),
        imageAt: [for (final m in _groupImages) m.position],
        page: page,
        strokeOrder: List.of(_strokesPerPage[page] ?? const []),
        boxOrder: List.of(_textBoxesPerPage[page] ?? const []),
        imageOrder: List.of(_imagesPerPage[page] ?? const []),
      );
      _moveSelection(delta);
      _commitStrokeMove();
    } else {
      final box = _activeSelectedBox, image = _selectedImage;
      if (box != null && _boxEditable(box)) {
        page = _pageOfBox(box) ?? -1;
        if (page < 0) return false;
        box.position += delta;
      } else if (image != null && _imageEditable(image)) {
        page = _pageOfImage(image) ?? -1;
        if (page < 0) return false;
        image.position += delta;
      } else {
        return false;
      }
    }
    _sel.changed(page);
    _scheduleSave();
    // (what stands over the selection, like its tools, is placed when the editor is built: once the keys rest)
    final version = _sel.version;
    Timer(const Duration(milliseconds: 350), () {
      if (mounted && _sel.version == version) setState(() {});
    });
    return true;
  }

  /// The things Tab walks through on [page], in reading order (from the top, and from the left in a row): text boxes, pictures,
  /// everything that is in a group as one, and the drawings that are shapes (a connector, a filled, curved or labelled line, or a big
  /// closed one) but not the strokes of handwriting.
  List<_PageObject> _pageObjects(int page) {
    final strokes = [for (final s in _strokesPerPage[page] ?? const <DrawingStroke>[]) if (s.points.isNotEmpty && _layers.editable(s)) s];
    final boxes = [for (final b in _textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[]) if (_boxEditable(b) && !_inGutter(b)) b];
    final images = [for (final m in _imagesPerPage[page] ?? const <ImageItem>[]) if (_imageEditable(m)) m];
    _PageObject make(List<DrawingStroke> s, List<TextBoxWidgetModel> b, List<ImageItem> m) {
      Rect? r;
      for (final x in s) {
        r = r == null ? _boundsOf(x) : r.expandToInclude(_boundsOf(x));
      }
      for (final x in b) {
        r = r == null ? _boxRect(x) : r.expandToInclude(_boxRect(x));
      }
      for (final x in m) {
        r = r == null ? x.position & x.size : r.expandToInclude(x.position & x.size);
      }
      return (strokes: s, boxes: b, images: m, rect: r!);
    }

    final objects = <_PageObject>[];
    final groups = <String>{};
    String groupOf(Object o) => o is DrawingStroke ? o.group : o is TextBoxWidgetModel ? o.group : (o as ImageItem).group;
    for (final o in <Object>[...boxes, ...images, ...strokes]) {
      final g = _groupsOn ? groupOf(o) : noGroup;
      if (g != noGroup) {
        if (groups.add(g)) objects.add(make([for (final s in strokes) if (s.group == g) s], [for (final b in boxes) if (b.group == g) b], [for (final m in images) if (m.group == g) m]));
      } else if (o is TextBoxWidgetModel) {
        objects.add(make(const [], [o], const []));
      } else if (o is ImageItem) {
        objects.add(make(const [], const [], [o]));
      } else if (o is DrawingStroke) {
        final b = _boundsOf(o);
        final shape = o.link != null || o.fill != null || o.curve != null || o.gradient != null || o.label != null || (o.isClosed && b.width >= 40 && b.height >= 40);
        if (shape) objects.add(make([o], const [], const []));
      }
    }
    // reading order: rows from the top (what starts within 12 units of a row's top is in it), each from the left
    objects.sort((a, b) => a.rect.top.compareTo(b.rect.top));
    final ordered = <_PageObject>[];
    for (var i = 0; i < objects.length;) {
      final top = objects[i].rect.top;
      var j = i;
      while (j < objects.length && objects[j].rect.top - top < 12) {
        j++;
      }
      ordered.addAll(objects.sublist(i, j)..sort((a, b) => a.rect.left.compareTo(b.rect.left)));
      i = j;
    }
    return ordered;
  }

  /// Selects the next ([by] 1) or previous (-1) object of the page that has the selection, or of the page on screen, leaving the
  /// canvas via focus traversal at the ends; the page is scrolled to it if it is out of sight.
  bool _selectNextObject(int by) {
    final box = _activeSelectedBox, image = _selectedImage;
    final page = _hasSelection ? _selectedStrokePage : ((box != null ? _pageOfBox(box) : null) ?? (image != null ? _pageOfImage(image) : null) ?? _visiblePage().$1);
    final objects = _pageObjects(page);
    if (objects.isEmpty) {
      _moveFocusOut(forward: by > 0);
      return true;
    }
    // where the selection is in the walk: the object that is all of it (or, for a box or picture on its own, that one)
    var at = -1;
    for (var i = 0; i < objects.length && at < 0; i++) {
      final o = objects[i];
      final whole = _hasSelection
          ? o.strokes.length == _selection.length && o.boxes.length == _groupBoxes.length && o.images.length == _groupImages.length && o.strokes.every(_selection.contains) && o.boxes.every(_groupBoxes.contains) && o.images.every(_groupImages.contains)
          : o.strokes.isEmpty && o.boxes.length + o.images.length == 1 && (o.boxes.contains(box) || o.images.contains(image));
      if (whole) at = i;
    }
    final next = at < 0 ? (by > 0 ? 0 : objects.length - 1) : at + by;
    if (next < 0 || next >= objects.length) {
      setState(() {
        _clearSelection();
        _activeSelectedBox = null;
        _selectedImage = null;
      });
      _moveFocusOut(forward: by > 0);
      return true;
    }
    final o = objects[next];
    setState(() {
      _clearSelection();
      _activeSelectedBox = null;
      _selectedImage = null;
      final inGroup = o.strokes.any((s) => s.group != noGroup) || o.boxes.any((b) => b.group != noGroup) || o.images.any((m) => m.group != noGroup);
      if (!inGroup && o.boxes.length == 1 && o.strokes.isEmpty && o.images.isEmpty) {
        _activeSelectedBox = o.boxes.single;
      } else if (!inGroup && o.images.length == 1 && o.strokes.isEmpty && o.boxes.isEmpty) {
        _selectedImage = o.images.single;
      } else {
        _selection = List.of(o.strokes);
        _groupBoxes = List.of(o.boxes);
        _groupImages = List.of(o.images);
        _selectedStrokePage = page;
      }
    });
    _showRect(page, o.rect);
    return true;
  }

  /// Scrolls (or, on the canvas, moves the window) so that [rect] of [page] is in sight; nothing moves if it is.
  void _showRect(int page, Rect rect) {
    if (_infinite) {
      final view = _viewCorner & Size(_viewportW / _pageScale, _viewportH / _pageScale);
      if (!view.deflate(20).contains(rect.center)) _centerCanvasOn(rect.center);
      return;
    }
    if (!_pageScroll.hasClients) return;
    final top = _pageTop(page) + _rulerExtent + rect.top * _pageScale;
    final bottom = _pageTop(page) + _rulerExtent + rect.bottom * _pageScale;
    final position = _pageScroll.position;
    if (top < position.pixels + 40 || bottom > position.pixels + position.viewportDimension - 40) _scrollTo(page, rect.top);
  }
}
