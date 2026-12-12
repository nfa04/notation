part of 'fixed_page_note_editor.dart';

// A tap on linked ink that started with a finger that does not write (it scrolls): where and when, so that its lifting can open the link.
({int pointer, Offset at, DateTime time, int page})? _inkLinkTap;

/// Lassoed ink as a link: to another note (at a page of it), to a web address or to a page of this note. Every stroke of the selection
/// carries the link (`DrawingStroke.inkLink`), a thin line under the ink shows it, and a tap opens it in the modes that do not write.
extension _EditorInkLink on _FixedPageNoteEditorState {
  /// The strokes of page [page] that can be seen (a link on a hidden layer is not there to tap).
  List<DrawingStroke> _linkableStrokes(int page) => [for (final s in _strokesPerPage[page] ?? const <DrawingStroke>[]) if (s.inkLink != null && _layers.byId(s.layer).visible) s];

  /// The link of the ink at [at] on [page], or null.
  InkLink? _inkLinkAtPoint(int page, Offset at) {
    final list = _linkableStrokes(page);
    return list.isEmpty ? null : inkLinkAt(list, at);
  }

  /// The thin line that marks linked ink.
  Widget _inkLinkOverlay(int pageIndex) {
    final rects = inkLinkRects(_linkableStrokes(pageIndex));
    if (rects.isEmpty) return const SizedBox.shrink();
    return Positioned.fill(
      child: IgnorePointer(child: CustomPaint(key: ValueKey('ink-links-$pageIndex'), painter: _InkLinkPainter([for (final (r, _) in rects) r], Theme.of(context).colorScheme.primary))),
    );
  }

  /// Opens what a tap on linked ink points at. A web address asks first.
  Future<void> _openInkLink(InkLink link) async {
    final messenger = ScaffoldMessenger.of(context);
    switch (link.kind) {
      case InkLinkKind.note:
        final id = link.noteId!;
        if (!await widget.repository.noteExists(id)) {
          if (mounted) messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('That note no longer exists'))));
          return;
        }
        if (widget.onOpenNoteAt != null) {
          widget.onOpenNoteAt!(id, link.page);
        } else {
          widget.onOpenNote?.call(id);
        }
      case InkLinkKind.page:
        final page = link.page!;
        if (page < 0 || page >= _pageCount) {
          messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('That page no longer exists'))));
          return;
        }
        _jumpToPage(page);
      case InkLinkKind.web:
        final uri = link.webAddress;
        if (uri == null) return;
        final ok = await showDialog<bool>(
          context: context,
          builder: (context) => PlatformAlertDialog(
            title: Text(tr('Open this web address?')),
            content: Text.verbatim(uri.toString()),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
              FilledButton(key: const ValueKey('ink-link-open-web'), onPressed: () => Navigator.pop(context, true), child: Text(tr('Open'))),
            ],
          ),
        );
        if (ok == true && mounted) await _openPage(uri);
    }
  }

  /// Asks where the selected ink should lead and sets that on it (or takes the link off), as one step to take back.
  Future<void> _linkSelection() async {
    final strokes = List.of(_selection);
    if (strokes.isEmpty) return;
    final current = strokes.map((s) => s.inkLink).firstWhere((l) => l != null, orElse: () => null);
    final notes = [for (final n in await widget.repository.listNotes()) if (n.id != widget.noteId && !n.locked) n];
    if (!mounted) return;
    final answer = await showDialog<({InkLink? link, bool remove})>(
      context: context,
      builder: (context) => _InkLinkDialog(notes: notes, current: current, pages: _pageCount, titleOf: (id) => notes.where((n) => n.id == id).firstOrNull?.shownTitle),
    );
    if (answer == null || !mounted) return;
    final before = [for (final s in strokes) s.inkLink];
    final InkLink? after = answer.remove ? null : answer.link;
    if (after == null && !answer.remove) return;
    void apply(List<InkLink?> links) {
      for (var i = 0; i < strokes.length; i++) {
        strokes[i].inkLink = links[i];
      }
    }

    setState(() {
      apply(List.filled(strokes.length, after));
      _undoStack.push(UndoStep(() => apply(before), () => apply(List.filled(strokes.length, after))));
    });
    _scheduleSave();
  }
}

class _InkLinkPainter extends CustomPainter {
  final List<Rect> rects;
  final Color color;

