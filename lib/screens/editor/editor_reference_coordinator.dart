import 'dart:async';
import 'dart:convert' show jsonDecode, jsonEncode;
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_math_fork/flutter_math.dart' show Math;
import 'package:material_symbols_icons/symbols.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../../ai/ai_prompt.dart' show hasWords, worthSummarizing;
import '../../ai/ai_service.dart';
import '../../ai/cloze.dart' show clozeAround;
import '../../ai/flashcards.dart' show clozeCards;
import '../../ai/note_knowledge.dart';
import '../../ai/origin.dart';
import '../../ai/selection_reading.dart';
import '../../ai/text_provider.dart';
import '../../ai/translation.dart';
import '../../algebra/calculator.dart';
import '../../algebra/equation_solver.dart';
import '../../algebra/plot.dart';
import '../../algebra/text_equation.dart';
import '../../app_services.dart';
import '../../block_editor/block_editor.dart';
import '../../citations/citation_document.dart';
import '../../citations/citation_library_screen.dart';
import '../../citations/citation_service.dart';
import '../../citations/citation_style.dart';
import '../../citations/cite_picker.dart';
import '../../citations/lookup.dart';
import '../../citations/source.dart';
import '../../core/data_plot_blocks.dart';
import '../../data/card_repository.dart';
import '../../data/file_digest.dart';
import '../../data/link_repository.dart' show linkedNoteIds;
import '../../data/note_data.dart';
import '../../data/note_pdfs.dart';
import '../../data/note_repository.dart';
import '../../data/page_move_repository.dart';
import '../../editor/rich_text_controller.dart';
import '../../editor/text_box_editing.dart';
import '../../features/feature.dart';
import '../../graph/echo_prefs.dart';
import '../../graph/echoes.dart';
import '../../history/note_history.dart';
import '../../ink/ink_clusters.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../margin/margin_marks.dart';
import '../../markdown/document_toolbar.dart';
import '../../markdown/grammar.dart' show grammarMenuItems;
import '../../markdown/live_markdown.dart';
import '../../markdown/markdown_parser.dart' show MdRun, withoutParagraphFormats;
import '../../markdown/markdown_table.dart';
import '../../markdown/markdown_toolbar.dart';
import '../../markdown/mention.dart';
import '../../markdown/note_embeds.dart' show offsetOfFragment;
import '../../models/canvas_models.dart';
import '../../models/pdf_models.dart';
import '../../models/rich_text.dart';
import '../../models/undo_stack.dart';
import '../../navigation_requests.dart';
import '../../pdf/note_pdf_editor.dart';
import '../../pdf/open_pdf.dart';
import '../../pdf/pdf_content_editor.dart';
import '../../pdf/pdf_stand_in_fonts.dart';
import '../../review/ai_role.dart';
import '../../review/essay_look.dart';
import '../../review/quote_reader.dart';
import '../../review/quotes.dart';
import '../../scan/ocr_service.dart';
import '../../spelling/spell_menu.dart';
import '../../spelling/spell_service.dart';
import '../../style/platform_dialog.dart';
import '../../style/zoomed_selection.dart';
import '../../util/user_message.dart';
import '../card_editor.dart' show writeQuestion;
import '../essay_look_box.dart';
import '../lookup_panel.dart';
import '../panel_controller.dart';
import '../plot_dialog.dart';
import '../quotes_panel.dart';
import '../selection_actions.dart';
import '../selection_card_actions.dart' show SelectionHelp;
import '../translate_dialog.dart';

/// Where the selected text is in a text that can be changed, for "Replace".
typedef EditorTextPlace = ({RichInlineTextController text, int start, int end});

/// Where a card goes, in the coordinates of the page area.
typedef EditorCardAnchor = Rect? Function(RenderBox area);

/// What the menu on some text is made from, whichever kind of editor that text is in.
class EditorMenuOn {
  final BuildContext context;
  final List<ContextMenuButtonItem> items;
  final TextEditingValue value;
  final VoidCallback hide;
  final TextSelectionToolbarAnchors anchors;

  /// Whether it comes out scaled with the page (see [menuAtScreenSize]).
  final bool scaled;

  EditorMenuOn.field(EditableTextState state)
      : context = state.context,
        items = state.contextMenuButtonItems,
        value = state.textEditingValue,
        hide = state.hideToolbar,
        anchors = state.contextMenuAnchors,
        scaled = true;

  EditorMenuOn.blocks(BlockMenu menu)
      : context = menu.context,
        items = menu.items,
        value = menu.value,
        hide = menu.hide,
        anchors = menu.anchors,
        scaled = false;
}

/// Host contract for [EditorReferenceCoordinator], exposing only the editor state
/// and callbacks needed by citations, echoes, quotes, lookup, and translation.
abstract interface class EditorReferenceHost {
  BuildContext get context;
  bool get mounted;
  void setState(VoidCallback fn);

  // Core note & service references
  String get noteId;
  NoteRepository get repository;
  Future<void> get ready;
  bool get loaded;
  AiService? get ai;
  NoteKnowledge? get knowledge;
  NoteHistory? get history;
  OcrService? get ocr;
  SpellService? get spell;
  CardRepository? get cards;
  WebPageBuilder? get webPage;
  NavigationRequests? get navigation;
  ValueChanged<String>? get onOpenNote;
  void Function(String noteId, int? page)? get onOpenNoteAt;
  ValueChanged<String>? get onOpenBeside;

  bool isFeatureOn(Feature feature);

  // Document & page state
  CanvasInteractionMode get mode;
  bool get isBlank;
  bool get infinite;
  bool get hasDocument;
  int? get documentAt;
  bool get writesDocument;
  bool get textView;
  bool get pageViewChosen;
  set pageViewChosen(bool value);
  LiveMarkdownController get documentController;
  GlobalKey<BlockEditorState> get documentEditor;
  TextEditingController get titleController;
  TextBoxWidgetModel? get activeSelectedBox;
  Map<int, List<TextBoxWidgetModel>> get textBoxesPerPage;
  Map<int, List<PdfHighlight>> get highlightsPerPage;
  Map<int, List<DrawingStroke>> get strokesPerPage;
  Set<int> get nativePages;
  Map<int, ValueNotifier<PdfPageWords?>> get wordsOf;
  Iterable<({InkCluster block, String? text, String? latex})> get inkReadings;

  // PDF state
  String? get importedPdfName;
  String? get pdfFilePath;
  String? get pdfSha256;
  bool get pdfEditable;
  int get totalPages;
  NotePdfs? get pdfTable;
  Map<String, PdfDocument> get tableDocs;

  // Citation style state (shared with note rendering / preview)
  CitationStyle? get citationStyle;
  set citationStyle(CitationStyle? value);
  CitationStyle? get ownCitationStyle;
  set ownCitationStyle(CitationStyle? value);

  // Viewport & panel state
  (int page, double scrolled) visiblePage();
  (int first, int last) screenPages();
  double get visibleLeft;
  double get viewportW;
  double get viewportH;
  double get pageScale;
  Offset get viewCorner;
  bool get roomForSidePanel;
  bool get quotesOpen;
  PanelController get panels;
  MarginModel get margin;
  UndoStack get undoStack;

  // Cross-domain actions
  void addTextBoxAt(int page, Offset position, {String initialText = '', String? id, double? width});
  void jumpToPage(int page);
  void jumpToText(int offset);
  void flushMeta();
  void recordMeta();
  void scheduleSave();
  Future<void> saveNow();
  Future<bool> documentPageAfterPdf();
  void toggleSidePanel(SidePanel panel);
  void closeSidePanels();
  void closeFindForPanel();
  Widget? noteToolsButton();
  void insertTable();
  Future<void> insertDocumentPicture();
  Future<void> importWordDocument();
  Future<void> openOriginLink(String id, int n);
  Future<void> placeImage(Uint8List bytes);
  void closePdfEditor();
  void showPdf(String path, String sha, PdfDocument doc);
  void showTableFile(int index, NotePdf file, PdfDocument doc);
  void announcePdfContent();
  Future<void> openPdfEditor();
  void pdfEditMessage(Object error);

  // Selection menu & help hooks
  EditorCardAnchor atMenu(Offset primary, Offset? secondary);
  EditorCardAnchor onWords(RichInlineTextController controller, int start, int end, EditorCardAnchor fallback);
  List<ContextMenuButtonItem> sharedMenuItems(
    SelectionReading reading,
    VoidCallback hide, {
    FutureOr<void Function(String summary)> Function()? prepare,
    String around = '',
    int start = 0,
    int end = 0,
    EditorCardAnchor? anchor,
    EditorTextPlace? replace,
  });
  List<ContextMenuButtonItem> extensionItems(TextEditingController controller, TextSelection selection, VoidCallback hide);
  Future<void> helpWith(
    SelectionReading reading,
    SelectionHelp help, {
    FutureOr<void Function(String summary)> Function()? prepare,
    String around = '',
    int start = 0,
    int end = 0,
    EditorCardAnchor? anchor,
  });
}

/// Coordinates citations, echoes ("you wrote about this before"), quotes,
/// lookup/web/solve menus, and full-note translation.
class EditorReferenceCoordinator {
  static const _echoDismissedKey = 'echo_dismissed';

  final EditorReferenceHost _host;

  // --- Quotes state ---
  QuoteReader? quoteReaderKept;
  String? quoteScope;
  String? quoteScopeName;
  Map<int, String> colourNames = const {};

  // --- Lookup / translate state ---
  List<NoteSummary> _noteChoices = const [];
  bool _choicesLoaded = false;

