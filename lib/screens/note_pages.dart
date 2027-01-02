/// The pages of a note, drawn as they look in the editor but without anything to touch: the history shows a version of a note with them,
/// a study session the pages of a part.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide Text;
import 'package:pdfrx/pdfrx.dart';

import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import '../data/note_repository.dart';
import '../editor/rich_text_controller.dart';
import '../editor/text_box_editing.dart';
import '../export/export_scene.dart' show documentPageOf;
import '../ink/ink_looks.dart';
import '../widgets/shown_ink_text.dart';
import '../markdown/markdown_view.dart';
import 'package:notation_content/models/canvas_models.dart';
import '../models/canvas_view.dart';
import '../painters/canvas_painters.dart';
import '../pdf/note_pdf_document.dart';
import '../pdf/pdf_page_loader.dart';
import '../widgets/document_sheet.dart';

/// The width of a page in the editor's page space (as `basePageWidth` of the editor).
const double _pdfPageWidth = 800;

/// The note [noteId] with the files of its PDFs and pictures, to show its pages; null when it is gone or locked and not open. What it
/// holds is in memory only.
Future<ParsedNoteFile?> readNotePages(NoteRepository notes, String noteId) async {
  if (!await notes.locks.isReadable(noteId)) return null;
  final note = await notes.loadNote(noteId);
  if (note == null) return null;
  Future<Uint8List?> read(String? path) async {
    if (path == null) return null;
    try {
      return await File(path).readAsBytes();
    } on FileSystemException {
      return null; // gone: shown without it
    }
  }

  final images = <String, ({Uint8List bytes, String extension})>{};
  for (final m in note.images.values.expand((l) => l)) {
    final bytes = await read(m.path);
    if (bytes != null) images[m.id] = (bytes: bytes, extension: m.path.split('.').last);
  }
  final more = <Uint8List>[];
  for (var i = 1; i < (note.pdfs?.files.length ?? 0); i++) {
    more.add(await read(note.pdfs!.files[i].path) ?? Uint8List(0));
  }
  return ParsedNoteFile(note, pdf: await read(note.pdfPath), morePdfs: more, images: images);
}

/// What is marked on the pages (a comparison of versions); without it they are as they are.
abstract class NotePageMarks {
  /// Pages beyond those that have something on them that are shown too.
  Iterable<int> get pages;

  /// A picture or text box ([key]: its kind and id) of page [index].
  Widget faded(int index, String key, Widget child);

  /// The drawings of page [index].
  Widget ink(int index, List<DrawingStroke> strokes);

  /// Whether handwriting that is shown as text is shown so here; false where its lines are what is being looked at.
  bool showsText(int index, PlacedLook look);

  /// What lies on top of page [index].
  List<Widget> over(int index);
}

/// The pages of one note.
abstract class NotePages {
  int get count;

  /// Page [index] at the width of its paper (see [notePageSlot]). [pixels]: how many pixels of the screen it has room for; the picture
  /// of a PDF page is drawn that big (only where pictures are not kept; 1200 across without it).
  Widget page(int index, {Size? pixels});

  /// Page [index] to be shown small (a thumbnail): the picture of a PDF page is drawn [thumbPixelWidth] across and let go of when it
  /// leaves. It has no key of its own, so that it is not taken for the page.
  Widget thumb(int index);
}

/// How many pixels across the picture of a PDF page is drawn for a thumbnail.
const thumbPixelWidth = 256;

/// A page in a list: as wide as there is room, at most 900.
Widget notePageSlot(Widget page) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: FittedBox(fit: BoxFit.fitWidth, child: page),
        ),
      ),
    );

/// Opens the PDFs of [file] and gives its pages to [builder] (a list or a sliver of them).
class NotePagesBuilder extends StatefulWidget {
  final ParsedNoteFile file;
  final NotePageMarks? marks;

