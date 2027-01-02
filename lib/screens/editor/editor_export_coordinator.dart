import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb, Uint8List;
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';
import 'package:notation_content/data/ink_look.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import '../../ai/origin.dart';
import '../../citations/citation_document.dart';
import '../../collab/collab_service.dart';
import 'package:notation_content/collab/link_stats.dart' show LinkBand;
import 'package:notation_content/collab/session.dart';
import '../../data/card_repository.dart';
import '../../data/note_file_service.dart';
import 'package:notation_content/data/note_pdfs.dart';
import '../../data/note_repository.dart';
import '../../editor/board_controller.dart';
import '../../editor/text_chain.dart' show ChainLayout, boxesForExport;
import '../../export/export_options.dart';
import '../../export/export_scene.dart';
import '../../export/file_dialogs.dart';
import '../../export/image_export.dart';
import '../../export/note_export_service.dart';
import '../../export/note_pdf_export.dart';
import '../../export/note_pictures.dart' show oraPage, picturePage, svgPage;
import '../../export/note_publisher.dart' show NotePublisher;
import '../../export/pdf_ink_text.dart';
import '../../export/pdf_page_cut.dart';
import '../../export/shared_files.dart';
import '../../extensions/extension_doors.dart' show ExtensionExporter;
import '../../extensions/extension_service.dart';
import '../../features/feature.dart';
import '../../ink/ink_clusters.dart';
import '../../ink/ink_prefetcher.dart';
import '../../ink/ink_recognizer.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../markdown/live_markdown.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/models/layers.dart';
import 'package:notation_content/models/page_background.dart';
import '../../models/pdf_models.dart';
import '../../nativeshare/share_model.dart' show ShareKind;
import '../../pdf/note_pdf_document.dart';
import '../../pdf/pdf_content_editor.dart';
import '../../style/platform_dialog.dart';
import '../../util/user_message.dart';
import '../collab_editor_controller.dart';
import '../export_dialog.dart';
import '../link_signal.dart';
import '../note_file_actions.dart';
import '../pdf_forms_controller.dart';
import '../publish_dialog.dart';
import '../review_export.dart' show exportCardsToAnki;
import '../share_people.dart';

export '../link_signal.dart' show LinkDot, LinkSignal;

/// Progress reported by an export in flight for the bottom snack bar.
typedef ExportProgress = ({String text, int? done, int? of});

/// Narrow contract exposing only the state and callbacks that
/// [EditorExportCoordinator] reads from the note editor.
abstract interface class EditorExportHost {
  // Flutter state & lifecycle
  BuildContext get context;
  bool get mounted;
  Future<void> get ready;
  bool get isLoadingPdf;
  void setLoadingPdf(bool loading);
  Future<void> saveNow();
  VisualDensity get barDensity;

  // Note identity & services
  String get noteId;
  String get title;
  NoteRepository get repository;
  InkRecognizer? get handwriting;
  double get stylusSensitivity;
  CollabEditorController get collab;
  CollabService? get collabService;
  NotePublisher? get publisher;
  NoteFileService? get noteFiles;
  CardRepository? get cards;
  ExtensionService? get extensions;

  // Feature & lock state
  bool featureOn(Feature feature);
  bool inSettings(Feature feature);
  bool get isLocked;

  // Scene & editor content state
  bool get exportTape;
  bool get isBlank;
  bool get infinite;
  bool get hasDocument;
  bool get hasOriginSpans;
  bool get isBoard;
  PageBackground get background;
  LayerStack get layers;
  double get paperWidth;
  double get basePageHeight;
  double get marginLeft;
  double get marginRight;
  double get marginTop;
  double get marginBottom;
  LiveMarkdownController get documentController;
  Set<int> get nativePages;
  int? get keptDocumentPage;
  Map<int, List<DrawingStroke>> get strokesPerPage;
  Map<String, InkLook> get inkLooks;
  Map<int, List<TextBoxWidgetModel>> get textBoxesPerPage;
  Map<String, ChainLayout> get boxLayouts;
  Map<int, List<PdfHighlight>> get highlightsPerPage;
  Map<int, List<ImageItem>> get imagesPerPage;
  int get totalPages;
  NotePdfDocument? get pdfDocument;
  NotePdfs? get pdfTable;
  String? get pdfFilePath;
  String? get importedPdfName;
  PdfFormsController get forms;
  BoardController get boardCards;
  InkPrefetcher? get inkPrefetcher;
  int get visiblePage;

  // Editor callbacks
  double heightOf(int page);
  double? shownHeight(TextBoxWidgetModel box);
  bool inGutter(TextBoxWidgetModel box);
  CitationDocument? citationsFor(String text);
  Future<Uint8List> pagePng(int page);
  Future<void> exportDocument(String kind);
  Future<void> exportWithExtension(ExtensionService service, ({InstalledExtension extension, ExtensionExporter exporter}) choice);
  void openLivePanel();
}

/// Coordinates all note exports (PDF, PNG pictures, SVG, Markdown, OpenRaster),
/// the export choices dialog, the progress/error snack bars, and the Export /
/// Share toolbar buttons and sheets.
class EditorExportCoordinator {
  final EditorExportHost host;

