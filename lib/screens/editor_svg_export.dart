part of 'fixed_page_note_editor.dart';

/// The pages of the note as SVG (see `svg_export.dart`): the lines stay shapes, the layers are named groups, for a vector program to
/// open. A written document, the text boxes and a PDF page under the lines are pictures in the file.
extension _EditorSvgExport on _FixedPageNoteEditorState {
  /// Asks which pages (and whether the paper is left out), then makes the files and saves them.
  Future<void> _exportSvg() async {
    final pages = _picturePages;
    final shown = pages.contains(_visiblePage().$1) ? _visiblePage().$1 : pages.first;
    var all = false, seeThrough = false;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => PlatformAlertDialog(
          title: Text(tr('Export as SVG')),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('Drawings stay shapes you can edit in a vector program; layers become named groups. Text boxes and pictures are pictures in the file.')),
              if (pages.length > 1)
                SwitchListTile(key: const ValueKey('export-svg-all'), contentPadding: EdgeInsets.zero, title: Text(tr('All pages (a ZIP of files)')), value: all, onChanged: (v) => setLocal(() => all = v)),
              SwitchListTile(key: const ValueKey('export-svg-clear'), contentPadding: EdgeInsets.zero, title: Text(tr('Leave the paper out (see-through)')), value: seeThrough, onChanged: (v) => setLocal(() => seeThrough = v)),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
            TextButton(key: const ValueKey('export-svg-go'), onPressed: () => Navigator.pop(context, true), child: Text(tr('Export'))),
          ],
        ),
      ),
    );
    if (go != true || !mounted) return;
    await _exportSvgPages(all ? pages : [shown], seeThrough: seeThrough);
  }

  Future<void> _exportSvgPages(List<int> pages, {required bool seeThrough}) async {
    if (pages.isEmpty) return;
    try {
      _setLoadingPdf(true);
      await Future<void>.delayed(Duration.zero);
      final made = <Uint8List>[];
      for (final page in pages) {
        if (!mounted) return;
        made.add(Uint8List.fromList(utf8.encode(await svgPage(_exportScene(), page, seeThrough: seeThrough))));
      }
      if (mounted) _setLoadingPdf(false);
      final packed = packPages(_titleController.text, pages, made, 'svg', wholeNote: _picturePages.length == 1, store: false);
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
