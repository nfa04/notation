part of 'fixed_page_note_editor.dart';

/// The panels that stand beside the pages on a wide screen (the layers, the outline, the sounds, the assistant, the history, what the
/// AI made, a look-up): one at a time, one width for all of them, a thin bar between them and the note to drag. On a narrow screen
/// each of them is a dialog, a sheet or a page over the note instead.
extension _EditorSidePanels on _FixedPageNoteEditorState {
  /// Whether the screen has room for a panel beside the pages.
  bool get _roomForSidePanel => MediaQuery.of(context).size.width >= _sidePanelFrom;

  /// Shuts every panel beside the pages (the picture being edited too). Call it before opening another one, so that only one is open.
  void _closeSidePanels() {
    _panels.closeAll();
    _endPictureEdit(null);
  }

  /// Opens [panel] beside the pages (and shuts the others), or shuts it if it is open.
  void _toggleSidePanel(SidePanel panel) {
    _closeFindForPanel();
    setState(() {
      _endPictureEdit(null);
      _panels.toggle(panel);
    });
  }

  /// The resize bar and the box of the panel [name] (its bar is keyed '[name]-resize'). The width is not asked of the editor but of
  /// [_panels], and only the box of the panel is built again when it changes (the panel inside it is not, and nor is the editor).
  List<Widget> _sidePanel(String name, Widget child) {
    final screen = MediaQuery.of(context).size.width;
    return [
      MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        child: GestureDetector(
          key: ValueKey('$name-resize'),
          behavior: HitTestBehavior.opaque,
          onHorizontalDragUpdate: (d) => _panels.drag(d.delta.dx, screen),
          child: SizedBox(
            width: 14,
            child: Center(child: Container(width: 4, height: 48, decoration: BoxDecoration(color: Theme.of(context).dividerColor, borderRadius: BorderRadius.circular(2)))),
          ),
        ),
      ),
      ListenableBuilder(listenable: _panels, builder: (context, child) => SizedBox(width: _panels.widthOn(screen), child: child), child: child),
    ];
  }
}
