import 'dart:async';
import 'dart:convert' show jsonDecode, jsonEncode;
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../ai/ai_image_util.dart';
import '../../ai/ai_prompt.dart' show AiImage, AiPrompt, AiTask;
import '../../ai/ai_service.dart';
import '../../ai/ai_texts.dart';
import '../../ai/document_index.dart';
import '../../ai/flashcards.dart' show Flashcard, RegionCard;
import '../../ai/text_provider.dart' show AiCancel, ProviderState;
import '../../ai/work_check.dart' show WorkRow;
import '../../algebra/latex_parser.dart' show normalizeLatex;
import '../../algebra/logic.dart' show looksLogical;
import '../../algebra/truth_table.dart' show parseFormulaText;
import '../../app/app_services.dart';
import '../../data/card_repository.dart';
import '../../data/cited_places_repository.dart';
import '../../data/learning_repository.dart';
import 'package:notation_content/data/note_data.dart';
import '../../data/note_repository.dart';
import '../../diagram/advanced.dart' show DiagramMode, buildAdvanced;
import '../../diagram/diagram.dart';
import '../../diagram/diagram_layout.dart';
import '../../diagram/diagram_source.dart';
import '../../diagram/ink_diagram.dart';
import '../../diagram/place_layout.dart';
import '../../editor/text_box_editing.dart';
import '../../export/image_export.dart';
import '../../features/feature.dart';
import '../../ink/hand_synth.dart';
import '../../ink/ink_grouping.dart' show strokeBounds;
import '../../ink/ink_prefetcher.dart';
import '../../ink/ink_recognizer.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../lock/note_lock_service.dart';
import '../../markdown/live_markdown.dart';
import '../../markdown/markdown_parser.dart' show MdBlockType, parsedMarkdown, withoutParagraphFormats;
import '../../markdown/markdown_table.dart' show insertBlock, tableText;
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/models/layers.dart';
import 'package:notation_content/models/stroke_label.dart';
import '../../models/undo_stack.dart';
import '../../pdf/note_pdf_document.dart';
import '../../pdf/pdf_page_loader.dart' show renderPageImage;
import '../../pdf/question_split.dart';
import '../../pdf/sheet_read.dart';
import '../../review/ai_role.dart';
import '../../review/card_worthy.dart';
import '../../review/mastery_repository.dart' show MasteryRepository;
import '../../review/mock_paper.dart' show drawAreas;
import '../../review/problem_sheet.dart';
import '../../review/quiz.dart';
import '../../review/quiz_generate.dart' show QuizModel;
import '../../review/vocabulary.dart';
import '../../util/user_message.dart';
import '../card_from_selection.dart';
import '../card_offer_dialog.dart';
import '../diagram_dialog.dart';
import '../../editor/editor_save_controller.dart';
import '../hand_calibration_screen.dart';
import '../hand_in_dialog.dart';
import '../ideas_dialog.dart';
import '../label_dialog.dart';
import '../place_finder.dart';
import '../practise_page.dart' as practise_ui;
import '../problem_borders.dart';
import '../problem_help.dart';
import '../problem_strip.dart';
import '../quiz_launch.dart' show quizMarker;
import '../truth_table_dialog.dart';

/// Host contract exposing only what [EditorStudyTools] needs from `_FixedPageNoteEditorState`.
abstract interface class EditorStudyHost {
  BuildContext get context;
  bool get mounted;

  String get noteId;
  bool get loaded;
  bool get isBlank;
  bool get infinite;
  double get paperWidth;
  double heightOf(int page);
  int get totalPages;
  int get pageCount;
  CanvasInteractionMode get mode;
  (int, double) visiblePage();
  double get visibleLeft;

  bool isOn(Feature feature);
  LockMode get lockMode;
  bool get hasLecture;
  bool get hasSoundMarks;
  bool get marginShowsCards;
  void refreshMarginSoon();

  NoteRepository get repository;
  CardRepository? get cards;
  AiService? get ai;
  MasteryRepository? get masteryLog;
  InkRecognizer? get mathReader;
  InkPrefetcher? get ink;
  EditorSaveController get saveCtrl;
  Future<void> refreshDbStamp();

  TextEditingController get titleController;
  LiveMarkdownController get documentController;
  bool get hasDocument;
  int? get documentAt;
  LayerStack get layers;
  bool get drawingLayerEditable;
  void layerBlocked();
  String get placeLayer;
  String? get currentAuthor;
  Color get selectedPenColor;
  double get strokeWidth;
  String get brush;

  Map<int, List<DrawingStroke>> get strokesPerPage;
  Map<int, List<TextBoxWidgetModel>> get textBoxesPerPage;
  Map<int, List<ImageItem>> get imagesPerPage;
  List<DrawingStroke> get selection;
  List<TextBoxWidgetModel> get groupBoxes;
  List<ImageItem> get groupImages;
  TextBoxWidgetModel? get activeSelectedBox;
  int get selectedStrokePage;
  Rect? selectionBounds();
  String? get currentSelectedText;
  bool get mayMakeTableFromInk;
  bool boxEditable(TextBoxWidgetModel box);
  int? pageOfBox(TextBoxWidgetModel box);
  void attachBox(TextBoxWidgetModel box);
  void addTextBoxAt(int page, Offset position, {String initialText = '', double? width});
  void setDiagramSelection({
    required List<DrawingStroke> strokes,
    required List<TextBoxWidgetModel> groupBoxes,
    required int selectedStrokePage,
  });
  void clearSelection();

  NotePdfDocument? get pdfDocument;
  String? get pdfFilePath;
  bool get canShapePages;
  Future<void> insertPage(int at);
  Future<String?> exportPdf({List<int>? onlyPages, String? name, VoidCallback? saved});

  Future<Uint8List> picturePage(int page, ImagePreset preset, {required bool seeThrough, Rect? area, double? across});
  Future<DocumentIndex> documentIndex();
  Future<List<WorkRow>> workRows(int page, Rect? area, AiCancel? cancel);
  Future<AiImage?> workPicture(int page, Rect area);
  Future<bool> workMaySend();

  Future<void> keepColours(List<Color> colours);
  void addAnswerToNote(String text);
  void showAdded(String message);
  void showPageMessage(String message);
  void scrollTo(int page, double y);
  void jumpToPage(int page);

  void mutate(VoidCallback fn);
  void inkShows(VoidCallback fn);
  void pushUndo(UndoStep step);
  void scheduleSave();
}

/// Study tools for the fixed-page note editor: cards, card offers, vocabulary, truth tables,
/// ideas, stroke labels, synthetic handwriting, problem sheets, and diagrams.
class EditorStudyTools {
  final EditorStudyHost host;

  EditorStudyTools(this.host);

  /// The most pages a sheet is offered for, and the most that are read for one marked by hand.
  static const int _offerPages = 12;
  static const int _readPages = 40;

  // Card offer state.
  bool _cardsAsked = false;
  bool _cardsHeldLoading = false;
  bool _cardsHeldStale = false;
  ({List<ReviewCard> cards, Set<String> anchored, Set<String> away})? _heldCards;
  // ignore: cancel_subscriptions (cancelled in dispose)
  StreamSubscription<void>? _noteCardsSub;
  final Set<String> _cardsSaid = <String>{};
  final Map<String, Worthy?> _worthySeen = <String, Worthy?>{};