  /// Whether the pictures of PDF pages are kept once drawn (false: a page that goes out of sight lets go of its picture).
  final bool keepRendered;
  final Widget Function(BuildContext context, NotePages pages) builder;

  const NotePagesBuilder({super.key, required this.file, required this.builder, this.marks, this.keepRendered = true});

  @override
  State<NotePagesBuilder> createState() => _NotePagesBuilderState();
}

class _NotePagesBuilderState extends State<NotePagesBuilder> implements NotePages {
  NotePdfDocument? _pdf;
  final List<PdfDocument> _docs = [];
  final Map<int, ui.Image> _rendered = {};
  final Map<int, Future<ui.Image?>> _rendering = {};
  late final RichInlineTextController _document = RichInlineTextController()
    ..text = widget.file.note.documentText
    ..attributes.addAll(widget.file.note.documentSpans);

  @override
  void initState() {
    super.initState();
    final bytes = widget.file.pdf;
    if (bytes != null) {
      final table = widget.file.note.pdfs;
      final all = [bytes, if (table != null && widget.file.morePdfs.length == table.files.length - 1) ...widget.file.morePdfs];
      Future.wait([for (final b in all) PdfDocument.openData(b)]).then((docs) {
        if (mounted) {
          _docs.addAll(docs);
          setState(() => _pdf = table != null && docs.length == table.files.length ? NotePdfDocument.table(docs, table.layout) : NotePdfDocument.single(docs.first));
        } else {
          for (final d in docs) {
            d.dispose();
          }
        }
      }, onError: (Object _) {});
    }
  }

  @override
  void dispose() {
    for (final i in _rendered.values) {
      i.dispose();
    }
    _pdf?.dispose();
    for (final d in _docs) {
      d.dispose();
    }
    _document.dispose();
    super.dispose();
  }

  NoteData get _note => widget.file.note;

  /// The width of a page in the page space: that of the paper, and 800 for the pages of a PDF.
  double get _pageWidth => _isPdf ? _pdfPageWidth : _note.pageFormat.widthUnits(landscape: _note.landscape);

  bool get _isPdf => widget.file.pdf != null;
  /// The page the written document is on (in a note from a PDF, the first page added after it; see [documentPageOf]).
  int? get _documentAt => documentPageOf(isBlank: !_isPdf, infinite: _infinite, nativePages: _note.nativePages, pageCount: _pageCount, kept: _note.documentPage);
  bool get _hasDocument => _documentAt != null && _note.documentText.trim().isNotEmpty;

  @override
  int get count => _pageCount;

  @override
  Widget page(int index, {Size? pixels}) => _page(index, pixels: pixels);

  @override
  Widget thumb(int index) => _page(index, small: true);

  int get _pageCount {
    if (_isPdf) return _pdf?.pages.length ?? _note.pdfPageCount ?? 1;
    var last = 0;
    for (final m in [_note.strokes, _note.textBoxes, _note.images, _note.highlights]) {
      for (final page in m.keys) {
        if ((m[page] as List).isNotEmpty && page > last) last = page;
      }
    }
    for (final page in widget.marks?.pages ?? const <int>[]) {
      if (page > last) last = page;
    }
    return last + 1;
  }

  double _heightOf(int index) {
    final pdf = _pdf;
    if (pdf != null && index < pdf.pages.length) {
      final page = pdf.pages[index];
      return _pdfPageWidth * page.height / page.width;
    }
    return _pageWidth * _note.pageFormat.aspect(landscape: _note.landscape);
  }

  Future<ui.Image?> _render(int index) => _rendering[index] ??= () async {
        final pdf = _pdf;
        if (pdf == null || index >= pdf.pages.length) return null;
        final image = await renderPageImage(pdf.pages[index], 1200);
        if (!mounted) {
          image.dispose();
          return null;
        }
        _rendered[index] = image;
        return image;
      }();

  @override
  Widget build(BuildContext context) => widget.builder(context, this);

