import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/widgets.dart' show BuildContext;

import '../citations/citation_document.dart';
import '../data/note_pdfs.dart';
import '../editor/text_box_editing.dart';
import '../markdown/live_markdown.dart';
import '../ink/ink_looks.dart';
import '../models/canvas_models.dart';
import '../models/canvas_view.dart';
import '../models/image_item.dart';
import 'package:notation_content/data/ink_look.dart';

import '../models/layers.dart';
import '../models/page_background.dart';
import '../models/pdf_models.dart';
import '../pdf/note_pdf_document.dart';
import '../screens/board_controller.dart';
import '../pdf/pdf_forms.dart';

/// Whether study tape is on the pages of an export: not at all (the default), or the tape that is still on (a peeled one is left out).
enum StudyTapeInExport { none, hidden }

/// A note as the exports draw it: what is on its pages, how big the pages are, which layers there are, and the few things that only a
/// screen can say (how tall a text box is when it is laid out, a page of the PDF as a picture). The editor makes one from what it
/// holds in memory, `NoteExportService` makes one from the note as it is stored; the exports (PDF, pictures, SVG, OpenRaster) read
/// nothing else, so they do not need the editor.
class ExportScene {
  final String noteId;
  final String title;

  /// No PDF is imported: the note is a notebook (or a canvas).
  final bool isBlank;

  /// The note is an infinite canvas: one page, the part of the surface that has something on it.
  final bool infinite;
  final PageBackground background;
  final LayerStack layers;

  /// The width of every page, and the height of a page of the notebook (a page of a PDF has its own, see [pageHeight]).
  final double paperWidth;
  final double basePageHeight;
  final double marginLeft, marginRight, marginTop, marginBottom;

  /// The written document (the text of the first page of a notebook).
  final LiveMarkdownController document;

  /// The pages (zero-based) of the PDF that are notebook pages.
  final Set<int> nativePages;

  /// The page the note keeps for its written document (see `NoteData.documentPage`).
  final int? keptDocumentPage;
  Map<int, List<DrawingStroke>> get strokes => _ink.drawn;

  /// Also the lines that are not drawn because their handwriting is shown as text: what is on a page, and how far it reaches.
  Map<int, List<DrawingStroke>> get allStrokes => _ink.all;

  /// The handwriting of page [i] that is shown as text (see [InkLook]): whatever draws the page sets these texts, and takes its lines
  /// from [strokes], which have none of theirs.
  List<PlacedLook> textsOf(int i) => _ink.texts[i] ?? const [];

  final ShownInk _ink;
  final Map<int, List<TextBoxWidgetModel>> textBoxes;
  final Map<int, List<PdfHighlight>> highlights;
  final Map<int, List<ImageItem>> images;

  /// The pages of the imported PDF (0 for a notebook), the PDF itself, the table of a note with several PDFs, and the file's name.
  final int totalPages;
  final NotePdfDocument? pdf;
  final NotePdfs? pdfTable;
  final String? pdfPath;
  final String? pdfName;

  /// The form fields of the note's PDFs (null: none are known), what was filled into them (by [formKey]), and whether the form is made
  /// part of the pages instead of being left to fill in.
  final PdfFormSource? forms;
  final Map<String, List<String>> formValues;
  final bool flattenForms;

  /// How much the pen's pressure shows in a line (the setting of the pen), as the pages on the screen have it.
  final double sensitivity;

  /// How tall page [i] is (a page of a notebook, a PDF page fitted to the width, a written document as long as its text).
  final double Function(int page) pageHeight;

  /// How tall a text box is on the screen, or null if it is not on it (or being edited).
  final double? Function(TextBoxWidgetModel box) shownHeightOf;

  /// Whether a comment is shown beside the page instead of on it.
  final bool Function(TextBoxWidgetModel box) inGutterOf;

  /// What the citations of a text of the note read as (null: none, or citations are off).
  final CitationDocument? Function(String text) citationsOf;

  /// A page of the PDF as a PNG, at the resolution of the settings (for the export that draws every page as a picture).
  final Future<Uint8List> Function(int page) pagePng;

  /// The footnotes that say what the assistant made (see `originFootnotes`); null, or an answer of null: none are wanted.
  final Future<Map<String, String>?> Function()? originNotes;

  /// A place in the widget tree to draw text, formulas and the like out of sight (null: the app is not on screen).
  final BuildContext? Function() host;

  /// What is said when [host] has nothing.
  final String noHostMessage;

  /// Whether what the scene was made from is still there (an editor that was closed is not).
  final bool Function() alive;

  /// What the note cards of a board show of their notes; null: the note is not a board (a text that is a link to a note is text).
  final BoardController? cards;

  /// Lets go of what the scene opened itself (a PDF, the boxes' controllers); what it was given is not touched.
  final void Function()? onDispose;

  ExportScene({
    required this.noteId,
    required this.title,
    required this.isBlank,
    required this.infinite,
    required this.background,
    required this.layers,
    required this.paperWidth,
    required this.basePageHeight,
    required this.marginLeft,
    required this.marginRight,
    required this.marginTop,
    required this.marginBottom,
    required this.document,
    required this.nativePages,
    this.keptDocumentPage,
    required Map<int, List<DrawingStroke>> strokes,
    Map<String, InkLook> inkLooks = const {},
    StudyTapeInExport studyTape = StudyTapeInExport.none,
    required this.textBoxes,
    required this.highlights,
    required this.images,
    required this.totalPages,
    required this.pdf,
    required this.pdfTable,
    required this.pdfPath,
    required this.pdfName,
    required this.sensitivity,
    required this.pageHeight,
    required this.shownHeightOf,
    required this.inGutterOf,
    required this.citationsOf,
    this.originNotes,
    required this.pagePng,
    required this.host,
    required this.noHostMessage,
    this.forms,
    this.formValues = const {},
    this.flattenForms = false,
    this.alive = _always,
    this.cards,
    this.onDispose,
  }) : _ink = ShownInk(
          switch (studyTape) {
            StudyTapeInExport.none => withoutStudyTape(strokes),
            StudyTapeInExport.hidden => withoutStudyTape(strokes, hidden: true),
          },
          inkLooks,
          visible: (s) => layers.byId(s.layer).visible,
        );

