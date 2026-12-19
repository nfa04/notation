part of 'fixed_page_note_editor.dart';

/// What the exports of the Export... sheet have in common: the one dialog with the choices of the format (remembered per format), the
/// bar that says an export is being made (with the page it is on), and the message when one fails, in plain words with what to do.
extension _EditorExportFlow on _FixedPageNoteEditorState {
  /// The page to export when only one is: the one in view, else the first there is.
  int _shownExportPage(List<int> pages) => pages.contains(_visiblePage().$1) ? _visiblePage().$1 : pages.first;

  /// Asks for the choices of [format] (null: cancelled), starting from what was chosen the last time and keeping what is chosen now.
  Future<({ExportChoices choices, List<int> pages})?> _askExport(ExportFormat format) async {
    final all = _picturePages;
    if (all.isEmpty) return null;
    final shown = _shownExportPage(all);
    final hasForms = format == ExportFormat.pdf && _forms.hasFields.value;
    final options = exportOptionsOf(format, pages: all.length, canCutPdf: pdfContentEditingSupported, hasForms: hasForms);
    final settings = widget.repository.settings;
    final base = ExportChoices(handwritingText: await settings.get(pdfInkTextSetting) != '0');
    final initial = ExportChoices.parse(await settings.get(ExportChoices.settingKey(format)), base: base);
    final title = _titleController.text.trim();
    final defaultName = format == ExportFormat.pdf && !_isBlank ? 'Annotated_${(_importedPdfName ?? '').replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '')}' : fileNameOf(title, format == ExportFormat.markdown ? 'Document' : 'Note');
    if (!mounted) return null;
    final choices = await showExportDialog(
      context,
      format: format,
      options: options,
      pageSize: _pictureSize(shown),
      pages: all.length,
      shownPage: all.indexOf(shown) + 1,
      defaultName: defaultName,
      initial: initial,
      flatten: hasForms ? _forms.flatten : null,
    );
    if (choices == null) return null;
    await settings.set(ExportChoices.settingKey(format), choices.toJson(options));
    return (choices: choices, pages: options.contains(ExportOption.pages) ? pagesChosen(choices, all, shown) : (format == ExportFormat.pdf ? all : [shown]));
  }

  /// Says that an export is being made: [text], and how far it is when that is known.
  void _exportStep(String text, [int? done, int? of]) {
    if (_exportTo != null || !mounted) return; // (an automation's export has nobody to tell)
    _exportProgress.value = (text: text, done: done, of: of);
    if (_exportBar != null) return;
    // (an older message goes: the bar has to be the one on show to be taken away again)
    // (taken away at once, not hidden with an animation: a message still on its way out would stay in front of the bar, and closing the
    // bar later asserts that it is the one on show)
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..removeCurrentSnackBar();
    _exportBar = ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      key: const ValueKey('export-progress'),
      duration: const Duration(days: 1),
      content: ValueListenableBuilder(
        valueListenable: _exportProgress,
        builder: (context, p, _) => Row(children: [
          SizedBox(width: 160, child: LinearProgressIndicator(value: p?.done == null || p?.of == null ? null : p!.done! / p.of!)),
          const SizedBox(width: 12),
          Expanded(child: Text.verbatim(p == null ? '' : (p.done != null && p.of != null ? '${p.text} ${p.done} / ${p.of}' : p.text))),
        ]),
      ),
    ));
  }

  /// Takes the "being made" bar away.
  void _exportStepDone() {
    _exportBar?.close();
    _exportBar = null;
    _exportProgress.value = null;
  }

  /// Tells in words that the export of [what] failed ("PDF", "pictures"...) and what to do; [retry] is offered when there is one.
  void _exportFailed(Object e, String what, {VoidCallback? retry}) {
    _exportError = userMessage(e);
    if (!mounted) return;
    _exportStepDone();
    _setLoadingPdf(false);
    if (_exportTo != null) return;
    final writing = e is FileSystemException || e is PathAccessException;
    final text = writing
        ? tr('The {what} could not be saved: {error}. Check that there is free space and that the folder can be written to, then try again.', {'what': what, 'error': userMessage(e)})
        : tr('The {what} could not be made: {error}. Try again. If it keeps failing, export a part of the note.', {'what': what, 'error': userMessage(e)});
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      key: const ValueKey('export-failed'),
      duration: const Duration(seconds: 12),
      content: Text.verbatim(text),
      action: retry == null ? null : SnackBarAction(label: tr('Try again'), onPressed: retry),
    ));
  }
}
