import 'package:flutter/widgets.dart';

import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_pdfs.dart';
import '../markdown/live_markdown.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/models/page_background.dart';
import 'package:notation_content/models/page_format.dart';
import '../models/pdf_models.dart';
import 'package:notation_content/models/rich_text.dart';
import 'document_layout_controller.dart';
import 'layer_controller.dart';

/// The content of the note an editor has open: what is saved, and the objects it is changed in. The layers are in [lay] and the margins of
/// the written document in [layout], which have their listeners; the values of the PDF's forms are asked of who holds them.
class NoteDoc {
  NoteDoc({required this.lay, required this.layout, required Map<String, List<String>> Function() formValues, required int Function() formSignature})
      : _formValues = formValues,
        _formSignature = formSignature;

  final LayerController lay;
  final DocumentLayoutController layout;
  final Map<String, List<String>> Function() _formValues;
  final int Function() _formSignature;

  final TextEditingController title = TextEditingController();
  final LiveMarkdownController document = LiveMarkdownController();

  final Map<int, List<DrawingStroke>> strokes = {};
  final Map<int, List<TextBoxWidgetModel>> textBoxes = {};
  final Map<int, List<PdfHighlight>> highlights = {};
  final Map<int, List<ImageItem>> images = {};
  final Map<String, InkLook> inkLooks = {};

  PageFormat pageFormat = PageFormat.a4;
  bool landscape = false;
  PageBackground background = PageBackground.blank;

  /// The banner of the note itself (the folder's, shown when it has none, is not part of the note).
  String? themeImage;

  /// The PDF the note was made from: none when [pdfPath] is null, and then what else is here of it is not saved.
  String? pdfName;
  String? pdfPath;
  String? pdfSha256;
  int totalPages = 0;
  NotePdfs? pdfTable;

  /// The pages of the PDF that are notebook pages (added ones): the paper of the note shows on them, not the file.
  Set<int> nativePages = {};

  /// The page a note from a PDF keeps for its written document (see `NoteData.documentPage`); it moves with the pages.
  int? documentPageKept;

  /// A copy to be written: what is changed while the write is under way is not part of it.
  NoteData snapshot(String id) => _data(id,
      spans: List.of(document.attributes),
      native: Set.of(nativePages),
      looks: Map.of(inkLooks),
      forms: {for (final e in _formValues().entries) e.key: List.of(e.value)},
      strokesOf: {for (final e in strokes.entries) e.key: List.of(e.value)},
      boxesOf: {
        for (final e in textBoxes.entries) e.key: [for (final b in e.value) b.frozenCopy()],
      },
      highlightsOf: {for (final e in highlights.entries) e.key: List.of(e.value)},
      imagesOf: {for (final e in images.entries) e.key: List.of(e.value)});

  /// The editor's own collections, to be changed in place (for collaboration and for restoring a version).
  NoteData live(String id) => _data(id,
      spans: document.attributes, native: nativePages, looks: inkLooks, forms: _formValues(), strokesOf: strokes, boxesOf: textBoxes, highlightsOf: highlights, imagesOf: images);

  NoteData _data(String id,
          {required List<TextSpanAttribute> spans,
          required Set<int> native,
          required Map<String, InkLook> looks,
          required Map<String, List<String>> forms,
          required Map<int, List<DrawingStroke>> strokesOf,
          required Map<int, List<TextBoxWidgetModel>> boxesOf,
          required Map<int, List<PdfHighlight>> highlightsOf,
          required Map<int, List<ImageItem>> imagesOf}) =>
      NoteData(
        id: id,
        title: title.text,
        background: background,
        layers: lay.stack,
        pageFormat: pageFormat,
        landscape: landscape,
        marginLeft: layout.marginLeft,
        marginRight: layout.marginRight,
        marginTop: layout.marginTop,
        marginBottom: layout.marginBottom,
        documentText: document.text,
        documentSpans: spans,
        pdfName: pdfPath == null ? null : pdfName,
        pdfPath: pdfPath,
        pdfSha256: pdfPath == null ? null : pdfSha256,
        pdfPageCount: pdfPath == null ? null : totalPages,
        pdfs: pdfPath == null ? null : pdfTable,
        nativePages: pdfPath == null ? null : native,
        documentPage: pdfPath == null ? null : documentPageKept,
        formValues: forms,
        inkLooks: looks,
        strokes: strokesOf,
        textBoxes: boxesOf,
        highlights: highlightsOf,
        images: imagesOf,
      );

  /// Cheap fingerprint of everything that is saved, so that UI-only setStates (mode switches, selections) do not rewrite the note.
  int signature() => Object.hashAll([
        title.text,
        background,
        lay.stack.fingerprint,
        pageFormat,
        landscape,
        layout.marginLeft,
        layout.marginRight,
        layout.marginTop,
        layout.marginBottom,
        document.text,
        ...document.attributes.map((a) => a.fingerprint),
        pdfPath == null ? null : pdfName,
        pdfPath,
        pdfPath == null ? null : pdfSha256,
        pdfTable?.toJsonText(),
        totalPages,
        _formSignature(),
        for (final l in inkLooks.values) Object.hash(l.id, l.at, l.shown, l.text, l.print, l.x, l.y, l.beside.length),
        ...nativePages,
        documentPageKept,
        for (final e in strokes.entries)
          for (final s in e.value) Object.hash(e.key, s.stamp),
        for (final e in textBoxes.entries)
          for (final b in e.value)
            Object.hash(e.key, b.id, b.layer, b.group, b.author, b.chainId, b.chainOrder, b.position, b.size, b.fontSize, b.style, b.text, Object.hashAll(b.attributes.map((a) => a.fingerprint))),
        for (final e in highlights.entries)
          for (final h in e.value) Object.hash(e.key, h.id, h.rect, h.color, h.commentBox, h.author),
        for (final e in images.entries)
          for (final m in e.value) Object.hash(e.key, m.id, m.path, m.layer, m.group, m.author, m.position, m.size),
      ]);
}