  static bool _always() => true;

  void dispose() => onDispose?.call();

  /// The place to draw things out of sight; says why when there is none.
  BuildContext context() => host() ?? (throw StateError(noHostMessage));

  /// The page the written document is on (see [documentPageOf]).
  int? get documentPage => documentPageOf(isBlank: isBlank, infinite: infinite, nativePages: nativePages, pageCount: totalPages, kept: keptDocumentPage);

  /// Whether there is a written document: on the first page of a notebook, or on the pages added after a PDF.
  bool get hasDocument => documentPage != null && document.text.trim().isNotEmpty;

  bool isDocumentPage(int page) => page == documentPage && hasDocument;

  /// Whether anything was placed on notebook page [i] (the document counts for the first page).
  bool blankPageHasContent(int i) =>
      isDocumentPage(i) || (allStrokes[i] ?? []).isNotEmpty || (textBoxes[i] ?? []).isNotEmpty || (highlights[i] ?? []).isNotEmpty || (images[i] ?? []).isNotEmpty;

  /// Index of the last notebook page with content, -1 if none. The notebook always shows one empty page after it.
  int get lastUsedBlankPage {
    final indices = {...allStrokes.keys, ...textBoxes.keys, ...highlights.keys, ...images.keys, 0};
    var last = -1;
    for (final i in indices) {
      if (i > last && blankPageHasContent(i)) last = i;
    }
    return last;
  }

  /// How many pages the editor shows.
  int get pageCount => infinite ? 1 : (isBlank ? lastUsedBlankPage + 2 : totalPages);

  /// The pages there are to export: the blank notebook without the empty page it always shows after the last used one.
  List<int> get picturePages => infinite ? const [0] : [for (var i = 0; i < (isBlank ? math.max(1, lastUsedBlankPage + 1) : totalPages); i++) i];

  /// The part of the surface of a canvas that has something on it, which is its one page.
  Rect canvasPicture() => canvasWindow(canvasContentBounds(strokes: allStrokes[0] ?? const [], boxes: textBoxes[0] ?? const [], images: images[0] ?? const []));

  /// The size of page [i] in the units of the page space.
  Size pictureSize(int i) => infinite ? canvasPicture().size : Size(paperWidth, pageHeight(i));

  /// The text boxes that hold a comment some highlights belong to.
  Set<String> get commentBoxIds {
    final marked = {
      for (final list in highlights.values)
        for (final h in list)
          if (h.commentBox != null) h.commentBox!,
    };
    return {
      for (final list in textBoxes.values)
        for (final b in list)
          if (marked.contains(b.id)) b.id,
    };
  }

  /// How the pictures, lines and boxes of the page lie over each other, if the layers need that done; null if the usual order is right.
  PageStacking? stackingOf(int pageIndex) {
    if (layers.isPlain) return null;
    final stacking = PageStacking(
      layers,
      pictures: {for (final m in images[pageIndex] ?? const <ImageItem>[]) layers.indexOf(m.layer)},
      ink: {for (final s in allStrokes[pageIndex] ?? const <DrawingStroke>[]) layers.indexOf(s.layer)},
      boxes: {for (final b in textBoxes[pageIndex] ?? const <TextBoxWidgetModel>[]) if (!inGutterOf(b)) layers.indexOf(b.layer)},
    );
    return stacking.isUsual ? null : stacking;
  }

  /// Whether the picture / the box is where a page puts it without any ordering.
  bool imageUsual(PageStacking? s, ImageItem m) => s == null || s.isUsualFor(StackKind.picture, layers.indexOf(m.layer));
  bool boxUsual(PageStacking? s, TextBoxWidgetModel b) => s == null || s.isUsualFor(StackKind.box, layers.indexOf(b.layer));

  /// The lines of the usual place: those of the layers that are not put in order one by one (all, with no ordering).
  Set<int>? usualInk(PageStacking? s) => s?.usualLayers(StackKind.ink);

  /// The text of the note that citations are numbered over: the written document, then the text boxes page by page.
  String get citationText => [
        document.text,
        for (final page in textBoxes.keys.toList()..sort())
          for (final box in textBoxes[page]!) box.controller.text,
      ].join('\n');
}

/// The page a note's written document is on: the first page of a notebook; in a note made from a PDF, the first of the notebook pages
/// ([nativePages]) that were added after the PDF's last page, of the [pageCount] there are (null when none was added). A canvas has none.
/// [kept] is the page the note keeps for it (see `NoteData.documentPage`), which wins while it is a notebook page of the note.
int? documentPageOf({required bool isBlank, required bool infinite, required Set<int> nativePages, required int pageCount, int? kept}) {
  if (infinite) return null;
  if (isBlank) return 0;
  if (kept != null && kept >= 0 && kept < pageCount && nativePages.contains(kept)) return kept;
  var start = pageCount;
  while (start > 0 && nativePages.contains(start - 1)) {
    start--;
  }
  // (a note that is all added pages has no PDF page to come after: never so, but then the first one)
  return start < pageCount ? start : null;
}
