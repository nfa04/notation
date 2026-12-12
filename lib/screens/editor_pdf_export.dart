part of 'fixed_page_note_editor.dart';

/// The PDF export: the drawing of the pages is in `lib/export/note_pdf_export.dart` and needs no editor; this is what the editor adds
/// (its note in memory as a scene, the handwriting its reader has read ahead, the dialog and the messages).
extension _PdfExport on _FixedPageNoteEditorState {
  /// The note as the exports read it: what is held in memory here, so that unsaved changes are in it.
  ExportScene _exportScene({StudyTapeInExport? tape}) => ExportScene(
        studyTape: tape ?? (_exportTape ? StudyTapeInExport.hidden : StudyTapeInExport.none),
        noteId: widget.noteId,
        title: _titleController.text,
        isBlank: _isBlank,
        infinite: _infinite,
        background: _background,
        layers: _layers,
        paperWidth: _paperWidth,
        basePageHeight: basePageHeight,
        marginLeft: _marginLeft,
        marginRight: _marginRight,
        marginTop: _marginTop,
        marginBottom: _marginBottom,
        document: _documentController,
        nativePages: _nativePages,
        keptDocumentPage: _documentPageKept,
        strokes: _strokesPerPage,
        textBoxes: boxesForExport(_textBoxesPerPage, layouts: _boxes.layouts, context: mounted ? context : null),
        highlights: _highlightsPerPage,
        images: _imagesPerPage,
        totalPages: _totalPages,
        pdf: _pdfDocument,
        pdfTable: _pdfTable,
        pdfPath: _pdfFilePath,
        pdfName: _importedPdfName,
        forms: _forms.source,
        formValues: _forms.values,
        flattenForms: _forms.flatten.value,
        sensitivity: widget.stylus?.effectiveSensitivity ?? 0.6, // (as the pages on the screen have it)
        pageHeight: _heightOf,
        shownHeightOf: _shownHeight,
        inGutterOf: _inGutter,
        citationsOf: _citationsFor,
        pagePng: _pagePng,
        host: () => mounted ? context : null,
        noHostMessage: 'the note was closed',
        alive: () => mounted,
        cards: _isBoard ? _boardCards : null,
      );

  /// The menu beside the PDF export button for a note whose PDFs have form fields: leave them fillable (the default) or flatten them.
  Widget _pdfFormExportOptions() => ValueListenableBuilder<bool>(
        valueListenable: _forms.hasFields,
        builder: (context, has, _) => !has
            ? const SizedBox.shrink()
            : ValueListenableBuilder<bool>(
                valueListenable: _forms.flatten,
                builder: (context, flat, _) => PopupMenuButton<bool>(
                  key: const ValueKey('export-pdf-options'),
                  tooltip: tr('Options for the PDF export'),
                  icon: const Icon(Symbols.tune, size: 20),
                  onSelected: (_) => _forms.flatten.value = !flat,
                  itemBuilder: (context) => [
                    CheckedPopupMenuItem<bool>(
                      key: const ValueKey('export-pdf-flatten'),
                      value: true,
                      checked: flat,
                      child: Tooltip(
                        message: tr('Makes what was filled in part of the pages, so the fields can no longer be changed. Off: the fields stay fillable. A note made of several PDFs always has what was filled in written into the pages.'),
                        child: Text(tr('Flatten form fields')),
                      ),
                    ),
                  ],
                ),
              ),
      );

  /// The text boxes that hold a comment some highlights belong to.
  Set<String> _commentBoxIds() {
    final marked = {
      for (final list in _highlightsPerPage.values)
        for (final h in list)
          if (h.commentBox != null) h.commentBox!,
    };
    return {
      for (final list in _textBoxesPerPage.values)
        for (final b in list)
          if (marked.contains(b.id)) b.id,
    };
  }

  /// The service the exports that need only the stored note go through.
  NoteExportService _exportService() => NoteExportService(widget.repository);