  _InkLinkPainter(this.rects, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = color.withValues(alpha: 0.75)
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    for (final r in rects) {
      final y = r.bottom + 4;
      canvas.drawLine(Offset(r.left, y), Offset(r.right, y), line);
      canvas.drawCircle(Offset(r.right, y), 2.5, Paint()..color = color.withValues(alpha: 0.75));
    }
  }

  @override
  bool shouldRepaint(_InkLinkPainter old) => old.color != color || old.rects.length != rects.length || !_sameRects(old.rects, rects);

  static bool _sameRects(List<Rect> a, List<Rect> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// The dialog that asks where a link leads: a note (and a page of it), a web address, or a page of this note.
class _InkLinkDialog extends StatefulWidget {
  final List<NoteSummary> notes;
  final InkLink? current;
  final int pages;
  final String? Function(String id) titleOf;

  const _InkLinkDialog({required this.notes, required this.current, required this.pages, required this.titleOf});

  @override
  State<_InkLinkDialog> createState() => _InkLinkDialogState();
}

class _InkLinkDialogState extends State<_InkLinkDialog> {
  late InkLinkKind _kind = widget.current?.kind ?? InkLinkKind.note;
  late String? _noteId = widget.current?.noteId;
  late final _page = TextEditingController(text: widget.current?.page == null ? '' : '${widget.current!.page! + 1}');
  late final _url = TextEditingController(text: widget.current?.url ?? 'https://');

  @override
  void dispose() {
    _page.dispose();
    _url.dispose();
    super.dispose();
  }

  int? get _pageNumber {
    final n = int.tryParse(_page.text.trim());
    return n == null || n < 1 ? null : n - 1;
  }

  InkLink? get _link => switch (_kind) {
        InkLinkKind.note => _noteId == null ? null : InkLink.note(_noteId!, page: _pageNumber),
        InkLinkKind.web => InkLink.web(_url.text.trim()).webAddress == null ? null : InkLink.web(_url.text.trim()),
        InkLinkKind.page => _pageNumber == null || _pageNumber! >= widget.pages ? null : InkLink.page(_pageNumber!),
      };

  Future<void> _pickNote() async {
    final id = await showDialog<String>(context: context, builder: (context) => NotePickerDialog(notes: widget.notes, title: tr('Link to which note?')));
    if (id != null) setState(() => _noteId = id);
  }

  @override
  Widget build(BuildContext context) {
    final link = _link;
    return PlatformAlertDialog(
      title: Text(tr('Link this writing')),
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 8, children: [
            for (final (k, name) in [(InkLinkKind.note, 'Another note'), (InkLinkKind.web, 'Web address'), (InkLinkKind.page, 'Page in this note')])
              ChoiceChip(key: ValueKey('ink-link-kind-${k.code}'), label: Text(tr(name)), selected: _kind == k, onSelected: (_) => setState(() => _kind = k)),
          ]),
          const SizedBox(height: 12),
          if (_kind == InkLinkKind.note) ...[
            OutlinedButton.icon(
              key: const ValueKey('ink-link-pick-note'),
              icon: const Icon(Symbols.description, size: 18),
              label: Text.verbatim(_noteId == null ? tr('Choose a note') : (widget.titleOf(_noteId!) ?? tr('Untitled')), maxLines: 1, overflow: TextOverflow.ellipsis),
              onPressed: _pickNote,
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('ink-link-page'),
              controller: _page,
              keyboardType: TextInputType.number,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: tr('Page (optional)'), border: const OutlineInputBorder(), isDense: true),
            ),
          ],
          if (_kind == InkLinkKind.web)
            TextField(
              key: const ValueKey('ink-link-url'),
              controller: _url,
              keyboardType: TextInputType.url,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: tr('Web address'), border: const OutlineInputBorder(), isDense: true),
            ),
          if (_kind == InkLinkKind.page)
            TextField(
              key: const ValueKey('ink-link-page'),
              controller: _page,
              keyboardType: TextInputType.number,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: tr('Page (1 to {n})', {'n': widget.pages}), border: const OutlineInputBorder(), isDense: true),
            ),
        ]),
      ),
      actions: [
        if (widget.current != null)
          TextButton(key: const ValueKey('ink-link-remove'), onPressed: () => Navigator.pop(context, (link: null, remove: true)), child: Text(tr('Remove the link'))),
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
        FilledButton(key: const ValueKey('ink-link-save'), onPressed: link == null ? null : () => Navigator.pop(context, (link: link, remove: false)), child: Text(tr('Make a link'))),
      ],
    );
  }
}
