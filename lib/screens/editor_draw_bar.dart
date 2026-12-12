part of 'fixed_page_note_editor.dart';

/// The line widths of the highlighter in the width menu.
const _highlighterWidthOptions = <(double, String)>[
  (12.0, 'Slim (12pt)'),
  (18.0, 'Normal (18pt)'),
  (28.0, 'Wide (28pt)'),
  (40.0, 'Broad (40pt)'),
  (60.0, 'Huge (60pt)'),
];

/// The line widths of the pen in the width menu (the keys of the line width step through them too), thinnest first.
const _penWidthOptions = <(double, String)>[
  (0.5, 'Hairline (0.5pt)'),
  (1.0, 'Extra fine (1.0pt)'),
  (1.5, 'Fine (1.5pt)'),
  (2.0, 'Light (2.0pt)'),
  (3.0, 'Normal (3.0pt)'),
  (4.0, 'Medium (4.0pt)'),
  (6.0, 'Thick (6.0pt)'),
  (9.0, 'Bold (9pt)'),
  (14.0, 'Marker (14pt)'),
  (24.0, 'Extra thick (24pt)'),
];

/// The drawing menu on the right: pens, colours, shapes and plots.
extension _EditorDrawBar on _FixedPageNoteEditorState {
  /// The last entry of the width menu: a slider for any width in between (the pen's or the highlighter's, whichever is in use).
  /// It changes the width as it is moved and leaves the menu open, so the others stay the quick way.
  PopupMenuEntry<double> _customWidthSlider() {
    final (min, max) = _highlighter ? (5.0, 100.0) : (0.5, 40.0);
    return PopupMenuItem<double>(
      key: const ValueKey('custom-width'),
      enabled: false, // (it is not picked: it is moved)
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: StatefulBuilder(
        builder: (context, setLocal) {
          final value = (_highlighter ? _highlighterWidth : _strokeWidth).clamp(
            min,
            max,
          );
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${tr('Custom')}: ${value.toStringAsFixed(1)}pt',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              SizedBox(
                width: 200,
                child: Slider.adaptive(
                  min: min,
                  max: max,
                  value: value,
                  onChanged: (v) {
                    final width = double.parse(v.toStringAsFixed(1));
                    setLocal(() {});
                    _tools.widthInUse = width;
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// What goes with picking another tool for the pen: the eyedropper and the bucket are put down and the lasso's path is let go. The
  /// editor is built only if one of them was on (picking a tool is nothing the whole editor has to be built again for).
  void _leaveSpecialTools({bool picking = true, bool bucket = true, bool clearLassoPath = true}) {
    if (!((picking && _picking) || (bucket && (_bucket || _gapTool)) || (clearLassoPath && _lassoPath != null))) return;
    setState(() {
      if (picking) _picking = false;
      if (bucket) {
        _bucket = false;
        _gapTool = false;
      }
      if (clearLassoPath) _lassoPath = null;
    });
  }

  Future<void> _loadCustomColors() async {
    final saved = await widget.repository.settings.penColors();
    final straighten = await widget.repository.settings.get('straighten_lines');
    final looseness = straightenLooseness(await widget.repository.settings.get(straightenStrengthSetting));
    final onionBack = int.tryParse(await widget.repository.settings.get('onion_back') ?? '');
    final onionNext = await widget.repository.settings.get('onion_next');
    final more = await widget.repository.settings.get('draw_bar_more');
    final stabiliser = double.tryParse(
      await widget.repository.settings.get('stabiliser_strength') ?? '',
    );
    final layout = _decodeToolbarLayout(
      await widget.repository.settings.get('toolbar_layout'),
    );
    final profiles = decodeToolbarProfiles(
      await widget.repository.settings.get('toolbar_profiles'),
    );
    final savedMode = await widget.repository.settings.get('note_mode_${widget.noteId}');
    final penSeen = await widget.repository.settings.get('pen_seen');
    if (mounted) {
      setState(() {
        _savedMode = savedMode;
        _penSeen = penSeen == '1';
        _penSeenWritten = _penSeen;
        _modeWritten = savedMode;
        _modeSettingsRead = true;
        _applyStartMode();
        _toolbarOrder = layout.top;
        _toolbarBottom = layout.bottom;
        _toolbarHidden = layout.hidden;
        _toolbarProfiles = profiles.profiles;
        _activeToolbarProfile = profiles.active;
        _customColors = saved;
        _straighten = straighten != '0';
        _straightenLooseness = looseness;
        _moreTools = more == '1';
        _onionBack = (onionBack ?? 0).clamp(0, 3);
        _onionNext = onionNext == '1';
        _stabiliserStrength = (stabiliser ?? 0).clamp(0.0, 1.0);
      });
    }
  }

  Future<void> _addCustomColor() async {
    final choice = await pickColorsOnWheel(context, _selectedPenColor);
    if (choice == null || !mounted) return;
    _tools.useColor(choice.use);
    setState(() {
      for (final c in choice.keep) {
        if (c.toARGB32() != choice.use.toARGB32() && [...drawColors, ..._customColors].any((x) => x.toARGB32() == c.toARGB32())) continue;
        _customColors.removeWhere((x) => x.toARGB32() == c.toARGB32());
        _customColors.add(c);
        if (_customColors.length > _maxCustomColors) _customColors.removeAt(0);
      }
    });
    await widget.repository.settings.setPenColors(_customColors);
  }

  Future<void> _removeCustomColor(Color c) async {
    setState(
      () => _customColors.removeWhere((x) => x.toARGB32() == c.toARGB32()),
    );
    await widget.repository.settings.setPenColors(_customColors);
  }

  /// Page area with the drawing tools on the right while in draw mode.
  Widget _withDrawBar(Widget pages) {
    // always the same layout, so that the pages keep their state (and their scroll
    // position) when the tools come and go
    final draw = _mode == CanvasInteractionMode.draw;
    final wide = MediaQuery.of(context).size.width >= _sidePanelFrom;
    List<Widget> panelItems() => <Widget>[
      if (_lookup != null && wide)
        ..._sidePanel(
          'lookup',
          LookupPanel(
            key: const ValueKey('lookup-panel'),
            term: _lookup!.term,
            source: _lookup!.source,
            address: _lookup!.address,
            page: widget.webPage,
            onLinkPage: _linkWebPage,
            onAddText: _addWebText,
            language: _translateTo,
            onLanguage: _setTranslateTo,
            onClose: () => _panels.close(SidePanel.lookup),
          ),
        ),
      if (_assistantOpen && _assistant != null && wide)
        ..._sidePanel(
          'assistant',
          AssistantPanel(
            key: const ValueKey('assistant-panel'),
            ai: widget.ai!,
            chat: _assistant!,
            onClose: () => _panels.close(SidePanel.assistant),
            onJumpToPage: _jumpToPage,
            onShowPassage: _showPassage,
            onAddToNote: _addGenerated,
            flashcards: _on(Feature.flashcards),
            onMake: (kind) => _openNoteAi(kind),
          ),
        ),
      if (_historyOpen && widget.history != null && wide) ..._sidePanel('history', _historyPanel(onClose: () => _panels.close(SidePanel.history))),
      if (_generatedOpen && widget.ai != null && wide) ..._sidePanel('generated', _generatedPanel(onClose: () => _panels.close(SidePanel.generated))),
      if (_layersOpen && wide) ..._sidePanel('layers', _layersPanel(onClose: () => _panels.close(SidePanel.layers))),
      if (_outlineOpen && wide) ..._sidePanel('outline', _outlinePanel(onClose: () => _panels.close(SidePanel.outline))),
      if (_findOpen && wide) ..._sidePanel('find', _findPanel()),
      if (_pictureEditing != null && wide) ..._sidePanel('picture-edit', _pictureEditPanel()),
      if (_stampsOpen && wide) ..._sidePanel('stamps', _stampsPanel(onClose: () => _panels.close(SidePanel.stamps))),
      if (_audioOpen && widget.audio != null && wide) ..._sidePanel('audio', _audioPanel(onClose: () => _panels.close(SidePanel.audio))),
    ];
    // (the bars slide in and out, so that the page does not jump aside)
    return PageWithSideBars(
      pages: _focusGroup(5, pages),
      pagesDrop: _rulerExtent,
      pagesScale: () => _pageScale,
      // (the panels fill the height, whatever they hold)
      panels: panelItems().isEmpty
          ? null
          : _focusGroup(6, Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: panelItems())),
      first: draw ? _focusGroup(4, _beside(ListenableBuilder(listenable: _tools, builder: (context, _) => _buildDrawToolBar()))) : null,
      second: _documentBarAtSide ? _focusGroup(4, _beside(SteadyBar(child: _documentSideBar()))) : null,
    );
  }

  /// A bar at the side of the page, with the thin line between it and the page.
  Widget _beside(Widget bar) => Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [const VerticalDivider(width: 1, thickness: 1), bar],
      );

  /// Asks which part of the plane an empty plot shows, and puts it on the page.
  Future<void> _addEmptyPlot() => showDialog<void>(
    context: context,
    builder: (context) =>
        EmptyPlotDialog(onAdd: (png, size) => _placeImage(png, keepMode: true)),
  );

  /// Asks how the next shapes look.
  Future<void> _chooseShapeStyle() async {
    final style = await showShapeStyleDialog(
      context,
      ShapeStyle(
        color: _selectedPenColor,
        width: _strokeWidth,
        dash: _shapeDash,
        fill: _shapeFill,
        gradient: _shapeGradient,
      ),
    );
    if (style == null || !mounted) return;
    _tools.batch(() {
      _selectedPenColor = style.color;
      _strokeWidth = style.width;
    });
    setState(() {
      _shapeDash = style.dash;
      _shapeFill = style.fill;
      _shapeGradient = style.gradient;
    });
  }

  /// The brushes the person can choose: the pen, the roller and the others that come with the app (if their tools are on) and those
  /// of extensions.
  List<Brush> get _availableBrushes => [
    for (final b in Brushes.all)
      if (Brushes.isListed(b.id) &&
          (b.id != rollerBrushId || _on(Feature.roller)) &&
          (!Brushes.creative.contains(b) || _on(Feature.brushes)))
        b,
  ];

  /// The menu item that opens the brush designer (it is not the id of a brush).
  static const _designBrushes = '\u0000design';

  /// Chooses the brush the pen draws with, among those there are (the pen, the roller, and those of extensions).
  Widget _brushButton() {
    final scheme = Theme.of(context).colorScheme;
    final brush = Brushes.byId(_brush) ?? Brushes.pen;
    final chosen =
        _brush != penBrushId && !_erasing && !_lassoing && !_highlighter;
    return PopupMenuButton<String>(
      key: const ValueKey('brush-picker'),
      tooltip: tr('Brush: {brush}', {'brush': tr(brush.label)}),
      position: PopupMenuPosition.under,
      initialValue: _brush,
      onSelected: (id) async {
        if (id == _designBrushes) {
          final made = await showBrushDesigner(context, BrushLibrary(widget.repository.settings));
          if (made == null || !mounted || Brushes.byId(made) == null) return;
          id = made;
        }
        _leaveSpecialTools(picking: false);
        _tools.useBrush(id);
      },
      itemBuilder: (context) => [
        for (final b in _availableBrushes)
          PopupMenuItem(
            key: ValueKey('brush-${b.id}'),
            value: b.id,
            child: Row(
              children: [
                Icon(b.icon, size: 20),
                const SizedBox(width: 12),
                // (the name of a brush that was designed can be long)
                Flexible(child: Text(tr(b.label), overflow: TextOverflow.ellipsis)),
              ],
            ),
          ),
        if (_on(Feature.brushes)) ...[
          const PopupMenuDivider(),
          PopupMenuItem(
            key: const ValueKey('brush-design'),
            value: _designBrushes,
            child: Row(
              children: [
                const Icon(Symbols.tune, size: 20),
                const SizedBox(width: 12),
                Flexible(child: Text(tr('Design a brush...'), overflow: TextOverflow.ellipsis)),
              ],
            ),
          ),
        ],
      ],
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: chosen ? scheme.secondaryContainer : null,
        ),
        child: Icon(
          Symbols.brush,
          size: 20,
          color: chosen ? scheme.onSecondaryContainer : null,
        ),
      ),
    );
  }

  /// How steady the line is: nothing, or a string of some length between the pen and the line.
  Widget _stabiliserButton() {
    final scheme = Theme.of(context).colorScheme;
    const levels = [
      ('Off', 0.0),
      ('Light', 0.25),
      ('Medium', 0.55),
      ('Strong', 0.9),
    ];
    final on = _stabiliserStrength > 0;
    final current = levels.lastWhere((l) => l.$2 <= _stabiliserStrength + 1e-9);
    return PopupMenuButton<double>(
      key: const ValueKey('stabiliser-picker'),
      tooltip: tr('Line stabiliser: {level}', {'level': tr(current.$1)}),
      position: PopupMenuPosition.under,
      onSelected: (v) {
        setState(() => _stabiliserStrength = v);
        widget.repository.settings.set('stabiliser_strength', '$v');
      },
      itemBuilder: (context) => [
        for (final (name, v) in levels)
          CheckedPopupMenuItem(
            key: ValueKey('stabiliser-$name'),
            value: v,
            checked: v == current.$2,
            child: Text(tr(name)),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: on ? scheme.secondaryContainer : null,
        ),
        child: Icon(
          Symbols.timeline,
          size: 20,
          color: on ? scheme.onSecondaryContainer : null,
        ),
      ),
    );
  }

  /// Chooses how lines are repeated while drawing (a mirror, or turns around the centre of the page).
  Widget _symmetryButton() {
    final scheme = Theme.of(context).colorScheme;
    final on = !_symmetry.isOff;
    return PopupMenuButton<Object>(
      key: const ValueKey('symmetry-picker'),
      tooltip: tr('Symmetry: {kind}', {'kind': tr(_symmetry.kind.label)}),
      position: PopupMenuPosition.under,
      onSelected: (v) => setState(() {
        if (v is Symmetry) {
          _symmetry = v;
        } else {
          _symmetryAt = const Offset(0.5, 0.5); // "Centre it again"
        }
      }),
      itemBuilder: (context) => [
        for (final k in SymmetryKind.values)
          CheckedPopupMenuItem(
            key: ValueKey('symmetry-${k.name}'),
            value: k == _symmetry.kind
                ? _symmetry
                : Symmetry(k, turns: _symmetry.turns),
            checked: k == _symmetry.kind,
            child: Text(tr(k.label)),
          ),
        if (_symmetry.hasTurns) ...[
          const PopupMenuDivider(),
          for (final n in const [3, 4, 5, 6, 8, 10, 12])
            CheckedPopupMenuItem(
              key: ValueKey('symmetry-turns-$n'),
              value: _symmetry.withTurns(n),
              checked: _symmetry.turns == n,
              child: Text(tr('{n} turns', {'n': '$n'})),
            ),
        ],
        if (!_symmetry.isOff) ...[
          const PopupMenuDivider(),
          PopupMenuItem(
            key: const ValueKey('symmetry-centre'),
            value: 'centre',
            enabled: _symmetryAt != const Offset(0.5, 0.5),
            child: Text(tr('Centre it on the page again')),
          ),
        ],
      ],
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: on ? scheme.secondaryContainer : null,
        ),
        child: Icon(
          Symbols.flip,
          size: 20,
          color: on ? scheme.onSecondaryContainer : null,
        ),
      ),
    );
  }