  /// An infinite canvas: not a page but the part of the surface that has something on it, as big as it is.
  bool get _infinite => !_isPdf && _note.pageFormat.isInfinite;

  late final Rect _canvasView = canvasWindow(canvasContentBounds(
    strokes: _note.strokes.values.expand((e) => e),
    boxes: _note.textBoxes.values.expand((e) => e),
    images: _note.images.values.expand((e) => e),
  ));

  Widget _canvasPage(int index, Key? key) {
    final view = _canvasView;
    return Container(
      key: key,
      width: view.width,
      height: view.height,
      decoration: BoxDecoration(color: Colors.white, boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.15), blurRadius: 12, offset: const Offset(0, 3))]),
      child: ClipRect(
        child: Stack(children: [
          Positioned(
            left: -view.left,
            top: -view.top,
            width: canvasExtent,
            height: canvasExtent,
            child: Stack(children: [
              Positioned.fill(child: CustomPaint(painter: CanvasBackgroundPainter(_note.background, () => (rect: view, scale: 1.0)))),
              Positioned.fill(child: _content(index)),
            ]),
          ),
        ]),
      ),
    );
  }

  /// How many pixels across the picture of page [index] of a PDF is drawn.
  int _pictureWidth(PdfPage page, bool small, Size? pixels) {
    if (small) return thumbPixelWidth;
    if (pixels == null) return 1200;
    return pagePixelWidth(screenPixels: math.min(pixels.width, pixels.height * page.width / page.height), pageWidth: page.width, dpi: 300);
  }

  Widget _page(int index, {bool small = false, Size? pixels}) {
    final key = small ? null : ValueKey('preview-page-$index');
    if (_infinite) return _canvasPage(index, key);
    final h = _heightOf(index);
    final content = _content(index);
    if (_hasDocument && index == _documentAt) {
      // the written document: the page grows with it
      return Stack(key: key, children: [
        DocumentSheet(
          controller: _document,
          editing: false,
          width: _pageWidth,
          minHeight: h,
          background: _note.background,
          marginLeft: _note.marginLeft,
          marginRight: _note.marginRight,
          marginTop: _note.marginTop,
          marginBottom: _note.marginBottom,
        ),
        Positioned.fill(child: content),
      ]);
    }
    return Container(
      key: key,
      width: _pageWidth,
      height: h,
      decoration: BoxDecoration(color: Colors.white, boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.15), blurRadius: 12, offset: const Offset(0, 3))]),
      child: ClipRect(
        child: Stack(children: [
          // (a page added to a PDF shows the paper, not the file)
          if (_isPdf && !_note.nativePages.contains(index))
            Positioned.fill(
              child: small || !widget.keepRendered
                  ? (_pdf != null && index < _pdf!.pages.length ? _PdfPicture(
                          key: ValueKey(index),
                          page: _pdf!.pages[index],
                          pixelWidth: _pictureWidth(_pdf!.pages[index], small, pixels),
                          priority: small ? PdfPageRenderPriority.low : PdfPageRenderPriority.high) : const SizedBox.shrink())
                  : FutureBuilder<ui.Image?>(
                      future: _pdf == null ? null : _render(index),
                      builder: (context, snap) => snap.data == null ? const SizedBox.shrink() : RawImage(image: snap.data, fit: BoxFit.fill),
                    ),
            )
          else
            Positioned.fill(child: CustomPaint(painter: PageBackgroundPainter(_note.background))),
          Positioned.fill(child: content),
        ]),
      ),
    );
  }

  /// The handwriting of the note that is shown as text.
  late final ShownInk _shownInk = ShownInk(_note.strokes, _note.inkLooks, visible: (s) => _note.layers.byId(s.layer).visible);

  /// What is on page [index].
  Widget _content(int index) {
    final marks = widget.marks;
    Widget faded(String key, Widget child) => marks == null ? child : marks.faded(index, key, child);
    var strokes = _note.strokes[index] ?? const <DrawingStroke>[];
    final texts = [for (final p in _shownInk.texts[index] ?? const <PlacedLook>[]) if (marks == null || marks.showsText(index, p)) p];
    if (texts.isNotEmpty) {
      final hidden = Set<DrawingStroke>.identity()..addAll([for (final p in texts) ...p.strokes]);
      strokes = [for (final s in strokes) if (!hidden.contains(s)) s];
    }
    return IgnorePointer(
      child: Stack(clipBehavior: Clip.hardEdge, children: [
        for (final m in _note.images[index] ?? const [])
          if (_note.layers.byId(m.layer).visible)
          if (widget.file.images[m.id] case final picture?)
            Positioned(
              left: m.position.dx,
              top: m.position.dy,
              width: m.size.width,
              height: m.size.height,
              child: faded('image:${m.id}', Image.memory(picture.bytes, fit: BoxFit.fill, errorBuilder: (_, _, _) => const SizedBox.shrink())),
            ),
        Positioned.fill(child: CustomPaint(painter: HighlightsPainter(highlights: _note.highlights[index] ?? const [], behindText: _isPdf))),
        Positioned.fill(child: marks == null ? CustomPaint(painter: UnifiedInkPainter(strokes: strokes, layers: _note.layers)) : marks.ink(index, strokes)),
        for (final p in texts) Positioned(left: p.bounds.left - 2, top: p.bounds.top - 2, child: faded('look:${p.look.id}', shownLookBox(p))),
        for (final box in _note.textBoxes[index] ?? const <TextBoxWidgetModel>[])
          if (_note.layers.byId(box.layer).visible)
          Positioned(
            left: box.position.dx,
            top: box.position.dy,
            child: faded(
              'box:${box.id}',
              Container(
                width: box.size.width,
                constraints: BoxConstraints(minHeight: box.size.height),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: box.style.fill,
                  borderRadius: BorderRadius.circular(box.style.radius),
                  border: box.style.borderWidth > 0 ? Border.all(color: box.style.borderColor, width: box.style.borderWidth) : null,
                ),
                child: MarkdownView(controller: box.controller, fontSize: box.fontSize, textColor: box.style.textColor),
              ),
            ),
          ),
        ...?marks?.over(index),
      ]),
    );
  }
}

