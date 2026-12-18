part of 'fixed_page_note_editor.dart';

/// The page as an OpenRaster file (see `ora_export.dart`): every layer of the note a layer of the file, with its name, opacity,
/// visibility and blend mode, the groups as groups, and the paper (with the page of a PDF and the highlights) as the layer at the
/// bottom; for Krita, GIMP and other programs that paint on layers. The size is chosen as for pictures.
extension _EditorOraExport on _FixedPageNoteEditorState {
  Future<void> _exportOra() async {
    final asked = await _askExport(ExportFormat.ora);
    if (asked == null || !mounted) return;
    await _exportOraPages(asked.choices.preset, asked.pages, seeThrough: asked.choices.seeThrough, name: asked.choices.fileName);
  }

  Future<void> _exportOraPages(ImagePreset preset, List<int> pages, {required bool seeThrough, String? name}) async {
    if (pages.isEmpty) return;
    try {
      _setLoadingPdf(true);
      await Future<void>.delayed(Duration.zero);
      final made = <Uint8List>[];
      for (final page in pages) {
        if (!mounted) return;
        _exportStep(tr('Making the file with layers: page'), made.length + 1, pages.length);
        made.add(await oraPage(_exportScene(), page, preset, seeThrough: seeThrough));
      }
      if (mounted) _setLoadingPdf(false);
      _exportStep(tr('Saving the file'));
      final packed = packPages(name ?? _titleController.text, pages, made, 'ora', wholeNote: _picturePages.length == 1);
      await _saveExportedFile(packed.bytes, packed.fileName, packed.extension);
      _exportStepDone();
    } catch (e) {
      _exportFailed(e, tr('file with layers'), retry: () => unawaited(_exportOraPages(preset, pages, seeThrough: seeThrough, name: name)));
    }
  }
}
