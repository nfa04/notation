part of 'fixed_page_note_editor.dart';

/// The page as an OpenRaster file (see `ora_export.dart`): every layer of the note a layer of the file, with its name, opacity,
/// visibility and blend mode, the groups as groups, and the paper (with the page of a PDF and the highlights) as the layer at the
/// bottom; for Krita, GIMP and other programs that paint on layers. The size is chosen as for pictures.
extension _EditorOraExport on _FixedPageNoteEditorState {
  Future<void> _exportOra() async {
    final pages = _picturePages;
    final shown = pages.contains(_visiblePage().$1) ? _visiblePage().$1 : pages.first;
    final choice = await showImageExportDialog(context, pageSize: _pictureSize(shown), pages: pages.length);
    if (choice == null || !mounted) return;
    await _exportOraPages(choice.preset, choice.allPages ? pages : [shown], seeThrough: choice.seeThrough);
  }

  Future<void> _exportOraPages(ImagePreset preset, List<int> pages, {required bool seeThrough}) async {
    if (pages.isEmpty) return;
    try {
      _setLoadingPdf(true);
      await Future<void>.delayed(Duration.zero);
      final made = <Uint8List>[];
      for (final page in pages) {
        if (!mounted) return;
        made.add(await oraPage(_exportScene(), page, preset, seeThrough: seeThrough));
      }
      if (mounted) _setLoadingPdf(false);
      final packed = packPages(_titleController.text, pages, made, 'ora', wholeNote: _picturePages.length == 1);
      await _saveExportedFile(packed.bytes, packed.fileName, packed.extension);
    } catch (e) {
      _exportError = userMessage(e);
      if (mounted) {
        _setLoadingPdf(false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Error exporting pictures: {error}', {'error': userMessage(e)}))));
      }
    }
  }
}