  // Problem sheet state.
  SheetController? sheet;
  NotePdfDocument? _sheetDoc;
  String? _sheetFile;
  final Map<String, SheetHelpText> _sheetHelp = {};

  /// Cancels card subscriptions and disposes the problem sheet controller.
  void dispose() {
    final sub = _noteCardsSub;
    _noteCardsSub = null;
    if (sub != null) unawaited(sub.cancel());
    sheet?.dispose();
    sheet = null;
    _sheetDoc = null;
    _sheetFile = null;
    _sheetHelp.clear();
    _worthySeen.clear();
  }

  // ---------------------------------------------------------------------------
  // Cards from selection (editor_cards.dart)
  // ---------------------------------------------------------------------------

  /// Whether "Make cards" is offered for the selection.
  bool get canMakeCards =>
      host.cards != null &&
      host.isOn(Feature.flashcards) &&
      host.selectedStrokePage >= 0 &&
      host.selectionBounds() != null;

  Future<void> makeCardsFromSelection() async {
    final cards = host.cards;
    final page = host.selectedStrokePage;
    var area = host.selectionBounds();
    if (cards == null || page < 0 || area == null) return;
    // (the cards cite the strokes they were made from, so that the page shows them where they were written)
    final anchor = ([for (final s in host.selection) s.id]..sort()).join(',');
    if (!host.infinite) area = area.intersect(Offset.zero & Size(host.paperWidth, host.heightOf(page)));
    if (area.width < 4 || area.height < 4) return;
    final messenger = ScaffoldMessenger.of(host.context);
    // about 1200 pixels across (sharp on a tablet), never less than the page's own size or more than three times it
    final scale = (1200 / area.width).clamp(1.0, 3.0);
    final width = (area.width * scale).round();
    final height = math.max(1, (area.height * scale).round());
    final Uint8List png;
    try {
      png = await host.picturePage(page, ImagePreset.screen, seeThrough: false, area: area, across: width.toDouble());
    } catch (e) {
      if (host.mounted) {
        messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Could not make the picture: {error}', {'error': userMessage(e)}))));
      }
      return;
    }
    if (!host.mounted) return;
    // what is known of the text already (typed in boxes, handwriting read in the background): offered as the answer
    final read = [
      for (final b in host.groupBoxes)
        if (b.controller.text.trim().isNotEmpty) b.controller.text.trim(),
      if (host.selection.isNotEmpty) ?host.ink?.lookupText(host.selection)?.trim(),
    ].where((t) => t.isNotEmpty).join('\n');
    final context = host.context;
    if (!context.mounted) return;
    final draft = await showMakeCards(context, png: png, width: width, height: height, readText: read);
    if (draft == null) return;
    final picture = await cards.putPicture(png, width: width, height: height);
    final base = RegionCard(
      picture: picture,
      width: width,
      height: height,
      note: host.noteId,
      page: page,
      area: [area.left, area.top, area.width, area.height],
    );
    final made = draft.cards(base);
    final added = await cards.addAll(host.noteId, made, anchor: anchor);
    if (!host.mounted) return;
    offerMoreCards(); // (the margin offers what else looks worth a card)
    messenger.showSnackBar(SnackBar(
      key: const ValueKey('cards-made'),
      content: Text.verbatim(added == 0
          ? tr('These cards are kept for review already.')
          : trCount(added, '{n} card kept for review', '{n} cards kept for review')),
    ));
  }

  // ---------------------------------------------------------------------------
  // Card offer & practise page (editor_card_offer.dart)
  // ---------------------------------------------------------------------------

  /// Whether cards are offered and practised here.
  bool get cardsOn => host.cards != null && host.isOn(Feature.flashcards);

  /// Whether the margin offers cards now: not during the recording, and nothing of a locked note.
  bool get cardOfferOn =>
      cardsOn &&
      !host.infinite &&
      host.lockMode == LockMode.none &&
      !host.hasLecture &&
      (host.hasSoundMarks || _cardsAsked);

  String get cardsAwayKey => 'card_offer_away:${host.noteId}';

  /// What is offered when leaving a lecture note with definitions or formulas without cards.
  Future<String?>? offerCardsOnLeave() {
    if (!host.mounted ||
        !host.loaded ||
        !cardsOn ||
        host.infinite ||
        !host.marginShowsCards ||
        host.lockMode != LockMode.none ||
        (!host.hasLecture && !host.hasSoundMarks)) {
      return null;
    }
    // (taken now, from what is in memory: the editor may be gone by the time the cards are looked up)
    final candidates = cardCandidates();
    return candidates.isEmpty ? null : _worthyOnLeave(candidates);
  }

  Future<void> practisePage(int page) async {
    final cards = host.cards;
    if (cards == null) return;
    final provider = host.ai?.provider;
    final QuizModel? model = provider == null || provider.state != ProviderState.ready
        ? null
        : (p, {maxTokens = 900, cancel}) => AiService.completeWhole(provider, p, maxTokens: maxTokens, cancel: cancel);
    await practise_ui.practisePage(
      host.context,
      noteId: host.noteId,
      page: page,
      cards: cards,
      quizzes: QuizRepository(LearningRepository(host.repository.database)),
      // (the evidence names the question: nothing of a locked note is written there)
      mastery: host.lockMode == LockMode.none ? host.masteryLog : null,
      noteTitle: host.titleController.text,
      marker: quizMarker(model),
    );
  }

  /// The blocks of the note that say something a card can be made of, from what is in memory: what was read of the handwriting,
  /// the text boxes and the written document.
  List<CardCandidate> cardCandidates() {
    final out = <CardCandidate>[];
    final layers = host.layers;
    final hidden = {
      for (var i = 0; i < layers.layers.length; i++)
        if (!layers.isShown(i)) layers.layers[i].id,
    };
    for (final r in host.ink?.readings() ?? const []) {
      if (hidden.isNotEmpty && r.block.strokes.every((s) => hidden.contains(s.layer))) continue;
      final said = r.text ?? (r.latex == null ? null : '\$${r.latex}\$');
      final worthy = said == null ? null : _worthyRead(said);
      if (worthy != null) {
        out.add(CardCandidate(
          worthy,
          r.block.page,
          bounds: r.block.bounds,
          strokeIds: [for (final s in r.block.strokes) s.id],
          inkKey: r.block.key,
        ));
      }
    }
    for (final e in host.textBoxesPerPage.entries) {
      for (final box in e.value) {
        out.addAll([for (final w in worthyTyped(box.controller.text)) CardCandidate(w, e.key)]);
      }
    }
    if (host.hasDocument) {
      final doc = host.documentController;
      final text = doc.text;
      final at = host.documentAt!;
      for (final b in parsedMarkdown(doc)) {
        // (headings, tables, code and tasks are no definitions)
        if (b.type != MdBlockType.paragraph &&
            b.type != MdBlockType.bullet &&
            b.type != MdBlockType.numbered &&
            b.type != MdBlockType.quote &&
            b.type != MdBlockType.math) {
          continue;
        }
        out.addAll([for (final w in worthyTyped(withoutParagraphFormats(text.substring(b.start, b.end)))) CardCandidate(w, at)]);
      }
    }
    mergeSort(
      out,
      compare: (a, b) => a.page != b.page ? a.page.compareTo(b.page) : (a.bounds?.top ?? 0).compareTo(b.bounds?.top ?? 0),
    ); // (stable)
    return out;
  }