  /// The language "Translate" goes to: the saved choice, else the device's.
  String translateTo = translateLanguages.containsKey(ui.PlatformDispatcher.instance.locale.languageCode)
      ? ui.PlatformDispatcher.instance.locale.languageCode
      : 'en';
  String? translateLast;
  String translateWords = '';

  // --- Echoes state ---
  List<Echo> echoes = const [];
  EchoIndex? echoIndex;
  DateTime? echoIndexAt;
  EchoPrefs echoPrefs = EchoPrefs.standard;
  Timer? echoTimer;
  String Function()? echoText;
  String? echoLooked;
  Map<String, String> echoTitles = const {};
  bool echoHidden = false;
  Set<String>? echoDismissed;

  EditorReferenceCoordinator(this._host);

  /// Reads saved translation language and glossary defaults from settings.
  void loadTranslatePrefs() {
    _host.repository.settings.get('translate_to').then((v) {
      if (_host.mounted && v != null && translateLanguages.containsKey(v)) {
        _host.setState(() => translateTo = v);
      }
    });
    _host.repository.settings.get(translateLanguageKey).then((v) => translateLast = v);
    _host.repository.settings.get(translateGlossaryKey).then((v) => translateWords = v ?? '');
  }

  /// Cancels any pending echo search timer.
  void cancelEchoTimer() {
    echoTimer?.cancel();
    echoTimer = null;
  }

  /// Releases timers held by this coordinator.
  void dispose() {
    cancelEchoTimer();
    echoText = null;
  }

  /// Hides currently shown echoes in the margin without dismissing them permanently.
  void hideEchoes() {
    echoHidden = true;
  }

  // ===========================================================================
  // Citations (from editor_citations.dart)
  // ===========================================================================

  /// All the text of the note: the written document, then the text boxes page by page. Its citations are numbered and listed as one.
  String noteCitationText() => [
        _host.documentController.text,
        for (final page in _host.textBoxesPerPage.keys.toList()..sort())
          for (final box in _host.textBoxesPerPage[page]!) box.controller.text,
      ].join('\n');

  /// What the citations of [text] (a text of this note) read as in this note's style (null: none, or citations are off).
  CitationDocument? citationsFor(String text) {
    final whole = noteCitationText();
    return CitationScope.maybeOf(_host.context)?.documentFor(whole.contains(text) ? whole : text, style: _host.citationStyle);
  }

  /// Changes (or takes out) the citation [run] of the text in [controller]: the sheet of sources opens with what it cites now.
  Future<void> editCitation(TextEditingController controller, MdRun run) async {
    final service = CitationScope.maybeOf(_host.context);
    if (service == null || run.cite == null) return;
    final citation = await showCitePicker(_host.context, service, editing: run.cite);
    if (citation == null || !_host.mounted) return;
    final end = run.src + run.text.length;
    // (the text may have been changed while the sheet was open)
    if (end > controller.text.length || controller.text.substring(run.src, end) != run.text) return;
    controller.value = replaceCitation(controller.value, CitationMark(run.src, end, run.cite!), citation);
    _host.setState(() {});
  }

  /// Puts the list of the sources the note cites into the note: at the cursor in the text being edited (the written document, or the
  /// text box that is selected), else as a text box of its own on the page on screen.
  void insertBibliography() {
    final inText = _host.mode == CanvasInteractionMode.document ? _host.documentController : _host.activeSelectedBox?.controller;
    if (inText != null) {
      inText.value = withBibliography(inText.value);
      _host.setState(() {}); // (the preview shows it)
    } else {
      citationBox('[bibliography]', width: 340);
    }
  }

  /// The button that puts the list of sources into the note; nothing when citations are off.
  Widget? bibliographyButton() {
    if (CitationScope.maybeOf(_host.context) == null || !_host.isFeatureOn(Feature.citations)) return null;
    return IconButton(
      key: const ValueKey('insert-bibliography'),
      tooltip: tr('Insert the list of sources'),
      icon: const Icon(Symbols.menu_book, size: 20),
      onPressed: insertBibliography,
    );
  }

  /// A text box with [text] on the page on screen (for the citations of a note that is written by hand).
  void citationBox(String text, {double width = 220}) {
    final (page, scrolled) = _host.visiblePage();
    _host.addTextBoxAt(page, Offset(_host.visibleLeft + 40, scrolled + 40), initialText: text, width: width);
  }

  /// Reads which style the note is cited in (its own, its folder's), and again when the library or a choice changes.
  Future<void> readCitationStyle() async {
    final service = CitationScope.maybeOf(_host.context);
    if (service == null) return;
    final own = service.ownStyleOfNote(_host.noteId);
    final style = own ?? await service.styleOfNote(_host.noteId);
    if (_host.mounted && (style?.id != _host.citationStyle?.id || own?.id != _host.ownCitationStyle?.id)) {
      _host.setState(() {
        _host.citationStyle = style;
        _host.ownCitationStyle = own;
      });
    }
  }

  /// The button of the note's citation style, and of citing the PDF; nothing when citations are off.
  Widget? citationsButton() {
    final service = CitationScope.maybeOf(_host.context);
    if (service == null || !_host.isFeatureOn(Feature.citations)) return null;
    return PopupMenuButton<String>(
      key: const ValueKey('note-citations'),
      tooltip: tr('Citations of this note'),
      icon: const Icon(Symbols.format_quote, size: 20),
      onSelected: (v) async {
        if (v == 'pdf') return citePdf();
        if (v == 'cite-here') {
          final citation = await showCitePicker(_host.context, service);
          if (citation != null && _host.mounted) citationBox(citation);
          return;
        }
        if (v == 'library') {
          await Navigator.push(_host.context, MaterialPageRoute(builder: (_) => CitationLibraryScreen(service: service)));
          return;
        }
        await service.setNoteStyle(_host.noteId, v == 'style:' ? null : citationStyleById(v.substring(6)));
        await readCitationStyle();
      },
      itemBuilder: (_) => [
        CheckedPopupMenuItem(
          value: 'style:',
          checked: _host.ownCitationStyle == null,
          child: Text.verbatim(tr('The style of the folder or of every note ({name})', {'name': (_host.citationStyle ?? service.style).name})),
        ),
        for (final s in citationStyles)
          CheckedPopupMenuItem(value: 'style:${s.id}', checked: _host.ownCitationStyle?.id == s.id, child: Text.verbatim(s.name)),
        const PopupMenuDivider(),
        // (in the written document a citation is typed or put in with the button above the keyboard, and the list comes by itself)
        if (_host.mode != CanvasInteractionMode.document) ...[
          const PopupMenuItem(value: 'cite-here', child: Text('Cite a source on the page...')),
        ],
        if (_host.importedPdfName != null) const PopupMenuItem(value: 'pdf', child: Text('Cite this PDF')),
        const PopupMenuItem(value: 'library', child: Text('Open the library of sources')),
      ],
    );
  }

