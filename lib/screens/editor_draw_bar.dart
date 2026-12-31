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

/// How far the eraser reaches, in the width menu while it erases (the keys of the line width step through them too).
const _eraserSizeOptions = <(double, String)>[
  (5.0, 'Fine (5pt)'),
  (10.0, 'Normal (10pt)'),
  (20.0, 'Wide (20pt)'),
  (35.0, 'Broad (35pt)'),
  (50.0, 'Huge (50pt)'),
];

/// What the width menu answers while the eraser is on, besides a size: the two switches of the eraser.
const _erasePartlyChoice = -1.0, _eraseHighlighterChoice = -2.0;

/// The drawing menu on the right: pens, colours, shapes and plots.
extension _EditorDrawBar on _FixedPageNoteEditorState {
  /// The last entry of the width menu: a slider for any width in between (the pen's or the highlighter's, whichever is in use).
  /// It changes the width as it is moved and leaves the menu open, so the others stay the quick way.
  PopupMenuEntry<double> _customWidthSlider() {
    final (min, max) = _erasing ? (3.0, 60.0) : _highlighter ? (5.0, 100.0) : (0.5, 40.0);
    return PopupMenuItem<double>(
      key: const ValueKey('custom-width'),
      enabled: false, // (it is not picked: it is moved)
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: StatefulBuilder(
        builder: (context, setLocal) {
          final value = _tools.widthInUse.clamp(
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
        _tapeTool = false;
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
    final exportTape = await widget.repository.settings.get(exportStudyTapeSetting);
    final pins = await widget.repository.settings.get('draw_phone_pins');
    final stabiliser = double.tryParse(
      await widget.repository.settings.get('stabiliser_strength') ?? '',
    );
    final perDevice = toolbarPerDeviceFrom(await widget.repository.settings.get(toolbarScopeKey), phone: mounted && MediaQuery.sizeOf(context).shortestSide < 600);
    final (layout, profiles) = await _readToolbars(perDevice);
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
        _toolbarPerDevice = perDevice;
        _toolbarOrder = layout.top;
        _toolbarBottom = layout.bottom;
        _toolbarHidden = layout.hidden;
        _toolbarProfiles = profiles.profiles;
        _activeToolbarProfile = profiles.active;
        _customColors = saved;
        _straighten = straighten != '0';
        _straightenLooseness = looseness;
        _moreTools = more == '1';
        _exportTape = exportTape == '1';
        _phonePins = _decodePins(pins);
        _onionBack = (onionBack ?? 0).clamp(0, 3);
        _onionNext = onionNext == '1';
        _stabiliserStrength = (stabiliser ?? 0).clamp(0.0, 1.0);
      });
    }
  }

  /// The arrangement of the toolbars and the profiles as they are kept for the scope: this device's own, or the synced ones. A device
  /// that has none of its own yet starts from the synced ones.
  Future<(_ToolbarLayout, ({List<ToolbarProfile> profiles, String? active}))> _readToolbars(bool perDevice) async {
    final settings = widget.repository.settings;
    var layout = await settings.get(toolbarLayoutKey(perDevice: perDevice));
    var profiles = await settings.get(toolbarProfilesKey(perDevice: perDevice));
    if (perDevice && layout == null && profiles == null) {
      layout = await settings.get(toolbarLayoutKey(perDevice: false));
      profiles = await settings.get(toolbarProfilesKey(perDevice: false));
    }
    return (_decodeToolbarLayout(layout), decodeToolbarProfiles(profiles));
  }

  /// The ids of the tools pinned to the phone's row, null when none were chosen (or the saved text is unreadable).
  static List<String>? _decodePins(String? saved) {
    if (saved == null) return null;
    try {
      return [for (final id in jsonDecode(saved) as List) id as String];
    } catch (_) {
      return null;
    }
  }

  Future<void> _addCustomColor() async {
    final choice = await pickColorsOnWheel(context, _selectedPenColor, settings: widget.repository.settings, penColours: _customColors);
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
        ..._panelActions.sidePanel(
          'lookup',
          LookupPanel(
            key: const ValueKey('lookup-panel'),
            term: _lookup!.term,
            source: _lookup!.source,
            address: _lookup!.address,
            page: widget.webPage,
            onLinkPage: _refs.linkWebPage,
            onAddText: _refs.addWebText,
            language: _refs.translateTo,
            onLanguage: _refs.setTranslateTo,
            onClose: () => _panels.close(SidePanel.lookup),
          ),
        ),
      if (_assistantOpen && _assistant != null && wide)
        ..._panelActions.sidePanel(
          'assistant',
          AssistantPanel(
            desk: _jobDesk(),
            key: const ValueKey('assistant-panel'),
            ai: widget.ai!,
            chat: _assistant!,
            onClose: () => _panels.close(SidePanel.assistant),
            onJumpToPage: _jumpToPage,
            onShowPassage: _showPassage,
            onShowReading: _showReading,
            onAnswerCards: widget.cards == null || !_on(Feature.flashcards) ? null : (r) => unawaited(_cardsFromText(r)),
            onAnswerLink: (r) => unawaited(_linkText(r)),
            onOpenSource: _openCitedSource,
            onPlayMoment: _openCitedMoment,
            onShowChange: (step) => _showAgentChange(summary: step.action.summary),
            onAddToNote: _addGenerated,
            flashcards: _on(Feature.flashcards),
            unread: _unreadInk(),
            onKeepCards: widget.cards == null ? null : (cards) => widget.cards!.addAll(widget.noteId, cards),
            showMade: _assistantMade,
            onCoach: _canCoach ? () => unawaited(_openCoach()) : null,
            quote: _assistantQuote,
            made: (_) => _generatedPanel(),
            tutorEmpty: widget.student == null ? null : (context) => _tutorStarters(context, _assistant!, widget.student!),
            tutorKnows: widget.student == null ? null : (context, onBack) => _tutorKnows(context, _assistant!, widget.student!, onBack),
            onShowWork: _math.showWorkLine,
          ),
        ),
      if (_coachOpen && wide) ..._panelActions.sidePanel('coach-side', _coachPanel()),
      if (_quotesOpen && wide) ..._panelActions.sidePanel('quotes-side', _refs.quotesPanel(close: () => _panels.close(SidePanel.quotes))),
      if (_historyOpen && widget.history != null && wide) ..._panelActions.sidePanel('history', _panelActions.historyPanel(onClose: () => _panels.close(SidePanel.history))),
      if (_layersOpen && wide) ..._panelActions.sidePanel('layers', _layersPanel(onClose: () => _panels.close(SidePanel.layers))),
      if (_outlineOpen && wide) ..._panelActions.sidePanel('outline', _panelActions.outlinePanel(onClose: () => _panels.close(SidePanel.outline))),
      if (_findOpen && wide) ..._panelActions.sidePanel('find', _findPanel()),
      if (_pictureEditing != null && wide) ..._panelActions.sidePanel('picture-edit', _pictureEditPanel()),
      if (_stampsOpen && wide) ..._panelActions.sidePanel('stamps', _panelActions.stampsPanel(onClose: () => _panels.close(SidePanel.stamps))),
      if (_audioOpen && widget.audio != null && wide) ..._panelActions.sidePanel('audio', _media.audioPanel(onClose: () => _panels.close(SidePanel.audio))),
    ];
    // on a phone the drawing tools stand in a row below the page (upright) or in a slim column that scrolls (sideways), and the
    // written document's formatting is a row above the keyboard
    final phone = _phoneBars;
    final size = MediaQuery.sizeOf(context);
    final upright = phone && size.width < size.height;
    final Widget? phoneRow = !phone
        ? null
        : draw && upright
            ? ListenableBuilder(listenable: _tools, builder: (context, _) => _buildPhoneDrawRow())
            : _refs.documentBarAtSide
                ? _refs.documentPhoneRow()
                : null;
    // (the bars slide in and out, so that the page does not jump aside)
    final bars = PageWithSideBars(
      pages: _focusGroup(5, pages),
      pagesDrop: _rulerExtent,
      pagesScale: () => _pageScale,
      // (the panels fill the height, whatever they hold)
      panels: panelItems().isEmpty
          ? null
          : _focusGroup(6, Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: panelItems())),
      first: !draw || (phone && upright)
          ? null
          : _focusGroup(4, _beside(ListenableBuilder(listenable: _tools, builder: (context, _) => phone ? _buildPhoneDrawColumn() : _buildDrawToolBar()))),
      second: _refs.documentBarAtSide && !phone ? _focusGroup(4, _beside(SteadyBar(child: _refs.documentSideBar()))) : null,
    );
    if (!phone) return bars;
    return Column(children: [Expanded(child: bars), if (phoneRow != null) _focusGroup(4, phoneRow)]);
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
        _tapeTool = false;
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
        _tapeTool = false;
        _lassoPath = null;
      }),
      itemBuilder: (context) => [
        for (final tool in ShapeTool.values)
          PopupMenuItem(
            key: ValueKey('shape-${tool.name}'),
            value: tool,
            child: Row(
              children: [
                shapeIcon(tool),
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
        child: shapeIcon(
          _shape,
          color: shaped ? scheme.onSecondaryContainer : null,
        ),
      ),
    );
  }

  /// One colour of the palette: a tap draws in it, a long press takes an added one away.
  Widget _colorSwatch(Color color) {
    final picked = !_erasing && !_lassoing && _selectedPenColor.toARGB32() == color.toARGB32();
    return _ColorSwatch(
      color: color,
      picked: picked,
      label: tr('Pen colour: {color}', {'color': colorName(color)}),
      onTap: () {
        _leaveSpecialTools(bucket: false, clearLassoPath: false);
        _tools.useColor(color);
      },
      onLongPress: _customColors.any((c) => c.toARGB32() == color.toARGB32())
          ? () => _removeCustomColor(color) // only added colours can go
          : null,
    );
  }

  /// The menu of line widths, with the dot that shows the width in use.
  Widget _widthMenu() => PopupMenuButton<double>(
        key: const ValueKey('stroke-size'),
        tooltip: tr('Stroke Size'),
        position: PopupMenuPosition.under,
        icon: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6 + (_erasing ? _tools.eraserRadius : _highlighter ? _highlighterWidth / 2 : _strokeWidth).clamp(1.5, 20.0),
              height: 6 + (_erasing ? _tools.eraserRadius : _highlighter ? _highlighterWidth / 2 : _strokeWidth).clamp(1.5, 20.0),
              decoration: _erasing
                  ? BoxDecoration(border: Border.all(color: Theme.of(context).colorScheme.onSurface, width: 1.5), shape: BoxShape.circle)
                  : BoxDecoration(color: _selectedPenColor, shape: BoxShape.circle),
            ),
            const Icon(Symbols.arrow_drop_down, size: 16),
          ],
        ),
        onSelected: (newWidth) {
          if (newWidth == _erasePartlyChoice) {
            _tools.erasesPartly = !_tools.erasesPartly;
          } else if (newWidth == _eraseHighlighterChoice) {
            _tools.erasesOnlyHighlighter = !_tools.erasesOnlyHighlighter;
          } else {
            _tools.widthInUse = newWidth;
          }
        },
        itemBuilder: (context) => [
          if (_erasing) ...[
            for (final (size, label) in _eraserSizeOptions) PopupMenuItem(value: size, child: Text(label)),
            const PopupMenuDivider(),
            CheckedPopupMenuItem(key: const ValueKey('erase-partly'), value: _erasePartlyChoice, checked: _tools.erasesPartly, child: Text(tr('Erase only the part under the eraser'))),
            CheckedPopupMenuItem(key: const ValueKey('erase-highlighter'), value: _eraseHighlighterChoice, checked: _tools.erasesOnlyHighlighter, child: Text(tr('Erase only the highlighter'))),
          ] else if (_highlighter)
            for (final (width, label) in _highlighterWidthOptions) PopupMenuItem(value: width, child: Text(label))
          else
            for (final (width, label) in _penWidthOptions) PopupMenuItem(value: width, child: Text(label)),
          const PopupMenuDivider(),
          _customWidthSlider(),
        ],
      );

  /// The ordinary pen (what is left when nothing else is chosen): the phone's bar has a button for it.
  Widget _penButton() => IconButton.filledTonal(
        key: const ValueKey('pen-button'),
        isSelected: !_erasing && !_lassoing && !_highlighter && _brush == penBrushId,
        style: toggleToolStyle(context),
        selectedIcon: const Icon(Symbols.edit, size: 20, fill: 1),
        icon: const Icon(Symbols.edit, size: 20),
        tooltip: tr('Pen'),
        onPressed: () {
          _leaveSpecialTools(clearLassoPath: false);
          _tools.choose();
        },
      );

  String _toolTipWithShortcut(String label, String actionId) {
    final key = _shortcuts.bindingsOf(actionId).firstOrNull?.label();
    final base = tr(label);
    return key == null ? base : '$base ($key)';
  }

  /// Every tool of the drawing bar by its id, in the order of the bar. Each is only built if its feature is on. The wide bar lays them
  /// out in columns; the phone's bar pins some of them in a row and puts all of them in a sheet.
  Map<String, Widget> _drawToolMap() => <String, Widget>{
        if (_availableBrushes.length > 1) 'brush': _brushButton(),
        if (_on(Feature.highlighter))
          'highlighter': IconButton.filledTonal(
            key: const ValueKey('highlighter-button'),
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
        if ((widget.extensions?.drawTools ?? const []).isNotEmpty) 'extension': _drawToolButton(),
        if (_on(Feature.layers)) 'layers': _layersButton(),
        if (_on(Feature.shapes)) ...{
          'shape': _shapeButton(),
          'shape-style': IconButton(
            key: const ValueKey('shape-style'),
            tooltip: tr('Style of the shapes: line, dashes and fill'),
            icon: Icon(Symbols.format_color_fill, size: 20, color: _shapeFill ?? _selectedPenColor),
            onPressed: _chooseShapeStyle,
          ),
          'route': _routeButton(),
        },
        'eraser': IconButton.filledTonal(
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
        if (_on(Feature.lasso))
          'lasso': IconButton.filledTonal(
            isSelected: _lassoing,
            style: toggleToolStyle(context),
            selectedIcon: const Icon(Symbols.gesture, size: 20, fill: 1),
            icon: const Icon(Symbols.gesture, size: 20),
            tooltip: tr('Lasso: draw around drawings, text boxes and pictures to select them'),
            onPressed: () {
              _leaveSpecialTools(clearLassoPath: _lassoing);
              _tools.toggleLasso();
            },
          ),
        'add-color': IconButton(
          icon: const Icon(Symbols.add_circle_outline, size: 22),
          tooltip: tr('Add a colour (hold an added colour to remove it)'),
          onPressed: _addCustomColor,
        ),
        if (_on(Feature.colorPicker))
          'eyedropper': IconButton.filledTonal(
            key: const ValueKey('eyedropper-button'),
            isSelected: _picking,
            style: toggleToolStyle(context),
            selectedIcon: const Icon(Symbols.colorize, size: 20, fill: 1),
            icon: const Icon(Symbols.colorize, size: 20),
            tooltip: _toolTipWithShortcut('Eyedropper: touch anything on the page to draw in its colour', 'tool.eyedropper'),
            onPressed: _toggleEyedropper,
          ),
        if (_on(Feature.fillBucket)) ...{
          'bucket': IconButton.filledTonal(
            key: const ValueKey('fill-bucket-button'),
            isSelected: _bucketOn,
            style: toggleToolStyle(context),
            selectedIcon: const Icon(Symbols.format_color_fill, size: 20, fill: 1),
            icon: const Icon(Symbols.format_color_fill, size: 20),
            tooltip: _toolTipWithShortcut('Fill bucket: touch a closed area to fill it with the pen colour', 'tool.fillBucket'),
            onPressed: _toggleBucket,
          ),
          'bucket-gap': _fillGapButton(),
        },
        if (_on(Feature.insertSpace))
          'space': IconButton.filledTonal(
            key: const ValueKey('insert-space-button'),
            isSelected: _gapOn,
            style: toggleToolStyle(context),
            selectedIcon: const Icon(Symbols.expand, size: 20, fill: 1),
            icon: const Icon(Symbols.expand, size: 20),
            tooltip: _toolTipWithShortcut('Insert space: press on the page and drag down to push everything below down, or up to take space out', 'tool.insertSpace'),
            onPressed: _toggleGapTool,
          ),
        if (_on(Feature.studyTape)) ...{
          'tape': IconButton.filledTonal(
            key: const ValueKey('study-tape-button'),
            isSelected: _tapeOn,
            style: toggleToolStyle(context),
            selectedIcon: const Icon(Symbols.layers_clear, size: 20, fill: 1),
            icon: const Icon(Symbols.layers_clear, size: 20),
            tooltip: tr('Study tape: drag over an answer to hide it, tap the tape to peel it back'),
            onPressed: _toggleTapeTool,
          ),
          'tape-menu': _tapeMenu(),
        },
        'width': _widthMenu(),
        ..._rareDrawTools(),
      };

  /// The tools that come and go with what is chosen: whether they are there now, null for a tool that is always there.
  bool? _drawToolComes(String id) => switch (id) {
        'shape-style' => _shape != ShapeTool.freehand && !_erasing && !_lassoing,
        'route' => _connecting,
        'bucket-gap' => _bucketOn,
        'tape-menu' => _tapeOn,
        _ => null,
      };

  /// The tools of the "more" part of the bar (the wide bar folds them away until the person opens them).
  Map<String, Widget> _rareDrawTools() => <String, Widget>{
        'clear-page': IconButton(
          key: const ValueKey('clear-page'),
          icon: const Icon(Symbols.cleaning_services, size: 22),
          tooltip: tr('Clear the drawings and highlights on this page'),
          onPressed: _clearPage,
        ),
        if (!_infinite) 'zoom-box': _zoomBoxButton(),
        if (_on(Feature.guides)) 'guides': _guidesButton(),
        if (_on(Feature.stabiliser)) 'stabiliser': _stabiliserButton(),
        if (_on(Feature.symmetry)) 'symmetry': _symmetryButton(),
        if (_on(Feature.shapes))
          'straighten': IconButton.filledTonal(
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
              widget.repository.settings.set('straighten_lines', _straighten ? '1' : '0');
            },
          ),
        if (_on(Feature.plots))
          'empty-plot': IconButton(
            key: const ValueKey('empty-plot'),
            icon: const Icon(Symbols.auto_graph, size: 22),
            tooltip: tr('Place an empty plot to draw into'),
            onPressed: _addEmptyPlot,
          ),
      };

  /// The tools of the drawing bar that stand in a row on a phone until the person chooses others: the pen, the highlighter, the eraser
  /// and the lasso, the colour and the width.
  static const _defaultPhonePins = ['pen', 'highlighter', 'eraser', 'lasso', 'color', 'width'];

  /// The tools that stand in the row of a phone, in their order (those the settings have switched off are left out).
  List<String> _phonePinned(Map<String, Widget> tools) => [for (final id in _phonePins ?? _defaultPhonePins) if (id == 'pen' || id == 'color' || tools.containsKey(id)) id];

  Future<void> _setPhonePins(List<String> pins) async {
    setState(() => _phonePins = pins);
    await widget.repository.settings.set('draw_phone_pins', jsonEncode(pins));
  }

  /// [tool] with the room of a finger.
  Widget _phoneSized(Widget tool) => ConstrainedBox(constraints: const BoxConstraints(minWidth: 44, minHeight: 44), child: Center(child: tool));

  /// The button of the colour in use that opens the palette (a phone has no room for the palette in a row).
  Widget _colorOpener() => IconButton(
        key: const ValueKey('color-opener'),
        tooltip: tr('Pen colours'),
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        icon: Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(color: _selectedPenColor, shape: BoxShape.circle, border: Border.all(color: Theme.of(context).colorScheme.outline, width: 1.5)),
        ),
        onPressed: _openColorSheet,
      );

  List<Widget> _paletteForPhone(Map<String, Widget> tools) => [for (final c in [...drawColors, ..._customColors]) _phoneSized(_colorSwatch(c)), _phoneSized(tools['add-color']!)];

  /// The palette, in a sheet over the page.
  Future<void> _openColorSheet() => showModalBottomSheet<void>(
        context: context,
        builder: (sheet) => SafeArea(
          child: ListenableBuilder(
            listenable: _tools,
            builder: (_, _) => Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(key: const ValueKey('color-sheet'), alignment: WrapAlignment.center, crossAxisAlignment: WrapCrossAlignment.center, spacing: 4, children: _paletteForPhone(_drawToolMap())),
            ),
          ),
        ),
      );

  /// The sheet with every tool of the drawing bar, the palette and the widths; a tool can be pinned to the row (or taken off it) when
  /// "Choose the tools in the row" is on.
  Future<void> _openDrawSheet() async {
    var choosing = false;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: StatefulBuilder(
          builder: (sheet, setSheet) => ListenableBuilder(
            listenable: _tools,
            builder: (_, _) {
              final tools = _drawToolMap();
              final pinned = _phonePinned(tools);
              final rare = _rareDrawTools();
              Widget tile(String id, Widget tool) => Stack(
                    alignment: Alignment.center,
                    children: [
                      IgnorePointer(ignoring: choosing, child: _phoneSized(tool)),
                      if (choosing)
                        Positioned.fill(
                          child: InkWell(
                            key: ValueKey('pin-$id'),
                            borderRadius: BorderRadius.circular(8),
                            onTap: () {
                              _setPhonePins(pinned.contains(id) ? ([...pinned]..remove(id)) : [...pinned, id]);
                              setSheet(() {});
                            },
                            child: Align(alignment: Alignment.topRight, child: Icon(pinned.contains(id) ? Symbols.push_pin : Symbols.add_circle_outline, size: 14, fill: pinned.contains(id) ? 1 : 0)),
                          ),
                        ),
                    ],
                  );
              bool shown(String id) => _drawToolComes(id) ?? true;
              final main = ['pen', for (final k in tools.keys) if (!rare.containsKey(k) && k != 'add-color' && k != 'width' && shown(k)) k, 'width'];
              return ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(
                    child: SingleChildScrollView(
                      key: const ValueKey('draw-sheet'),
                      padding: const EdgeInsets.all(12),
                      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Wrap(spacing: 4, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                          for (final id in main) tile(id, id == 'pen' ? _penButton() : tools[id]!),
                          tile('color', _colorOpener()),
                        ]),
                        const Divider(),
                        Wrap(spacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: _paletteForPhone(tools)),
                        if (rare.isNotEmpty) ...[
                          const Divider(),
                          Wrap(spacing: 4, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [for (final id in rare.keys) tile(id, tools[id]!)]),
                        ],
                      ]),
                    ),
                  ),
                  const Divider(height: 1),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      key: const ValueKey('draw-sheet-choose'),
                      onPressed: () => setSheet(() => choosing = !choosing),
                      icon: Icon(choosing ? Symbols.check : Symbols.push_pin, size: 18),
                      label: Text(tr(choosing ? 'Done' : 'Choose the tools in the row')),
                    ),
                  ),
                ]),
              );
            },
          ),
        ),
      ),
    );
  }

  /// The drawing tools on a phone held upright: one row below the page (the pinned tools, scrolling sideways, and the button that
  /// opens the sheet with all the others).
  Widget _buildPhoneDrawRow() {
    final tools = _drawToolMap();
    return Material(
      key: const ValueKey('draw-row'),
      color: toolBarColor(context),
      child: SizedBox(
        height: 52,
        child: Row(children: [
          _noteToolsButton(),
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              children: [
                for (final id in _phonePinned(tools))
                  if (id == 'pen')
                    _phoneSized(_penButton())
                  else if (id == 'color')
                    _colorOpener()
                  else if (_drawToolComes(id) ?? true)
                    _phoneSized(tools[id]!),
              ],
            ),
          ),
          IconButton(
            key: const ValueKey('draw-more-sheet'),
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            icon: const Icon(Symbols.more_horiz, size: 22),
            tooltip: tr('More tools'),
            onPressed: _openDrawSheet,
          ),
        ]),
      ),
    );
  }

  /// The drawing tools on a phone held sideways: one slim column at the side of the page that scrolls, with everything in it.
  Widget _buildPhoneDrawColumn() {
    final tools = _drawToolMap();
    return Container(
      key: const ValueKey('draw-column'),
      decoration: BoxDecoration(color: toolBarColor(context), border: toolBarEdge(context, left: true)),
      width: 56,
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(children: [
          _noteToolsButton(),
          _phoneSized(_penButton()),
          for (final id in tools.keys)
            if (id != 'add-color' && id != 'width' && (_drawToolComes(id) ?? true)) _phoneSized(tools[id]!),
          const ToolGroupDivider(width: 32, height: 12),
          for (final c in [...drawColors, ..._customColors]) _phoneSized(_colorSwatch(c)),
          _phoneSized(tools['add-color']!),
          const ToolGroupDivider(width: 32, height: 12),
          _phoneSized(tools['width']!),
        ]),
      ),
    );
  }

  Widget _buildDrawToolBar() {
    final all = _drawToolMap();
    // (a tool that comes and goes folds in and out; the others stand as they are)
    Widget? one(String id) {
      final tool = all[id];
      if (tool == null) return null;
      final centred = Center(heightFactor: 1, child: tool);
      final comes = _drawToolComes(id);
      return comes == null ? centred : Pop(open: comes, child: centred);
    }

    Widget? rare(String id) => all[id] == null ? null : Pop(open: _moreTools, child: Center(heightFactor: 1, child: all[id]!));
    const gap = SizedBox(height: 8);
    final tools = <Widget>[
      ?one('brush'),
      ?one('highlighter'),
      ?one('extension'),
      ?one('layers'),
      gap,
      gap,
      if (_on(Feature.shapes)) ...[
        ?one('shape'),
        ?one('shape-style'),
        ?one('route'),
        gap,
      ],
      ?one('eraser'),
      gap,
      gap,
      ?one('lasso'),
      gap,
      const ToolGroupDivider(width: 32, height: 24),
      for (final color in [...drawColors, ..._customColors]) Center(heightFactor: 1, child: _colorSwatch(color)),
      ?one('add-color'),
      ?one('eyedropper'),
      ?one('bucket'),
      ?one('bucket-gap'),
      ?one('space'),
      ?one('tape'),
      ?one('tape-menu'),
      const ToolGroupDivider(width: 32, height: 24),
      ?one('width'),
      gap,
      gap,
      const ToolGroupDivider(width: 32, height: 24),
      Center(
        heightFactor: 1,
        child: IconButton(
          key: const ValueKey('more-tools'),
          icon: Icon(_moreTools ? Symbols.expand_less : Symbols.more_horiz, size: 22),
          tooltip: _moreTools ? tr('Fewer tools') : tr('More tools: guides, stabiliser, symmetry, straightening, clear the page'),
          onPressed: () {
            setState(() => _moreTools = !_moreTools);
            unawaited(widget.repository.settings.set('draw_bar_more', _moreTools ? '1' : '0'));
          },
        ),
      ),
      ?rare('clear-page'),
      ?rare('zoom-box'),
      ?rare('guides'),
      ?rare('stabiliser'),
      ?rare('symmetry'),
      ?rare('straighten'),
      ?rare('empty-plot'),
    ];
    return Container(
      decoration: BoxDecoration(color: toolBarColor(context), border: toolBarEdge(context, left: true)),
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
      // (as wide as the tools, which the larger touch targets make wider)
      child: SteadyBar(child: ToolColumns(children: tools)),
    );
  }
}

/// A keyboard-focusable palette colour swatch with visible focus highlight.
class _ColorSwatch extends StatefulWidget {
  final Color color;
  final bool picked;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const _ColorSwatch({
    required this.color,
    required this.picked,
    required this.label,
    required this.onTap,
    this.onLongPress,
  });

  @override
  State<_ColorSwatch> createState() => _ColorSwatchState();
}

class _ColorSwatchState extends State<_ColorSwatch> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final borderColor = widget.picked
        ? scheme.primary
        : (_focused ? scheme.onSurface.withValues(alpha: 0.7) : Colors.transparent);
    return Semantics(
      button: true,
      selected: widget.picked,
      label: widget.label,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Material(
          type: MaterialType.transparency,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            customBorder: const CircleBorder(),
            focusColor: scheme.primary.withValues(alpha: 0.22),
            onFocusChange: (v) {
              if (_focused != v && mounted) setState(() => _focused = v);
            },
            onTap: widget.onTap,
            onLongPress: widget.onLongPress,
            child: Container(
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: borderColor, width: 2),
              ),
              child: CircleAvatar(radius: 9, backgroundColor: widget.color),
            ),
          ),
        ),
      ),
    );
  }
}