  /// Where an automation wants the exported file written (null: interactive dialog).
  String? _exportTo;
  String? get exportTo => _exportTo;

  /// Last error recorded by a failed export.
  String? exportError;

  /// What an export in progress says (shown in the bar at the bottom).
  final ValueNotifier<ExportProgress?> progress = ValueNotifier(null);
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _exportBar;
  int _barsAlive = 0;
  bool _disposed = false;
  bool _progressDisposed = false;

  int get barsAlive => _barsAlive;
  bool get isDisposed => _disposed;
  bool get isProgressDisposed => _progressDisposed;

  EditorExportCoordinator(this.host);

  CollabSession? get _live => host.collab.session;

  /// [title] as the name of a file (what a file name cannot hold is made an underscore).
  static String safeFileName(String title) =>
      (title.trim().isEmpty ? 'Document' : title.trim()).replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

  /// Closes any active progress snack bar and disposes [progress] once no bar
  /// widget can still be listening to it.
  void dispose() {
    _disposed = true;
    final bar = _exportBar;
    _exportBar = null;
    bar?.close();
    _disposeProgressIfIdle();
  }

  void _disposeProgressIfIdle() {
    if (_disposed && _barsAlive == 0 && !_progressDisposed) {
      _progressDisposed = true;
      progress.dispose();
    }
  }

  // ---------------------------------------------------------------------------
  // Scene & shared helpers
  // ---------------------------------------------------------------------------

  /// The note as the exports read it: what is held in memory here, so that unsaved changes are in it.
  ExportScene exportScene({StudyTapeInExport? tape}) => ExportScene(
        studyTape: tape ?? (host.exportTape ? StudyTapeInExport.hidden : StudyTapeInExport.none),
        noteId: host.noteId,
        title: host.title,
        isBlank: host.isBlank,
        infinite: host.infinite,
        background: host.background,
        layers: host.layers,
        paperWidth: host.paperWidth,
        basePageHeight: host.basePageHeight,
        marginLeft: host.marginLeft,
        marginRight: host.marginRight,
        marginTop: host.marginTop,
        marginBottom: host.marginBottom,
        document: host.documentController,
        nativePages: host.nativePages,
        keptDocumentPage: host.keptDocumentPage,
        strokes: host.strokesPerPage,
        inkLooks: host.inkLooks,
        textBoxes: boxesForExport(host.textBoxesPerPage, layouts: host.boxLayouts, context: host.mounted ? host.context : null),
        highlights: host.highlightsPerPage,
        images: host.imagesPerPage,
        totalPages: host.totalPages,
        pdf: host.pdfDocument,
        pdfTable: host.pdfTable,
        pdfPath: host.pdfFilePath,
        pdfName: host.importedPdfName,
        forms: host.forms.source,
        formValues: host.forms.values,
        flattenForms: host.forms.flatten.value,
        sensitivity: host.stylusSensitivity, // (as the pages on the screen have it)
        pageHeight: host.heightOf,
        shownHeightOf: host.shownHeight,
        inGutterOf: host.inGutter,
        originNotes: () => originFootnotes(host.repository, host.noteId),
        citationsOf: host.citationsFor,
        pagePng: host.pagePng,
        host: () => host.mounted ? host.context : null,
        noHostMessage: 'the note was closed',
        alive: () => host.mounted,
        cards: host.isBoard ? host.boardCards : null,
      );

  /// The text boxes that hold a comment some highlights belong to.
  Set<String> commentBoxIds() {
    final marked = {
      for (final list in host.highlightsPerPage.values)
        for (final h in list)
          if (h.commentBox != null) h.commentBox!,
    };
    return {
      for (final list in host.textBoxesPerPage.values)
        for (final b in list)
          if (marked.contains(b.id)) b.id,
    };
  }

  /// The service the exports that need only the stored note go through.
  NoteExportService exportService() => NoteExportService(host.repository);

  /// The pages there are to export: the blank notebook without the empty page it always shows after the last used one.
  List<int> get picturePages => exportScene().picturePages;

  /// The size of page [i] in the units of the page space.
  Size pictureSize(int i) => exportScene().pictureSize(i);

  /// The page to export when only one is: the one in view, else the first there is.
  int shownExportPage(List<int> pages) => pages.contains(host.visiblePage) ? host.visiblePage : pages.first;

  // ---------------------------------------------------------------------------
  // Export choices dialog & progress / error bars
  // ---------------------------------------------------------------------------