  /// [worthyText] of a reading, worked out once for each text: the margin asks for every block again whenever something was written.
  Worthy? _worthyRead(String said) {
    if (_worthySeen.length > 4000) _worthySeen.clear();
    return _worthySeen.putIfAbsent(said, () => worthyText(said));
  }

  /// The cards of the note, the strokes cards were made from, and the blocks put away; null for a locked note.
  Future<({List<ReviewCard> cards, Set<String> anchored, Set<String> away})?> _cardsHeld() async {
    final cards = host.cards;
    final repository = host.repository;
    final note = host.noteId;
    final key = cardsAwayKey;
    if (cards == null || await repository.locks.lockModeOf(note) != 0) return null;
    final kept = await cards.all(source: note);
    final anchored = {
      for (final r in await repository.cited.citing(note))
        if (r.madeKind == CitedPlacesRepository.card) ...r.place.strokeIds,
    };
    Set<String> away;
    try {
      away = {for (final k in jsonDecode(await repository.settings.get(key) ?? '[]') as List) '$k'};
    } on FormatException {
      away = {};
    }
    return (cards: kept, anchored: anchored, away: away);
  }

  /// Reads (again) what the offer is filtered by, and draws the margin anew.
  Future<void> loadCardsHeld() async {
    if (_cardsHeldLoading) {
      _cardsHeldStale = true;
      return;
    }
    _cardsHeldLoading = true;
    _noteCardsSub ??= host.cards?.changes.listen((_) => unawaited(loadCardsHeld()));
    try {
      do {
        _cardsHeldStale = false;
        final held = await _cardsHeld();
        if (!host.mounted) return;
        final drawAgain = held != null || _heldCards != null; // (a locked note has nothing to draw: asking again would go round)
        _heldCards = held;
        if (drawAgain) host.refreshMarginSoon();
      } while (_cardsHeldStale);
    } catch (e) {
      debugPrint('the cards of the note could not be read: $e');
    } finally {
      _cardsHeldLoading = false;
    }
  }

  /// What the margin offers now.
  List<CardCandidate> offeredCards() {
    if (!cardOfferOn) return const [];
    final held = _heldCards;
    if (held == null) {
      if (!_cardsHeldLoading) unawaited(loadCardsHeld());
      return const [];
    }
    return worthOffering(cardCandidates(), held.cards, away: held.away, anchored: held.anchored);
  }

  /// "Make cards" was chosen somewhere: from now on the margin offers what else looks worth a card.
  void offerMoreCards() {
    _cardsAsked = true;
    host.refreshMarginSoon();
  }

  /// "Cards from definitions and formulas": the list at once, also with what was put away before (the person asks for it).
  Future<void> askForCards() async {
    _cardsAsked = true;
    final held = await _cardsHeld();
    if (!host.mounted || held == null) return;
    final found = worthOffering(cardCandidates(), held.cards, anchored: held.anchored);
    if (found.isEmpty) {
      host.showAdded(tr('No definition or formula without a card was found. A definition is written as "term: what it means".'));
      return;
    }
    host.refreshMarginSoon();
    await chooseCards(found);
  }

  Future<void> putAwayCards(Iterable<CardCandidate> blocks) async {
    final settings = host.repository.settings;
    final key = cardsAwayKey;
    final held = await _cardsHeld();
    if (held == null) return;
    final away = [...held.away, for (final c in blocks) ...[c.key, ?c.termKey]];
    // (the newest are kept: a note rewritten over and over does not grow the list without end)
    await settings.set(key, jsonEncode(away.toSet().toList().reversed.take(600).toList().reversed.toList()));
    if (host.mounted) await loadCardsHeld();
  }

  /// Lets the person choose among [offered] and makes what they chose; what they took out is put away.
  Future<void> chooseCards(List<CardCandidate> offered) async {
    final cards = host.cards;
    if (cards == null || offered.isEmpty) return;
    final context = host.context;
    final messenger = ScaffoldMessenger.of(context);
    final chosen = await showCardOffer(context, offered);
    if (chosen == null || !host.mounted) return;
    var added = 0;
    try {
      for (final c in offered) {
        if (!chosen.contains(c)) continue;
        added += c.ink ? await _makeInkCard(cards, c) : await _makeTextCard(cards, c);
        if (!host.mounted) return;
      }
    } catch (e) {
      if (host.mounted) {
        messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Could not make the picture: {error}', {'error': userMessage(e)}))));
      }
      return;
    }
    await putAwayCards([
      for (final c in offered)
        if (!chosen.contains(c)) c,
    ]);
    if (!host.mounted || chosen.isEmpty) return;
    messenger.showSnackBar(SnackBar(
      key: const ValueKey('cards-made'),
      content: Text.verbatim(added == 0
          ? tr('These cards are kept for review already.')
          : trCount(added, '{n} card kept for review', '{n} cards kept for review')),
    ));
  }

  /// A picture card of the person's own ink, linked to its place.
  Future<int> _makeInkCard(CardRepository cards, CardCandidate c) async {
    var area = c.bounds!.inflate(8);
    if (!host.infinite) area = area.intersect(Offset.zero & Size(host.paperWidth, host.heightOf(c.page)));
    if (area.width < 4 || area.height < 4) return 0;
    // (as for "Make cards" of a selection)
    final scale = (1200 / area.width).clamp(1.0, 3.0);
    final width = (area.width * scale).round();
    final height = math.max(1, (area.height * scale).round());
    final png = await host.picturePage(c.page, ImagePreset.screen, seeThrough: false, area: area, across: width.toDouble());
    if (!host.mounted) return 0;
    final picture = await cards.putPicture(png, width: width, height: height);
    return cards.addAll(
      host.noteId,
      [c.inkCard(picture: picture, width: width, height: height, note: host.noteId, area: area)],
      anchor: (c.strokeIds.toList()..sort()).join(','),
    );
  }

  Future<int> _makeTextCard(CardRepository cards, CardCandidate c) async {
    var card = c.textCard();
    // (two formulas with the same left side ask the same: the later one is told apart by a number)
    for (var n = 2; n < 20; n++) {
      final same = (await cards.byIds([CardRepository.idOf(host.noteId, card.identity)])).values.firstOrNull;
      if (same == null || same.card.back == card.back.trim()) break;
      card = Flashcard('${c.question} ($n)', card.back, page: c.page);
    }
    return cards.addAll(host.noteId, [card]);
  }

  /// What is said when a lecture note is left: looked up after the note is gone from the screen.
  Future<String?> _worthyOnLeave(List<CardCandidate> candidates) async {
    final held = await _cardsHeld();
    if (held == null) return null;
    final offered = worthOffering(candidates, held.cards, away: held.away, anchored: held.anchored);
    // (said once for the same blocks while the note is kept)
    if (offered.every((c) => _cardsSaid.contains(c.key))) return null;
    _cardsSaid.addAll([for (final c in offered) c.key]);
    return worthySentence(offered);
  }

