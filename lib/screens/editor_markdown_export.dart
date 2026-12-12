part of 'fixed_page_note_editor.dart';

/// The whole note as Markdown (see `note_markdown.dart`): the written document and every page's texts, handwriting readings and
/// formulas in reading order; pictures go along as files in a ZIP.
extension _EditorMarkdownExport on _FixedPageNoteEditorState {
  Future<void> _exportNoteMarkdown() async {
    try {
      _setLoadingPdf(true);
      await _saveNow();
      final made = await _exportService().exportMarkdown(widget.noteId, document: _hasDocument ? _documentController.text : null, name: _safeFileName(_titleController.text), allowLocked: true);
      if (!mounted) return;
      _setLoadingPdf(false);
      final name = _safeFileName(_titleController.text);
      final packed = made;
      final target = _exportTo;
      if (target != null) {
        await File(target).writeAsBytes(packed.bytes);
        return;
      }
      final savePath = await saveWithDialog(dialogTitle: tr('Export as Markdown'), fileName: '$name.${packed.extension}', extension: packed.extension, bytes: packed.bytes);
      if (savePath == null || !mounted) return;
      final inked = made.handwriting;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text.verbatim(
          tr('Successfully exported to {path}', {'path': savePath}) +
              (inked == 0 ? '' : ' ${tr('Handwriting is in it as read by the app: check it. Drawings are not in it.')}'),
        ),
      ));
    } catch (e) {
      _exportError = userMessage(e);
      if (mounted) {
        _setLoadingPdf(false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Could not export the document: {error}', {'error': userMessage(e)}))));
      }
    }
  }
}
