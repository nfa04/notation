part of 'fixed_page_note_editor.dart';

/// The two buttons of the note: "Export..." (every format the note can be saved as) and "Share..." (every way to put it in front of
/// somebody else). Each opens one sheet that lists them, so the bars hold two buttons and not a dozen.
extension _EditorExportShare on _FixedPageNoteEditorState {
  Widget _exportButton() => IconButton(
        key: const ValueKey('export-button'),
        tooltip: tr('Export...'),
        visualDensity: _barDensity,
        icon: const Icon(Symbols.ios_share, size: 20),
        onPressed: _openExportSheet,
      );

  /// Handing a file to another app through the system's share sheet: where the system has one.
  bool get _canSendToApp => !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS || Platform.isWindows);

  /// Whether any way to share is there.
  bool get _canShare => (widget.collab != null && _on(Feature.live)) || widget.collab?.nativeShares != null || widget.publisher != null || _canSendToApp;

  Widget? _shareButton() {
    if (!_canShare) return null;
    final live = widget.collab != null && _live != null && _live!.state != SessionState.ended;
    return IconButton(
      key: const ValueKey('share-button'),
      tooltip: tr(live ? 'Share... (a live session is on)' : 'Share...'),
      visualDensity: _barDensity,
      icon: Badge(isLabelVisible: live, smallSize: 8, child: const Icon(Symbols.share, size: 20)),
      onPressed: _openShareSheet,
    );
  }

  Widget _sheetTile(IconData icon, String label, VoidCallback onTap, {Key? key, bool enabled = true}) =>
      ListTile(key: key, enabled: enabled, leading: Icon(icon), title: Text.verbatim(label), onTap: enabled ? onTap : null);

  Widget _sheetHeading(String label) => Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 4),
        child: Text.verbatim(label, style: Theme.of(context).textTheme.labelLarge),
      );

  Future<void> _showSheet(String title, List<Widget> Function(void Function(VoidCallback run) pick) items) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) {
        void pick(VoidCallback run) {
          Navigator.pop(sheet);
          // (the sheet is gone first: what opens next opens over the editor)
          run();
        }

        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.8),
            child: ListView(shrinkWrap: true, children: [
              Padding(padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 4), child: Text.verbatim(title, style: Theme.of(sheet).textTheme.titleMedium)),
              ...items(pick),
            ]),
          ),
        );
      },
    );
  }

  Future<void> _openExportSheet() {
    final busy = _isLoadingPdf;
    final ext = widget.extensions?.exporters ?? const [];
    return _showSheet(tr('Export...'), (pick) => [
          if (_on(Feature.pdf) && !_infinite) ...[
            _sheetTile(Symbols.picture_as_pdf, tr('Export as PDF'), () => pick(_exportPdf), key: const ValueKey('export-pdf-button'), enabled: !busy),
            // (a PDF with form fields: whether they are made part of the pages)
            ValueListenableBuilder<bool>(
              valueListenable: _forms.hasFields,
              builder: (context, has, _) => !has
                  ? const SizedBox.shrink()
                  : ValueListenableBuilder<bool>(
                      valueListenable: _forms.flatten,
                      builder: (context, flat, _) => CheckboxListTile(
                        key: const ValueKey('export-pdf-flatten'),
                        value: flat,
                        title: Tooltip(
                          message: tr('Makes what was filled in part of the pages, so the fields can no longer be changed. Off: the fields stay fillable. A note made of several PDFs always has what was filled in written into the pages.'),
                          child: Text.verbatim(tr('Flatten form fields')),
                        ),
                        onChanged: (_) => _forms.flatten.value = !flat,
                      ),
                    ),
            ),
          ],
          if (_on(Feature.exportImages)) ...[
            _sheetTile(Symbols.image, tr('Export as pictures'), () => pick(_exportImages), key: const ValueKey('export-images-button'), enabled: !busy),
            _sheetTile(Symbols.polyline, tr('Export as SVG (shapes for a vector program)'), () => pick(_exportSvg), key: const ValueKey('export-svg-button'), enabled: !busy),
            _sheetTile(Symbols.layers, tr('Export with layers (OpenRaster, for Krita or GIMP)'), () => pick(_exportOra), key: const ValueKey('export-ora-button'), enabled: !busy),
          ],
          _sheetTile(Symbols.article, tr('Export the whole note as Markdown'), () => pick(_exportNoteMarkdown), key: const ValueKey('export-markdown-button'), enabled: !busy),
          if (widget.noteFiles != null && _on(Feature.noteFiles))
            _sheetTile(Symbols.save_alt_rounded, tr('Save this note as a Notation file (.notation), to keep or to open on another device'),
                () => pick(() => saveNoteAsFile(context, widget.noteFiles!, widget.noteId, _titleController.text, beforeExport: _saveNow)),
                key: const ValueKey('save-note-file')),
          if (widget.cards != null && _on(Feature.flashcards))
            _sheetTile(Symbols.style, tr('Export to Anki'), () => pick(() => exportCardsToAnki(context, widget.cards!, repository: widget.repository, source: widget.noteId)), key: const ValueKey('export-anki')),
          if (_hasDocument) ...[
            _sheetHeading(tr('Export the document')),
            Column(key: const ValueKey('export-document'), children: [
              _sheetTile(Symbols.print, tr('Print preview...'), () => pick(() => unawaited(_exportDocument('preview'))), key: const ValueKey('export-document-preview'), enabled: !busy),
              for (final (kind, label) in const [
                ('pdf', 'PDF, cut into pages'),
                ('docx', 'Word document (.docx)'),
                ('html', 'Web page (.html)'),
                ('md', 'Markdown (.md)'),
                ('tex', 'LaTeX (.tex)'),
                ('txt', 'Plain text (.txt)'),
              ])
                _sheetTile(Symbols.description, tr(label), () => pick(() => unawaited(_exportDocument(kind))), key: ValueKey('export-document-$kind'), enabled: !busy),
            ]),
          ],
          if (ext.isNotEmpty) ...[
            _sheetHeading(tr('Your extensions')),
            for (final x in ext)
              _sheetTile(Symbols.extension, tr('Export: {name}', {'name': '${x.extension.manifest.name}: ${x.exporter.title}'}), () => pick(() => unawaited(_exportWithExtension(widget.extensions!, x))),
                  key: ValueKey('extension-export-${x.extension.id}-${x.exporter.id}')),
          ],
        ]);
  }

  Future<void> _openShareSheet() => _showSheet(tr('Share...'), (pick) => [
        if (widget.collab != null && _on(Feature.live)) _liveTile(pick),
        if (widget.collab?.nativeShares != null) _sheetTile(Symbols.group, tr('Share with people...'), () => pick(() => unawaited(_shareWithPeople())), key: const ValueKey('share-people')),
        if (widget.publisher != null)
          _sheetTile(Symbols.public, tr('Publish...'), () => pick(() => unawaited(showPublishDialog(context, widget.publisher!, widget.noteId, _titleController.text))), key: const ValueKey('share-publish')),
        if (_canSendToApp) _sheetTile(Symbols.ios_share, tr('Send to another app...'), () => pick(() => unawaited(_sendToApp())), key: const ValueKey('share-system')),
      ]);

  Widget _liveTile(void Function(VoidCallback run) pick) => ListenableBuilder(
        listenable: _collab,
        builder: (context, _) {
          final live = _live != null && _live!.state != SessionState.ended;
          return _sheetTile(live ? Symbols.group : Symbols.group_add, live ? tr('Live session: {n} here', {'n': _live!.participants.length}) : tr('Work on this note together, live'), () => pick(_openLivePanel),
              key: const ValueKey('live-button'));
        },
      );

  Future<void> _shareWithPeople() async {
    await _saveNow();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text.verbatim(_titleController.text.trim().isEmpty ? tr('Untitled') : _titleController.text.trim()),
        content: SizedBox(width: 460, child: SingleChildScrollView(child: SharePeoplePanel(service: widget.collab!.nativeShares!, kind: ShareKind.note, rootId: widget.noteId, beforeShare: _saveNow))),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text.verbatim(tr('Close')))],
      ),
    );
  }

  /// Makes a file of the note (a PDF, else Markdown) and hands it to the system's share sheet.
  Future<void> _sendToApp() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final dir = await getTemporaryDirectory();
      final name = _safeFileName(_titleController.text);
      final pdf = _on(Feature.pdf) && !_infinite;
      final path = '${dir.path}/$name.${pdf ? 'pdf' : 'md'}';
      final problem = pdf ? await exportPdfTo(path) : await exportMarkdownTo(path);
      if (problem != null) throw problem;
      await SharePlus.instance.share(ShareParams(files: [XFile(path)], subject: _titleController.text));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Could not export the document: {error}', {'error': userMessage(e)}))));
    }
  }
}
