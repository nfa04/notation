part of 'fixed_page_note_editor.dart';

/// The sections of the toolbars, with what the list calls them.
const _toolbarSections = <String, String>{
  'note': 'Pages, lock and favourite',
  'mode': 'Select, draw or document',
  'insert': 'Insert text, tables and pictures',
  'page': 'Page background and size',
  'tools': 'Assistant',
  'history': 'History and live work',
  'files': 'PDF and files',
  'more': 'Stamps, mood board and other tools',
};


/// The sections that start in the bottom bar, until the user moves them.
const _defaultBottomSections = {'insert', 'page', 'files', 'more'};

typedef _ToolbarLayout = ({List<String> top, List<String> bottom, Set<String> hidden});

/// The saved layout; anything unreadable means the default.
_ToolbarLayout _decodeToolbarLayout(String? saved) {
  const none = (top: <String>[], bottom: <String>[], hidden: <String>{});
  if (saved == null) return none;
  try {
    final json = jsonDecode(saved) as Map<String, dynamic>;
    List<String> ids(String key) => [for (final id in (json[key] as List? ?? const [])) id as String];
    if (!json.containsKey('top')) {
      // the first version had one bar and called its order "order": keep that order, with the sections that now start below moved down
      final order = ids('order');
      return (
        top: [for (final id in order) if (!_defaultBottomSections.contains(id)) id],
        bottom: [for (final id in order) if (_defaultBottomSections.contains(id)) id],
        hidden: ids('hidden').toSet(),
      );
    }
    return (top: ids('top'), bottom: ids('bottom'), hidden: ids('hidden').toSet());
  } catch (_) {
    return none;
  }
}

/// [order] and [bottomOrder] as the top and bottom bars hold them: the sections of each in that order, then the ones in neither,
/// each in its default bar. No section is in both.
(List<String>, List<String>) _placeToolbarSections(List<String> order, List<String> bottomOrder) {
  final top = <String>[];
  final bottom = <String>[];
  for (final id in order) {
    if (_toolbarSections.containsKey(id) && !top.contains(id)) top.add(id);
  }
  for (final id in bottomOrder) {
    if (_toolbarSections.containsKey(id) && !top.contains(id) && !bottom.contains(id)) bottom.add(id);
  }
  for (final id in _toolbarSections.keys) {
    if (top.contains(id) || bottom.contains(id)) continue;
    (_defaultBottomSections.contains(id) ? bottom : top).add(id);
  }
  return (top, bottom);
}

/// The height of a line of buttons that scrolls sideways, and of the title line above the top one.
const _stripHeight = 44.0;

/// Rearranging the toolbars: which sections show, in what order, and in which bar.
extension _EditorToolbar on _FixedPageNoteEditorState {
  /// What the top and bottom bars hold: the saved order, then the sections never placed, each in its default bar. No section is in both.
  (List<String>, List<String>) _toolbarPlaced() => _placeToolbarSections(_toolbarOrder, _toolbarBottom);

  List<String> _toolbarTopIds() => _toolbarPlaced().$1;
  List<String> _toolbarBottomIds() => _toolbarPlaced().$2;

  /// Whether the bars are laid out for a phone: each in one line that scrolls sideways, instead of wrapping onto rows that eat the page.
  /// The sections, their order, the profile and what is hidden are the same as on a wide screen; only how they are shown changes.
  /// A phone, or a narrow window on a computer (the same laid out for a phone), and a phone held sideways is wide but not high, and rows of buttons would take the page there too.
  bool get _phoneBars {
    final size = MediaQuery.sizeOf(context);
    return size.width < 720 || size.height < 500;
  }

  /// The density of the buttons in the bars: compact as before, the normal size on a phone (a compact button is below 44).
  VisualDensity get _barDensity => _phoneBars ? VisualDensity.standard : VisualDensity.compact;

  /// The theme of what a finger touches: buttons with the 48 px a finger needs to land in (a computer's theme packs them closer).
  ThemeData _fingerTheme(BuildContext context) => Theme.of(context).copyWith(materialTapTargetSize: MaterialTapTargetSize.padded, visualDensity: VisualDensity.standard);