  /// Chooses a drawing tool of an extension, or the plain pen again.
  Widget _drawToolButton() {
    final scheme = Theme.of(context).colorScheme;
    final tools = widget.extensions?.drawTools ?? const [];
    final active = _activeDrawTool;
    return PopupMenuButton<int>(
      key: const ValueKey('draw-tool-picker'),
      tooltip: active == null
          ? tr('Drawing tools of extensions')
          : tr('Drawing tool: {tool}', {'tool': active.tool.title}),
      position: PopupMenuPosition.under,
      onSelected: (i) => setState(() {
        if (i >= 0) {
          _tools.batch(() {
            _highlighter = false;
            _erasing = false;
            _lassoing = false;
          });
        }
        if (i < 0) {
          _chosenDrawTool = null;
          _shape = ShapeTool.freehand;
          return;
        }
        final t = tools[i];
        _chosenDrawTool = t;
        _shape = switch (t.tool.preview) {
          DrawPreview.path => ShapeTool.freehand,
          DrawPreview.line => ShapeTool.line,
          DrawPreview.rect => ShapeTool.rectangle,
          DrawPreview.ellipse => ShapeTool.ellipse,
        };
        _bucket = false;
        _gapTool = false;
        _lassoPath = null;
      }),
      itemBuilder: (context) => [
        PopupMenuItem(
          value: -1,
          child: Row(
            children: [
              const Icon(Symbols.edit, size: 20),
              const SizedBox(width: 12),
              Text(tr('Plain pen')),
            ],
          ),
        ),
        for (var i = 0; i < tools.length; i++)
          PopupMenuItem(
            key: ValueKey(
              'draw-tool-${tools[i].extension.id}-${tools[i].tool.id}',
            ),
            value: i,
            child: Row(
              children: [
                const Icon(Symbols.auto_fix_high, size: 20),
                const SizedBox(width: 12),
                Text.verbatim(
                  _EditorExtensions.toolLabel(
                    tools[i].extension,
                    ExtensionTool(tools[i].tool.id, tools[i].tool.title),
                  ),
                ),
              ],
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: active != null ? scheme.secondaryContainer : null,
        ),
        child: Icon(
          Symbols.auto_fix_high,
          size: 20,
          color: active != null ? scheme.onSecondaryContainer : null,
        ),
      ),
    );
  }

  /// Chooses what a drag with the pen draws: the hand's own line, or a shape.
  Widget _shapeButton() {
    final scheme = Theme.of(context).colorScheme;
    final shaped = _shape != ShapeTool.freehand && !_erasing && !_lassoing;
    return PopupMenuButton<ShapeTool>(
      key: const ValueKey('shape-tool'),
      tooltip: tr(
        'Shapes: {shape} (hold Shift for even sides and 45 degrees)',
        {'shape': tr(_shape.label)},
      ),
      position: PopupMenuPosition.under,
      initialValue: _shape,
      onSelected: (tool) => setState(() {
        _tools.stopErasingAndSelecting();
        _shape = tool;
        _chosenDrawTool = null;
        _bucket = false;
        _gapTool = false;
        _lassoPath = null;
      }),
      itemBuilder: (context) => [
        for (final tool in ShapeTool.values)
          PopupMenuItem(
            key: ValueKey('shape-${tool.name}'),
            value: tool,
            child: Row(
              children: [
                _shapeIcon(tool),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(tr(tool.label), overflow: TextOverflow.ellipsis),
                ),
              ],
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: shaped ? scheme.secondaryContainer : null,
        ),
        child: _shapeIcon(
          _shape,
          color: shaped ? scheme.onSecondaryContainer : null,
        ),
      ),
    );
  }

  Widget _buildDrawToolBar() {
    final colors = drawColors;
    final primary = Theme.of(context).colorScheme.primary;

    final tools = <Widget>[
      if (_availableBrushes.length > 1) Center(heightFactor: 1, child: _brushButton()),
      if (_on(Feature.highlighter))
        Center(
          heightFactor: 1,
          child: IconButton.filledTonal(
            isSelected: _highlighter,
            style: toggleToolStyle(context),
            selectedIcon: const Icon(Symbols.border_color, size: 20, fill: 1),
            icon: const Icon(Symbols.border_color, size: 20),
            tooltip: tr('Highlighter (see-through, in the chosen colour)'),
            onPressed: () {
              _leaveSpecialTools(clearLassoPath: false);
              _tools.toggleHighlighter();
            },
          ),
        ),
      if ((widget.extensions?.drawTools ?? const []).isNotEmpty)
        Center(heightFactor: 1, child: _drawToolButton()),
      if (_on(Feature.layers)) Center(heightFactor: 1, child: _layersButton()),
      const SizedBox(height: 8),
      const SizedBox(height: 8),
      if (_on(Feature.shapes)) ...[
        Center(heightFactor: 1, child: _shapeButton()),
        Pop(
          open: _shape != ShapeTool.freehand && !_erasing && !_lassoing,
          child: Center(
            heightFactor: 1,
            child: IconButton(
              key: const ValueKey('shape-style'),
              tooltip: tr('Style of the shapes: line, dashes and fill'),
              icon: Icon(
                Symbols.format_color_fill,
                size: 20,
                color: _shapeFill ?? _selectedPenColor,
              ),
              onPressed: _chooseShapeStyle,
            ),
          ),
        ),
        Pop(open: _connecting, child: Center(heightFactor: 1, child: _routeButton())),
        const SizedBox(height: 8),
      ],
      Center(
        heightFactor: 1,
        child: IconButton.filledTonal(
          isSelected: _erasing,
            style: toggleToolStyle(context),
          selectedIcon: const Icon(Symbols.auto_fix_normal, size: 20, fill: 1),
          icon: const Icon(Symbols.auto_fix_normal, size: 20),
          tooltip: tr('Eraser (drawings only)'),
          onPressed: () {
            _leaveSpecialTools(clearLassoPath: false);
            _tools.toggleEraser();
          },
        ),
      ),
      const SizedBox(height: 8),
      const SizedBox(height: 8),
      if (_on(Feature.lasso))
        Center(
          heightFactor: 1,
          child: IconButton.filledTonal(
            isSelected: _lassoing,
            style: toggleToolStyle(context),
            selectedIcon: const Icon(Symbols.gesture, size: 20, fill: 1),
            icon: const Icon(Symbols.gesture, size: 20),
            tooltip: tr(
              'Lasso: draw around drawings, text boxes and pictures to select them',
            ),
            onPressed: () {
              _leaveSpecialTools(clearLassoPath: _lassoing);
              _tools.toggleLasso();
            },
          ),
        ),
      const SizedBox(height: 8),
      const ToolGroupDivider(width: 32, height: 24),
      for (final color in [...colors, ..._customColors])
        Center(
          heightFactor: 1,
          child: GestureDetector(
            onLongPress:
                _customColors.any((c) => c.toARGB32() == color.toARGB32())
                ? () =>
                      _removeCustomColor(color) // only added colours can go
                : null,
            onTap: () {
              _leaveSpecialTools(bucket: false, clearLassoPath: false);
              _tools.useColor(color);
            },
            child: Semantics(
              button: true,
              selected:
                  !_erasing &&
                  !_lassoing &&
                  _selectedPenColor.toARGB32() == color.toARGB32(),
              label: tr('Pen colour: {color}', {'color': colorName(color)}),
              child: Container(
                margin: const EdgeInsets.symmetric(vertical: 3),
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color:
                        !_erasing &&
                            !_lassoing &&
                            _selectedPenColor.toARGB32() == color.toARGB32()
                        ? primary
                        : Colors.transparent,
                    width: 2,
                  ),
                ),
                child: CircleAvatar(radius: 9, backgroundColor: color),
              ),
            ),
          ),
        ),
      Center(
        heightFactor: 1,
        child: IconButton(
          icon: const Icon(Symbols.add_circle_outline, size: 22),
          tooltip: tr('Add a colour (hold an added colour to remove it)'),
          onPressed: _addCustomColor,
        ),
      ),
      if (_on(Feature.colorPicker))
        Center(
          heightFactor: 1,
          child: IconButton.filledTonal(
            key: const ValueKey('eyedropper-button'),
            isSelected: _picking,
            style: toggleToolStyle(context),
            selectedIcon: const Icon(Symbols.colorize, size: 20, fill: 1),
            icon: const Icon(Symbols.colorize, size: 20),
            tooltip: tr('Eyedropper: touch anything on the page to draw in its colour (I)'),
            onPressed: _toggleEyedropper,
          ),
        ),
      if (_on(Feature.fillBucket)) ...[
        Center(
          heightFactor: 1,
          child: IconButton.filledTonal(
            key: const ValueKey('fill-bucket-button'),
            isSelected: _bucketOn,
            style: toggleToolStyle(context),
            selectedIcon: const Icon(Symbols.format_color_fill, size: 20, fill: 1),
            icon: const Icon(Symbols.format_color_fill, size: 20),
            tooltip: tr('Fill bucket: touch a closed area to fill it with the pen colour (G)'),
            onPressed: _toggleBucket,
          ),
        ),
        Pop(open: _bucketOn, child: Center(heightFactor: 1, child: _fillGapButton())),
      ],
      if (_on(Feature.insertSpace))
        Center(
          heightFactor: 1,
          child: IconButton.filledTonal(
            key: const ValueKey('insert-space-button'),
            isSelected: _gapOn,
            style: toggleToolStyle(context),
            selectedIcon: const Icon(Symbols.expand, size: 20, fill: 1),
            icon: const Icon(Symbols.expand, size: 20),
            tooltip: tr('Insert space: press on the page and drag down to push everything below down, or up to take space out (J)'),
            onPressed: _toggleGapTool,
          ),
        ),
      const ToolGroupDivider(width: 32, height: 24),
      Center(
        heightFactor: 1,
        child: PopupMenuButton<double>(
          tooltip: tr('Stroke Size'),
          position: PopupMenuPosition.under,
          icon: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width:
                    6 +
                    (_highlighter ? _highlighterWidth / 2 : _strokeWidth).clamp(
                      1.5,
                      20.0,
                    ),
                height:
                    6 +
                    (_highlighter ? _highlighterWidth / 2 : _strokeWidth).clamp(
                      1.5,
                      20.0,
                    ),
                decoration: BoxDecoration(
                  color: _selectedPenColor,
                  shape: BoxShape.circle,
                ),
              ),
              const Icon(Symbols.arrow_drop_down, size: 16),
            ],
          ),
          onSelected: (newWidth) => _tools.widthInUse = newWidth,
          itemBuilder: (context) => [
            if (_highlighter)
              for (final (width, label) in _highlighterWidthOptions)
                PopupMenuItem(value: width, child: Text(label))
            else
              for (final (width, label) in _penWidthOptions)
                PopupMenuItem(value: width, child: Text(label)),
            const PopupMenuDivider(),
            _customWidthSlider(),
          ],
        ),
      ),
      const SizedBox(height: 8),
      const SizedBox(height: 8),
      const ToolGroupDivider(width: 32, height: 24),
      Center(
        heightFactor: 1,
        child: IconButton(
          key: const ValueKey('more-tools'),
          icon: Icon(_moreTools ? Symbols.expand_less : Symbols.more_horiz, size: 22),
          tooltip: _moreTools ? tr('Fewer tools') : tr('More tools: guides, stabiliser, symmetry, onion skin, straightening, clear the page'),
          onPressed: () {
            setState(() => _moreTools = !_moreTools);
            unawaited(widget.repository.settings.set('draw_bar_more', _moreTools ? '1' : '0'));
          },
        ),
      ),
      Pop(
        open: _moreTools,
        child: Center(
          heightFactor: 1,
          child: IconButton(
            key: const ValueKey('clear-page'),
            icon: const Icon(Symbols.cleaning_services, size: 22),
            tooltip: tr('Clear the drawings and highlights on this page'),
            onPressed: _clearPage,
          ),
        ),
      ),
      if (_on(Feature.flipbook) && !_infinite) Pop(open: _moreTools, child: Center(heightFactor: 1, child: _onionButton())),
      if (!_infinite) Pop(open: _moreTools, child: Center(heightFactor: 1, child: _zoomBoxButton())),
      if (_on(Feature.guides)) Pop(open: _moreTools, child: Center(heightFactor: 1, child: _guidesButton())),
      if (_on(Feature.stabiliser)) Pop(open: _moreTools, child: Center(heightFactor: 1, child: _stabiliserButton())),
      if (_on(Feature.symmetry)) Pop(open: _moreTools, child: Center(heightFactor: 1, child: _symmetryButton())),
      if (_on(Feature.straighten))
        Pop(open: _moreTools, child: Center(
          heightFactor: 1,
          child: IconButton.filledTonal(
            key: const ValueKey('straighten-toggle'),
            isSelected: _straighten,
            style: toggleToolStyle(context),
            selectedIcon: const Icon(Symbols.show_chart, size: 20, fill: 1),
            icon: const Icon(Symbols.show_chart, size: 20),
            tooltip: tr(
              _straighten
                  ? 'Straight lines and shapes: on (lines drawn nearly straight are straightened, and drawings very close to a rectangle, ellipse, triangle or diamond become that shape)'
                  : 'Straight lines and shapes: off',
            ),
            onPressed: () {
              setState(() => _straighten = !_straighten);
              widget.repository.settings.set(
                'straighten_lines',
                _straighten ? '1' : '0',
              );
            },
          ),
        )),
      if (_on(Feature.plots)) ...[
        Pop(open: _moreTools, child: Center(
          heightFactor: 1,
          child: IconButton(
            key: const ValueKey('empty-plot'),
            icon: const Icon(Symbols.auto_graph, size: 22),
            tooltip: tr('Place an empty plot to draw into'),
            onPressed: _addEmptyPlot,
          ),
        )),
      ],
    ];
    return Container(
      decoration: BoxDecoration(color: toolBarColor(context), border: toolBarEdge(context, left: true)),
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
      // (as wide as the tools, which the larger touch targets make wider)
      child: SteadyBar(child: ToolColumns(children: tools)),
    );
  }
}