/// The picture of a PDF page, drawn when it comes into sight and let go of when it leaves.
class _PdfPicture extends StatefulWidget {
  final PdfPage page;
  final int pixelWidth;
  final PdfPageRenderPriority priority;

  const _PdfPicture({super.key, required this.page, required this.pixelWidth, required this.priority});

  @override
  State<_PdfPicture> createState() => _PdfPictureState();
}

class _PdfPictureState extends State<_PdfPicture> {
  ui.Image? _image;

  /// Stops the render under way when it is not needed any more (a strip of thumbnails that is flung through).
  PdfPageRenderCancellationToken? _pending;

  @override
  void initState() {
    super.initState();
    _draw();
  }

  /// (the picture that is there stays until the new one is drawn)
  @override
  void didUpdateWidget(_PdfPicture old) {
    super.didUpdateWidget(old);
    if (old.page != widget.page || old.pixelWidth != widget.pixelWidth) _draw();
  }

  void _draw() {
    _pending?.cancel();
    final token = _pending = widget.page.createCancellationToken();
    renderPageImage(widget.page, widget.pixelWidth, cancel: token, priority: widget.priority).then((image) {
      if (!mounted || !identical(token, _pending)) {
        image.dispose();
        return;
      }
      _pending = null;
      setState(() {
        _image?.dispose();
        _image = image;
      });
    }, onError: (Object _) {});
  }

  @override
  void dispose() {
    _pending?.cancel();
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _image == null ? const SizedBox.shrink() : RawImage(image: _image, fit: BoxFit.fill);
}
