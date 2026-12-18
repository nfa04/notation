part of 'fixed_page_note_editor.dart';

/// The whole note as Markdown (see `note_markdown.dart`): the written document and every page's texts, handwriting readings and
/// formulas in reading order; pictures go along as files in a ZIP.
extension _EditorMarkdownExport on _FixedPageNoteEditorState {
  /// Asks for the choices (only the name), then exports.
  Future<void> _exportNoteMarkdownAsked() async {
    final asked = await _askExport(ExportFormat.markdown);
    if (asked == null || !mounted) return;
    await _exportNoteMarkdown(name: asked.choices.fileName);
  }

  Future<void> _exportNoteMarkdown({String? name}) async {
    try {
      _setLoadingPdf(true);
      _exportStep(tr('Making the Markdown file'));
      await _saveNow();
      final fileName = name ?? _safeFileName(_titleController.text);
      final made = await _exportService().exportMarkdown(widget.noteId, document: _hasDocument ? _documentController.text : null, name: fileName, allowLocked: true);
      if (!mounted) return;
      _setLoadingPdf(false);
      final packed = made;
      final target = _exportTo;
      if (target != null) {
        await File(target).writeAsBytes(packed.bytes);
        return;
      }
      _exportStep(tr('Saving the file'));
      final savePath = await saveWithDialog(dialogTitle: tr('Export as Markdown'), fileName: '$fileName.${packed.extension}', extension: packed.extension, bytes: packed.bytes);
      _exportStepDone();
      if (savePath == null || !mounted) return;
      final inked = made.handwriting;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text.verbatim(
          tr('Successfully exported to {path}', {'path': savePath}) +
              (inked == 0 ? '' : ' ${tr('Handwriting is in it as read by the app: check it. Drawings are not in it.')}'),
        ),
      ));
    } catch (e) {
      _exportFailed(e, tr('Markdown file'), retry: () => unawaited(_exportNoteMarkdown(name: name)));
    }
  }
}