  /// Asks for the choices of [format] (null: cancelled), starting from what was chosen the last time and keeping what is chosen now.
  Future<({ExportChoices choices, List<int> pages})?> askExport(ExportFormat format) async {
    final all = picturePages;
    if (all.isEmpty) return null;
    final shown = shownExportPage(all);
    final hasForms = format == ExportFormat.pdf && host.forms.hasFields.value;
    final options = exportOptionsOf(format, pages: all.length, canCutPdf: pdfContentEditingSupported, hasForms: hasForms);
    final settings = host.repository.settings;
    final base = ExportChoices(handwritingText: await settings.get(pdfInkTextSetting) != '0');
    final initial = ExportChoices.parse(await settings.get(ExportChoices.settingKey(format)), base: base);
    final title = host.title.trim();
    final defaultName = format == ExportFormat.pdf && !host.isBlank
        ? 'Annotated_${(host.importedPdfName ?? '').replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '')}'
        : fileNameOf(title, format == ExportFormat.markdown ? 'Document' : 'Note');
    if (!host.mounted) return null;
    final context = host.context;
    if (!context.mounted) return null;
    final choices = await showExportDialog(
      context,
      format: format,
      options: options,
      pageSize: pictureSize(shown),
      pages: all.length,
      shownPage: all.indexOf(shown) + 1,
      defaultName: defaultName,
      initial: initial,
      flatten: hasForms ? host.forms.flatten : null,
    );
    if (choices == null) return null;
    await settings.set(ExportChoices.settingKey(format), choices.toJson(options));
    return (choices: choices, pages: options.contains(ExportOption.pages) ? pagesChosen(choices, all, shown) : (format == ExportFormat.pdf ? all : [shown]));
  }