  // ---------------------------------------------------------------------------
  // Vocabulary cards (editor_vocabulary.dart)
  // ---------------------------------------------------------------------------

  /// Whether vocabulary cards can be made here.
  bool get canMakeVocabulary => host.cards != null && host.isOn(Feature.vocabulary);

  /// Whether the selected handwriting is a grid that can be read as a vocabulary list.
  bool get mayMakeVocabularyFromInk => canMakeVocabulary && host.mayMakeTableFromInk;

  /// Makes cards of the tables in the written document and in the text boxes of the note.
  Future<void> makeVocabularyCards() async {
    if (!canMakeVocabulary) return;
    final entries = <VocabularyEntry>[...vocabularyEntries(host.documentController.text)];
    for (final page in host.textBoxesPerPage.keys.toList()..sort()) {
      for (final b in host.textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[]) {
        entries.addAll(vocabularyEntries(b.controller.text));
      }
    }
    await keepVocabulary(entries);
  }

  /// Keeps the two-way cards of [entries] for review and says how many were new.
  Future<void> keepVocabulary(List<VocabularyEntry> entries, {int? page}) async {
    final cards = host.cards;
    if (cards == null) return;
    final messenger = ScaffoldMessenger.of(host.context);
    final made = vocabularyCards(entries, page: page);
    if (made.isEmpty) {
      messenger.showSnackBar(SnackBar(
        content: Text.verbatim(tr('No vocabulary rows found: a table with the word in the first column and its meaning in the second.')),
      ));
      return;
    }
    final added = await cards.addAll(host.noteId, made);
    if (!host.mounted) return;
    messenger.showSnackBar(SnackBar(
      key: const ValueKey('vocabulary-cards-made'),
      content: Text.verbatim(added == 0
          ? tr('These cards are kept for review already.')
          : trCount(added, '{n} card kept for review', '{n} cards kept for review')),
    ));
  }

  // ---------------------------------------------------------------------------
  // Truth tables (editor_truth_table.dart)
  // ---------------------------------------------------------------------------

  Future<void> insertTruthTable({String initial = ''}) async {
    final cells = await showTruthTable(host.context, initial: initial);
    if (cells == null || !host.mounted) return;
    putTable(cells);
  }

  /// A table of [cells] (the head first) where the person is: at the cursor of the written document, else in a text box on the page in view.
  void putTable(List<List<String>> cells) {
    final text = tableText(cells);
    if (host.mode == CanvasInteractionMode.document) {
      host.documentController.value = insertBlock(host.documentController.value, text);
      host.mutate(() {}); // the preview shows it
      return;
    }
    final (page, scrolled) = host.visiblePage();
    final widths = [
      for (var c = 0; c < cells.first.length; c++) cells.map((r) => r[c].length).reduce(math.max) * 8.5 + 26,
    ];
    final width = widths.fold(0.0, (a, b) => a + b).clamp(160.0, math.max(160.0, host.paperWidth - 80)).toDouble();
    host.addTextBoxAt(page, Offset(host.visibleLeft + 40, scrolled + 40), initialText: text, width: width);
  }

