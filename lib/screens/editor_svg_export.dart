part of 'fixed_page_note_editor.dart';

/// The pages of the note as SVG (see `svg_export.dart`): the lines stay shapes, the layers are named groups, for a vector program to
/// open. A written document, the text boxes and a PDF page under the lines are pictures in the file.
extension _EditorSvgExport on _FixedPageNoteEditorState {
  /// Asks for the choices, then makes the files and saves them.
  Future<void> _exportSvg() async {
    final asked = await _askExport(ExportFormat.svg);
    if (asked == null || !mounted) return;
    await _exportSvgPages(asked.pages, seeThrough: asked.choices.seeThrough, name: asked.choices.fileName);
  }

  Future<void> _exportSvgPages(List<int> pages, {required bool seeThrough, String? name}) async {
    if (pages.isEmpty) return;
    try {
      _setLoadingPdf(true);
      await Future<void>.delayed(Duration.zero);
      final made = <Uint8List>[];
      for (final page in pages) {
        if (!mounted) return;
        _exportStep(tr('Making SVG files: page'), made.length + 1, pages.length);
        made.add(Uint8List.fromList(utf8.encode(await svgPage(_exportScene(), page, seeThrough: seeThrough))));
      }
      if (mounted) _setLoadingPdf(false);
      _exportStep(tr('Saving the files'));
      final packed = packPages(name ?? _titleController.text, pages, made, 'svg', wholeNote: _picturePages.length == 1, store: false);
      await _saveExportedFile(packed.bytes, packed.fileName, packed.extension);
      _exportStepDone();
    } catch (e) {
      _exportFailed(e, tr('SVG files'), retry: () => unawaited(_exportSvgPages(pages, seeThrough: seeThrough, name: name)));
    }
  }
}
