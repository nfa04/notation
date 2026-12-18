import 'package:flutter/material.dart' hide Text;

import '../export/export_options.dart';
import '../export/image_export.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../style/platform_dialog.dart';

/// The one dialog every export of the Export... sheet asks its choices in. A format shows the choices that make sense for it
/// ([exportOptionsOf]) in the same order and with the same words, and leaves the others out; what it has no choice for is said in one
/// line at the bottom. [initial] is what was chosen the last time for this format.
Future<ExportChoices?> showExportDialog(
  BuildContext context, {
  required ExportFormat format,
  required Set<ExportOption> options,
  required Size pageSize,
  required int pages,
  required int shownPage,
  required String defaultName,
  ExportChoices initial = const ExportChoices(),
  ValueNotifier<bool>? flatten,
}) =>
    showDialog<ExportChoices>(
      context: context,
      builder: (_) => ExportDialog(format: format, options: options, pageSize: pageSize, pages: pages, shownPage: shownPage, defaultName: defaultName, initial: initial, flatten: flatten),
    );

/// The title of the dialog of [format].
String exportTitleOf(ExportFormat format) => switch (format) {
      ExportFormat.pdf => 'Export as PDF',
      ExportFormat.png => 'Export as pictures',
      ExportFormat.svg => 'Export as SVG',
      ExportFormat.ora => 'Export with layers (OpenRaster, for Krita or GIMP)',
      ExportFormat.markdown => 'Export as Markdown',
    };

/// What [format] always does, said where it has no choice for it.
String exportNoteOf(ExportFormat format) => switch (format) {
      ExportFormat.pdf => 'Comments become PDF comments. Hidden layers are left out.',
      ExportFormat.png => 'Hidden layers are left out.',
      ExportFormat.svg => 'Drawings stay shapes you can edit in a vector program; layers become named groups. Text boxes and pictures are pictures in the file.',
      ExportFormat.ora => 'Every layer of the note is a layer of the file.',
      ExportFormat.markdown => 'The whole note, in reading order. Handwriting is in it as read by the app; drawings are not.',
    };

class ExportDialog extends StatefulWidget {
  final ExportFormat format;
  final Set<ExportOption> options;

  /// The size of the page in view in the editor's page space, to say how big each size makes the picture.
  final Size pageSize;

  /// How many pages there are, and the number (from 1) of the one in view.
  final int pages;
  final int shownPage;
  final String defaultName;
  final ExportChoices initial;

  /// Whether the form fields of a PDF are made part of the pages (null: there are none).
  final ValueNotifier<bool>? flatten;

  const ExportDialog({
    super.key,
    required this.format,
    required this.options,
    required this.pageSize,
    required this.pages,
    required this.shownPage,
    required this.defaultName,
    this.initial = const ExportChoices(),
    this.flatten,
  });

  @override
  State<ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<ExportDialog> {
  late ExportChoices _choices = widget.initial;
  late final _range = TextEditingController(text: widget.initial.range);
  late final _name = TextEditingController(text: widget.defaultName);

  @override
  void dispose() {
    _range.dispose();
    _name.dispose();
    super.dispose();
  }

  bool _offers(ExportOption o) => widget.options.contains(o);

  bool get _rangeOk => _choices.pages != ExportPages.range || parsePageRange(_choices.range, widget.pages) != null;

  Widget _heading(String label) => Padding(padding: const EdgeInsets.only(top: 8, bottom: 6), child: Text(label, style: Theme.of(context).textTheme.labelLarge));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PlatformAlertDialog(
      title: Text(exportTitleOf(widget.format)),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (_offers(ExportOption.pages)) ...[
              _heading('Pages'),
              SegmentedButton<ExportPages>(
                key: const ValueKey('export-pages'),
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: ExportPages.current, label: Text.verbatim(tr('This page'))),
                  ButtonSegment(value: ExportPages.all, label: Text.verbatim(tr('All {n} pages', {'n': widget.pages}))),
                  ButtonSegment(value: ExportPages.range, label: Text.verbatim(tr('Choose pages'))),
                ],
                selected: {_choices.pages},
                onSelectionChanged: (s) => setState(() => _choices = _choices.copyWith(pages: s.first)),
              ),
              if (_choices.pages == ExportPages.range)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TextField(
                    key: const ValueKey('export-range'),
                    controller: _range,
                    autofocus: true,
                    keyboardType: TextInputType.text,
                    decoration: InputDecoration(
                      labelText: tr('Pages'),
                      hintText: tr('For example 1-3, 5'),
                      errorText: _rangeOk ? null : tr('Use page numbers from 1 to {n}, like 1-3, 5', {'n': widget.pages}),
                    ),
                    onChanged: (v) => setState(() => _choices = _choices.copyWith(range: v)),
                  ),
                ),
            ],
            if (_offers(ExportOption.size)) ...[
              _heading('Size'),
              RadioGroup<ImagePreset>(
                groupValue: _choices.preset,
                onChanged: (v) => setState(() => _choices = _choices.copyWith(preset: v)),
                child: Column(children: [
                  for (final p in ImagePreset.values)
                    RadioListTile<ImagePreset>.adaptive(
                      key: ValueKey('export-preset-${p.name}'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: p,
                      title: Text(p.label),
                      subtitle: Text.verbatim('${tr(p.hint)}\n${planImage(p, widget.pageSize)} px'),
                      isThreeLine: true,
                    ),
                ]),
              ),
            ],
            if (_offers(ExportOption.background))
              SwitchListTile.adaptive(
                key: const ValueKey('export-see-through'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _choices.seeThrough,
                onChanged: (v) => setState(() => _choices = _choices.copyWith(seeThrough: v)),
                title: const Text('See-through background'),
                subtitle: const Text('Leave the white paper and its lines out, so that only what is on the page shows'),
              ),
            if (_offers(ExportOption.handwritingText))
              SwitchListTile.adaptive(
                key: const ValueKey('export-handwriting-text'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _choices.handwritingText,
                onChanged: (v) => setState(() => _choices = _choices.copyWith(handwritingText: v)),
                title: const Text('Handwriting as text'),
                subtitle: const Text('Put what the handwriting says under it, so that it can be selected and searched in the PDF'),
              ),
            if (_offers(ExportOption.flattenForms) && widget.flatten != null)
              ValueListenableBuilder<bool>(
                valueListenable: widget.flatten!,
                builder: (context, flat, _) => SwitchListTile.adaptive(
                  key: const ValueKey('export-pdf-flatten'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: flat,
                  onChanged: (v) => widget.flatten!.value = v,
                  title: const Text('Flatten form fields'),
                  subtitle: const Text('Makes what was filled in part of the pages, so the fields can no longer be changed. Off: the fields stay fillable. A note made of several PDFs always has what was filled in written into the pages.'),
                ),
              ),
            if (_offers(ExportOption.fileName)) ...[
              _heading('File name'),
              TextField(key: const ValueKey('export-file-name'), controller: _name, decoration: const InputDecoration(isDense: true)),
            ],
            const SizedBox(height: 12),
            Text(exportNoteOf(widget.format), style: theme.textTheme.bodySmall),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const ValueKey('export-go'),
          onPressed: _rangeOk ? () => Navigator.pop(context, _choices.copyWith(fileName: _name.text.trim().isEmpty ? widget.defaultName : _name.text.trim())) : null,
          child: const Text('Export'),
        ),
      ],
    );
  }
}
