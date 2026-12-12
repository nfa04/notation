part of 'fixed_page_note_editor.dart';

/// The pages of the note as pictures (PNG) in a size to choose: for the web, a screen, print, or a post, a slide or a story. A page is
/// drawn the way the editor shows it, but out of sight: the paper and its lines (or the page of the PDF), the written document, the
/// pictures, highlights, lines and text boxes (formulas included) in the order of the layers; hidden layers are left out.
extension _EditorImageExport on _FixedPageNoteEditorState {
  /// The pages there are to export: the blank notebook without the empty page it always shows after the last used one.
  List<int> get _picturePages => _exportScene().picturePages;

  /// The size of page [i] in the units of the page space.
  Size _pictureSize(int i) => _exportScene().pictureSize(i);

  /// Asks for a size, then makes the pictures and saves them.
  Future<void> _exportImages() async {
    final pages = _picturePages;
    final shown = pages.contains(_visiblePage().$1) ? _visiblePage().$1 : pages.first;
    final choice = await showImageExportDialog(context, pageSize: _pictureSize(shown), pages: pages.length);
    if (choice == null || !mounted) return;
    await _exportPictures(choice.preset, choice.allPages ? pages : [shown], seeThrough: choice.seeThrough);
  }

  /// Makes a picture of each of [pages] and saves them: the one picture, or a ZIP of them.
  Future<void> _exportPictures(ImagePreset preset, List<int> pages, {required bool seeThrough}) async {
    if (pages.isEmpty) return;
    try {
      _setLoadingPdf(true);
      await Future<void>.delayed(Duration.zero); // let the spinner paint
      final made = <Uint8List>[];
      for (final page in pages) {
        if (!mounted) return;
        made.add(await _picturePage(page, preset, seeThrough: seeThrough));
      }
      if (mounted) _setLoadingPdf(false);
      final packed = packPages(_titleController.text, pages, made, 'png', wholeNote: _picturePages.length == 1);
      await _saveExportedFile(packed.bytes, packed.fileName, packed.extension);
    } catch (e) {
      _exportError = userMessage(e);
      if (mounted) {
        _setLoadingPdf(false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Error exporting pictures: {error}', {'error': userMessage(e)}))));
      }
    }
  }

  Future<void> _saveExportedFile(Uint8List bytes, String fileName, String extension) async {
    // an automation (or a test) names the file itself: no dialog, no message
    final target = _exportTo;
    if (target != null) {
      await File(target).writeAsBytes(bytes);
      return;
    }
    final savePath = await saveWithDialog(dialogTitle: tr('Export as pictures'), fileName: fileName, extension: extension, bytes: bytes);
    if (savePath == null) return;
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Successfully exported to {path}', {'path': savePath}))));
    }
  }

  /// A PNG of page [i] in the size of [preset] (see `picturePage`: it draws from the scene, with no editor).
  ///
  /// With [only] the picture is of one layer of the note alone, see-through (for the layers of an OpenRaster file): its lines, pictures
  /// and text boxes at full opacity, or with [paperLayer] the paper, the PDF page, the written document and the highlights.
  /// [area] limits the picture to that part of the page (in the page's units): the picture of a card made from a selection.
  Future<Uint8List> _picturePage(int i, ImagePreset preset, {required bool seeThrough, String? only, double? across, Rect? area}) =>
      picturePage(_exportScene(), i, preset, seeThrough: seeThrough, only: only, across: across, area: area);
}