  /// The button that opens the truth table of the line [latex] in a sheet about maths, when the line is a formula of logic.
  Widget truthTableButton(String latex) {
    if (!host.isOn(Feature.tables) || !looksLogical(normalizeLatex(latex)) || parseFormulaText(latex) == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: OutlinedButton.icon(
        key: const ValueKey('math-mark-truth-table'),
        icon: const Icon(Symbols.grid_on, size: 18),
        label: Text(tr('Truth table')),
        onPressed: () async {
          final navigator = Navigator.of(host.context);
          final cells = await showTruthTable(host.context, initial: latex);
          if (cells == null || !host.mounted) return;
          if (navigator.canPop()) navigator.pop(); // (the sheet)
          putTable(cells);
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Ideas (editor_ideas.dart)
  // ---------------------------------------------------------------------------

  Future<void> openIdeas() async {
    final ai = host.ai;
    if (ai == null || ai.provider == null) return;
    final answer = await showIdeasDialog(host.context, ai);
    if (answer == null || !host.mounted) return;
    if (answer.colours.isNotEmpty) await host.keepColours(answer.colours);
    final text = answer.text;
    if (text != null && text.trim().isNotEmpty) host.addAnswerToNote(text.trim());
  }

  // ---------------------------------------------------------------------------
  // Stroke labels (editor_labels.dart)
  // ---------------------------------------------------------------------------

  /// Whether the selection is one drawing that can have text.
  bool get mayLabel =>
      host.isOn(Feature.pathText) &&
      host.selection.length == 1 &&
      host.groupBoxes.isEmpty &&
      host.groupImages.isEmpty;

  Future<void> editLabel() async {
    if (!mayLabel) return;
    final stroke = host.selection.first;
    final before = stroke.label;
    final edit = await showLabelDialog(
      host.context,
      initial: before,
      lineColor: stroke.color,
      fill: stroke.fill,
      closed: stroke.isClosed,
    );
    if (edit == null || !host.mounted) return;
    final after = edit.label == null || edit.label!.isEmpty ? null : edit.label;
    if (after == before) return;
    void put(StrokeLabel? label) => host.mutate(() => stroke.label = label);
    put(after);
    host.pushUndo(UndoStep(() => put(before), () => put(after)));
    host.scheduleSave();
  }

  // ---------------------------------------------------------------------------
  // Write in my hand (editor_hand_write.dart)
  // ---------------------------------------------------------------------------

  Widget handWriteButton(TextBoxWidgetModel box) {
    return ValueListenableBuilder<HandProfile?>(
      valueListenable: currentHandProfile,
      builder: (context, profile, _) => IconButton(
        key: const ValueKey('write-in-my-hand'),
        icon: const Icon(Symbols.draw, size: 20),
        tooltip: profile?.usable == true
            ? tr('Write in my hand')
            : tr('Write in my hand: first write your letters on the sheet (Settings, Your handwriting)'),
        visualDensity: VisualDensity.compact,
        onPressed: profile?.usable == true ? () => writeInMyHand(box, profile!) : null,
      ),
    );
  }

  void writeInMyHand(TextBoxWidgetModel box, HandProfile profile) {
    final text = box.controller.text.trim();
    final page = host.pageOfBox(box);
    if (text.isEmpty || page == null) return;
    if (!host.drawingLayerEditable) {
      host.layerBlocked();
      return;
    }
    final written = HandWriter(profile, seed: DateTime.now().microsecondsSinceEpoch & 0x7fffffff).write(text, width: box.size.width);
    final origin = handOrigin(box.position & box.size, written.height, pageHeight: host.infinite ? null : host.heightOf(page));
    if (origin == null) {
      host.showAdded(tr('There is no room for the writing on this page. Move the text box, or make it wider.'));
      return;
    }
    final strokes = handStrokes(
      written,
      origin: origin,
      color: host.selectedPenColor,
      penWidth: host.strokeWidth,
      brush: host.brush,
      layer: host.placeLayer,
      author: host.currentAuthor,
    );
    if (strokes.isEmpty) return;
    host.mutate(() => host.strokesPerPage.putIfAbsent(page, () => []).addAll(strokes));
    host.pushUndo(UndoStep(
      () => host.strokesPerPage[page]?.removeWhere(strokes.contains),
      () => host.strokesPerPage.putIfAbsent(page, () => []).addAll(strokes),
    ));
    host.scheduleSave();
    if (written.skipped.isNotEmpty) {
      ScaffoldMessenger.of(host.context).showSnackBar(SnackBar(
        content: Text(tr('Left out, because you have not written them yet: {characters}', {'characters': written.skipped.join(' ')})),
      ));
    }
  }

  // ---------------------------------------------------------------------------
  // Problem sheet (editor_problem_sheet.dart)
  // ---------------------------------------------------------------------------

  bool get canBeSheet => !host.isBlank && !host.infinite && host.pdfDocument != null && host.isOn(Feature.pdf);

  /// Notices that the note has another PDF than the strip goes by: one imported into the open note, taken out, or replaced.
  void watchSheetPdf() {
    if (!host.loaded || identical(_sheetDoc, host.pdfDocument)) return;
    _sheetDoc = host.pdfDocument;
    WidgetsBinding.instance.addPostFrameCallback((_) => sheetPdfChanged());
  }

  void sheetPdfChanged() {
    if (!host.mounted) return;
    final controller = sheet;
    final step = sheetPdfStep(
      can: canBeSheet,
      have: controller != null,
      marked: controller?.sheet != null,
      otherFile: _sheetFile != host.pdfFilePath,
    );
    if (controller != null && (step == SheetPdfStep.drop || step == SheetPdfStep.again)) {
      host.inkShows(() => sheet = null);
      controller.dispose();
    }
    if (step == SheetPdfStep.open || step == SheetPdfStep.again) openSheet();
    _sheetFile = host.pdfFilePath;
  }

  /// Looks up whether it is a sheet, and offers to use it as one when it looks like it.
  void openSheet() {
    if (!host.mounted || sheet != null || !canBeSheet) return;
    final app = AppScope.maybeOf(host.context);
    final created = SheetController(
      notes: host.repository,
      noteId: host.noteId,
      readLines: sheetLines,
      courses: app?.courses,
      focus: app?.focus,
      find: app == null ? null : appPlaceFinder(app),
    );
    _sheetFile = host.pdfFilePath;
    host.inkShows(() => sheet = created);
    unawaited((host.totalPages <= _offerPages ? created.consider() : created.load())
        .catchError((Object e) => debugPrint('looking for a problem sheet failed: $e')));
  }

  Future<List<List<SheetLine>>> sheetLines() async {
    final doc = host.pdfDocument;
    if (doc == null) return const [];
    return [for (var i = 0; i < doc.pages.length && i < _readPages; i++) await readSheetLines(doc.pages[i])];
  }

  Widget sheetStrip(SheetController controller) => ProblemStrip(
        controller: controller,
        pages: () => host.totalPages,
        onGo: goToProblem,
        onShowQuestion: showQuestion,
        onOwnPage: (p) => unawaited(problemPage(p)),
        onMorePage: (p) => unawaited(morePage(p)),
        onMark: (p, result) => unawaited(markProblem(p, result)),
        onBorders: editBorders,
        onHandIn: () => unawaited(handIn()),
        onHelp: canHelp ? (p) => unawaited(helpWithProblem(p)) : null,
      );

  /// Whether there is a model to help with a problem. Without one there is no such entry.
  bool get canHelp =>
      host.ai != null &&
      host.ai!.provider?.state == ProviderState.ready &&
      host.isOn(Feature.assistant) &&
      (AppScope.maybeOf(host.context)?.aiSwitch?.enabled ?? true);

  /// The words of [p] on the sheet's pages; empty for a scan.
  Future<String> problemWords(SheetProblem p) async {
    final current = sheet?.sheet;
    if (current == null) return '';
    final lines = await sheetLines();
    final index = current.problems.indexWhere((x) => x.id == p.id);
    return problemText(lines.take(current.pages).toList(), current.cuts, index);
  }

  /// What the person wrote for [p]: on its own pages, or else where the problem stands on the sheet.
  Future<SheetAttempt> attemptAt(SheetProblem p) async {
    final current = sheet?.sheet;
    if (current == null) return (text: '', picture: null);
    final work = current.workPages(p, host.totalPages);
    final parts = <(int, Rect?)>[];
    if (work.isNotEmpty) {
      parts.addAll([for (final page in work) (page, null)]);
    } else {
      final index = current.problems.indexWhere((x) => x.id == p.id);
      for (final a in problemAreas(current.cuts, index, math.min(current.pages, host.totalPages))) {
        parts.add((
          a.page,
          Rect.fromLTRB(
            a.left * host.paperWidth,
            a.top * host.heightOf(a.page),
            a.right * host.paperWidth,
            a.bottom * host.heightOf(a.page),
          ),
        ));
      }
    }
    final words = <String>[];
    AiImage? picture;
    for (final (page, area) in parts) {
      final strokes = [
        for (final s in host.strokesPerPage[page] ?? const <DrawingStroke>[])
          if (area == null || area.overlaps(_inkRect(s))) s,
      ];
      final boxes = [
        for (final b in host.textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[])
          if (b.text.trim().isNotEmpty && (area == null || area.contains(b.position))) b.text.trim(),
      ];
      words.addAll(boxes);
      if (strokes.isEmpty) continue;
      for (final row in await host.workRows(page, area, null)) {
        if (row.read.isNotEmpty) words.add(row.read);
      }
      // (one picture: of the first page written on)
      picture ??= await host.workPicture(page, strokes.map(_inkRect).reduce((a, b) => a.expandToInclude(b)).inflate(12));
    }
    return (text: words.join('\n'), picture: picture);
  }

  Future<void> helpWithProblem(SheetProblem p) async {
    final controller = sheet;
    final app = AppScope.maybeOf(host.context);
    if (controller == null || !canHelp) return;
    controller.select(p.id);
    // (the words of a locked note do not go to a service somewhere else)
    if (!await host.workMaySend() || !host.mounted) {
      if (host.mounted) host.showPageMessage(tr('A locked note is not sent to an AI service.'));
      return;
    }
    final words = await problemWords(p);
    final question = await questionPicture(p);
    final picture = question == null ? null : prepareAiImage(question.png, label: problemName(p));
    final role = app?.aiRoles?.roleOf(controller.course == null ? null : controller.folderId) ?? AiRole.youFirst;
    final mastery = app?.mastery;
    final context = host.context;
    if (!host.mounted || !context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => ProblemHelpDialog(
        title: problemName(p),
        question: words,
        questionPicture: picture,
        role: role,
        ai: host.ai!,
        attempt: () => attemptAt(p),
        helped: p.help,
        kept: _sheetHelp[p.id],
        keep: (help) => _sheetHelp[p.id] = help,
        onHelp: (help) => controller.repository.setHelp(p, help),
        onResult: (result) async {
          if (mastery != null) await controller.repository.record(host.noteId, p, result, mastery);
        },
      ),
    );
  }

  void showQuestion(SheetProblem p) => host.scrollTo(p.cut.page, p.cut.y * host.heightOf(p.cut.page));

  void goToProblem(SheetProblem p) =>
      p.ownPage != null && p.ownPage! < host.pageCount ? host.jumpToPage(p.ownPage!) : showQuestion(p);

  Future<void> markProblem(SheetProblem p, ProblemResult result) async {
    final mastery = AppScope.maybeOf(host.context)?.mastery;
    final controller = sheet;
    if (controller != null && mastery != null) await controller.repository.record(host.noteId, p, result, mastery);
  }

  void editBorders() {
    final controller = sheet;
    final pages = controller?.sheet?.pages ?? 0;
    if (controller == null || pages == 0) return;
    Navigator.push(
      host.context,
      MaterialPageRoute<void>(
        builder: (_) => ProblemBordersScreen(
          repository: controller.repository,
          noteId: host.noteId,
          pages: math.min(pages, host.totalPages),
          picture: sheetPicture,
        ),
      ),
    );
  }

  Future<SheetPicture?> sheetPicture(int page) async {
    final doc = host.pdfDocument;
    if (doc == null || page >= doc.pages.length) return null;
    final image = await renderPageImage(doc.pages[page], 900);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data == null ? null : (png: data.buffer.asUint8List(), aspect: image.height / image.width);
    } finally {
      image.dispose();
    }
  }

  /// The question of [p] as one picture of its parts of the sheet's pages (see [drawAreas]). Null: it cannot be drawn.
  Future<({Uint8List png, int width, int height})?> questionPicture(SheetProblem p) async {
    final current = sheet?.sheet;
    final doc = host.pdfDocument;
    if (current == null || doc == null) return null;
    final index = current.problems.indexWhere((x) => x.id == p.id);
    try {
      return await drawAreas(
        doc.pages,
        problemAreas(current.cuts, index, math.min(current.pages, doc.pages.length)).take(2).toList(),
        1200,
      );
    } catch (e) {
      debugPrint('drawing the question of a problem failed: $e');
      return null;
    }
  }

  /// Goes to the page of [p], made after the last page when it has none yet, with the question at its top.
  Future<void> problemPage(SheetProblem p) async {
    final controller = sheet;
    if (controller == null) return;
    if (p.ownPage != null && p.ownPage! < host.pageCount) {
      host.jumpToPage(p.ownPage!);
      return;
    }
    if (!host.canShapePages) {
      host.showPageMessage(tr('This PDF cannot be given more pages here.'));
      return;
    }
    final question = await questionPicture(p);
    if (!host.mounted) return;
    final at = host.totalPages;
    await host.insertPage(at);
    if (!host.mounted || host.totalPages <= at) return;
    if (question != null) await pinQuestion(at, question);
    await controller.repository.setOwnPage(host.noteId, p, at);
    if (host.mounted) WidgetsBinding.instance.addPostFrameCallback((_) => host.jumpToPage(at));
  }

  Future<void> morePage(SheetProblem p) async {
    final work = sheet?.sheet?.workPages(p, host.totalPages) ?? const [];
    if (work.isEmpty) return;
    if (!host.canShapePages) {
      host.showPageMessage(tr('This PDF cannot be given more pages here.'));
      return;
    }
    await host.insertPage(work.last + 1);
  }

  /// The rectangle the points of [s] are in (with the width of the line: a straight line has a rectangle too).
  Rect _inkRect(DrawingStroke s) {
    if (s.points.isEmpty) return Rect.zero;
    var box = Rect.fromPoints(s.points.first, s.points.first);
    for (final pt in s.points) {
      box = box.expandToInclude(Rect.fromPoints(pt, pt));
    }
    return box.inflate(s.width / 2);
  }

  /// Whether anything of the person's is on [page] (within [area]).
  bool _written(int page, [Rect? area]) =>
      (host.strokesPerPage[page] ?? const <DrawingStroke>[]).any((s) => area == null || area.overlaps(_inkRect(s))) ||
      (host.textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[])
          .any((b) => b.text.trim().isNotEmpty && (area == null || area.contains(b.position)));

  /// The pages [p] was worked on: its own with something on them, else the sheet's pages where something is written at the problem.
  List<int> pagesWorked(ProblemSheet current, SheetProblem p) {
    final own = [
      for (final page in current.workPages(p, host.totalPages))
        // (the pinned question alone is no work)
        if (_written(page)) page,
    ];
    if (own.isNotEmpty) return own;
    final index = current.problems.indexWhere((x) => x.id == p.id);
    return [
      for (final a in problemAreas(current.cuts, index, math.min(current.pages, host.totalPages)))
        if (_written(
          a.page,
          Rect.fromLTRB(
            a.left * host.paperWidth,
            a.top * host.heightOf(a.page),
            a.right * host.paperWidth,
            a.bottom * host.heightOf(a.page),
          ),
        ))
          a.page,
    ];
  }

  Future<void> handIn() async {
    final controller = sheet;
    final current = sheet?.sheet;
    if (controller == null || current == null) return;
    final l = MaterialLocalizations.of(host.context);
    final part = controller.part;
    final course = controller.course;
    final name = host.titleController.text.trim().isEmpty ? tr('Problem sheet') : host.titleController.text.trim();
    final total = course?.parts.where((x) => x.counts).fold<double>(0, (sum, x) => sum + x.weight) ?? 0;
    final subtitle = [
      if (part?.due case final due?) tr('Due {day}', {'day': l.formatMediumDate(due)}),
      if (controller.courseName.isNotEmpty && course != null) controller.courseName,
      if (part != null && part.counts && total > 0) tr('{n} %', {'n': (part.weight / total * 100).round()}),
    ].join(' · ');
    String status(SheetProblem x) {
      final worked = pagesWorked(current, x);
      if (worked.isEmpty && x.state != ProblemState.done) return tr('Nothing written yet');
      final where = worked.isEmpty
          ? ''
          : (worked.length == 1
              ? tr('page {n}', {'n': worked.single + 1})
              : tr('pages {a} to {b}', {'a': worked.first + 1, 'b': worked.last + 1}));
      return [tr(x.state.title), if (where.isNotEmpty) where].join(' · ');
    }

    final on = math.min(current.pages, host.totalPages);
    final choice = await showDialog<HandInChoice>(
      context: host.context,
      builder: (_) => HandInDialog(
        title: tr('Hand in {sheet}', {'sheet': name}),
        subtitle: subtitle,
        name: name,
        canMark: part != null && controller.courses != null,
        problems: [for (final x in current.problems) (id: x.id, label: x.label, status: status(x), open: x.state != ProblemState.done)],
        pages: [
          (
            title: on == 1 ? tr('Page 1, with the questions') : tr('Pages 1 to {n}, with the questions', {'n': on}),
            pages: [for (var i = 0; i < on; i++) i],
            chosen: true,
          ),
          for (var i = on; i < host.totalPages; i++) (title: tr('Page {n}', {'n': i + 1}), pages: [i], chosen: _written(i)),
        ],
      ),
    );
    if (choice == null || !host.mounted) return;
    if (choice.goTo != null) {
      final target = current.problems.where((x) => x.id == choice.goTo).firstOrNull;
      if (target != null) {
        controller.select(target.id);
        goToProblem(target);
      }
      return;
    }
    final courses = controller.courses;
    await host.exportPdf(
      onlyPages: choice.pages.length == host.totalPages ? null : choice.pages,
      name: name,
      // (only a sheet of which there is a file)
      saved: choice.mark && part != null && course != null && courses != null
          ? () => unawaited(markPartHandedIn(courses, course.folderId, part.id))
          : null,
    );
  }

  /// Puts the question as a picture at the top of [page]: the person's to move, and part of what is handed in.
  Future<void> pinQuestion(int page, ({Uint8List png, int width, int height}) question) async {
    final dir = Directory(p.join((await getApplicationSupportDirectory()).path, 'images'));
    await dir.create(recursive: true);
    final id = NoteRepository.newId();
    final file = p.join(dir.path, '${host.noteId}-$id.png');
    await File(file).writeAsBytes(question.png);
    if (!host.mounted) return;
    var width = host.paperWidth - 48;
    var height = width * question.height / question.width;
    final most = host.heightOf(page) * 0.5;
    if (height > most) {
      width *= most / height;
      height = most;
    }
    host.inkShows(() {
      host.imagesPerPage.putIfAbsent(page, () => []).add(ImageItem(
            id: id,
            path: file,
            position: const Offset(24, 24),
            size: Size(width, height),
            author: host.currentAuthor,
            layer: host.placeLayer,
          ));
    });
    host.scheduleSave();
  }

  // ---------------------------------------------------------------------------
  // Diagrams (editor_diagram.dart)
  // ---------------------------------------------------------------------------

  /// The prompt that asks the assistant for an outline of [text], which `parseOutline` reads.
  static AiPrompt _outlinePrompt(String text) => AiTask.mindMap.template.fill(
        {'text': text},
        format: AiTexts.mindMapFormat.fill(),
      );

  Future<void> insertDiagram() async {
    final ai = host.ai;
    final title = host.titleController.text.trim();
    final selected = host.currentSelectedText?.trim() ?? '';
    final request = await askDiagram(
      host.context,
      initial: selected.contains('\n') || selected.contains('->') ? selected : '',
      rootTitle: title,
      draft: ai == null || ai.provider?.state != ProviderState.ready
          ? null
          : () async {
              final index = await host.documentIndex();
              var all = index.chunks.map((c) => c.text).join('\n').trim();
              if (all.length > ai.contextChars) all = all.substring(0, ai.contextChars);
              if (all.isEmpty) throw StateError(tr('There is nothing in the note to make an outline of yet.'));
              return ai.generate(_outlinePrompt(all), maxTokens: 900);
            },
    );
    if (request == null || !host.mounted) return;
    final DiagramLayout made;
    if (request.mode == DiagramMode.simple) {
      final diagram = parseDiagram(request.text, rootTitle: title);
      if (diagram.isEmpty) return;
      made = layoutDiagram(diagram);
    } else {
      // (a state diagram, a tree or a graph)
      final advanced = buildAdvanced(request.mode, request.text, options: request.options);
      if (advanced.isEmpty) return;
      made = advanced.layout;
    }
    placeDiagram(made, source: DiagramSource(request.mode, request.text, options: request.options, rootTitle: title));
  }

  /// The group of the diagram that anything in the selection belongs to, or null if the selection is no diagram's.
  String? selectedDiagramGroup() {
    for (final g in [
      for (final s in host.selection) s.group,
      for (final b in [...host.groupBoxes, ?host.activeSelectedBox]) b.group,
    ]) {
      if (DiagramSource.keyOf(g) != null) return g;
    }
    return null;
  }

  /// The text the diagram of [group] was made from: inside the group id (older notes) or in the note's store; null if it is not there
  /// (a note that came from another device before its text did).
  Future<DiagramSource?> diagramSource(String group) async {
    final inside = DiagramSource.fromGroupId(group);
    if (inside != null) return inside;
    final key = DiagramSource.keyOf(group);
    if (key == null) return null;
    final row = await host.repository.ai.get(host.noteId, DiagramSource.kind, key);
    return row == null ? null : DiagramSource.fromJson(row.content);
  }

  /// Keeps [source] with the note under the group [group] (written by hand: the person's, so that the sync carries it).
  Future<void> keepDiagramSource(String group, DiagramSource source) async {
    final key = DiagramSource.keyOf(group);
    if (key == null) return;
    await host.saveCtrl.enqueue(() async {
      await host.repository.keepAi(NoteAiRow(
        noteId: host.noteId,
        kind: DiagramSource.kind,
        key: key,
        content: source.toJson(),
        model: NoteAiRow.handModel,
        createdAt: DateTime.now(),
      ));
      await host.refreshDbStamp();
    });
  }

  /// Opens the text the selected diagram was made from, and makes the diagram again from what it is changed to, where the old one was,
  /// as one step to take back. (Whatever was changed by hand on the old diagram is not kept: it is made again from its text.) The new
  /// diagram is a new group with its own row of text, so that taking the step back finds the old text for the old diagram.
  Future<void> editDiagram() async {
    final group = selectedDiagramGroup();
    if (group == null) return;
    final messenger = ScaffoldMessenger.of(host.context);
    final source = await diagramSource(group);
    if (!host.mounted) return;
    if (source == null) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('The text of this diagram is not on this device (yet).'))));
      return;
    }
    final page = host.selection.isNotEmpty
        ? host.selectedStrokePage
        : (host.activeSelectedBox != null
            ? host.pageOfBox(host.activeSelectedBox!)
            : host.groupBoxes.isNotEmpty
                ? host.pageOfBox(host.groupBoxes.first)
                : null);
    if (page == null) return;
    final oldStrokes = [
      for (final s in host.strokesPerPage[page] ?? const <DrawingStroke>[])
        if (s.group == group) s,
    ];
    final oldBoxes = [
      for (final b in host.textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[])
        if (b.group == group) b,
    ];
    if (oldStrokes.any((s) => !host.layers.editable(s)) || oldBoxes.any((b) => !host.boxEditable(b))) return;
    final context = host.context;
    if (!context.mounted) return;
    final request = await askDiagram(
      context,
      initial: source.text,
      mode: source.mode,
      options: source.options,
      rootTitle: source.rootTitle,
    );
    if (request == null || !host.mounted) return;
    final DiagramLayout made;
    if (request.mode == DiagramMode.simple) {
      final diagram = parseDiagram(request.text, rootTitle: source.rootTitle);
      if (diagram.isEmpty) return;
      made = layoutDiagram(diagram);
    } else {
      final advanced = buildAdvanced(request.mode, request.text, options: request.options);
      if (advanced.isEmpty) return;
      made = advanced.layout;
    }
    // the new diagram starts where the top left of the old one was
    var left = double.infinity;
    var top = double.infinity;
    for (final b in oldBoxes) {
      left = math.min(left, b.position.dx);
      top = math.min(top, b.position.dy);
    }
    for (final st in oldStrokes) {
      for (final pt in st.points) {
        left = math.min(left, pt.dx);
        top = math.min(top, pt.dy);
      }
    }
    placeDiagram(
      made,
      source: DiagramSource(request.mode, request.text, options: request.options, rootTitle: source.rootTitle),
      replacing: oldStrokes,
      replacingBoxes: oldBoxes,
      replacingPage: page,
      topLeft: left.isFinite && top.isFinite ? Offset(left, top) : null,
    );
  }

  /// Reads the circles and lines of the selected drawing as a state diagram, a tree or a graph, shows what was made of it in the
  /// diagram dialog (the names are the handwriting model's reading, which can be put right there) and, when it is accepted, puts the
  /// clean diagram in place of the drawing, as one step to take back.
  Future<void> diagramFromDrawing() async {
    final drawn = List.of(host.selection);
    final page = host.selectedStrokePage;
    if (drawn.length < 3) return;
    final messenger = ScaffoldMessenger.of(host.context);
    // (the formula reader: it reads a letter, a digit or a short name far better than the text reader, which takes everything for words)
    final reader = host.mathReader;
    final canRead = reader != null && reader.status == HandwritingStatus.installed;
    final reading = await readInkDiagram(drawn, (strokes) {
      if (!canRead) throw StateError('no formula model');
      return reader.recognize(strokes);
    });
    if (!host.mounted) return;
    if (reading.isEmpty) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('No circles joined by lines were found in the selection.'))));
      return;
    }
    final notes = [
      tr('Read from your drawing: {nodes} circles, {edges} lines. Check the names, then put it on the page; your drawing is replaced.', {
        'nodes': reading.nodes,
        'edges': reading.edges,
      }),
      if (!canRead) tr('The formula reader is not installed, so the circles are numbered: rename them here.'),
      for (final (text, params) in reading.notes) tr(text, params),
    ].join('\n');
    final context = host.context;
    if (!context.mounted) return;
    final request = await askDiagram(
      context,
      initial: reading.text,
      mode: reading.mode,
      note: notes,
      rootTitle: host.titleController.text.trim(),
    );
    if (request == null || !host.mounted || request.mode == DiagramMode.simple) return;
    final advanced = buildAdvanced(request.mode, request.text, options: request.options);
    if (advanced.isEmpty) return;
    placeDiagram(
      advanced.layout,
      replacing: drawn,
      replacingPage: page,
      source: DiagramSource(request.mode, request.text, options: request.options),
    );
  }

  /// Puts [made] on the page in view (or, with [replacing], where the drawing it was read from was, which it takes the place of), all of
  /// it selected, as one step to take back.
  ///
  /// [source] is what it was made from: it is kept with the items (they are made one group that holds it) so that "Edit diagram" can open it
  /// again. [replacingBoxes] and [topLeft] are for making a diagram again from its text: the old boxes go too, and the new one starts at [topLeft].
  void placeDiagram(
    DiagramLayout made, {
    List<DrawingStroke>? replacing,
    int? replacingPage,
    DiagramSource? source,
    List<TextBoxWidgetModel> replacingBoxes = const [],
    Offset? topLeft,
  }) {
    final (visiblePage, visibleScrolled) = host.visiblePage();
    final page = replacing == null ? visiblePage : replacingPage!;
    final scrolled = replacing == null ? visibleScrolled : 0.0;
    final gone = <(int, DrawingStroke)>[];
    Rect? over;
    if (replacing != null) {
      for (final st in replacing) {
        final b = strokeBounds(st);
        over = over == null ? b : over.expandToInclude(b);
      }
    }
    final room = math.max(200.0, host.paperWidth - 80);
    var layout = made.fitted(room);
    // a diagram taller than the page is made smaller still
    final tall = host.infinite ? double.infinity : math.max(200.0, host.heightOf(page) - 80);
    if (layout.size.height > tall) {
      layout = layout.fitted(math.max(100.0, layout.size.width * tall / layout.size.height), minScale: 0.3);
    }
    final origin = Offset(
      math.max(0.0, host.visibleLeft + (host.paperWidth - layout.size.width) / 2).clamp(0.0, math.max(0.0, host.paperWidth - layout.size.width)),
      host.infinite ? scrolled + 40 : math.min(scrolled + 40, math.max(0.0, host.heightOf(page) - layout.size.height - 20)),
    );
    // (over the drawing it was read from: in the middle of it)
    final at = topLeft != null
        ? Offset(
            topLeft.dx.clamp(0.0, math.max(0.0, host.paperWidth - layout.size.width)),
            host.infinite ? math.max(0.0, topLeft.dy) : topLeft.dy.clamp(0.0, math.max(0.0, host.heightOf(page) - layout.size.height)),
          )
        : over == null
            ? origin
            : Offset(
                (over.center.dx - layout.size.width / 2).clamp(0.0, math.max(0.0, host.paperWidth - layout.size.width)),
                host.infinite
                    ? math.max(0.0, over.center.dy - layout.size.height / 2)
                    : (over.center.dy - layout.size.height / 2).clamp(0.0, math.max(0.0, host.heightOf(page) - layout.size.height)),
              );

    final placed = placeLayout(layout, at, author: host.currentAuthor, layer: host.placeLayer);
    final boxes = placed.boxes;
    final strokes = placed.strokes;
    if (source != null) {
      final group = DiagramSource.newGroupId();
      unawaited(keepDiagramSource(group, source));
      for (final b in boxes) {
        b.group = group;
      }
      for (final st in strokes) {
        st.group = group;
      }
    }
    final goneBoxes = <(int, TextBoxWidgetModel)>[];
    for (final b in boxes) {
      host.attachBox(b);
    }
    host.mutate(() {
      final list = host.strokesPerPage.putIfAbsent(page, () => []);
      if (replacing != null) {
        for (var i = 0; i < list.length; i++) {
          if (replacing.contains(list[i])) gone.add((i, list[i]));
        }
        list.removeWhere(replacing.contains);
      }
      final boxList = host.textBoxesPerPage.putIfAbsent(page, () => []);
      for (var i = 0; i < boxList.length; i++) {
        if (replacingBoxes.contains(boxList[i])) goneBoxes.add((i, boxList[i]));
      }
      boxList.removeWhere(replacingBoxes.contains);
      list.addAll(strokes);
      host.textBoxesPerPage.putIfAbsent(page, () => []).addAll(boxes);
      // all of it is selected, so that it can be moved as one
      host.setDiagramSelection(strokes: strokes, groupBoxes: boxes, selectedStrokePage: page);
      host.pushUndo(UndoStep(
        () {
          for (final s in strokes) {
            host.strokesPerPage[page]?.remove(s);
          }
          for (final b in boxes) {
            host.textBoxesPerPage[page]?.remove(b);
          }
          for (final (i, b) in goneBoxes) {
            final l = host.textBoxesPerPage.putIfAbsent(page, () => []);
            l.insert(math.min(i, l.length), b);
          }
          // (the drawing comes back where it was in the order of the strokes)
          for (final (i, st) in gone) {
            final l = host.strokesPerPage.putIfAbsent(page, () => []);
            l.insert(math.min(i, l.length), st);
          }
          host.clearSelection();
        },
        () {
          host.strokesPerPage[page]?.removeWhere(replacing?.contains ?? (_) => false);
          host.textBoxesPerPage[page]?.removeWhere(replacingBoxes.contains);
          host.strokesPerPage.putIfAbsent(page, () => []).addAll(strokes);
          host.textBoxesPerPage.putIfAbsent(page, () => []).addAll(boxes);
        },
      ));
    });
    host.scheduleSave();
  }
}