  /// What the handwriting says, to be put under it in the PDF about to be made; null: nothing is (the person switched it off).
  Future<PdfInkText?> _newInkText() async {
    // what the open note has read ahead (by block, as the export has them, also while the maths check reads by rows)
    final ahead = {for (final t in _reader.prefetcher?.toKeep().texts ?? const <({InkCluster block, String text})>[]) t.block.key: t.text};
    final reader = widget.handwriting;
    final canRead = reader != null && _inSettings(Feature.handwriting) && reader.status == HandwritingStatus.installed;
    // (a block the background reader is reading right now is waited for, not read twice; the models do one job at a time)
    final background = _reader.prefetcher;
    final read = !canRead
        ? null
        : background == null
            ? reader.recognize
            : (List<DrawingStroke> strokes) => background.exclusive(() async => background.lookupText(strokes) ?? await reader.recognize(strokes));
    return newInkText(widget.repository, widget.noteId, alsoKnown: ahead, read: read);
  }

  /// Keeps what the export had to read, so that it is not read again (by the next export, a conversion or the search), also for the
  /// open note's reader.
  Future<void> _keepExportReadings(PdfInkText? text) async {
    if (text == null || text.fresh.isEmpty || _lockMode != LockMode.none) return;
    _reader.prefetcher?.seed(texts: {for (final t in text.fresh) t.key: t.text});
    await keepExportReadings(widget.repository, widget.noteId, text);
  }

  Future<void> _saveExportedPdf(Uint8List bytes, PdfExportRun run, String? target) async {
    final unread = run.ink?.unread ?? 0;
    await _keepExportReadings(run.ink);
    // an automation names the file itself: no dialog, no message
    if (target != null) {
      await File(target).writeAsBytes(bytes);
      return;
    }
    final savePath = await saveWithDialog(
      dialogTitle: 'Export as PDF',
      fileName: _isBlank
          ? '${_titleController.text.trim().isEmpty ? 'Note' : _titleController.text.trim()}.pdf'
          : 'Annotated_$_importedPdfName',
      extension: 'pdf',
      bytes: bytes,
    );
    if (savePath == null) return;
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text.verbatim(tr('Successfully exported to {path}', {'path': savePath}))));
      if (unread > 0) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text.verbatim(trCount(unread, '1 block of handwriting could not be read in time: it cannot be selected in the PDF',
                '{n} blocks of handwriting could not be read in time: they cannot be selected in the PDF'))));
      }
    }
  }

  /// Exports the note as a PDF: into the file [to] for an automation (null: the person picks one). [prepared] is called once the
  /// open editor is no longer needed (the pages are laid out): the handwriting is read and the file written after that, also when the
  /// note has been left or closed meanwhile. Gives what went wrong, or null.
  Future<String?> _exportPdf({String? to, void Function()? prepared}) async {
    if (_infinite) {
      // (the pages of a PDF are a fixed size; a canvas has none to cut it into)
      final error = tr('A note that is an infinite canvas cannot be exported as a PDF');
      if (to == null) ScaffoldMessenger.maybeOf(context,)?.showSnackBar(SnackBar(content: Text.verbatim(error)));
      return error;
    }
    final run = PdfExportRun(
      await _newInkText(),
      prepared: prepared,
      // (the spinner goes when the editor is no longer needed for an automation's export, the rest goes on unseen, else when it is done)
      laidOut: () {
        if (to != null && mounted) _setLoadingPdf(false);
      },
    );
    try {
      _setLoadingPdf(true);
      final bytes = await renderNotePdf(_exportScene(), run);
      if (mounted) _setLoadingPdf(false);
      await _saveExportedPdf(bytes, run, to);
    } catch (e) {
      // (a note closed meanwhile has nobody to tell)
      if (mounted) {
        _setLoadingPdf(false);
        if (to == null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Error exporting PDF: {error}', {'error': userMessage(e)}))));
      }
      return userMessage(e);
    }
    return null;
  }
}