  /// Changes the mode on a phone, in a menu of one button (there is no room for the three segments in the title row). The top bar is the
  /// same in every mode: title, undo and redo, this menu and more; the toolbar's sections are behind the "+" button below.
  Widget _modeMenuButton() {
    final modes = [
      (CanvasInteractionMode.selectText, Symbols.near_me, 'Select', true),
      (CanvasInteractionMode.draw, Symbols.edit, 'Draw', true),
      (CanvasInteractionMode.document, _isBlank || _onWrittenPages ? Symbols.article : Symbols.edit_document, _isBlank || _onWrittenPages ? 'Document' : 'Edit PDF', _isBlank && !_infinite || _pdfEditable || _onWrittenPages),
    ];
    final current = modes.firstWhere((m) => m.$1 == _mode, orElse: () => modes.first);
    return PopupMenuButton<CanvasInteractionMode>(
      key: const ValueKey('mode-menu'),
      tooltip: tr('Select, draw or document'),
      icon: Icon(current.$2, size: 22),
      initialValue: _mode,
      onSelected: _selectMode,
      itemBuilder: (context) => [
        for (final (mode, icon, label, enabled) in modes)
          PopupMenuItem(key: ValueKey('mode-item-${mode.name}'), value: mode, enabled: enabled, child: Row(children: [Icon(icon, size: 20), const SizedBox(width: 12), Text(label)])),
      ],
    );
  }

  /// The button that opens the toolbar's sections (insert, page, files and the others) in a sheet; on a phone it stands at the start of
  /// the row below the page (in a column beside it for drawing with the phone held sideways).
  Widget _noteToolsButton() => IconButton(
        key: const ValueKey('note-tools-plus'),
        tooltip: tr('Insert, page and other tools of the note'),
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        icon: const Icon(Symbols.add, size: 24),
        onPressed: _openNoteTools,
      );

