import 'dart:convert';

import 'image_export.dart';

/// The formats the Export... sheet writes with a choices dialog. (The Notation file and Anki cards have nothing to choose.)
enum ExportFormat { pdf, png, svg, ora, markdown }

/// The choices an export can have. A format offers the ones that make sense for it ([exportOptionsOf]) and hides the rest, always in
/// this order, with the same wording.
enum ExportOption { pages, size, background, handwritingText, flattenForms, fileName }

/// Which choices [format] offers.
///
/// - [canCutPdf]: whether pages can be taken out of a finished PDF here (not where nothing can edit a PDF).
/// - [hasForms]: the PDF note has form fields (else there is nothing to flatten).
/// - [pages]: how many pages the note has (one page: there is nothing to choose between).
///
/// What a format has no choice for, and why (so nothing is "greyed out without a reason"):
/// - Layers: an OpenRaster file always has every layer, SVG always has them as named groups, the others have hidden layers left out.
/// - Comments: a PDF always has them as PDF comments, the others are text boxes on the page.
/// - Background in a PDF: the PDF page (or white page) is the paper the marks are merged onto.
/// - Size in SVG and PDF: they are vectors, there is no pixel size.
/// - Pages in Markdown: it is always the whole note, in reading order.
Set<ExportOption> exportOptionsOf(ExportFormat format, {required int pages, bool canCutPdf = true, bool hasForms = false}) {
  final several = pages > 1;
  return {
    if (several && (format != ExportFormat.pdf || canCutPdf) && format != ExportFormat.markdown) ExportOption.pages,
    if (format == ExportFormat.png || format == ExportFormat.ora) ExportOption.size,
    if (format == ExportFormat.png || format == ExportFormat.svg || format == ExportFormat.ora) ExportOption.background,
    if (format == ExportFormat.pdf) ExportOption.handwritingText,
    if (format == ExportFormat.pdf && hasForms) ExportOption.flattenForms,
    ExportOption.fileName,
  };
}

/// Which pages are exported.
enum ExportPages { current, all, range }

/// What the person chose in the dialog of an export.
class ExportChoices {
  final ExportPages pages;

  /// The pages typed for [ExportPages.range], like `1-3, 5`.
  final String range;
  final ImagePreset preset;

  /// Leave the paper out: the file is see-through where the page is empty.
  final bool seeThrough;

  /// Put the text the handwriting says under it (PDF).
  final bool handwritingText;

  /// The name of the file, without its extension (empty: the note's title). Never remembered: it belongs to the note.
  final String fileName;

  const ExportChoices({this.pages = ExportPages.current, this.range = '', this.preset = ImagePreset.screen, this.seeThrough = false, this.handwritingText = true, this.fileName = ''});

  ExportChoices copyWith({ExportPages? pages, String? range, ImagePreset? preset, bool? seeThrough, bool? handwritingText, String? fileName}) => ExportChoices(
        pages: pages ?? this.pages,
        range: range ?? this.range,
        preset: preset ?? this.preset,
        seeThrough: seeThrough ?? this.seeThrough,
        handwritingText: handwritingText ?? this.handwritingText,
        fileName: fileName ?? this.fileName,
      );

  /// What is kept for the next export of [format]: only the choices that format offers.
  String toJson(Set<ExportOption> offered) => jsonEncode({
        if (offered.contains(ExportOption.pages)) ...{'pages': pages.name, 'range': range},
        if (offered.contains(ExportOption.size)) 'preset': preset.name,
        if (offered.contains(ExportOption.background)) 'seeThrough': seeThrough,
        if (offered.contains(ExportOption.handwritingText)) 'handwritingText': handwritingText,
      });

  /// What was kept ([text] null or unreadable: [base]).
  static ExportChoices parse(String? text, {ExportChoices base = const ExportChoices()}) {
    if (text == null) return base;
    try {
      final m = jsonDecode(text) as Map<String, dynamic>;
      return base.copyWith(
        pages: ExportPages.values.where((e) => e.name == m['pages']).firstOrNull,
        range: m['range'] as String?,
        preset: ImagePreset.values.where((e) => e.name == m['preset']).firstOrNull,
        seeThrough: m['seeThrough'] as bool?,
        handwritingText: m['handwritingText'] as bool?,
      );
    } catch (_) {
      return base;
    }
  }

  static String settingKey(ExportFormat format) => 'export_choices_${format.name}';
}

/// The pages typed as `1-3, 5` (counted from 1) as indexes counted from 0, in order, once each; null when it is not that, is empty, or
/// names a page the note [count] pages does not have.
List<int>? parsePageRange(String text, int count) {
  final out = <int>{};
  for (final part in text.split(RegExp(r'[,;]'))) {
    final t = part.trim();
    if (t.isEmpty) continue;
    final m = RegExp(r'^(\d+)\s*(?:[-–]\s*(\d+))?$').firstMatch(t);
    if (m == null) return null;
    final a = int.parse(m.group(1)!), b = m.group(2) == null ? a : int.parse(m.group(2)!);
    if (a < 1 || b < a || b > count) return null;
    for (var i = a; i <= b; i++) {
      out.add(i - 1);
    }
  }
  return out.isEmpty ? null : (out.toList()..sort());
}

/// The pages of [available] (the note's pages that can be exported) that [choices] ask for; [shown] is the one in view. Empty when a
/// range is not valid.
List<int> pagesChosen(ExportChoices choices, List<int> available, int shown) {
  switch (choices.pages) {
    case ExportPages.current:
      return [shown];
    case ExportPages.all:
      return available;
    case ExportPages.range:
      final at = parsePageRange(choices.range, available.length);
      return at == null ? const [] : [for (final i in at) available[i]];
  }
}