  /// Adds the PDF of this note to the library of sources: its DOI is looked for on the first pages and the details fetched;
  /// without one the form opens with the name of the file.
  Future<void> citePdf() async {
    final context = _host.context;
    final service = CitationScope.maybeOf(context);
    if (service == null) return;
    final doi = CitationLookup.doiIn(await _host.repository.text.pdfStartText(_host.noteId));
    CitationSource? found;
    if (doi != null) {
      try {
        found = await CitationLookup().fromDoi(doi);
      } catch (_) {} // offline: the form opens without it
    }
    if (!_host.mounted || !context.mounted) return;
    final name = (_host.importedPdfName ?? '').replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '').replaceAll(RegExp(r'[_]+'), ' ');
    final made = await addSourceByHand(context, service, initial: found ?? CitationSource(id: '', title: name, doi: doi ?? ''));
    if (made == null || !_host.mounted || !context.mounted) return;
    await Clipboard.setData(ClipboardData(text: '[@${made.id}]'));
    if (_host.mounted && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text.verbatim(tr('Added. [@{key}] is copied, paste it where you quote the PDF.', {'key': made.id}))),
      );
    }
  }

  // ===========================================================================
  // Echoes (from editor_echoes.dart)
  // ===========================================================================

  bool get echoesOn =>
      _host.isFeatureOn(Feature.echoes) &&
      _host.margin.prefs.shows('echo') &&
      (_host.onOpenNote != null || _host.onOpenNoteAt != null);

  /// A moment after the text [text] (read when the moment comes) was changed: look for notes that say the same.
  void echoesSoon(String Function() text) {
    if (!_host.loaded || !echoesOn) return;
    echoText = text;
    echoTimer?.cancel();
    echoTimer = Timer(Duration(milliseconds: echoPrefs.delayMs), lookForEchoes);
  }

  /// The view moved (scrolled, or panned on a canvas without pages): look again, for what is in it now, a moment after it rests.
  void echoesOnView() => echoesSoon(visibleEchoText);

  /// The text that is on the screen now: the text boxes and the read handwriting inside the view (of the pages that are on screen,
  /// or of the window of an endless canvas), and the written document when its page is. What is out of view is not looked for: an
  /// echo names what the person is looking at, and goes when that has been scrolled away.
  String visibleEchoText() {
    final infinite = _host.infinite;
    final (first, last) = infinite ? (0, 0) : _host.screenPages();
    final window = infinite ? _host.viewCorner & Size(_host.viewportW / _host.pageScale, _host.viewportH / _host.pageScale) : null;
    bool seen(int page, Rect r) => page >= first && page <= last && (window == null || window.overlaps(r));
    final docAt = _host.documentAt;
    final parts = <String>[
      if (!infinite && _host.hasDocument && docAt != null && docAt >= first && docAt <= last)
        withoutParagraphFormats(_host.documentEditor.currentState?.visibleText() ?? _host.documentController.text),
      for (var page = first; page <= last; page++)
        for (final b in _host.textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[])
          if (b.text.trim().isNotEmpty && seen(page, b.position & b.size)) b.text.trim(),
      // the text of the PDF pages on screen (as far as it has been read for the text layer: when a page's words arrive, the look is made again)
      if (!infinite)
        for (var page = first; page <= last; page++)
          if (!_isDocumentPage(page) && _host.wordsOf[page]?.value != null)
            _host.wordsOf[page]!.value!.lines.map((l) => l.text.trim()).where((t) => t.isNotEmpty).join('\n'),
      for (final r in _host.inkReadings)
        if ((r.text ?? '').trim().isNotEmpty && seen(r.block.page, r.block.bounds)) r.text!.trim(),
    ];
    return parts.join('\n');
  }

  bool _isDocumentPage(int page) => _host.hasDocument && _host.documentAt == page;

  Future<void> lookForEchoes() async {
    final read = echoText;
    if (!_host.mounted || read == null || !echoesOn) return;
    // (what the person chose is read at each look: a change in the settings counts at once)
    try {
      final prefs = EchoPrefs.parse(await _host.repository.settings.get(EchoPrefs.settingKey));
      if (prefs != echoPrefs) echoLooked = null;
      echoPrefs = prefs;
    } catch (_) {
      // (the standard stays)
    }
    if (!_host.mounted) return;
    final prefs = echoPrefs;
    // (the facts are read when first needed and again after a few minutes: a graph that was made meanwhile counts)
    final now = DateTime.now();
    if (echoIndex == null || echoIndexAt == null || now.difference(echoIndexAt!) > const Duration(minutes: 5)) {
      try {
        echoIndex = EchoIndex(await _host.repository.knowledge.allFacts());
        echoIndexAt = now;
      } catch (_) {
        return;
      }
    }
    if (!_host.mounted) return;
    final text = read();
    // (notes the person called not related, and those the text already links to, are left out)
    if (echoDismissed == null) {
      try {
        echoDismissed = {for (final v in jsonDecode(await _host.repository.settings.get(_echoDismissedKey) ?? '[]') as List) v as String};
      } catch (_) {
        echoDismissed = {};
      }
      if (!_host.mounted) return;
    }
    final linked = prefs.skipLinked ? linkedNoteIds(text) : const <String>{};
    bool left(String id) => !echoDismissed!.contains('${_host.noteId}>$id') && !linked.contains(id);
    final found = [
      if (prefs.words) ...echoIndex!.find(text, exceptNote: _host.noteId, max: prefs.max + 5).where((e) => left(e.noteId)).take(prefs.max),
    ];
    // notes that say the same in other words (when a sentence model is there): after the ones that share words, up to the number chosen in all
    final knowledge = _host.knowledge;
    if (knowledge != null && prefs.meaning && found.length < prefs.max) {
      unawaited(knowledge.indexMissing()); // (idle reading of notes without vectors; does nothing while running)
      try {
        for (final s in await knowledge.similarPassages(text, exceptNote: _host.noteId, max: prefs.max + 5, from: prefs.similarFrom)) {
          if (found.length < prefs.max && left(s.noteId) && !found.any((e) => e.noteId == s.noteId)) {
            found.add(Echo(s.noteId, const [], s.page, similarity: s.score, snippet: s.snippet));
          }
        }
      } catch (_) {
        // (a model that fails leaves the echoes of words)
      }
      if (!_host.mounted) return;
    }
    final key = found.map((e) => e.noteId).join(',');
    if (key == echoLooked) {
      _host.margin.refreshSoon(); // (the same notes: the mark moves to the page that is at the top now)
      return; // a person who closed the note does not see it come back
    }
    echoLooked = key;
    final titles = <String, String>{};
    for (final e in found) {
      final info = await _host.repository.noteInfo(e.noteId);
      if (info != null) titles[e.noteId] = info.title;
    }
    if (!_host.mounted) return;
    _host.setState(() {
      echoHidden = false;
      echoes = [for (final e in found) if (titles.containsKey(e.noteId)) e];
      echoTitles = titles;
    });
    _host.margin.refresh();
  }

  /// The notes the person says are not related to this one are not named again.
  void dismissEcho(Echo e) {
    echoDismissed = {...?echoDismissed, '${_host.noteId}>${e.noteId}'};
    unawaited(_host.repository.settings.set(_echoDismissedKey, jsonEncode(echoDismissed!.toList())));
    _host.setState(() => echoes = [for (final o in echoes) if (o.noteId != e.noteId) o]);
    _host.margin.refresh();
  }

  /// Writes a link to the note of [e] into the text being edited: at the cursor in the written document or in the selected text
  /// box, else as a text box of its own on the page on screen.
  void linkEcho(Echo e) {
    final link = noteLink(e.noteId, echoTitles[e.noteId] ?? '');
    final into = _host.mode == CanvasInteractionMode.document ? _host.documentController : _host.activeSelectedBox?.controller;
    if (into != null) {
      final v = into.value;
      final at = v.selection.isValid ? v.selection.end.clamp(0, v.text.length) : v.text.length;
      into.value = TextEditingValue(text: v.text.replaceRange(at, at, '$link '), selection: TextSelection.collapsed(offset: at + link.length + 1));
      _host.setState(() {});
    } else {
      final (page, scrolled) = _host.visiblePage();
      _host.addTextBoxAt(page, Offset(_host.visibleLeft + 40, scrolled + 40), initialText: link, width: 220);
    }
  }

  /// The more of a note named: where it is said, and what to do with it (opened beside, linked here, or called not related).
  Future<void> echoMenu(Echo e, Offset at) async {
    final screen = MediaQuery.sizeOf(_host.context);
    final picked = await showMenu<String>(
      context: _host.context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, screen.width - at.dx, screen.height - at.dy),
      items: [
        if (_host.onOpenBeside != null) PopupMenuItem(value: 'beside', child: Text(tr('Open beside'))),
        PopupMenuItem(value: 'link', child: Text(tr('Link here'))),
        PopupMenuItem(value: 'not', child: Text(tr('Not related'))),
      ],
    );
    if (!_host.mounted) return;
    switch (picked) {
      case 'beside':
        _host.onOpenBeside?.call(e.noteId);
      case 'link':
        linkEcho(e);
      case 'not':
        dismissEcho(e);
    }
  }

  // ===========================================================================
  // Quotes (from editor_quotes.dart)
  // ===========================================================================

  bool get quotesOn => _host.isFeatureOn(Feature.citations);

  Widget? quotesButton() {
    if (!quotesOn) return null;
    return IconButton(
      key: const ValueKey('quotes-button'),
      tooltip: tr('Quotes from your reading'),
      icon: Icon(
        Symbols.format_ink_highlighter,
        size: 20,
        color: _host.quotesOpen ? Theme.of(_host.context).colorScheme.primary : null,
      ),
      onPressed: openQuotes,
    );
  }

  Future<void> openQuotes() async {
    final context = _host.context;
    if (_host.roomForSidePanel) {
      if (!_host.quotesOpen) await readQuoteScope();
      if (_host.mounted) _host.toggleSidePanel(SidePanel.quotes);
      return;
    }
    await readQuoteScope();
    if (!_host.mounted || !context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (sheet) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
        child: SizedBox(height: MediaQuery.sizeOf(sheet).height * 0.75, child: quotesPanel(close: () => Navigator.pop(sheet))),
      ),
    );
  }

  /// The course (or else the folder) the note is in: its quotes can be shown too, and its colours have their meanings.
  Future<void> readQuoteScope() async {
    final context = _host.context;
    final rows = await _host.repository.database.query('notes', columns: ['folder_id'], where: 'id = ?', whereArgs: [_host.noteId]);
    final folder = rows.firstOrNull?['folder_id'] as String?;
    final folders = await _host.repository.listFolders();
    if (!_host.mounted || !context.mounted) return;
    final courses = AppScope.maybeOf(context)?.courses?.courses.keys.toSet() ?? const <String>{};
    final scope = courseFolderOf(folder, {for (final f in folders) f.id: f.parentId}, courses) ?? folder;
    quoteScope = scope;
    quoteScopeName = folders.where((f) => f.id == scope).firstOrNull?.name;
  }

  /// What a colour of the highlighter's menu is called: what it means in this course, else its own [name].
  String highlightName(String name, Color color) => colourNames[quoteColor(color.toARGB32())] ?? tr(name);

  Future<void> readColourNames() async {
    final context = _host.context;
    await _host.ready;
    // (only in an app with courses is there anything to read)
    if (!_host.mounted || !context.mounted || !quotesOn || (AppScope.maybeOf(context)?.courses?.courses.isEmpty ?? true)) return;
    await readQuoteScope();
    final scope = quoteScope;
    if (scope == null) return;
    final names = await quoteReader.store.namesOf(scope);
    if (_host.mounted) _host.setState(() => colourNames = names);
  }

  /// Asks what the colours mean in the course; [used] are the quotes there are, for colours the highlighter does not have.
  Future<void> nameColours(List<Quote> used) async {
    final context = _host.context;
    final scope = quoteScope;
    if (scope == null) return;
    final names = await quoteReader.store.namesOf(scope);
    if (!_host.mounted || !context.mounted) return;
    final colours = {for (final (_, c) in highlightColors) quoteColor(c.toARGB32()), for (final q in used) q.color};
    final changed = await showColourNames(context, colours.toList(), names);
    if (changed == null) return;
    await quoteReader.store.saveNames(scope, changed);
    if (_host.mounted) _host.setState(() => colourNames = changed);
  }

  Widget quotesPanel({required VoidCallback close}) {
    // (a narrow screen's sheet is shut before the note is shown)
    final sheet = !_host.roomForSidePanel;
    return QuotesPanel(
      key: const ValueKey('quotes-panel'),
      load: loadQuotes,
      changes: _host.documentController,
      revision: Object.hashAll([for (final marks in _host.highlightsPerPage.values) for (final h in marks) Object.hash(h.id, h.color)]),
      document: noteCitationText,
      courseName: quoteScopeName,
      onClose: close,
      onNameColours: quoteScope == null ? null : nameColours,
      onGo: (q) {
        if (sheet) close();
        goToQuote(q);
      },
      onType: (q, text) => quoteReader.store.saveTypedText(q.noteId, q.anchor, text),
      onInsert: insertQuote,
      onMakeCard: _host.cards == null || !_host.isFeatureOn(Feature.flashcards) ? null : cardFromQuote,
      onPutUnder: (q, heading) => quoteReader.store.putUnder(_host.noteId, q.markIds, heading),
      onGoHeading: (title) {
        final at = offsetOfFragment(_host.documentController.text, title);
        if (at == null) return;
        if (sheet) close();
        _host.jumpToText(at);
      },
      below: canLookOver ? (context, data) => EssayLookBox(look: (cancel) => lookOver(data, cancel), onAccept: acceptOutline) : null,
    );
  }

  bool get canLookOver {
    final provider = _host.ai?.provider;
    return provider != null &&
        provider.state == ProviderState.ready &&
        _host.isFeatureOn(Feature.assistant) &&
        (AppScope.maybeOf(_host.context)?.aiSwitch?.enabled ?? true);
  }

  /// Asks the model to look over the written document against the quotes of [data]; null: nothing was sent.
  Future<({String look, String? proposal})?> lookOver(QuotesData data, AiCancel cancel) async {
    final provider = _host.ai?.provider;
    if (provider == null) return null;
    if (provider is OffDevice && (provider as OffDevice).sendsOffDevice) {
      final send = await showDialog<bool>(
        context: _host.context,
        builder: (context) => PlatformAlertDialog(
          content: Text.verbatim(tr('Looking it over sends your text and the highlighted passages to {destination}.', {'destination': (provider as OffDevice).destination})),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(key: const ValueKey('essay-send'), onPressed: () => Navigator.pop(context, true), child: const Text('Send it')),
          ],
        ),
      );
      if (send != true) return null;
    }
    // how the assistant helps in the course of this note
    final context = _host.context;
    final folders = await _host.repository.listFolders();
    if (!_host.mounted || !context.mounted) return null;
    final courses = AppScope.maybeOf(context)?.courses?.courses.keys.toSet() ?? const <String>{};
    // (the app's own, which knows what was chosen a moment ago; read from the settings where there is none)
    final shared = AppScope.maybeOf(context)?.aiRoles;
    final roles = shared ?? AiRoleRepository(_host.repository.settings);
    if (shared == null) await roles.load();
    final role = roles.roleIn(quoteScope, {for (final f in folders) f.id: f.parentId}, courses);
    if (shared == null) roles.dispose();
    final draft = withoutDataPlots(noteCitationText()); // (the source of a chart is no part of the argument)
    final room = provider is ContextSized ? (provider as ContextSized).contextChars : 24000;
    if (draft.length > room) throw StateError('the draft is too long for the model');
    final prompt = essayLookPrompt(draft, data.quotes, role: role, names: data.names, room: room);
    final answer = await AiService.completeWhole(provider, prompt, maxTokens: 900, cancel: cancel);
    // what a quoted passage of the answer may be from: the draft, the passages, and the pages of the PDFs they are in
    final sources = [draft, for (final q in data.quotes) q.text];
    for (final id in {for (final q in data.quotes) q.noteId}) {
      sources.addAll((await _host.repository.text.pdfPages(id)) ?? const <String>[]);
    }
    return essayLookAnswer(answer, sources, role: role, leftOut: tr('[a quote that is not in your sources was left out]'));
  }

  /// The accepted outline goes to the end of the written document.
  void acceptOutline(String outline) {
    _host.flushMeta();
    final all = insertParagraph(_host.documentController.text, outline);
    _host.setState(() => _host.documentController.value = TextEditingValue(text: all, selection: TextSelection.collapsed(offset: all.length)));
    _host.recordMeta();
  }

  QuoteReader get quoteReader => quoteReaderKept ??= QuoteReader(_host.repository, scan: _host.ocr == null ? null : scanWith(_host.ocr!));

  /// What is on this note now, as the reader of quotes takes it.
  NoteData quoteNote() => NoteData(
        id: _host.noteId,
        title: _host.titleController.text,
        pdfPath: _host.pdfFilePath,
        pdfSha256: _host.pdfSha256,
        pdfName: _host.importedPdfName,
        pdfs: _host.pdfTable,
        nativePages: _host.nativePages,
        highlights: _host.highlightsPerPage,
        strokes: _host.strokesPerPage,
        textBoxes: _host.textBoxesPerPage,
      );

  /// The notes of the course [scope] that may have quotes and can be read: not locked, not thrown away, with a PDF.
  Future<List<String>> quoteNotesOf(String scope) async {
    final folders = await _host.repository.listFolders();
    final ids = {scope};
    for (var grown = true; grown;) {
      grown = false;
      for (final f in folders) {
        if (ids.contains(f.parentId) && ids.add(f.id)) grown = true;
      }
    }
    final rows = await _host.repository.database.query(
      'notes',
      columns: ['id'],
      where: 'folder_id IN (${List.filled(ids.length, '?').join(',')}) AND lock_mode = 0 AND deleted_at IS NULL AND pdf_path IS NOT NULL',
      whereArgs: ids.toList(),
      orderBy: 'title',
    );
    return [for (final r in rows) r['id'] as String];
  }

  Future<QuotesData> loadQuotes(bool course) async {
    final context = _host.context;
    await _host.ready;
    final scope = quoteScope;
    final ids = {_host.noteId, if (course && scope != null) ...await quoteNotesOf(scope)};
    final reader = quoteReader;
    final found = await reader.of(ids, open: quoteNote());
    // (this note's own title says nothing in its own list)
    final quotes = [for (final q in found) q.noteId == _host.noteId ? q.withTitle('') : q];
    if (!_host.mounted || !context.mounted) return const QuotesData();
    final service = CitationScope.maybeOf(context);
    final sources = <String, String>{};
    for (final key in {for (final q in quotes) q.fileKey}) {
      final of = [for (final q in quotes) if (q.fileKey == key) q];
      final cited = await reader.store.sourceFor(of.first.noteId, key, marks: {for (final q in of) ...q.markIds}, onlyFile: of.first.onlyFile);
      final source = cited == null ? null : service?.sources.where((s) => s.id == cited).firstOrNull;
      if (source != null) sources[key] = quoteSourceLabel(source);
    }
    final stored = await reader.store.headingsOfNote(_host.noteId);
    return QuotesData(
      quotes: quotes,
      names: scope == null ? const {} : await reader.store.namesOf(scope),
      under: {for (final q in quotes) q.anchor: ?q.markIds.map((m) => stored[m]).nonNulls.firstOrNull},
      sources: sources,
    );
  }

  /// Puts [q] into the written document as a block quote with its source: under [heading], else after the paragraph at [at] (the
  /// cursor while the document is written), else at the end.
  Future<void> insertQuote(Quote q, String? heading, {int? at}) async {
    final key = await sourceForQuote(q);
    if (!_host.mounted || (key != null && key.isEmpty)) return; // (the person gave no source after all)
    _host.flushMeta();
    final mark = _host.undoStack.mark;
    if (!_host.isBlank && !await _host.documentPageAfterPdf()) return;
    if (!_host.mounted) return;
    final now = _host.documentController.text;
    final cursor = _host.documentController.selection;
    var place = heading == null ? null : sectionEnd(now, heading);
    place ??= at != null ? paragraphEnd(now, at) : (_host.mode == CanvasInteractionMode.document && cursor.isValid ? paragraphEnd(now, cursor.end) : null);
    final all = insertParagraph(now, quoteBlock(q, key: key), at: place);
    _host.setState(() => _host.documentController.value = TextEditingValue(text: all, selection: TextSelection.collapsed(offset: all.length)));
    _host.recordMeta();
    _host.undoStack.joinSince(mark);
  }

  /// The key [q]'s file is cited as: asked for once for each PDF and remembered. Null: citations have no library here (the file's name
  /// stands in the text); empty: the person shut the form.
  Future<String?> sourceForQuote(Quote q) async {
    final context = _host.context;
    final service = CitationScope.maybeOf(context);
    if (service == null) return null;
    // (the marks of the file find its source again after the file was written anew)
    final ofFile = await quoteReader.of([q.noteId], open: q.noteId == _host.noteId ? quoteNote() : null);
    final marks = {...q.markIds, for (final other in ofFile) if (other.fileKey == q.fileKey) ...other.markIds};
    final kept = await quoteReader.store.sourceFor(q.noteId, q.fileKey, marks: marks, onlyFile: q.onlyFile);
    if (kept != null && service.has(kept)) {
      await quoteReader.store.saveSource(q.noteId, q.fileKey, kept, marks: marks);
      return kept;
    }
    final doi = CitationLookup.doiIn(await _host.repository.text.pdfStartText(q.noteId));
    CitationSource? found;
    if (doi != null) {
      try {
        found = await CitationLookup().fromDoi(doi);
      } catch (_) {} // offline: the form opens without it
    }
    if (!_host.mounted || !context.mounted) return '';
    final name = q.fileName.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '').replaceAll(RegExp(r'[_]+'), ' ');
    final made = await addSourceByHand(context, service, initial: found ?? CitationSource(id: '', title: name, doi: doi ?? ''));
    if (made == null) return '';
    await quoteReader.store.saveSource(q.noteId, q.fileKey, made.id, marks: marks);
    return made.id;
  }

  /// The written document takes a quote that is dragged onto it.
  Widget quoteTarget(Widget sheet) => !quotesOn
      ? sheet
      : DragTarget<Quote>(
          onAcceptWithDetails: (d) {
            final writing = _host.documentEditor.currentState;
            final box = _host.documentEditor.currentContext?.findRenderObject() as RenderBox?;
            final at = writing == null || box == null ? null : writing.offsetAtHeight(box.globalToLocal(d.offset).dy);
            unawaited(insertQuote(d.data, null, at: at));
          },
          builder: (context, _, _) => sheet,
        );

  /// A card about [q], written in the card maker and kept with the note the quote is from.
  Future<void> cardFromQuote(Quote q) async {
    final cards = _host.cards;
    if (cards == null) return;
    final context = _host.context;
    final written = await writeQuestion(context, cards, draft: quoteCardDraft(q, q.fileName.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '')));
    if (written == null || !_host.mounted || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final added = await cards.addAll(q.noteId, [for (final c in written) quoteCard(c, q)]);
    messenger.showSnackBar(
      SnackBar(content: Text.verbatim(added == 0 ? tr('These cards are kept for review already.') : trCount(added, '{n} card kept for review', '{n} cards kept for review'))),
    );
  }

  /// Shows where [q] was marked.
  void goToQuote(Quote q) {
    if (q.noteId == _host.noteId) {
      _host.jumpToPage(q.page);
    } else if (_host.onOpenNoteAt != null) {
      _host.onOpenNoteAt!(q.noteId, q.page);
    } else {
      _host.onOpenNote?.call(q.noteId);
    }
  }

  /// A link from a quote in a document: to the page its place is on now.
  Future<void> takeQuoteFragment() async {
    final nav = _host.navigation;
    await _host.ready;
    final fragment = nav?.fragmentFor(_host.noteId);
    if (!_host.mounted || fragment == null || !fragment.startsWith(quoteFragment)) return;
    nav!.fragmentDone(_host.noteId);
    final moves = await PageMoveStore(_host.repository.database).of(_host.noteId);
    if (!_host.mounted) return;
    final page = pageOfAnchor(fragment.substring(quoteFragment.length), quoteNote(), moves);
    if (page != null) _host.jumpToPage(page);
  }

  // ===========================================================================
  // Lookup & menus (from editor_lookup.dart)
  // ===========================================================================

  /// Whether the written document's formatting bar stands at the right of the page (not along the bottom).
  bool get documentBarAtSide => _host.writesDocument;

  /// The formatting bar for whatever Markdown is being edited, with the notes
  /// to link to while an `@` is being typed. The document's own bar is at the right of the page, see [documentSideBar].
  Widget? bottomBar() {
    final TextEditingController? controller = _host.mode == CanvasInteractionMode.document
        ? (_host.writesDocument ? _host.documentController : null)
        : _host.activeSelectedBox?.controller;
    if (controller == null) return null;
    // a table has its own tools above it: bold and the like do not apply to its whole text
    if (_host.mode != CanvasInteractionMode.document && isTableText(controller.text)) return null;
    final atSide = identical(controller, _host.documentController) && documentBarAtSide;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final mention = mentionAt(controller.value);
        if (mention != null && !_choicesLoaded) loadNoteChoices();
        if (atSide) return mention == null ? const SizedBox.shrink() : mentionList(controller, mention);
        return Column(mainAxisSize: MainAxisSize.min, children: [
          if (mention != null) mentionList(controller, mention),
          MarkdownToolbar(
            controller: controller,
            onSolve: _host.isFeatureOn(Feature.solve) ? () => solveIn(controller) : null,
            onTable: _host.isFeatureOn(Feature.tables) ? _host.insertTable : null,
            onCite: _host.isFeatureOn(Feature.citations) && CitationScope.maybeOf(context) != null ? () => citeIn(controller) : null,
            onBibliography: _host.isFeatureOn(Feature.citations) && CitationScope.maybeOf(context) != null ? insertBibliography : null,
          ),
        ]);
      },
    );
  }

  /// The written document's formatting bar, in a column at the right of the page like the drawing tools.
  Widget documentSideBar() => FollowingToolbar(controller: _host.documentController, builder: (context) => documentToolbar(context, phone: false));

  /// The written document's formatting on a phone: one row that scrolls sideways, which stands above the keyboard (the page area ends
  /// where the keyboard begins), and sheets for the groups that are less used.
  Widget? documentPhoneRow() => FollowingToolbar(controller: _host.documentController, builder: (context) => documentToolbar(context, phone: true));

  /// Changes between the text view and the page view of the written document on a phone; null where there is only the page view.
  Widget? textViewButton() {
    final onText = _host.textView;
    // (the page view is the only one where something lies over the text, or the screen is as wide as the sheet)
    if (!onText && !_host.pageViewChosen) return null;
    return IconButton(
      key: const ValueKey('doc-view-toggle'),
      tooltip: tr(onText ? 'Page view: the sheets as they print' : 'Text view: the text at its real size'),
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      icon: Icon(onText ? Symbols.article : Symbols.subject, size: 20),
      onPressed: () => _host.setState(() => _host.pageViewChosen = onText),
    );
  }

  DocumentToolbar documentToolbar(BuildContext context, {required bool phone}) => DocumentToolbar(
        vertical: !phone,
        phone: phone,
        leading: phone ? _host.noteToolsButton() : null,
        viewButton: phone ? textViewButton() : null,
        controller: _host.documentController,
        onSolve: _host.isFeatureOn(Feature.solve) ? () => solveIn(_host.documentController) : null,
        onTable: _host.isFeatureOn(Feature.tables) ? _host.insertTable : null,
        onCite: _host.isFeatureOn(Feature.citations) && CitationScope.maybeOf(context) != null ? () => citeIn(_host.documentController) : null,
        onBibliography: _host.isFeatureOn(Feature.citations) && CitationScope.maybeOf(context) != null ? insertBibliography : null,
        onPicture: _host.isFeatureOn(Feature.images) ? _host.insertDocumentPicture : null,
        onImportWord: _host.importWordDocument,
      );

  /// Asks which source to cite and writes the citation at the cursor.
  Future<void> citeIn(TextEditingController controller) async {
    final service = CitationScope.maybeOf(_host.context);
    if (service == null) return;
    // with the cursor in a citation, that one is changed
    final around = citationAround(controller.text, controller.selection.isValid ? controller.selection.baseOffset : -1);
    final citation = await showCitePicker(_host.context, service, editing: around?.items);
    if (citation == null || !_host.mounted) return;
    controller.value = around == null ? withCitation(controller.value, citation) : replaceCitation(controller.value, around, citation);
  }

  /// The notes a link can point to, read each time an `@` starts.
  Future<void> loadNoteChoices() async {
    _choicesLoaded = true;
    final all = await _host.repository.listNotes();
    if (!_host.mounted) return;
    _host.setState(() => _noteChoices = all.where((n) => n.id != _host.noteId).toList());
  }

  Widget mentionList(TextEditingController controller, Mention mention) {
    final query = mention.query.toLowerCase();
    final matches = _noteChoices.where((n) => !n.locked && n.title.toLowerCase().contains(query)).take(6).toList();
    final scheme = Theme.of(_host.context).colorScheme;
    return ExcludeFocus(
      child: Material(
        key: const ValueKey('mention-list'),
        elevation: 0,
        shape: RoundedRectangleBorder(side: BorderSide(color: scheme.outlineVariant)),
        color: scheme.surfaceContainerHigh,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 260),
          child: matches.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text.verbatim(
                    _noteChoices.isEmpty ? tr('No other notes to link to') : tr('No note matches "{query}"', {'query': mention.query}),
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                )
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final n in matches)
                      ListTile(
                        key: ValueKey('mention-${n.id}'),
                        dense: true,
                        leading: Icon(n.isPdf ? Symbols.picture_as_pdf : Symbols.description, size: 20),
                        title: Text.verbatim(isUntitled(n.title) ? tr('Untitled') : n.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        onTap: () {
                          controller.value = withNoteLink(controller.value, mention, n.id, n.title);
                          _choicesLoaded = false; // read again next time
                        },
                      ),
                  ],
                ),
        ),
      ),
    );
  }

  /// A tapped link: another note opens here, a web address in the browser.
  Future<void> openLink(String target) async {
    if (originLink(target) case final link?) return _host.openOriginLink(link.id, link.n);
    if (target.startsWith('note:')) {
      final context = _host.context;
      final id = target.substring(5);
      if (!await _host.repository.noteExists(id)) {
        if (_host.mounted && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('That note no longer exists')));
        }
        return;
      }
      _host.onOpenNote?.call(id);
      return;
    }
    final uri = Uri.tryParse(target);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) await openPage(uri);
  }

  /// A web page from a link in the note: in the panel beside (or over) the note
  /// where the platform can show one, else in the browser.
  Future<void> openPage(Uri url) async {
    if (!isAllowedWebUrl(url)) return;
    if (!(_host.webPage != null || webViewSupported)) {
      await openInBrowser(url);
      return;
    }
    final name = url.host.replaceFirst(RegExp(r'^www\.'), '');
    await showPanel(name, LookupSource.web, address: url);
  }

  void setTranslateTo(String code) {
    translateTo = code;
    _host.repository.settings.set('translate_to', code);
  }

  /// Text selected in the web page, as a text box on the page on screen.
  void addWebText(String text) {
    final (page, scrolled) = _host.visiblePage();
    _host.addTextBoxAt(page, Offset(_host.visibleLeft + 40, scrolled + 40), initialText: text);
    ScaffoldMessenger.maybeOf(_host.context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text.verbatim(_host.infinite ? tr('Added to the canvas') : tr('Added to page {n}', {'n': page + 1}))));
  }

  /// Puts a link to the web page being looked at on the page on screen.
  void linkWebPage(Uri url, String? title) {
    final (page, scrolled) = _host.visiblePage();
    _host.addTextBoxAt(page, Offset(_host.visibleLeft + 40, scrolled + 40), initialText: markdownLink(url, title));
    ScaffoldMessenger.maybeOf(_host.context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text.verbatim(_host.infinite ? tr('Linked on the canvas') : tr('Linked on page {n}', {'n': page + 1}))));
  }

  Future<void> openLookup(String term, LookupSource source) async {
    final url = source.urlFor(term.trim(), language: translateTo);
    if (!(_host.webPage != null || webViewSupported)) {
      await openInBrowser(url);
      return;
    }
    await showPanel(term, source);
  }

  Future<void> showPanel(String term, LookupSource source, {Uri? address}) async {
    if (_host.roomForSidePanel) {
      _host.closeFindForPanel();
      _host.setState(() {
        _host.closeSidePanels();
        _host.panels.showLookup((term: term.trim(), source: source, address: address));
      });
      return;
    }
    await Navigator.of(_host.context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (context) => Scaffold(
        body: SafeArea(
          child: LookupPanel(
            term: term.trim(),
            source: source,
            address: address,
            page: _host.webPage,
            onLinkPage: linkWebPage,
            onAddText: addWebText,
            language: translateTo,
            onLanguage: setTranslateTo,
            onClose: () => Navigator.pop(context),
          ),
        ),
      ),
    ));
  }

  /// "Search the web" / "Wikipedia" for one or two highlighted words.
  List<ContextMenuButtonItem> lookupItems(String? selected, VoidCallback hide) {
    if (!_host.isFeatureOn(Feature.lookup)) return const [];
    ContextMenuButtonItem item(String label, LookupSource source) => ContextMenuButtonItem(
          label: label,
          onPressed: () {
            hide();
            openLookup(selected!, source);
          },
        );
    return [
      if (isLookupTerm(selected)) ...[
        item('Search the web', LookupSource.web),
        item('Wikipedia', LookupSource.wikipedia),
      ],
      if (isTranslatable(selected)) item('Translate', LookupSource.translate),
      // (one word: what else to say for it)
      if (selected != null && RegExp(r'^\p{L}[\p{L}\-]{1,40}$', unicode: true).hasMatch(selected.trim())) item('Synonyms', LookupSource.synonyms),
    ];
  }

  /// "Summarise" (more than two words) for highlighted text, when an AI provider can work here.
  ///
  /// [prepare] runs when an item is pressed, while the highlight is still there, and returns what puts the answer in the note.
  List<ContextMenuButtonItem> summarizeItems(
    String? selected,
    VoidCallback hide,
    FutureOr<void Function(String summary)> Function() prepare, {
    String around = '',
    int start = 0,
    int end = 0,
    EditorCardAnchor? anchor,
  }) {
    final ai = _host.ai;
    if (ai == null || !ai.canSummarize || !hasWords(selected) || !worthSummarizing(selected)) return const [];
    return [
      ContextMenuButtonItem(
        label: 'Summarise',
        onPressed: () {
          hide();
          unawaited(_host.helpWith(
            SelectionReading(kind: SelectionKind.documentText, text: selected!, noteId: _host.noteId),
            SelectionHelp.summarise,
            prepare: prepare,
            around: around,
            start: start,
            end: end,
            anchor: anchor,
          ));
        },
      ),
    ];
  }

  /// The usual cut/copy/paste menu, plus "Calculate" while text is highlighted.
  Widget calculateMenu(EditorMenuOn state, TextEditingController controller) {
    final items = List.of(state.items);
    final selection = state.value.selection;
    if (_host.spell != null && controller is RichInlineTextController) {
      items.insertAll(0, spellMenuItems(controller, _host.spell!, selection, state.hide));
    }
    if (controller is LiveMarkdownController && controller.checkGrammar) {
      items.insertAll(0, grammarMenuItems(controller, controller.grammar, selection, state.hide));
    }
    if (!selection.isCollapsed) {
      final picked = selection.textInside(state.value.text);
      final lookups = lookupItems(picked, state.hide);
      FutureOr<void Function(String)> prepare() {
        // a paragraph of its own under the one that was highlighted
        final text = controller.text;
        final from = selection.end.clamp(0, text.length);
        final newline = text.indexOf('\n', from);
        final at = newline < 0 ? text.length : newline;
        return (summary) {
          final now = controller.text;
          final lineEnd = at.clamp(0, now.length);
          final insert = '\n\n$summary';
          controller.value = TextEditingValue(
            text: now.replaceRange(lineEnd, lineEnd, insert),
            selection: TextSelection.collapsed(offset: lineEnd + insert.length),
          );
        };
      }

      final atMenu = _host.atMenu(state.anchors.primaryAnchor, state.anchors.secondaryAnchor);
      final anchor = controller is RichInlineTextController ? _host.onWords(controller, selection.start, selection.end, atMenu) : atMenu;
      final EditorTextPlace? place = controller is RichInlineTextController ? (text: controller, start: selection.start, end: selection.end) : null;
      final summaries = summarizeItems(picked, state.hide, prepare, around: state.value.text, start: selection.start, end: selection.end, anchor: anchor);
      // the same for every selection: Ask about this, Explain, Make cards, Link to, Copy
      final shared = _host.sharedMenuItems(
        SelectionReading(kind: state.scaled ? SelectionKind.textBox : SelectionKind.documentText, text: picked, noteId: _host.noteId),
        state.hide,
        prepare: prepare,
        around: state.value.text,
        start: selection.start,
        end: selection.end,
        anchor: anchor,
        replace: place,
      );
      if (picked.trim().isNotEmpty && !isPlainWords(picked) && (canCalculate(picked) || canPlot(picked))) {
        items.insert(
          0,
          ContextMenuButtonItem(
            label: 'Calculate',
            onPressed: () {
              state.hide();
              // the dialog takes the focus, which would drop the highlight
              controller.selection = selection;
              solveIn(controller);
            },
          ),
        );
      }
      final cards = _host.cards;
      final cloze = cards != null && _host.isFeatureOn(Feature.flashcards) ? clozeAround(state.value.text, selection.start, selection.end) : null;
      if (cloze != null) {
        items.insert(
          0,
          ContextMenuButtonItem(
            label: tr('Hide as a card'),
            onPressed: () async {
              state.hide();
              final messenger = ScaffoldMessenger.of(_host.context);
              final added = await cards!.addAll(_host.noteId, clozeCards(cloze));
              messenger.showSnackBar(SnackBar(
                key: const ValueKey('cards-made'),
                content: Text.verbatim(added == 0 ? tr('These cards are kept for review already.') : trCount(added, '{n} card kept for review', '{n} cards kept for review')),
              ));
            },
          ),
        );
      }
      // (the synonyms come after the tools of the extensions, which are looked for here by name)
      final synonyms = lookups.where((i) => i.label == 'Synonyms');
      items.insertAll(0, [
        ...shared,
        ...lookups.where((i) => i.label != 'Synonyms'),
        ...summaries,
        ..._host.extensionItems(controller, selection, state.hide),
        ...synonyms,
      ]);
    }
    final menu = _buildSelectionPillMenu(state, items);
    return state.scaled ? menuAtScreenSize(state.context, menu) : menu;
  }

  /// Renders the text selection context menu using the same compact [SelectionPill] visual design
  /// as selected vectors: icon buttons with tooltips for primary/edit actions, a 1 px divider,
  /// and an overflow "More" menu for secondary actions (lookups, summaries, extensions, etc.).
  Widget _buildSelectionPillMenu(EditorMenuOn state, List<ContextMenuButtonItem> items) {
    final editActions = <Widget>[];
    final primaryActions = <(SharedAction, SelectionItem)>[];
    final moreItems = <SelectionItem>[];

    IconData iconFor(ContextMenuButtonItem item) {
      if (item.type == ContextMenuButtonType.cut) return Symbols.content_cut;
      if (item.type == ContextMenuButtonType.copy) return Symbols.content_copy;
      if (item.type == ContextMenuButtonType.paste) return Symbols.content_paste;
      if (item.type == ContextMenuButtonType.selectAll) return Symbols.select_all;
      final label = item.label ?? '';
      if (label == tr('Ask about this')) return Symbols.auto_awesome;
      if (label == tr('Explain')) return Symbols.lightbulb;
      if (label == tr('Make cards')) return Symbols.style;
      if (label == tr('Link to...')) return Symbols.link;
      if (label == tr('Copy as text') || label == tr('Copy as LaTeX')) return Symbols.content_copy;
      if (label == tr('Simplify')) return Symbols.short_text;
      if (label == tr('Quiz me')) return Symbols.quiz;
      if (label == tr('Hide as a card')) return Symbols.visibility_off;
      if (label == 'Calculate' || label == tr('Calculate')) return Symbols.calculate;
      if (label == 'Synonyms' || label == tr('Synonyms')) return Symbols.menu_book;
      return Symbols.more_horiz;
    }

    for (final item in items) {
      final label = AdaptiveTextSelectionToolbar.getButtonLabel(state.context, item);
      final onPressed = item.onPressed;
      if (item.type == ContextMenuButtonType.cut ||
          item.type == ContextMenuButtonType.copy ||
          item.type == ContextMenuButtonType.paste ||
          item.type == ContextMenuButtonType.selectAll) {
        editActions.add(IconButton(
          icon: Icon(iconFor(item)),
          tooltip: label,
          visualDensity: VisualDensity.compact,
          onPressed: onPressed,
        ));
      } else if (item.label == tr('Ask about this')) {
        primaryActions.add((SharedAction.ask, SelectionItem(key: const ValueKey('selection-ask'), icon: const Icon(Symbols.auto_awesome), label: label, onPressed: onPressed)));
      } else if (item.label == tr('Explain')) {
        primaryActions.add((SharedAction.explain, SelectionItem(key: const ValueKey('selection-explain'), icon: const Icon(Symbols.lightbulb), label: label, onPressed: onPressed)));
      } else if (item.label == tr('Make cards')) {
        primaryActions.add((SharedAction.makeCards, SelectionItem(key: const ValueKey('selection-makeCards'), icon: const Icon(Symbols.style), label: label, onPressed: onPressed)));
      } else if (item.label == tr('Link to...')) {
        primaryActions.add((SharedAction.link, SelectionItem(key: const ValueKey('selection-link'), icon: const Icon(Symbols.link), label: label, onPressed: onPressed)));
      } else if (item.label == tr('Copy as text') || item.label == tr('Copy as LaTeX')) {
        primaryActions.add((SharedAction.copy, SelectionItem(key: const ValueKey('selection-copy'), icon: const Icon(Symbols.content_copy), label: label, onPressed: onPressed)));
      } else {
        moreItems.add(SelectionItem(icon: Icon(iconFor(item)), label: label, onPressed: onPressed));
      }
    }

    final pill = SelectionPill(
      shared: primaryActions,
      own: editActions,
      more: moreItems,
    );

    return TextSelectionToolbar(
      anchorAbove: state.anchors.primaryAnchor,
      anchorBelow: state.anchors.secondaryAnchor ?? state.anchors.primaryAnchor,
      toolbarBuilder: (context, child) => child,
      children: [pill],
    );
  }

  /// Solves the equation in the text being edited and adds the answer below it.
  Future<void> solveIn(TextEditingController controller) async {
    final target = equationTarget(controller.value);
    final solved = await solveDialog(_host.context, target?.latex ?? '');
    if (solved == null || target == null || !_host.mounted) return;
    // the text may have been edited while the dialog was open
    final now = controller.value;
    final at = target.insertAt.clamp(0, now.text.length);
    controller.value = withSolution(now, (latex: target.latex, insertAt: at), solved);
  }

  /// Works out what to do with [latex] (solve, differentiate or integrate),
  /// asks for what is missing, and shows the result. Returns the result as
  /// LaTeX when the user wants it added, otherwise null.
  Future<String?> solveDialog(BuildContext context, String latex) async {
    final plan = planCalculation(latex);
    final plot = planPlot(latex);
    if (plan.kind == CalcKind.none && plot == null) {
      await showDialog<void>(
        context: context,
        builder: (context) => PlatformAlertDialog(
          title: const Text('Nothing to calculate'),
          content: Text(
            plan.message ?? 'I need an equation like 2x + 3 = 11, or a formula with a letter to differentiate, integrate or plot.',
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
        ),
      );
      return null;
    }
    // what can be done with it; asked about only when there is a choice
    final options = <(String, String)>[
      if (plan.kind == CalcKind.solve) ('solve', 'Solve'),
      if (plan.kind == CalcKind.ask) ...[('derive', 'Differentiate'), ('integrate', 'Integrate')],
      if (plot != null) ('plot', 'Plot'),
    ];
    var choice = options.isEmpty ? '' : options.first.$1;
    if (plan.kind == CalcKind.derive) choice = 'derive';
    if (plan.kind == CalcKind.integrate) choice = 'integrate';
    if (options.length > 1) {
      final picked = await showDialog<String>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('What should I do?'),
          children: [
            for (final (key, label) in options)
              SimpleDialogOption(
                key: ValueKey('calc-$key'),
                onPressed: () => Navigator.pop(context, key),
                child: Text(label),
              ),
          ],
        ),
      );
      if (picked == null || !context.mounted) return null;
      choice = picked;
    }
    if (choice == 'plot') {
      await showDialog<void>(
        context: context,
        builder: (context) => PlotDialog(
          spec: plot!,
          onAdd: _host.mode == CanvasInteractionMode.document ? null : (png, size) => _host.placeImage(png),
        ),
      );
      return null;
    }
    final kind = switch (choice) {
      'derive' => CalcKind.derive,
      'integrate' => CalcKind.integrate,
      _ => plan.kind,
    };
    var variable = plan.variables.first;
    if (plan.variables.length > 1) {
      final picked = await showDialog<String>(
        context: context,
        builder: (context) => SimpleDialog(
          title: Text(switch (kind) {
            CalcKind.derive => 'Differentiate with respect to...',
            CalcKind.integrate => 'Integrate with respect to...',
            _ => 'Solve for...',
          }),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final v in plan.variables)
                    ActionChip(
                      key: ValueKey('solve-for-$v'),
                      label: Math.tex(
                        v,
                        textStyle: Theme.of(context).textTheme.titleMedium,
                      ),
                      onPressed: () => Navigator.pop(context, v),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
      if (picked == null || !context.mounted) return null;
      variable = picked;
    }
    EquationSolution? answer;
    String? problem;
    try {
      answer = calculate(latex, kind, variable);
    } on SolveException catch (e) {
      problem = e.message;
    }
    if (!context.mounted) return null;
    final text = answer?.solutions.isNotEmpty == true ? answer!.latex : null;
    final add = await showDialog<bool>(
      context: context,
      builder: (context) => PlatformAlertDialog(
        title: Text(kind == CalcKind.solve ? 'Solution' : 'Result'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: text != null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final s in answer!.solutions)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Math.tex(
                              s,
                              textStyle: Theme.of(context).textTheme.titleLarge,
                              onErrorFallback: (_) => Text.verbatim(s),
                            ),
                          ),
                        ),
                      if (answer.note != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text.verbatim(answer.note!),
                        ),
                    ],
                  )
                : Text(problem ?? answer?.note ?? 'No solution found.'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Close'),
          ),
          if (text != null)
            FilledButton(
              key: const ValueKey('add-solution'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Add below the equation'),
            ),
        ],
      ),
    );
    return add == true ? text : null;
  }

  // ===========================================================================
  // Translation (from editor_translate.dart)
  // ===========================================================================

  Widget translateButton() => IconButton(
        key: const ValueKey('translate-note'),
        tooltip: tr('Translate this note'),
        visualDensity: VisualDensity.compact,
        icon: const Icon(Symbols.translate, size: 20),
        onPressed: translateNote,
      );

  Future<void> translateNote() async {
    final ai = _host.ai;
    if (ai == null) return;
    final context = _host.context;
    await _host.ready;
    if (!_host.mounted || !context.mounted) return;
    final boxes = [
      for (final e in _host.textBoxesPerPage.entries)
        for (final b in e.value)
          if (worthTranslating(b.controller.text)) b,
    ];
    final withDocument = _host.hasDocument && worthTranslating(_host.documentController.text);
    final withPdf = _host.pdfEditable && _host.pdfFilePath != null && _host.totalPages > 0;
    final settings = _host.repository.settings;
    final choice = await askTranslationLanguage(
      context,
      pieces: boxes.length + (withDocument ? 1 : 0),
      pdf: withPdf,
      ready: ai.provider?.state == ProviderState.ready,
      initial: translateLast,
      glossary: translateWords,
    );
    if (choice == null || !_host.mounted || !context.mounted) return;
    final language = translationTargets[choice.code]!;
    final keepOriginal = choice.keepOriginal;

    final cancel = AiCancel();
    final progress = ValueNotifier<(int, int)>((0, boxes.length + (withDocument ? 1 : 0)));
    final navigator = Navigator.of(context, rootNavigator: true);
    unawaited(showDialog<void>(context: context, barrierDismissible: false, builder: (_) => TranslateProgress(progress: progress, cancel: cancel)));
    // (what was asked for is what is offered the next time)
    translateLast = choice.code;
    translateWords = choice.keepWords.join(', ');
    unawaited(settings.set(translateLanguageKey, choice.code));
    unawaited(settings.set(translateGlossaryKey, translateWords));

    final translator = NoteTranslator(
      (prompt, {cancel}) => ai.generate(prompt, cancel: cancel, maxTokens: (prompt.user.length * 3 ~/ 4).clamp(400, 4000)),
      keep: choice.keepWords,
    );
    final results = <TextBoxWidgetModel, String>{};
    String? document;
    Object? failure;
    NotePdfEditor? pdfEditor;
    final pdfLines = <int, List<PdfEditObject>>{};
    final pdfTexts = <int, List<String>>{};
    try {
      for (final b in boxes) {
        if (cancel.cancelled) break;
        results[b] = await translator.translate(b.controller.text, language, cancel: cancel);
        progress.value = (progress.value.$1 + 1, progress.value.$2);
      }
      if (withDocument && !cancel.cancelled) {
        document = await translator.translate(_host.documentController.text, language, cancel: cancel);
        progress.value = (progress.value.$1 + 1, progress.value.$2);
      }
      if (withPdf && !keepOriginal && !cancel.cancelled) {
        // the lines of each page, as the PDF draws them, then their translation a page at a time
        pdfEditor = await newPdfEditor(await standInFontsOrNone());
        for (var page = 0; page < _host.totalPages && !cancel.cancelled; page++) {
          final lines = [for (final o in await pdfEditor.objects(page)) if (o.kind == PdfObjectKind.text && worthTranslating(o.text ?? '')) o];
          if (lines.isEmpty) continue;
          pdfLines[page] = lines;
          progress.value = (progress.value.$1, progress.value.$2 + lines.length);
        }
        for (final page in pdfLines.keys) {
          if (cancel.cancelled) break;
          final before = progress.value.$1;
          pdfTexts[page] = await translator.translateLines(
            [for (final l in pdfLines[page]!) l.text!],
            language,
            cancel: cancel,
            onBatch: (n) => progress.value = (before + n, progress.value.$2),
          );
          progress.value = (before + pdfLines[page]!.length, progress.value.$2);
        }
      }
    } catch (e) {
      failure = e;
    }
    navigator.pop(); // the progress
    progress.dispose();
    if (!_host.mounted || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (failure != null) {
      unawaited(pdfEditor?.close().catchError((Object _) {}));
      messenger.showSnackBar(SnackBar(content: Text.verbatim(userMessage(failure))));
      return;
    }
    if (cancel.cancelled) {
      unawaited(pdfEditor?.close().catchError((Object _) {}));
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Stopped. Nothing in the note was changed.'))));
      return;
    }

    // a version to go back to, then the change itself as one step that can be taken back
    await _host.saveNow();
    await _host.history?.snapshot(_host.noteId, manual: true, label: tr('Before translating into {language}', {'language': language}));
    if (!_host.mounted) return;
    final oldBox = {for (final b in results.keys) b: (text: b.controller.text, spans: List.of(b.controller.attributes))};
    final oldDocument = (text: _host.documentController.text, spans: List.of(_host.documentController.attributes));
    void set(RichInlineTextController c, String text, List<TextSpanAttribute> spans) {
      c.value = TextEditingValue(text: text, selection: const TextSelection.collapsed(offset: 0));
      c.attributes
        ..clear()
        ..addAll(spans);
    }

    // (with the original kept, the translation goes below it and the original keeps its marks)
    String shown(String was, String now) => keepOriginal ? '${was.trimRight()}\n\n$now' : now;
    List<TextSpanAttribute> marks(List<TextSpanAttribute> was) => keepOriginal ? was : const [];

    void apply(bool forward) {
      for (final e in results.entries) {
        forward ? set(e.key.controller, shown(oldBox[e.key]!.text, e.value), marks(oldBox[e.key]!.spans)) : set(e.key.controller, oldBox[e.key]!.text, oldBox[e.key]!.spans);
      }
      if (document != null) {
        forward ? set(_host.documentController, shown(oldDocument.text, document), marks(oldDocument.spans)) : set(_host.documentController, oldDocument.text, oldDocument.spans);
      }
      _host.setState(() {});
    }

    // the PDF: its lines are set again in the translation and the result is the note's PDF from now on (for a note with several PDFs, each
    // file that has a translated page is a new file)
    final oldTable = _host.pdfTable;
    final oldPdf = (path: _host.pdfFilePath, sha: _host.pdfSha256 ?? '');
    ({String path, String sha})? newPdf;
    final newFiles = <int, NotePdf>{};
    var unshown = 0;
    if (pdfEditor != null && pdfTexts.isNotEmpty) {
      try {
        unshown = await rewritePdfLines(pdfEditor, pdfLines, pdfTexts);
        if (oldTable == null) {
          final bytes = await pdfEditor.save(0);
          final path = p.join(p.dirname(oldPdf.path!), '${_host.noteId}-${DateTime.now().millisecondsSinceEpoch}.pdf');
          await File(path).writeAsBytes(bytes);
          newPdf = (path: path, sha: await sha256Of(bytes));
        } else {
          for (final f in pdfEditor.touched) {
            final bytes = await pdfEditor.save(f);
            final was = oldTable.files[f];
            final path = p.join(p.dirname(was.path), '${_host.noteId}-${DateTime.now().millisecondsSinceEpoch}-$f.pdf');
            await File(path).writeAsBytes(bytes);
            newFiles[f] = was.copyWith(path: path, sha256: await sha256Of(bytes));
          }
        }
      } catch (e) {
        failure = e;
      }
    }
    unawaited(pdfEditor?.close().catchError((Object _) {}));
    if (!_host.mounted) return;
    if (failure != null) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(userMessage(failure))));
      return;
    }
    final oldFiles = {for (final f in newFiles.keys) f: oldTable!.files[f]};
    if (newPdf != null) await swapPdf(newPdf.path, newPdf.sha);
    if (newFiles.isNotEmpty) await swapTableFiles(newFiles);
    if (!_host.mounted) return;

    apply(true);
    _host.undoStack.push(UndoStep(() {
      apply(false);
      if (newPdf != null) unawaited(swapPdf(oldPdf.path!, oldPdf.sha));
      if (newFiles.isNotEmpty) unawaited(swapTableFiles(oldFiles));
    }, () {
      apply(true);
      if (newPdf != null) unawaited(swapPdf(newPdf.path, newPdf.sha));
      if (newFiles.isNotEmpty) unawaited(swapTableFiles(newFiles));
    }));
    final left = translator.kept + unshown;
    messenger.showSnackBar(SnackBar(
      content: Text.verbatim(left == 0
          ? tr('Translated into {language}.', {'language': language})
          : tr('Translated into {language}; {n} passages could not be translated and were left as they were.', {'language': language, 'n': left})),
    ));
  }

  /// Opens a [NotePdfEditor] over the note's PDF (or multi-PDF table) using [fonts].
  Future<NotePdfEditor> newPdfEditor(Map<String, Uint8List> fonts) async {
    final table = _host.pdfTable;
    if (table == null) {
      return NotePdfEditor.single(await PdfContentEditor.open(await File(_host.pdfFilePath!).readAsBytes(), fallbackFonts: fonts));
    }
    return NotePdfEditor.table(table, (f) async => PdfContentEditor.open(await File(table.files[f].path).readAsBytes(), fallbackFonts: fonts));
  }

  /// Sets the lines of the PDF again in [texts] (page -> a translation for each of [lines]); the number of lines that could not be
  /// shown (a character no font has) and stayed as they were.
  Future<int> rewritePdfLines(NotePdfEditor editor, Map<int, List<PdfEditObject>> lines, Map<int, List<String>> texts) async {
    var unshown = 0;
    for (final page in texts.keys) {
      final originals = lines[page]!;
      var now = originals;
      for (var i = 0; i < originals.length; i++) {
        final text = texts[page]![i];
        final was = originals[i];
        if (text.trim() == was.text!.trim()) continue;
        // (editing shifts the numbers of the page's objects: the line is found again by its text and place)
        final line = now.firstWhere((o) => o.text == was.text && (o.rect.center - was.rect.center).distance < 1.5, orElse: () => was);
        try {
          final info = await editor.fontInfo(page, line);
          final base = fitStandIn(line, info);
          final longer = fitStandIn(line.copyWith(text: text), info, minFactor: 0.6);
          await editor.setText(page, line, text, family: base.family == 'system' ? null : base.family, sizeFactor: math.min(base.factor, longer.factor), uniform: true);
        } on PdfEditException {
          unshown++;
          continue;
        }
        now = [for (final o in await editor.objects(page)) if (o.kind == PdfObjectKind.text) o];
      }
    }
    return unshown;
  }

  /// The stand-in fonts, or none where the app was started before they were added to it (a line is then kept in the PDF's own font
  /// where that can show the translation, and left as it was where not).
  Future<Map<String, Uint8List>> standInFontsOrNone() async {
    try {
      return await loadStandInFonts();
    } catch (e) {
      debugPrint('loading the stand-in fonts failed: $e');
      return const {};
    }
  }

  /// Shows the PDF at [path] as the note's PDF.
  Future<void> swapPdf(String path, String sha) async {
    try {
      final doc = await openPdfFile(path);
      if (!_host.mounted) {
        doc.dispose();
        return;
      }
      _host.closePdfEditor();
      _host.showPdf(path, sha, doc);
      _host.scheduleSave();
      _host.announcePdfContent();
      if (_host.mode == CanvasInteractionMode.document) unawaited(_host.openPdfEditor());
    } catch (e) {
      _host.pdfEditMessage(e);
    }
  }

  /// Shows the files [files] (by number) in the place of those of the same number in a note with several PDFs, for the translation of their pages (or
  /// taking it back).
  Future<void> swapTableFiles(Map<int, NotePdf> files) async {
    try {
      for (final e in files.entries) {
        final table = _host.pdfTable;
        if (table == null || e.key >= table.files.length) return;
        final doc = _host.tableDocs[e.value.path] ?? await openPdfFile(e.value.path);
        if (!_host.mounted) {
          doc.dispose();
          return;
        }
        _host.closePdfEditor();
        _host.showTableFile(e.key, e.value, doc);
      }
      _host.scheduleSave();
      _host.announcePdfContent();
      if (_host.mode == CanvasInteractionMode.document) unawaited(_host.openPdfEditor());
    } catch (e) {
      _host.pdfEditMessage(e);
    }
  }
}