  /// Every section of the toolbars (the top bar's, then the bottom bar's, as arranged; what is hidden stays hidden) in a sheet.
  Future<void> _openNoteTools() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (sheet) => Theme(
          data: _fingerTheme(context),
          child: SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
              child: SingleChildScrollView(
                key: const ValueKey('note-tools-sheet'),
                padding: const EdgeInsets.all(12),
                child: Wrap(
                  spacing: 2,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final b in [..._toolbarButtons(context), ..._toolbarButtons(context, bottom: true)]) ConstrainedBox(constraints: const BoxConstraints(minWidth: 44, minHeight: 44), child: Center(child: b)),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

  /// [buttons] in one line that scrolls sideways (a phone is too narrow for them in one row, and rows of them would take the page);
  /// an arrow stands at the edge where some are out of view.
  Widget _buttonStrip(List<Widget> buttons, {Key? key, bool center = false}) => SizedBox(
        key: key,
        height: _stripHeight,
        width: double.infinity,
        child: OverflowStrip(center: center, children: [for (final b in buttons) Center(child: b)]),
      );

  /// [buttons] beside the title: one line, pushed to the right, that scrolls sideways when they are too many.
  Widget _topLine(List<Widget> buttons) => OverflowStrip(key: const ValueKey('top-line'), children: buttons);

  /// The bar at the bottom of the screen: the formatting bar for the Markdown being edited, and the bottom toolbar. On a phone the
  /// toolbar starts with the "+" button, and Draw and Document have it in their own rows instead.
  Widget? _bottomBars() {
    final formatting = _refs.bottomBar();
    final phone = _phoneBars;
    if (phone && (_mode == CanvasInteractionMode.draw || _refs.documentBarAtSide)) return formatting;
    final buttons = _toolbarBottomIds().isEmpty ? <Widget>[] : _toolbarButtons(context, bottom: true);
    if (buttons.isEmpty && !phone) return formatting;
    final strip = _buttonStrip(buttons, key: const ValueKey('bottom-strip'), center: !phone);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      ?formatting,
      Material(
        elevation: toolBarElevation(context, 3),
        color: isIosLook(context) ? toolBarColor(context) : null,
        shape: toolBarEdge(context, top: true),
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            key: const ValueKey('bottom-toolbar'),
            constraints: const BoxConstraints(minHeight: 52),
            child: phone ? Row(children: [_noteToolsButton(), Expanded(child: strip)]) : strip,
          ),
        ),
      ),
    ]);
  }


  Future<void> _saveToolbar() async {
    final settings = widget.repository.settings;
    final device = _toolbarPerDevice;
    await settings.set(toolbarLayoutKey(perDevice: device), jsonEncode({'top': _toolbarOrder, 'bottom': _toolbarBottom, 'hidden': _toolbarHidden.toList()}));
    if (_toolbarProfiles.isEmpty) {
      await settings.remove(toolbarProfilesKey(perDevice: device));
    } else {
      await settings.set(toolbarProfilesKey(perDevice: device), encodeToolbarProfiles(_toolbarProfiles, _activeToolbarProfile));
    }
  }

  /// Changes to the profile [id]: its bars and its tools replace the ones in use. The settings are not touched: the profile
  /// only leaves out tools that are on there.
  Future<void> _switchToolbarProfile(String id) async {
    final target = _toolbarProfiles.where((p) => p.id == id).firstOrNull;
    if (target == null || id == _activeToolbarProfile) return;
    final placed = _placeToolbarSections(target.top, target.bottom);
    setState(() {
      _activeToolbarProfile = id;
      _toolbarOrder = placed.$1;
      _toolbarBottom = placed.$2;
      _toolbarHidden = {...target.hidden};
    });
    _math.syncMathCheck(); // (the check of the maths is a tool too)
    await _saveToolbar();
  }

  /// Changes to the profile [step] places on in the list (the one before for -1), after the last the first, and says which it is.
  Future<void> _stepToolbarProfile(int step) async {
    final at = _toolbarProfiles.indexWhere((p) => p.id == _activeToolbarProfile);
    final next = _toolbarProfiles[(at + step) % _toolbarProfiles.length];
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(duration: const Duration(seconds: 1), content: Text.verbatim(next.name)));
    await _switchToolbarProfile(next.id);
  }

  /// On a phone the profile choice and the arrange button share one "..." menu, so that the note's title keeps the room.
  Widget _phoneToolbarMenu() {
    final active = _toolbarProfiles.where((p) => p.id == _activeToolbarProfile).firstOrNull;
    const arrange = ' arrange';
    return PopupMenuButton<String>(
      key: const ValueKey('toolbar-more-menu'),
      tooltip: tr('Arrange the toolbars'),
      icon: const Icon(Symbols.more_vert, size: 20),
      onSelected: (v) => v == arrange ? _customizeToolbar() : _switchToolbarProfile(v),
      itemBuilder: (context) => [
        if (_toolbarProfiles.length > 1) ...[
          for (final p in _toolbarProfiles) CheckedPopupMenuItem(key: ValueKey('toolbar-profile-${p.id}'), value: p.id, checked: p.id == active?.id, child: Text(p.name)),
          const PopupMenuDivider(),
        ],
        PopupMenuItem(key: const ValueKey('customize-toolbar'), value: arrange, child: Text(tr('Arrange the toolbars'))),
      ],
    );
  }

  /// The button that changes the profile, once there is more than one. It stays in the app bar, outside the buttons that scroll.
  Widget? _toolbarProfileMenu() {
    if (_toolbarProfiles.length < 2) return null;
    final active = _toolbarProfiles.where((p) => p.id == _activeToolbarProfile).firstOrNull;
    final keyLabel = _shortcuts.bindingsOf('toolbar.nextProfile').firstOrNull?.label();
    final tip = keyLabel == null ? tr('Change the toolbar profile') : '${tr('Change the toolbar profile')} ($keyLabel)';
    return PopupMenuButton<String>(
      key: const ValueKey('toolbar-profile-menu'),
      tooltip: tip,
      onSelected: _switchToolbarProfile,
      itemBuilder: (context) => [
        for (final p in _toolbarProfiles) CheckedPopupMenuItem(key: ValueKey('toolbar-profile-${p.id}'), value: p.id, checked: p.id == active?.id, child: Text(p.name)),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Symbols.dashboard_customize, size: 20),
          const SizedBox(width: 4),
          ConstrainedBox(constraints: const BoxConstraints(maxWidth: 110), child: Text(active?.name ?? '', overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500))),
          const Icon(Symbols.arrow_drop_down, size: 18), // (it is a menu: the name says which toolbars these are, the arrow that they can be changed)
        ]),
      ),
    );
  }

  /// Asks for the name of a profile; null if the question is dismissed or the name is empty.
  Future<String?> _askProfileName(String title, String initial) async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) => _ProfileNameDialog(title: title, initial: initial),
    );
    final trimmed = name?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  Future<void> _customizeToolbar() async {
    final placed = _toolbarPlaced();
    var top = placed.$1;
    var bottom = placed.$2;
    final hidden = {..._toolbarHidden};
    var profiles = [..._toolbarProfiles];
    var active = _activeToolbarProfile;
    // the tools the profile uses (without profiles all of them: what the settings have on is what there is)
    var tools = {...(profiles.where((p) => p.id == active).firstOrNull?.tools ?? toolbarTools)};
    var perDevice = _toolbarPerDevice;

    /// Puts what is being arranged into the profile in use.
    void commit() {
      final i = profiles.indexWhere((p) => p.id == active);
      if (i >= 0) profiles[i] = profiles[i].copyWith(top: top, bottom: bottom, hidden: {...hidden}, tools: {...tools});
    }

    void open(ToolbarProfile p) {
      final placed = _placeToolbarSections(p.top, p.bottom);
      top = placed.$1;
      bottom = placed.$2;
      hidden
        ..clear()
        ..addAll(p.hidden);
      tools = {...p.tools};
      active = p.id;
    }

    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) {
          Widget bar(String title, String keyName, List<String> ids, void Function(List<String>) set, void Function(String) move, IconData moveIcon, String moveTip) =>
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 4),
                  child: Text(tr(title), style: Theme.of(context).textTheme.titleSmall),
                ),
                if (ids.isEmpty)
                  Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(tr('Nothing here. Move a section over from the other bar.'), style: Theme.of(context).textTheme.bodySmall))
                else
                  ReorderableListView(
                    key: ValueKey('toolbar-list-$keyName'),
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    buildDefaultDragHandles: false,
                    onReorderItem: (from, to) => setDialog(() {
                      final moved = [...ids];
                      moved.insert(to, moved.removeAt(from));
                      set(moved);
                    }),
                    children: [
                      for (var i = 0; i < ids.length; i++)
                        ListTile(
                          key: ValueKey('toolbar-${ids[i]}'),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: ReorderableDragStartListener(index: i, child: const Icon(Symbols.drag_handle)),
                          title: Text(tr(_toolbarSections[ids[i]]!)),
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                              key: ValueKey('toolbar-move-${ids[i]}'),
                              tooltip: tr(moveTip),
                              icon: Icon(moveIcon),
                              onPressed: () => setDialog(() => move(ids[i])),
                            ),
                            Switch.adaptive(
                              value: !hidden.contains(ids[i]),
                              onChanged: (on) => setDialog(() => on ? hidden.remove(ids[i]) : hidden.add(ids[i])),
                            ),
                          ]),
                        ),
                    ],
                  ),
              ]);

          Future<void> newProfile() async {
            final name = await _askProfileName('New profile', '');
            if (name == null) return;
            setDialog(() {
              // the first profile is the arrangement in use until now
              if (profiles.isEmpty) {
                active = 'default';
                profiles.add(ToolbarProfile(id: active!, name: tr('Default'), top: top, bottom: bottom, hidden: {...hidden}, tools: {...tools}));
              }
              commit();
              // the new one starts as a copy of what is in front of the user
              final id = 'p${DateTime.now().microsecondsSinceEpoch}';
              profiles.add(ToolbarProfile(id: id, name: name, top: top, bottom: bottom, hidden: {...hidden}, tools: {...tools}));
              active = id;
            });
          }

          Future<void> renameProfile() async {
            final current = profiles.firstWhere((p) => p.id == active);
            final name = await _askProfileName('Rename the profile', current.name);
            if (name == null) return;
            setDialog(() => profiles[profiles.indexOf(current)] = current.copyWith(name: name));
          }

          Future<void> deleteProfile() async {
            final current = profiles.where((p) => p.id == active).firstOrNull;
            if (current == null) return;
            final other = profiles.length == 2 ? profiles.firstWhere((p) => p.id != active) : null;
            final message = switch (profiles.length) {
              1 => tr('Delete "{name}"? Its arrangement will be kept and profiles will be turned off.', {'name': current.name}),
              2 => tr('Delete "{name}"? Only "{other}" will remain, so profiles will be turned off and its arrangement will be kept.', {'name': current.name, 'other': other!.name}),
              _ => tr('Delete "{name}"?', {'name': current.name}),
            };
            final sure = await showDialog<bool>(
              context: context,
              builder: (context) => PlatformAlertDialog(
                title: Text(tr('Delete this profile?')),
                content: Text.verbatim(message),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
                  FilledButton(key: const ValueKey('profile-delete-confirm'), onPressed: () => Navigator.pop(context, true), child: Text(tr('Delete'))),
                ],
              ),
            );
            if (sure != true || !context.mounted) return;
            setDialog(() {
              profiles.removeWhere((p) => p.id == current.id);
              if (profiles.isEmpty) {
                active = null;
              } else if (profiles.length == 1) {
                open(profiles.first);
                profiles.clear();
                active = null;
              } else {
                open(profiles.first);
              }
            });
          }

          Widget profilesSection() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr('Profiles'), style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 4),
                if (profiles.isEmpty)
                  Text(tr('A profile keeps an arrangement of the toolbars with the tools it uses, so you can change between ways of working (drawing, maths...) in one tap.'), style: Theme.of(context).textTheme.bodySmall)
                else
                  Wrap(spacing: 8, runSpacing: 4, children: [
                    for (final p in profiles)
                      ChoiceChip(
                        key: ValueKey('profile-chip-${p.id}'),
                        label: Text(p.name),
                        selected: p.id == active,
                        onSelected: (_) => setDialog(() {
                          commit();
                          open(p);
                        }),
                      ),
                  ]),
                Wrap(spacing: 8, children: [
                  TextButton.icon(key: const ValueKey('profile-new'), onPressed: newProfile, icon: const Icon(Symbols.add, size: 18), label: Text(tr('New profile'))),
                  if (active != null) TextButton.icon(key: const ValueKey('profile-rename'), onPressed: renameProfile, icon: const Icon(Symbols.edit, size: 18), label: Text(tr('Rename'))),
                  if (active != null) TextButton.icon(key: const ValueKey('profile-delete'), onPressed: deleteProfile, icon: const Icon(Symbols.delete_outline, size: 18), label: Text(tr('Delete'))),
                ]),
              ]);

          Widget toolsSection() {
            // only what is on in the settings: a tool that is off there is off in every profile
            final available = [for (final f in toolbarTools) if (_inSettings(f)) f];
            return ExpansionTile(
              key: const ValueKey('toolbar-tools'),
              tilePadding: EdgeInsets.zero,
              title: Text(tr('Tools in this profile'), style: Theme.of(context).textTheme.titleSmall),
              subtitle: Text(tr('The tools that are switched on in the settings. One that is off there is off in every profile.'), style: Theme.of(context).textTheme.bodySmall),
              children: [
                for (final f in available) ...[
                  if (f == available.firstWhere((t) => t.group == f.group))
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 8, bottom: 2),
                        child: Text(tr(f.group.title), style: PaperSection.style(context)),
                      ),
                    ),
                  SwitchListTile.adaptive(
                    key: ValueKey('toolbar-tool-${f.name}'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    secondary: Icon(f.icon, size: 20),
                    title: Text(tr(f.title)),
                    value: tools.contains(f),
                    onChanged: (on) => setDialog(() => on ? tools.add(f) : tools.remove(f)),
                  ),
                ],
              ],
            );
          }

          return PlatformAlertDialog(
            title: Text(tr('Arrange the toolbars')),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        key: const ValueKey('arranging-hint'),
                        profiles.where((p) => p.id == active).firstOrNull != null
                            ? tr('Arranging the toolbars of the profile "{name}". The other profiles keep their own.', {'name': profiles.firstWhere((p) => p.id == active).name})
                            : tr('Arranging the toolbars. Make a profile below to keep several arrangements and switch between them with one tap.'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ),
                  SwitchListTile.adaptive(
                    key: const ValueKey('toolbar-per-device'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('Only on this device')),
                    subtitle: Text(tr('Off: the same toolbars on all your devices. On: this device keeps its own, and they are not synced.'), style: Theme.of(context).textTheme.bodySmall),
                    value: perDevice,
                    onChanged: (on) => setDialog(() => perDevice = on),
                  ),
                  const Divider(),
                  profilesSection(),
                  const Divider(),
                  bar('Top bar', 'top', top, (l) => top = l, (id) {
                    top = [...top]..remove(id);
                    bottom = [...bottom, id];
                  }, Symbols.arrow_downward, 'Move to the bottom bar'),
                  const Divider(),
                  bar('Bottom bar', 'bottom', bottom, (l) => bottom = l, (id) {
                    bottom = [...bottom]..remove(id);
                    top = [...top, id];
                  }, Symbols.arrow_upward, 'Move to the top bar'),
                  const SizedBox(height: 4),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(tr('A section switched off here leaves its buttons out of the bar. A tool switched off in the list below is gone from this profile altogether.'), style: Theme.of(context).textTheme.bodySmall),
                  ),
                  if (active != null) ...[const Divider(), toolsSection()],
                ]),
              ),
            ),
            actions: [
              TextButton(
                key: const ValueKey('toolbar-reset'),
                onPressed: () => setDialog(() {
                  top = [for (final id in _toolbarSections.keys) if (!_defaultBottomSections.contains(id)) id];
                  bottom = [for (final id in _toolbarSections.keys) if (_defaultBottomSections.contains(id)) id];
                  hidden.clear();
                }),
                child: Text(tr('Reset')),
              ),
              FilledButton(onPressed: () => Navigator.pop(context), child: Text(tr('Done'))),
            ],
          );
        },
      ),
    );
    if (!mounted) return;
    final settings = widget.repository.settings;
    if (_toolbarPerDevice && !perDevice) {
      // back to the toolbars of all devices: the shared arrangement comes back, what was arranged for this device alone stays where it is
      await settings.set(toolbarScopeKey, 'all');
      final (layout, saved) = await _readToolbars(false);
      if (!mounted) return;
      setState(() {
        _toolbarPerDevice = false;
        _toolbarOrder = layout.top;
        _toolbarBottom = layout.bottom;
        _toolbarHidden = layout.hidden;
        _toolbarProfiles = saved.profiles;
        _activeToolbarProfile = saved.active;
      });
      _math.syncMathCheck();
      return;
    }
    // (to this device alone: what is in front of the person is kept for it, and the shared one is left as it is)
    if (_toolbarPerDevice != perDevice) await settings.set(toolbarScopeKey, perDevice ? 'device' : 'all');
    _toolbarPerDevice = perDevice;
    commit();
    setState(() {
      _toolbarOrder = top;
      _toolbarBottom = bottom;
      _toolbarHidden = hidden;
      _toolbarProfiles = profiles;
      _activeToolbarProfile = active;
    });
    _math.syncMathCheck();
    await _saveToolbar();
  }
}

class _ProfileNameDialog extends StatefulWidget {
  final String title;
  final String initial;

  const _ProfileNameDialog({required this.title, required this.initial});

  @override
  State<_ProfileNameDialog> createState() => _ProfileNameDialogState();
}

class _ProfileNameDialogState extends State<_ProfileNameDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initial);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PlatformAlertDialog(
        title: Text(tr(widget.title)),
        content: TextField(
          key: const ValueKey('toolbar-profile-name'),
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(hintText: tr('Name')),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, _controller.text), child: Text(tr('OK'))),
        ],
      );
}