  /// Says that an export is being made: [text], and how far it is when that is known.
  void showExportBar(String text, [int? done, int? of]) {
    if (_exportTo != null || !host.mounted || _disposed || _progressDisposed) return; // (an automation's export has nobody to tell)
    progress.value = (text: text, done: done, of: of);
    if (_exportBar != null) return;
    // (an older message goes: the bar has to be the one on show to be taken away again)
    // (taken away at once, not hidden with an animation: a message still on its way out would stay in front of the bar, and closing the
    // bar later asserts that it is the one on show)
    ScaffoldMessenger.of(host.context)
      ..clearSnackBars()
      ..removeCurrentSnackBar();
    final bar = ScaffoldMessenger.of(host.context).showSnackBar(SnackBar(
      key: const ValueKey('export-progress'),
      duration: const Duration(days: 1),
      content: ValueListenableBuilder(
        valueListenable: progress,
        builder: (context, p, _) => Row(children: [
          SizedBox(width: 160, child: LinearProgressIndicator(value: p?.done == null || p?.of == null ? null : p!.done! / p.of!)),
          const SizedBox(width: 12),
          Expanded(child: Text.verbatim(p == null ? '' : (p.done != null && p.of != null ? '${p.text} ${p.done} / ${p.of}' : p.text))),
        ]),
      ),
    ));
    _exportBar = bar;
    _barsAlive++;
    bar.closed.whenComplete(() {
      _barsAlive--;
      if (identical(_exportBar, bar)) _exportBar = null;
      if (_disposed && _barsAlive == 0 && !_progressDisposed) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _disposeProgressIfIdle());
      }
    });
  }

  /// Takes the "being made" bar away.
  void hideExportBar() {
    final bar = _exportBar;
    _exportBar = null;
    bar?.close();
    if (!_progressDisposed) progress.value = null;
  }

  /// Tells in words that the export of [what] failed ("PDF", "pictures"...) and what to do; [retry] is offered when there is one.
  void showExportFailed(Object e, String what, {VoidCallback? retry}) {
    exportError = userMessage(e);
    if (!host.mounted) return;
    hideExportBar();
    host.setLoadingPdf(false);
    if (_exportTo != null) return;
    final writing = e is FileSystemException || e is PathAccessException;
    final text = writing
        ? tr('The {what} could not be saved: {error}. Check that there is free space and that the folder can be written to, then try again.', {'what': what, 'error': userMessage(e)})
        : tr('The {what} could not be made: {error}. Try again. If it keeps failing, export a part of the note.', {'what': what, 'error': userMessage(e)});
    ScaffoldMessenger.of(host.context).showSnackBar(SnackBar(
      key: const ValueKey('export-failed'),
      duration: const Duration(seconds: 12),
      content: Text.verbatim(text),
      action: retry == null ? null : SnackBarAction(label: tr('Try again'), onPressed: retry),
    ));
  }

  // ---------------------------------------------------------------------------
  // PDF export
  // ---------------------------------------------------------------------------

  /// What the handwriting says, to be put under it in the PDF about to be made; null: nothing is (the person switched it off).
  Future<PdfInkText?> newInkTextForExport({bool? enabled}) async {
    if (enabled == false) return null;
    // what the open note has read ahead (by block, as the export has them, also while the maths check reads by rows)
    final ahead = {for (final t in host.inkPrefetcher?.toKeep().texts ?? const <({InkCluster block, String text})>[]) t.block.key: t.text};
    final reader = host.handwriting;
    final canRead = reader != null && host.inSettings(Feature.handwriting) && reader.status == HandwritingStatus.installed;
    // (a block the background reader is reading right now is waited for, not read twice; the models do one job at a time)
    final background = host.inkPrefetcher;
    final read = !canRead
        ? null
        : background == null
            ? reader.recognize
            : (List<DrawingStroke> strokes) => background.exclusive(() async => background.lookupText(strokes) ?? await reader.recognize(strokes));
    return newInkText(host.repository, host.noteId, alsoKnown: ahead, read: read, force: enabled == true);
  }

  /// Keeps what the export had to read, so that it is not read again (by the next export, a conversion or the search), also for the
  /// open note's reader.
  Future<void> keepReadingsFromExport(PdfInkText? text) async {
    if (text == null || text.fresh.isEmpty || host.isLocked) return;
    host.inkPrefetcher?.seed(texts: {for (final t in text.fresh) t.key: t.text});
    await keepExportReadings(host.repository, host.noteId, text);
  }

  Future<void> _saveExportedPdf(Uint8List bytes, PdfExportRun run, String? target, {String? name, void Function()? saved}) async {
    final unread = run.ink?.unread ?? 0;
    await keepReadingsFromExport(run.ink);
    // an automation names the file itself: no dialog, no message
    if (target != null) {
      await File(target).writeAsBytes(bytes);
      saved?.call();
      return;
    }
    final savePath = await saveWithDialog(
      dialogTitle: 'Export as PDF',
      fileName: name != null
          ? '$name.pdf'
          : host.isBlank
              ? '${host.title.trim().isEmpty ? 'Note' : host.title.trim()}.pdf'
              : 'Annotated_${host.importedPdfName}',
      extension: 'pdf',
      bytes: bytes,
    );
    if (fileWasSaved(savePath)) saved?.call();
    if (savePath == null) return;
    if (host.mounted) {
      final context = host.context;
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text.verbatim(tr('Successfully exported to {path}', {'path': savePath}))));
      if (unread > 0) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text.verbatim(trCount(unread, '1 block of handwriting could not be read in time: it cannot be selected in the PDF',
                '{n} blocks of handwriting could not be read in time: they cannot be selected in the PDF'))));
      }
    }
  }

  /// Asks for the choices (which pages, whether the handwriting is put under it as text, the name), then exports.
  Future<void> exportPdfAsked() async {
    final asked = await askExport(ExportFormat.pdf);
    if (asked == null || !host.mounted) return;
    final all = picturePages;
    await exportPdf(onlyPages: asked.pages.length == all.length ? null : asked.pages, handwritingText: asked.choices.handwritingText, name: asked.choices.fileName);
  }

  /// Exports the note as a PDF: into the file [to] for an automation (null: the person picks one). [prepared] is called once the
  /// open editor is no longer needed (the pages are laid out): the handwriting is read and the file written after that, also when the
  /// note has been left or closed meanwhile. Gives what went wrong, or null.
  ///
  /// [onlyPages] (note pages counted from 0) keeps just those in the file; [handwritingText] says whether the handwriting is put under
  /// it as text (null: as the setting says); [name] is the name of the file. [saved] is called once the file is there (not when the
  /// person cancelled where to put it, which gives null all the same).
  Future<String?> exportPdf({String? to, void Function()? prepared, List<int>? onlyPages, bool? handwritingText, String? name, void Function()? saved}) async {
    if (host.infinite) {
      // (the pages of a PDF are a fixed size; a canvas has none to cut it into)
      final error = tr('A note that is an infinite canvas cannot be exported as a PDF');
      if (to == null) ScaffoldMessenger.maybeOf(host.context)?.showSnackBar(SnackBar(content: Text.verbatim(error)));
      return error;
    }
    final run = PdfExportRun(
      await newInkTextForExport(enabled: handwritingText),
      prepared: prepared,
      // (the spinner goes when the editor is no longer needed for an automation's export, the rest goes on unseen, else when it is done)
      laidOut: () {
        if (to != null && host.mounted) host.setLoadingPdf(false);
      },
    );
    try {
      host.setLoadingPdf(true);
      if (to == null) showExportBar(handwritingText == false ? tr('Making the PDF') : tr('Making the PDF: reading handwriting can take a while'));
      var bytes = await renderNotePdf(exportScene(), run);
      if (onlyPages != null) {
        if (to == null) showExportBar(tr('Taking out the pages'));
        bytes = await keepPdfPages(bytes, onlyPages);
      }
      if (host.mounted) host.setLoadingPdf(false);
      if (to == null) showExportBar(tr('Saving the PDF'));
      await _saveExportedPdf(bytes, run, to, name: name, saved: saved);
      if (to == null) hideExportBar();
    } catch (e) {
      // (a note closed meanwhile has nobody to tell)
      if (host.mounted) {
        if (to != null) {
          host.setLoadingPdf(false);
        } else {
          showExportFailed(e, tr('PDF'), retry: () => unawaited(exportPdf(prepared: prepared, onlyPages: onlyPages, handwritingText: handwritingText, name: name, saved: saved)));
        }
      }
      return userMessage(e);
    }
    return null;
  }

  /// Exports the note as a PDF to [path] for an automation; null, or what went wrong.
  Future<String?> exportPdfTo(String path) async => await (await startPdfExport(path));

  /// Starts exporting the note as a PDF to [path] and returns once the editor is no longer needed (or the export ended).
  Future<Future<String?>> startPdfExport(String path) async {
    await host.ready;
    if (!host.mounted) return Future<String?>.value('the note was closed');
    final laidOut = Completer<void>();
    final written = exportPdf(
      to: path,
      prepared: () {
        if (!laidOut.isCompleted) laidOut.complete();
      },
    ).then((error) => error ?? (File(path).existsSync() ? null : 'nothing was written'));
    // (an export that ends before it gets that far, failed or not, is over as well)
    await Future.any([laidOut.future, written]);
    return written;
  }

  // ---------------------------------------------------------------------------
  // Image (PNG) export
  // ---------------------------------------------------------------------------

  /// Asks for the choices, then makes the pictures and saves them.
  Future<void> exportImages() async {
    final asked = await askExport(ExportFormat.png);
    if (asked == null || !host.mounted) return;
    await exportPictures(asked.choices.preset, asked.pages, seeThrough: asked.choices.seeThrough, name: asked.choices.fileName);
  }

  /// Makes a picture of each of [pages] and saves them: the one picture, or a ZIP of them. [name] is the name of the file (else the title).
  Future<void> exportPictures(ImagePreset preset, List<int> pages, {required bool seeThrough, String? name}) async {
    if (pages.isEmpty) return;
    try {
      host.setLoadingPdf(true);
      await Future<void>.delayed(Duration.zero); // let the spinner paint
      final made = <Uint8List>[];
      for (final page in pages) {
        if (!host.mounted) return;
        showExportBar(tr('Making pictures: page'), made.length + 1, pages.length);
        made.add(await renderPicturePage(page, preset, seeThrough: seeThrough));
      }
      if (host.mounted) host.setLoadingPdf(false);
      showExportBar(tr('Saving the pictures'));
      final packed = packPages(name ?? host.title, pages, made, 'png', wholeNote: picturePages.length == 1);
      await _saveExportedFile(packed.bytes, packed.fileName, packed.extension);
      hideExportBar();
    } catch (e) {
      showExportFailed(e, tr('pictures'), retry: () => unawaited(exportPictures(preset, pages, seeThrough: seeThrough, name: name)));
    }
  }

  Future<void> _saveExportedFile(Uint8List bytes, String fileName, String extension) async {
    // an automation (or a test) names the file itself: no dialog, no message
    final target = _exportTo;
    if (target != null) {
      await File(target).writeAsBytes(bytes);
      return;
    }
    final savePath = await saveWithDialog(dialogTitle: tr('Export as pictures'), fileName: fileName, extension: extension, bytes: bytes);
    if (savePath == null) return;
    if (host.mounted) {
      final context = host.context;
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Successfully exported to {path}', {'path': savePath}))));
    }
  }

  /// A PNG of page [i] in the size of [preset] (see `picturePage`: it draws from the scene, with no editor).
  ///
  /// With [only] the picture is of one layer of the note alone, see-through (for the layers of an OpenRaster file): its lines, pictures
  /// and text boxes at full opacity, or with [paperLayer] the paper, the PDF page, the written document and the highlights.
  /// [area] limits the picture to that part of the page (in the page's units): the picture of a card made from a selection.
  Future<Uint8List> renderPicturePage(int i, ImagePreset preset, {required bool seeThrough, String? only, double? across, Rect? area}) =>
      picturePage(exportScene(), i, preset, seeThrough: seeThrough, only: only, across: across, area: area);

  /// Makes a picture (PNG) of every page in the size of [preset] and saves them in the folder [dir], named after the note (and the
  /// page when there are several). Says what it did.
  Future<String> exportImagesInto(String dir, ImagePreset preset) async {
    await host.ready;
    if (!host.mounted) return tr('The note was closed');
    final pages = picturePages;
    final name = fileNameOf(host.title);
    final digits = '${pages.last + 1}'.length;
    try {
      for (final page in pages) {
        if (!host.mounted) return tr('The note was closed');
        final bytes = await renderPicturePage(page, preset, seeThrough: false);
        await File(p.join(dir, pages.length == 1 ? '$name.png' : '$name-${'${page + 1}'.padLeft(digits, '0')}.png')).writeAsBytes(bytes);
      }
    } catch (e) {
      return tr('Could not save the pictures: {error}', {'error': userMessage(e)});
    }
    return trCount(pages.length, 'Saved 1 picture in {dir}', 'Saved {n} pictures in {dir}').replaceAll('{dir}', dir);
  }

  /// Makes pictures of the pages in the size of [preset] and saves them at [path] (a PNG for one page, else a ZIP of them); null, or
  /// what went wrong.
  Future<String?> exportImagesTo(String path, {ImagePreset preset = ImagePreset.web, bool allPages = false, bool seeThrough = false}) async {
    await host.ready;
    if (!host.mounted) return 'the note was closed';
    _exportTo = path;
    exportError = null;
    try {
      final pages = picturePages;
      await exportPictures(preset, allPages ? pages : [shownExportPage(pages)], seeThrough: seeThrough);
    } finally {
      _exportTo = null;
    }
    if (exportError != null) return exportError;
    return File(path).existsSync() ? null : 'nothing was written';
  }

  // ---------------------------------------------------------------------------
  // SVG export
  // ---------------------------------------------------------------------------

  /// Asks for the choices, then makes the files and saves them.
  Future<void> exportSvg() async {
    final asked = await askExport(ExportFormat.svg);
    if (asked == null || !host.mounted) return;
    await exportSvgPages(asked.pages, seeThrough: asked.choices.seeThrough, name: asked.choices.fileName);
  }

  Future<void> exportSvgPages(List<int> pages, {required bool seeThrough, String? name}) async {
    if (pages.isEmpty) return;
    try {
      host.setLoadingPdf(true);
      await Future<void>.delayed(Duration.zero);
      final made = <Uint8List>[];
      for (final page in pages) {
        if (!host.mounted) return;
        showExportBar(tr('Making SVG files: page'), made.length + 1, pages.length);
        made.add(Uint8List.fromList(utf8.encode(await svgPage(exportScene(), page, seeThrough: seeThrough))));
      }
      if (host.mounted) host.setLoadingPdf(false);
      showExportBar(tr('Saving the files'));
      final packed = packPages(name ?? host.title, pages, made, 'svg', wholeNote: picturePages.length == 1, store: false);
      await _saveExportedFile(packed.bytes, packed.fileName, packed.extension);
      hideExportBar();
    } catch (e) {
      showExportFailed(e, tr('SVG files'), retry: () => unawaited(exportSvgPages(pages, seeThrough: seeThrough, name: name)));
    }
  }

  /// Saves the pages as SVG at [path] (an SVG for one page, else a ZIP of them); null, or what went wrong.
  Future<String?> exportSvgTo(String path, {bool allPages = false, bool seeThrough = false}) async {
    await host.ready;
    if (!host.mounted) return 'the note was closed';
    _exportTo = path;
    exportError = null;
    try {
      final pages = picturePages;
      await exportSvgPages(allPages ? pages : [shownExportPage(pages)], seeThrough: seeThrough);
    } finally {
      _exportTo = null;
    }
    if (exportError != null) return exportError;
    return File(path).existsSync() ? null : 'nothing was written';
  }

  // ---------------------------------------------------------------------------
  // Markdown export
  // ---------------------------------------------------------------------------

  /// Asks for the choices (only the name), then exports.
  Future<void> exportMarkdownAsked() async {
    final asked = await askExport(ExportFormat.markdown);
    if (asked == null || !host.mounted) return;
    await exportMarkdown(name: asked.choices.fileName);
  }

  Future<void> exportMarkdown({String? name}) async {
    try {
      host.setLoadingPdf(true);
      showExportBar(tr('Making the Markdown file'));
      await host.saveNow();
      final fileName = name ?? safeFileName(host.title);
      final made = await exportService().exportMarkdown(
        host.noteId,
        document: host.hasDocument ? host.documentController.text : null,
        name: fileName,
        allowLocked: true,
      );
      if (!host.mounted) return;
      host.setLoadingPdf(false);
      final packed = made;
      final target = _exportTo;
      if (target != null) {
        await File(target).writeAsBytes(packed.bytes);
        return;
      }
      showExportBar(tr('Saving the file'));
      final savePath = await saveWithDialog(dialogTitle: tr('Export as Markdown'), fileName: '$fileName.${packed.extension}', extension: packed.extension, bytes: packed.bytes);
      hideExportBar();
      if (savePath == null || !host.mounted) return;
      final context = host.context;
      if (!context.mounted) return;
      final inked = made.handwriting;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text.verbatim(
          tr('Successfully exported to {path}', {'path': savePath}) +
              (inked == 0 ? '' : ' ${tr('Handwriting is in it as read by the app: check it. Drawings are not in it.')}'),
        ),
      ));
    } catch (e) {
      showExportFailed(e, tr('Markdown file'), retry: () => unawaited(exportMarkdown(name: name)));
    }
  }

  /// Saves the whole note as Markdown at [path] (a ZIP when it has pictures); null, or what went wrong.
  Future<String?> exportMarkdownTo(String path) async {
    await host.ready;
    if (!host.mounted) return 'the note was closed';
    _exportTo = path;
    exportError = null;
    try {
      await exportMarkdown();
    } finally {
      _exportTo = null;
    }
    if (exportError != null) return exportError;
    return File(path).existsSync() ? null : 'nothing was written';
  }

  // ---------------------------------------------------------------------------
  // OpenRaster (.ora) export
  // ---------------------------------------------------------------------------

  Future<void> exportOra() async {
    final asked = await askExport(ExportFormat.ora);
    if (asked == null || !host.mounted) return;
    await exportOraPages(asked.choices.preset, asked.pages, seeThrough: asked.choices.seeThrough, name: asked.choices.fileName);
  }

  Future<void> exportOraPages(ImagePreset preset, List<int> pages, {required bool seeThrough, String? name}) async {
    if (pages.isEmpty) return;
    try {
      host.setLoadingPdf(true);
      await Future<void>.delayed(Duration.zero);
      final made = <Uint8List>[];
      for (final page in pages) {
        if (!host.mounted) return;
        showExportBar(tr('Making the file with layers: page'), made.length + 1, pages.length);
        made.add(await oraPage(exportScene(), page, preset, seeThrough: seeThrough));
      }
      if (host.mounted) host.setLoadingPdf(false);
      showExportBar(tr('Saving the file'));
      final packed = packPages(name ?? host.title, pages, made, 'ora', wholeNote: picturePages.length == 1);
      await _saveExportedFile(packed.bytes, packed.fileName, packed.extension);
      hideExportBar();
    } catch (e) {
      showExportFailed(e, tr('file with layers'), retry: () => unawaited(exportOraPages(preset, pages, seeThrough: seeThrough, name: name)));
    }
  }

  /// Saves the page as an OpenRaster file with layers at [path] (a ZIP of them for several pages); null, or what went wrong.
  Future<String?> exportOraTo(String path, {bool allPages = false, bool seeThrough = false, ImagePreset preset = ImagePreset.web}) async {
    await host.ready;
    if (!host.mounted) return 'the note was closed';
    _exportTo = path;
    exportError = null;
    try {
      final pages = picturePages;
      await exportOraPages(preset, allPages ? pages : [shownExportPage(pages)], seeThrough: seeThrough);
    } finally {
      _exportTo = null;
    }
    if (exportError != null) return exportError;
    return File(path).existsSync() ? null : 'nothing was written';
  }

  // ---------------------------------------------------------------------------
  // Toolbar buttons & Export / Share sheets
  // ---------------------------------------------------------------------------

  Widget exportButton() => IconButton(
        key: const ValueKey('export-button'),
        tooltip: tr('Export...'),
        visualDensity: host.barDensity,
        icon: const Icon(Symbols.ios_share, size: 20),
        onPressed: openExportSheet,
      );

  /// Handing a file to another app through the system's share sheet: where the system has one.
  bool get canSendToApp => !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS || Platform.isWindows);

  /// Whether any way to share is there.
  bool get canShare =>
      (host.collabService != null && host.featureOn(Feature.live)) ||
      host.collabService?.nativeShares != null ||
      host.publisher != null ||
      canSendToApp;

  Widget? shareButton() {
    if (!canShare) return null;
    return ListenableBuilder(
      listenable: host.collab,
      builder: (context, _) {
        final session = _live;
        final live = host.collabService != null && session != null && session.state != SessionState.ended;
        final band = live ? session.linkBand : LinkBand.unknown;
        final badLink = band == LinkBand.fair || band == LinkBand.poor;
        const shareIcon = Icon(Symbols.share, size: 20);
        return IconButton(
          key: const ValueKey('share-button'),
          tooltip: badLink
              ? '${tr('Share...')} (${LinkSignal.describe(band)})'
              : tr(live ? 'Share... (a live session is on)' : 'Share...'),
          visualDensity: host.barDensity,
          icon: badLink
              ? Stack(
                  clipBehavior: Clip.none,
                  children: [
                    shareIcon,
                    Positioned(right: -2, top: -2, child: LinkDot(band: band)),
                  ],
                )
              : Badge(isLabelVisible: live, smallSize: 8, child: shareIcon),
          onPressed: openShareSheet,
        );
      },
    );
  }

  Widget _sheetTile(IconData icon, String label, VoidCallback onTap, {Key? key, bool enabled = true}) =>
      ListTile(key: key, enabled: enabled, leading: Icon(icon), title: Text.verbatim(label), onTap: enabled ? onTap : null);

  Widget _sheetHeading(String label) => Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 4),
        child: Text.verbatim(label, style: Theme.of(host.context).textTheme.labelLarge),
      );

  Future<void> _showSheet(String title, List<Widget> Function(void Function(VoidCallback run) pick) items) {
    return showModalBottomSheet<void>(
      context: host.context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) {
        void pick(VoidCallback run) {
          Navigator.pop(sheet);
          // (the sheet is gone first: what opens next opens over the editor)
          run();
        }

        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.8),
            child: ListView(shrinkWrap: true, children: [
              Padding(padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 4), child: Text.verbatim(title, style: Theme.of(sheet).textTheme.titleMedium)),
              ...items(pick),
            ]),
          ),
        );
      },
    );
  }

  Future<void> openExportSheet() async {
    final busy = host.isLoadingPdf;
    final ext = host.extensions?.exporters ?? const [];
    var footnotes = false;
    final made = host.hasOriginSpans;
    if (made) footnotes = await host.repository.settings.get(originFootnotesSetting) == '1';
    if (!host.mounted) return;
    return _showSheet(tr('Export...'), (pick) => [
          if (made)
            StatefulBuilder(
              builder: (context, setTile) => SwitchListTile.adaptive(
                key: const ValueKey('export-ai-footnotes'),
                secondary: const Icon(Symbols.auto_awesome),
                title: Text(tr('Say in footnotes what the assistant made')),
                value: footnotes,
                onChanged: (on) {
                  setTile(() => footnotes = on);
                  unawaited(host.repository.settings.set(originFootnotesSetting, on ? '1' : '0'));
                },
              ),
            ),
          if (host.featureOn(Feature.pdf) && !host.infinite) ...[
            _sheetTile(Symbols.picture_as_pdf, tr('Export as PDF'), () => pick(exportPdfAsked), key: const ValueKey('export-pdf-button'), enabled: !busy),
          ],
          if (host.featureOn(Feature.exportImages)) ...[
            _sheetTile(Symbols.image, tr('Export as pictures'), () => pick(exportImages), key: const ValueKey('export-images-button'), enabled: !busy),
            _sheetTile(Symbols.polyline, tr('Export as SVG (shapes for a vector program)'), () => pick(exportSvg), key: const ValueKey('export-svg-button'), enabled: !busy),
            _sheetTile(Symbols.layers, tr('Export with layers (OpenRaster, for Krita or GIMP)'), () => pick(exportOra), key: const ValueKey('export-ora-button'), enabled: !busy),
          ],
          _sheetTile(Symbols.article, tr('Export the whole note as Markdown'), () => pick(exportMarkdownAsked), key: const ValueKey('export-markdown-button'), enabled: !busy),
          if (host.noteFiles != null && host.featureOn(Feature.noteFiles))
            _sheetTile(
              Symbols.save_alt_rounded,
              tr('Save this note as a Notation file (.notation), to keep or to open on another device'),
              () => pick(() => saveNoteAsFile(host.context, host.noteFiles!, host.noteId, host.title, beforeExport: host.saveNow)),
              key: const ValueKey('save-note-file'),
            ),
          if (host.cards != null && host.featureOn(Feature.flashcards))
            _sheetTile(
              Symbols.style,
              tr('Export to Anki'),
              () => pick(() => exportCardsToAnki(host.context, host.cards!, repository: host.repository, source: host.noteId)),
              key: const ValueKey('export-anki'),
            ),
          if (host.hasDocument) ...[
            _sheetHeading(tr('Export the document')),
            Column(key: const ValueKey('export-document'), children: [
              _sheetTile(Symbols.print, tr('Print preview...'), () => pick(() => unawaited(host.exportDocument('preview'))), key: const ValueKey('export-document-preview'), enabled: !busy),
              for (final (kind, label) in const [
                ('pdf', 'PDF, cut into pages'),
                ('docx', 'Word document (.docx)'),
                ('html', 'Web page (.html)'),
                ('md', 'Markdown (.md)'),
                ('tex', 'LaTeX (.tex)'),
                ('txt', 'Plain text (.txt)'),
              ])
                _sheetTile(Symbols.description, tr(label), () => pick(() => unawaited(host.exportDocument(kind))), key: ValueKey('export-document-$kind'), enabled: !busy),
            ]),
          ],
          if (ext.isNotEmpty) ...[
            _sheetHeading(tr('Your extensions')),
            for (final x in ext)
              _sheetTile(
                Symbols.extension,
                tr('Export: {name}', {'name': '${x.extension.manifest.name}: ${x.exporter.title}'}),
                () => pick(() => unawaited(host.exportWithExtension(host.extensions!, x))),
                key: ValueKey('extension-export-${x.extension.id}-${x.exporter.id}'),
              ),
          ],
        ]);
  }

  Future<void> openShareSheet() => _showSheet(tr('Share...'), (pick) => [
        if (host.collabService != null && host.featureOn(Feature.live)) _liveTile(pick),
        if (host.collabService?.nativeShares != null) _sheetTile(Symbols.group, tr('Share with people...'), () => pick(() => unawaited(shareWithPeople())), key: const ValueKey('share-people')),
        if (host.publisher != null)
          _sheetTile(Symbols.public, tr('Publish...'), () => pick(() => unawaited(showPublishDialog(host.context, host.publisher!, host.noteId, host.title))), key: const ValueKey('share-publish')),
        if (canSendToApp) _sheetTile(Symbols.ios_share, tr('Send to another app...'), () => pick(() => unawaited(sendToApp())), key: const ValueKey('share-system')),
      ]);

  Widget _liveTile(void Function(VoidCallback run) pick) => ListenableBuilder(
        listenable: host.collab,
        builder: (context, _) {
          final live = _live != null && _live!.state != SessionState.ended;
          return _sheetTile(
            live ? Symbols.group : Symbols.group_add,
            live ? tr('Live session: {n} here', {'n': _live!.participants.length}) : tr('Work on this note together, live'),
            () => pick(host.openLivePanel),
            key: const ValueKey('live-button'),
          );
        },
      );

  Future<void> shareWithPeople() async {
    await host.saveNow();
    if (!host.mounted) return;
    final context = host.context;
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text.verbatim(host.title.trim().isEmpty ? tr('Untitled') : host.title.trim()),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: SharePeoplePanel(service: host.collabService!.nativeShares!, kind: ShareKind.note, rootId: host.noteId, beforeShare: host.saveNow),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text.verbatim(tr('Close')))],
      ),
    );
  }

  /// Makes a file of the note (a PDF, else Markdown) and hands it to the system's share sheet.
  Future<void> sendToApp() async {
    final messenger = ScaffoldMessenger.of(host.context);
    try {
      final name = safeFileName(host.title);
      final pdf = host.featureOn(Feature.pdf) && !host.infinite;
      final file = await SharedFiles.file('$name.${pdf ? 'pdf' : 'md'}', noteId: host.noteId);
      final path = file.path;
      final problem = pdf ? await exportPdfTo(path) : await exportMarkdownTo(path);
      if (problem != null) throw problem;
      final result = await SharePlus.instance.share(ShareParams(files: [XFile(path)], subject: host.title));
      await SharedFiles.shared(file, result.status);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Could not export the document: {error}', {'error': userMessage(e)}))));
    }
  }
}
