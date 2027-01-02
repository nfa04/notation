import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:material_symbols_icons/symbols.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../../ai/ai_service.dart';
import '../../ai/document_index.dart';
import '../../ai/origin.dart';
import '../../ai/selection_reading.dart';
import '../../ai/spoken_make.dart';
import '../../ai/text_provider.dart';
import '../../audio/lecture_recorder.dart';
import 'package:notation_content/audio/sound_marks.dart';
import '../../audio/sound_player.dart';
import '../../citations/citation_document.dart';
import '../../data/audio_repository.dart';
import '../../data/bookmark_repository.dart';
import '../../data/card_repository.dart';
import 'package:notation_content/data/file_digest.dart';
import '../../data/learning_repository.dart';
import 'package:notation_content/data/note_pdfs.dart';
import '../../data/note_repository.dart';
import '../../export/file_dialogs.dart';
import '../../features/feature.dart';
import '../../import/pptx_convert.dart' show pptxToPdf;
import '../../ink/ink_clusters.dart';
import '../../l10n/language.dart';
import '../../l10n/text.dart';
import '../../lock/note_lock_service.dart';
import '../../margin/margin_said.dart';
import '../../markdown/block_svg.dart';
import '../../markdown/document_dialogs.dart' show showCommentDialog;
import '../../markdown/document_export.dart';
import '../../markdown/document_images.dart';
import '../../markdown/document_import.dart';
import '../../markdown/docx_import.dart';
import '../../markdown/latex_export.dart';
import '../../markdown/live_markdown.dart';
import '../../markdown/markdown_formatting.dart';
import '../../markdown/markdown_parser.dart' show MdMarkup, MdMarkupKind, parsedMarkdown, parseMarkdown;
import '../../markdown/math_images.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/models/page_format.dart';
import '../../models/pdf_models.dart';
import 'package:notation_content/models/rich_text.dart';
import '../../models/said_around.dart';
import '../../models/spoken.dart';
import '../../navigation/navigation_requests.dart';
import '../../pdf/open_pdf.dart';
import '../../pdf/pdf_content_editor.dart';
import '../../pdf/pdf_forms.dart';
import '../../pdf/pdf_page_loader.dart';
import '../../pdf/pdf_pages.dart';
import '../../pdf/pdf_stand_in_fonts.dart';
import '../../pdf/slide_highlights.dart';
import '../../pdf/slide_match.dart';
import '../../pdf/slide_mine.dart';
import '../../pdf/slide_read.dart';
import '../../pdf/slide_replace.dart';
import '../../review/mastery_repository.dart' show MasteryRepository;
import '../../review/problem_sheet.dart';
import '../../review/study_planner.dart' show StudyPlanEntry, StudyPlanner;
import '../../speech/mic_recorder.dart';
import '../../speech/read_aloud.dart';
import '../../speech/speakable_text.dart';
import '../../speech/speech_to_text.dart';
import '../../style/color_names.dart';
import '../../transcript/recording_transcription.dart';
import '../../util/user_message.dart';
import '../../web/picked_file.dart';
import '../../widgets/document_sheet.dart';
import '../audio_controller.dart';
import '../audio_panel.dart';
import '../document_words.dart';
import '../panel_controller.dart';
import '../print_preview.dart';
import '../replace_slides_dialog.dart';
import '../selection_actions.dart';

/// Stands in for the player's changes until there is a player.
final _noPlayer = ValueNotifier<int>(0);

/// Host contract between `_FixedPageNoteEditorState` and [EditorMediaCoordinator].
abstract interface class EditorMediaHost {
  bool get mounted;
  BuildContext get context;
  void updateState(VoidCallback fn);

  String get noteId;
  NoteRepository get repository;
  AudioRepository? get audioRepo;
  RecordingTranscription? get transcription;
  ReadAloud? get readAloud;
  SpeechToText? get speech;
  MicRecorder Function()? get lectureMic;
  CardRepository? get cards;
  MasteryRepository? get masteryLog;
  AiService? get ai;
  NoteLockService? get locks;
  NavigationRequests? get navigation;
  StudyPlanner? get planner;

  AudioController get audio;
  Future<void> get readyFuture;
  bool get audioOpen;
  bool get roomForSidePanel;
  bool get canAskAi;
  bool get hasLiveSession;
  LockMode get lockMode;

  ValueNotifier<int> get generatedTick;
  TextEditingController get titleController;
  LiveMarkdownController get documentController;
  Map<int, List<DrawingStroke>> get strokesPerPage;
  Map<int, List<TextBoxWidgetModel>> get textBoxesPerPage;
  Map<int, List<ImageItem>> get imagesPerPage;
  Map<int, List<PdfHighlight>> get highlightsPerPage;
  List<DrawingStroke> get selection;
  List<PageBookmark> get bookmarks;
  List<MarkedRecording> get heard;
  set heard(List<MarkedRecording> value);

  bool get isInfinite;
  bool get hasDocument;
  int? get documentAt;
  CanvasInteractionMode get mode;
  set mode(CanvasInteractionMode value);
  PageFormat get pageFormat;
  bool get landscape;
  double get marginLeft;
  double get marginRight;
  double get marginTop;
  double get marginBottom;
  double get paperWidth;
  double get basePageHeight;
  double get sheetGap;
  Color get highlightColor;
  set highlightColor(Color value);
  String? get exportTo;
  set exportError(String? value);

  bool get pdfEditBusy;
  set pdfEditBusy(bool value);
  bool get isLoadingPdf;
  Future<void>? get pdfEditWork;
  NotePdfs? get pdfTable;
  String? get pdfFilePath;
  String? get pdfSha256;
  String? get importedPdfName;
  set importedPdfName(String? value);
  int get totalPages;
  Set<int> get nativePages;
  Map<String, PdfDocument> get tableDocs;
  Set<String> get pdfShaped;
  bool get hasFormValues;
  bool formHasValue(String key);

  List<double> get docBreaks;
  LivePieces get readPieces;
  GlobalKey get documentMeasureKey;
  DocumentWordReader get docWordReader;
  Map<int, ValueNotifier<PdfPageWords?>> get wordsOf;

  int get layerCount;
  bool isLayerShown(int index);
  String layerIdAt(int index);
  bool featureOn(Feature feature);

  SharedHandlers sharedHandlers(SelectionReading line);
  CitationDocument? citationsFor(String text);
  String highlightName(String name, Color color);
  Future<DocumentIndex> documentIndex();
  Future<void> dictate();
  Future<void> readAloudToggle();
  void toggleSidePanel(SidePanel panel);
  void marginRefreshSoon();
  void scheduleSave();
  void setLoadingPdf(bool loading);
  void jumpToPage(int page);
  void showPageMessage(String message);
  Rect boundsOf(DrawingStroke stroke);
  Rect boxRect(TextBoxWidgetModel box);
  double shownPageHeight(int pageIndex);
  ValueNotifier<PdfPageWords?> wordsNotifier(int pageIndex);
  List<(PdfTextLine, int, int)>? selectedSpans(int pageIndex, PdfPageWords data, String text);

  void endPdfInlineEdit({required bool apply});
  Future<(NotePdf, PdfDocument)> takePdfCopy(String source);
  Future<PdfPageForms> readPageForms(int pageIndex);
  void discardEditedPdfs({required String? keep});
  void closePdfEditor();
  Future<void> openPdfEditor();
  void pdfEditMessage(Object error);
  void showPdf(String path, String sha, PdfDocument doc);
  Future<void> swapPdfFile(String path, String sha);
  Future<void> applyTable(NotePdfs? given);
  ({VoidCallback undo, VoidCallback redo}) moveNativePages(Set<int> after, int? Function(int page) to);
  void reshapePages(
    int? Function(int page) to, {
    VoidCallback? onUndo,
    VoidCallback? onRedo,
    Map<int, List<PdfHighlight>> relit = const {},
    List<PageBookmark> Function(List<PageBookmark> moved)? marks,
  });
}

/// Consolidates audio playback/recording UI, lecture stroke-sync, slide replacement,
/// document file import/export, and document word-selection/highlighting.
class EditorMediaCoordinator {
  EditorMediaCoordinator(this.host);

  final EditorMediaHost host;

  StreamSubscription<Destination>? _recordingOfferSub;
  final Map<int, ({int signature, List<InkCluster> clusters})> _saidClusters = {};
  int _docWordsSignature = 0;
  int _docWordsRun = 0;

  SoundPlayer get sounds => host.audio.sounds;
  SoundPlayer? get _soundPlayer => host.audio.player;
  LectureRecorder? get _lecture => host.audio.lecture;
  set _lecture(LectureRecorder? value) => host.audio.lecture = value;
  Map<int, int> get _lectureCounts => host.audio.lectureCounts;
  Map<String, SoundPoint> get _soundMarks => host.audio.marks;

  /// Clears cached state and cancels subscriptions.
  void dispose() {
    _recordingOfferSub?.cancel();
    _recordingOfferSub = null;
    _saidClusters.clear();
  }

  // ---------------------------------------------------------------------------
  // Audio panel & sound button
  // ---------------------------------------------------------------------------

  /// The one Sound button: a menu of the ways to work with sound (record while writing, dictate, read aloud, the sounds kept with the note).
  /// While one of them runs it shows that and a press stops it.
  Widget soundButton() => ListenableBuilder(
        listenable: Listenable.merge([_soundPlayer ?? _noPlayer, host.readAloud ?? _noPlayer]),
        builder: (context, _) {
          final scheme = Theme.of(context).colorScheme;
          const touch = BoxConstraints(minWidth: 44, minHeight: 44);
          final rec = _lecture, reader = host.readAloud;
          if (rec != null && rec.recording) {
            return StreamBuilder<int>(
              stream: Stream.periodic(const Duration(seconds: 1), (n) => n),
              builder: (context, _) => ConstrainedBox(
                constraints: touch,
                child: TextButton.icon(
                  key: const ValueKey('sound-button'),
                  onPressed: stopLecture,
                  style: TextButton.styleFrom(foregroundColor: scheme.error, visualDensity: VisualDensity.compact),
                  icon: const Icon(Symbols.stop_circle, size: 20),
                  label: Text.verbatim('${rec.length.inMinutes}:${(rec.length.inSeconds % 60).toString().padLeft(2, '0')}'),
                ),
              ),
            );
          }
          if (reader != null && (reader.preparing || reader.speaking)) {
            return ConstrainedBox(
              constraints: touch,
              child: IconButton(
                key: const ValueKey('sound-button'),
                tooltip: tr(reader.preparing ? 'Getting the voice ready... (press to stop)' : 'Stop reading'),
                visualDensity: VisualDensity.compact,
                icon: reader.preparing
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator.adaptive(key: ValueKey('read-aloud-preparing'), strokeWidth: 2))
                    : Icon(Symbols.stop_circle, size: 20, color: scheme.error),
                onPressed: host.readAloudToggle,
              ),
            );
          }
          final playing = _soundPlayer?.playing ?? false;
          PopupMenuItem<String> mode(String id, IconData icon, String label, {bool available = true, String? needs}) => PopupMenuItem<String>(
                key: ValueKey('sound-mode-$id'),
                value: id,
                enabled: available,
                height: 48,
                child: Row(children: [
                  Icon(icon, size: 20),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(tr(label)),
                      if (!available && needs != null) Text(tr(needs), style: Theme.of(context).textTheme.bodySmall),
                    ]),
                  ),
                ]),
              );
          return ConstrainedBox(
            constraints: touch,
            child: PopupMenuButton<String>(
              key: const ValueKey('sound-button'),
              tooltip: tr('Sound'),
              position: PopupMenuPosition.under,
              icon: Icon(playing ? Symbols.graphic_eq : Symbols.volume_up, size: 20, color: host.audioOpen || playing ? scheme.primary : null),
              onSelected: (id) {
                switch (id) {
                  case 'record':
                    unawaited(startLecture());
                  case 'dictate':
                    unawaited(host.dictate());
                  case 'read':
                    unawaited(host.readAloudToggle());
                  case 'sounds':
                    unawaited(openAudio());
                }
              },
              itemBuilder: (context) => [
                mode('record', Symbols.fiber_manual_record, 'Record while writing', available: host.audioRepo != null, needs: 'Not available on this device'),
                mode('dictate', Symbols.mic_none, 'Dictate', available: host.speech != null, needs: 'Needs a speech model (see the settings)'),
                mode('read', Symbols.volume_up, 'Read aloud', available: host.readAloud != null, needs: 'Needs a voice (see the settings)'),
                mode('sounds', Symbols.headphones, 'Sounds of this note', available: host.audioRepo != null, needs: 'Not available on this device'),
              ],
            ),
          );
        },
      );

  /// The sounds beside the note on a wide screen: a sound can go on while the person writes, and the lines written to it light up.
  Widget audioPanel({required VoidCallback onClose}) {
    final reader = host.readAloud;
    return Material(
      color: Theme.of(host.context).colorScheme.surface,
      child: AudioPanel(
        key: const ValueKey('audio-panel'),
        noteId: host.noteId,
        audio: host.audioRepo!,
        transcription: host.transcription,
        player: sounds,
        canMakeReading: reader?.canSynthesize ?? Future.value(false),
        onMakeReading: reader == null ? null : _makeReading,
        onClose: onClose,
        actions: host.sharedHandlers,
        makes: speechMakes,
        onMake: host.canAskAi ? _makeFromSpeech : null,
      ),
    );
  }

  Future<void> openAudio() async {
    final audioRepo = host.audioRepo;
    if (audioRepo == null) return;
    if (host.roomForSidePanel) {
      host.toggleSidePanel(SidePanel.audio);
      return;
    }
    final reader = host.readAloud;
    await showModalBottomSheet<void>(
      context: host.context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (sheet) => SizedBox(
        height: MediaQuery.of(sheet).size.height * 0.6,
        child: AudioPanel(
          noteId: host.noteId,
          audio: audioRepo,
          transcription: host.transcription,
          player: sounds,
          canMakeReading: reader?.canSynthesize ?? Future.value(false),
          onMakeReading: reader == null ? null : _makeReading,
          onClose: () => Navigator.pop(sheet),
          actions: host.sharedHandlers,
          makes: speechMakes,
          onMake: host.canAskAi ? _makeFromSpeech : null,
        ),
      ),
    );
    // (a sound goes on playing when the panel is closed; the button shows that it does)
    if (host.mounted) host.updateState(() {});
  }

  Set<SpeechMake> get speechMakes => {
        SpeechMake.summary,
        if (host.cards != null && host.featureOn(Feature.flashcards)) SpeechMake.flashcards,
        SpeechMake.quiz,
      };

  /// A summary, flashcards or a quiz of the recording [sound], made because the person asked; the answer tells them where it is.
  Future<String> _makeFromSpeech(SpeechMake what, NoteAudio sound, String name, AiCancel cancel) async {
    final maker = SpokenMaker(host.repository, host.ai!);
    switch (what) {
      case SpeechMake.summary:
        await maker.summary(host.noteId, sound.id, cancel);
        host.generatedTick.value++;
        return tr('The summary is kept under "Made" in the assistant.');
      case SpeechMake.flashcards:
        final added = await maker.flashcards(host.cards!, host.noteId, sound.id, cancel);
        return added == 0 ? tr('These cards are kept for review already.') : trCount(added, '{n} card kept for review', '{n} cards kept for review');
      case SpeechMake.quiz:
        final count = await maker.quiz(host.noteId, sound.id, name, cancel);
        return trCount(count, 'A quiz with {n} question was made.', 'A quiz with {n} questions was made.');
    }
  }

  /// Reads the whole note (its title, written document and text boxes) into a sound file kept with the note.
  Future<void> _makeReading(void Function(int done, int total) onProgress, AiCancel cancel) async {
    final reader = host.readAloud, audioRepo = host.audioRepo;
    if (reader == null || audioRepo == null) return;
    final index = await host.documentIndex();
    final text = speakableText(index.chunks.map((c) => c.text).join('\n'));
    if (text.trim().isEmpty) throw StateError(tr('There is nothing to read yet.'));
    final wav = await reader.synthesize(text, language: AppLanguage.instance.code, onProgress: onProgress, cancel: cancel);
    if (cancel.cancelled) return;
    if (wav == null) throw StateError(tr('This device cannot save a voice as a file.'));
    final title = host.titleController.text.trim();
    await audioRepo.add(host.noteId, wav, kind: AudioKind.speech, title: tr('{title} read aloud', {'title': title.isEmpty ? tr('Untitled') : title}));
  }

  // ---------------------------------------------------------------------------
  // Lecture recording & stroke-audio sync
  // ---------------------------------------------------------------------------

  /// The ids of the strokes and text boxes of every page.
  Map<int, List<String>> _elementIds() => {
        for (final e in host.strokesPerPage.entries) e.key: [for (final s in e.value) s.id],
        for (final e in host.textBoxesPerPage.entries) e.key: [for (final b in e.value) b.id],
      }..removeWhere((k, v) => v.isEmpty);

  Future<void> loadSoundMarks() async {
    final audioRepo = host.audioRepo;
    if (audioRepo == null) return;
    final marks = await audioRepo.marksOf(host.noteId);
    if (!host.mounted) return;
    host.updateState(() => host.audio.marks = marks); // (the lit lines are worked out again from them)
    if (marks.isNotEmpty) host.marginRefreshSoon(); // (a lecture note: the margin may offer cards)
    unawaited(loadSaid()); // (the margin is told when it is there: nothing waits for it)
  }

  /// Reads what was said in the marked recordings, for the margin. A note without marks costs nothing here, a locked one gives nothing.
  Future<void> loadSaid() async {
    final audioRepo = host.audioRepo;
    if (audioRepo == null) return;
    var heard = const <MarkedRecording>[];
    try {
      if (_soundMarks.isNotEmpty) heard = await audioRepo.markedRecordingsOf(host.noteId);
    } catch (e) {
      debugPrint('what was said could not be read: $e');
    }
    if (!host.mounted || (heard.isEmpty && host.heard.isEmpty)) return;
    host.heard = heard;
    host.marginRefreshSoon();
  }

  /// The blocks of handwriting and the text boxes that have one of the elements [marked] (those written while a recording ran).
  List<SaidBlock> saidBlocks(Set<String> marked) {
    final out = <SaidBlock>[];
    final hidden = {
      for (var i = 0; i < host.layerCount; i++)
        if (!host.isLayerShown(i)) host.layerIdAt(i),
    };
    for (final MapEntry(key: page, value: strokes) in host.strokesPerPage.entries) {
      if (!strokes.any((s) => marked.contains(s.id))) continue;
      // (the writing is grouped again only when the page's strokes are others, or have been moved)
      final signature = Object.hashAll([for (final s in strokes) Object.hash(s.id, s.points.firstOrNull)]);
      var held = _saidClusters[page];
      if (held == null || held.signature != signature) held = _saidClusters[page] = (signature: signature, clusters: clusterStrokes(page, strokes));
      for (final c in held.clusters) {
        // (nothing stands beside writing that is not shown)
        if (hidden.isNotEmpty && c.strokes.every((s) => hidden.contains(s.layer))) continue;
        if (c.ids.any(marked.contains)) out.add((key: c.key, page: page, bounds: c.bounds, ids: c.ids.toSet()));
      }
    }
    for (final MapEntry(key: page, value: boxes) in host.textBoxesPerPage.entries) {
      for (final b in boxes) {
        if (marked.contains(b.id) && !hidden.contains(b.layer)) out.add((key: 'box:${b.id}', page: page, bounds: host.boxRect(b), ids: {b.id}));
      }
    }
    return out;
  }

  /// What was written around the moment [ms] of recording [audioId]: the page and the ids of the elements (null: nothing was).
  ({int page, List<String> ids})? writtenAt(String audioId, int ms) {
    final near = <(int, String)>[
      for (final MapEntry(key: id, value: point) in _soundMarks.entries)
        if (point.audioId == audioId && point.offset.inMilliseconds >= ms - 5000 && point.offset.inMilliseconds <= ms + spokenPassageMs) (point.offset.inMilliseconds, id),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    if (near.isEmpty) return null;
    final ids = [for (final n in near) n.$2];
    final page = _pageOfElements({ids.first});
    return page == null ? null : (page: page, ids: ids);
  }

  /// Plays the recording [audioId] from [ms] (the margin, a citation of something that was said), with its lines in the sound panel.
  Future<void> playMoment(String audioId, int ms) async {
    final audioRepo = host.audioRepo;
    if (audioRepo == null) return;
    final messenger = ScaffoldMessenger.of(host.context);
    final sound = (await audioRepo.list(host.noteId)).where((a) => a.id == audioId).firstOrNull;
    final file = sound == null ? null : await audioRepo.fileOf(sound);
    if (!host.mounted) return;
    if (file == null) {
      messenger.showSnackBar(SnackBar(content: Text(tr('This recording is not there any more'))));
      return;
    }
    if (!host.audioOpen || !host.roomForSidePanel) unawaited(openAudio());
    try {
      await sounds.play(file.path, from: Duration(milliseconds: ms), length: sound!.duration);
      if (host.mounted) host.updateState(() {});
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(userMessage(e))));
    }
  }

  /// Which recording the file [path] is (null: not one of this note's).
  Future<String?> recordingOfFile(String path) async {
    final audioRepo = host.audioRepo;
    if (audioRepo == null) return null;
    for (final a in await audioRepo.list(host.noteId)) {
      if ((await audioRepo.fileOf(a))?.path == path) return a.id;
    }
    return null;
  }

  /// Other lines are lit: when they are on another page than before, that page is brought into view (not while they stay on one: a
  /// person who scrolls away meanwhile is left where they are).
  void litChanged(Set<String> ids) {
    final page = _pageOfElements(ids);
    if (page != null && page != host.audio.followedPage) {
      host.audio.followedPage = page;
      if (!host.isInfinite) host.jumpToPage(page);
    }
  }

  /// The first page that has one of the elements [ids].
  int? _pageOfElements(Set<String> ids) {
    if (ids.isEmpty) return null;
    final pages = {...host.strokesPerPage.keys, ...host.textBoxesPerPage.keys}.toList()..sort();
    for (final page in pages) {
      if ((host.strokesPerPage[page] ?? const <DrawingStroke>[]).any((s) => ids.contains(s.id)) ||
          (host.textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[]).any((b) => ids.contains(b.id))) {
        return page;
      }
    }
    return null;
  }

  /// Draws a glow around the lines that were being written at the moment of the sound that plays.
  Widget followOverlay(int pageIndex) => ValueListenableBuilder<Set<String>>(
        valueListenable: host.audio.lit,
        builder: (context, ids, _) {
          if (ids.isEmpty) return const SizedBox.shrink();
          final rects = <Rect>[
            for (final s in host.strokesPerPage[pageIndex] ?? const <DrawingStroke>[])
              if (ids.contains(s.id) && s.points.isNotEmpty) host.boundsOf(s),
            for (final b in host.textBoxesPerPage[pageIndex] ?? const <TextBoxWidgetModel>[])
              if (ids.contains(b.id)) host.boxRect(b).inflate(2),
          ];
          if (rects.isEmpty) return const SizedBox.shrink();
          return Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(key: ValueKey('follow-$pageIndex'), painter: _FollowPainter(rects, Theme.of(context).colorScheme.primary)),
            ),
          );
        },
      );

  /// A tap on a line that was written during the recording that plays: the sound goes to that moment (and goes on if it was paused).
  Future<void> jumpSoundTo(String elementId) async {
    final player = _soundPlayer, timeline = host.audio.timeline;
    if (player == null || player.path == null || timeline == null || !player.canSeek) return;
    final to = timeline.startFor(elementId);
    if (to == null) return;
    await player.seek(to);
    if (player.paused) await player.resume();
  }

  /// A lecture note opened from the timetable asks for the offer of a recording (a message with a button; the recording starts only when
  /// the button is pressed).
  void listenForRecordingOffer() {
    final nav = host.navigation;
    if (nav == null) return;
    _recordingOfferSub = nav.destinations.listen((d) {
      if (d is AtRecordingOffer && d.noteId == host.noteId) unawaited(_offerRecording());
    });
    if (nav.pending<AtRecordingOffer>(host.noteId) != null) unawaited(_offerRecording());
  }

  Future<void> _offerRecording() async {
    final context = host.context;
    final nav = host.navigation;
    await host.readyFuture;
    final asked = nav?.pending<AtRecordingOffer>(host.noteId);
    if (!host.mounted || !context.mounted || nav == null || asked == null) return;
    nav.done(asked);
    if (host.audioRepo == null || _lecture != null) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      key: const ValueKey('record-offer'),
      content: Text(tr('Record this lecture? Each line you write is tied to the moment of the sound.')),
      duration: const Duration(seconds: 20),
      action: SnackBarAction(label: tr('Start recording'), onPressed: () => unawaited(startLecture())),
    ));
  }

  Future<void> startLecture() async {
    // (the recorder is taken at once, before the microphone is open: a second press meanwhile starts no second one, which would go
    // on recording unseen; _lecture is null again only when a recording is over)
    if (host.audioRepo == null || _lecture != null) return;
    final rec = _lecture = LectureRecorder(mic: host.lectureMic?.call());
    final messenger = ScaffoldMessenger.of(host.context);
    try {
      if (!await rec.start(_elementIds())) {
        _lecture = null;
        messenger.showSnackBar(SnackBar(content: Text(tr('The microphone is not allowed (see the settings of the system)'))));
        return;
      }
    } catch (e) {
      _lecture = null;
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Could not start recording: {error}', {'error': userMessage(e)}))));
      return;
    }
    if (!host.mounted) {
      // the note was closed while the microphone was being opened: it is closed again (a moment of sound is not kept)
      unawaited(rec.cancel());
      return;
    }
    _lectureCounts
      ..clear()
      ..addAll(_pageCounts());
    host.updateState(() {});
  }

  Map<int, int> _pageCounts() => {
        for (final e in host.strokesPerPage.entries) e.key: e.value.length,
        for (final e in host.textBoxesPerPage.entries) e.key: e.value.length + 100000,
      };

  /// Called on every change: when the recording goes, the elements that came since get their moment. (A page whose number of strokes and
  /// text boxes has not changed is not looked through.)
  void observeLecture() {
    final rec = _lecture;
    if (rec == null || !rec.recording) return;
    final now = _pageCounts();
    if (now.length == _lectureCounts.length && now.entries.every((e) => _lectureCounts[e.key] == e.value)) return;
    _lectureCounts
      ..clear()
      ..addAll(now);
    rec.observe(_elementIds());
  }

  Future<void> stopLecture() async {
    final messenger = ScaffoldMessenger.of(host.context);
    final saved = await _finishLecture();
    if (!host.mounted) return;
    host.updateState(() => _lecture = null);
    host.marginRefreshSoon();
    if (saved == null) {
      messenger.showSnackBar(SnackBar(content: Text(tr('Nothing was recorded'))));
    } else {
      messenger.showSnackBar(SnackBar(content: Text(trCount(saved, 'Kept the sound with 1 line tied to its moment', 'Kept the sound with {n} lines tied to their moments'))));
    }
  }

  /// Ends the recording and keeps it with the note, with the marks; says how many elements were marked, null when nothing was kept.
  Future<int?> _finishLecture() async {
    final rec = _lecture, audioRepo = host.audioRepo;
    if (rec == null || audioRepo == null) return null;
    observeLecture();
    final result = await rec.finish();
    if (result == null) return null;
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final kept = await audioRepo.add(host.noteId, result.wav,
        title: tr('Lecture {date}', {'date': '${now.year}-${two(now.month)}-${two(now.day)} ${two(now.hour)}:${two(now.minute)}'}), duration: result.length);
    await audioRepo.saveMarks(host.noteId, kept.id, result.marks);
    await loadSoundMarks();
    // (written down by itself later, also when no line was written while it ran; not waited for, the recording is kept without it)
    unawaited(audioRepo.wantTranscript(host.noteId, kept.id).catchError((Object e) => debugPrint('the recording could not be marked to be written down: $e')));
    return result.marks.length;
  }

  /// A note that is left while the recording goes on keeps what was recorded.
  void finishLectureOnClose() {
    final rec = _lecture;
    if (rec == null || !rec.recording) return;
    unawaited(_finishLecture().catchError((Object e) {
      debugPrint('keeping the lecture failed: $e');
      return null;
    }));
  }

  /// Where the first of the selected strokes was written, if the recordings know.
  SoundPoint? soundPointOfSelection() {
    if (_soundMarks.isEmpty || host.selection.isEmpty) return null;
    SoundPoint? first;
    for (final s in host.selection) {
      final p = _soundMarks[s.id];
      if (p != null && (first == null || p.offsetMs < first.offsetMs)) first = p;
    }
    return first;
  }

  Widget playFromHereButton() => IconButton(
        key: const ValueKey('play-from-here'),
        icon: const Icon(Symbols.play_circle),
        tooltip: tr('Play the sound from when this was written'),
        visualDensity: VisualDensity.compact,
        onPressed: playFromSelection,
      );

  Future<void> playFromSelection() async {
    final point = soundPointOfSelection(), audioRepo = host.audioRepo;
    if (point == null || audioRepo == null) return;
    final messenger = ScaffoldMessenger.of(host.context);
    final sound = (await audioRepo.list(host.noteId)).where((a) => a.id == point.audioId).firstOrNull;
    final file = sound == null ? null : await audioRepo.fileOf(sound);
    if (file == null) {
      messenger.showSnackBar(SnackBar(content: Text(tr('The sound of this line is not there any more'))));
      return;
    }
    try {
      // a little before, so that the first words are not cut
      final from = point.offset - const Duration(seconds: 2);
      await sounds.play(file.path, from: from.isNegative ? Duration.zero : from, length: sound!.duration);
      if (host.mounted) host.updateState(() {});
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(userMessage(e))));
    }
  }

  // ---------------------------------------------------------------------------
  // Slide replacement
  // ---------------------------------------------------------------------------

  /// Why the slides cannot be replaced now; null: they can.
  String? get replaceSlidesBlocked {
    if (host.hasLiveSession) return tr('Not in a live session');
    if (host.lockMode != LockMode.none && host.locks?.isOpen(host.noteId) == false) return tr('The note is locked');
    if (host.pdfEditBusy || host.isLoadingPdf) return tr('The PDF is being changed');
    if (host.pdfTable == null && !pdfContentEditingSupported) return tr('Not available on this device');
    return null;
  }

  /// The menu entry that replaces file [file] of a note with several PDFs (null: the note's one PDF).
  PopupMenuItem<VoidCallback> replaceSlidesItem(int? file, {required Key key, required String label}) {
    final blocked = replaceSlidesBlocked;
    return PopupMenuItem(
      key: key,
      value: () => unawaited(replaceSlides(file)),
      enabled: blocked == null,
      child: blocked == null
          ? Text.verbatim(label)
          : Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text.verbatim(label),
              Text.verbatim(blocked, style: Theme.of(host.context).textTheme.bodySmall),
            ]),
    );
  }

  Future<void> replaceSlides(int? file) async {
    final context = host.context;
    if (replaceSlidesBlocked != null || host.pdfFilePath == null || (file == null) != (host.pdfTable == null)) return;
    final picked = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['pdf', 'pptx']);
    if (picked.isEmpty || !host.mounted) return;
    final source = await pickedPath(picked.first);
    if (source == null || !host.mounted || replaceSlidesBlocked != null) return;
    final table = host.pdfTable;
    if ((file == null) != (table == null) || table != null && file! >= table.files.length) return;

    host.updateState(() => host.pdfEditBusy = true);
    host.endPdfInlineEdit(apply: true);
    host.showPageMessage(tr('Reading the new slides...'));
    Directory? temp;
    PdfDocument? oldDoc, newDoc;
    NotePdf? fresh;
    var used = false;
    try {
      await host.pdfEditWork;
      var from = source;
      if (p.extension(source).toLowerCase() == '.pptx') {
        temp = await Directory.systemTemp.createTemp('notation_slides');
        final made = await pptxToPdf(await File(source).readAsBytes(), await loadStandInFonts());
        from = p.join(temp.path, '${p.basenameWithoutExtension(source)}.pdf');
        await File(from).writeAsBytes(made.pdf);
      }
      final (copy, doc) = await host.takePdfCopy(from);
      fresh = copy;
      newDoc = doc;
      final old = table != null
          ? table.files[file!]
          : NotePdf(name: host.importedPdfName ?? 'document.pdf', path: host.pdfFilePath!, sha256: host.pdfSha256 ?? '', pages: host.totalPages);
      if (copy.sha256 == old.sha256) {
        host.showPageMessage(tr('That is the same file as the one in the note.'));
        return;
      }
      oldDoc = await openPdfFile(old.path);

      // which page of the note shows which page of the file
      final slideOf = <int, int>{
        for (var k = 0; k < host.totalPages; k++)
          if (table == null ? !host.nativePages.contains(k) && k < oldDoc.pages.length : !table.layout[k].isBlank && table.layout[k].file == file)
            k: table == null ? k : table.layout[k].page,
      };
      final before = await readSlidePages(oldDoc);
      final after = await readSlidePages(newDoc);
      // (a note's one PDF also holds the blank pages put in it: they are no slides)
      final slides = table != null ? [for (var i = 0; i < before.length; i++) i] : slideOf.values.toList();
      final matching = matchSlides([for (final i in slides) before[i]], after);
      final matched = <int, SlideMatch>{for (final (n, i) in slides.indexed) i: matching.old[n]};
      final shown = {for (final e in slideOf.entries) e.value: e.key};
      final stuff = await _pagesWithMine({for (final e in shown.entries) e.value: before[e.key].text});

      // where the marks of each page go on each slide they could go to
      final oldWords = <int, PdfPageWords>{}, newWords = <int, PdfPageWords>{};
      Future<List<Rect?>> marksOn(int i, int j) async {
        final marks = [for (final h in host.highlightsPerPage[shown[i]!] ?? const <PdfHighlight>[]) h.rect];
        if (marks.isEmpty) return const [];
        final a = oldWords[i] ??= await loadPdfWords(await oldDoc!.pages[i].ensureLoaded());
        final b = newWords[j] ??= await loadPdfWords(await newDoc!.pages[j].ensureLoaded());
        return relocateMarks(marks, a, b, basePageWidth);
      }

      final rows = <ReplaceRow>[];
      for (final i in shown.keys.toList()..sort()) {
        final match = matched[i]!;
        rows.add(ReplaceRow(
          slide: i,
          match: match,
          mine: stuff.contains(shown[i]),
          lostHighlights: !match.step && match.to != null && (await marksOn(i, match.to!)).contains(null),
        ));
      }
      var otherShape = false;
      for (final r in rows) {
        final j = r.proposed;
        if (j == null) continue;
        final a = await oldDoc.pages[r.slide].ensureLoaded(), b = await newDoc.pages[j].ensureLoaded();
        if ((a.height / a.width - b.height / b.width).abs() > 0.03) otherShape = true;
      }
      if (!host.mounted || !context.mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      final thumbs = (oldDoc, newDoc);
      final chosen = await showReplaceSlidesDialog(
        context,
        oldName: old.name,
        newName: copy.name,
        rows: rows,
        slides: after.length,
        leftOut: {for (final e in matched.entries) if (!shown.containsKey(e.key)) ?e.value.to},
        thumbnail: (isNew, i) => PdfPageView(document: isNew ? thumbs.$2 : thumbs.$1, pageNumber: i + 1),
        warnings: [
          if (otherShape) tr('The new slides have another shape: check where your writing lands.'),
          if (pdfContentEditingSupported) tr('Changes made inside the old PDF’s own text are not in the new file.'),
        ],
      );
      if (chosen == null || !host.mounted) return;

      final choice = <int?>[for (var i = 0; i < before.length; i++) shown.containsKey(i) ? chosen[i] : (table == null ? null : matched[i]?.to)];
      final plan = planReplacement(count: host.totalPages, slideOf: slideOf, choice: choice, stuff: stuff, slides: after.length);
      final relit = <int, List<PdfHighlight>>{};
      for (final e in slideOf.entries) {
        final j = chosen[e.value];
        if (j == null) continue;
        final at = await marksOn(e.value, j);
        if (at.isEmpty) continue;
        relit[e.key] = [
          for (final (n, h) in host.highlightsPerPage[e.key]!.indexed)
            at[n] == null ? h : PdfHighlight(id: h.id, rect: at[n]!, color: h.color, commentBox: h.commentBox, author: h.author),
        ];
      }
      // (a problem sheet or past paper made of these slides: how long it was, before the pages move)
      final sheets = ProblemSheetRepository(LearningRepository(host.repository.database));
      final sheet = await sheets.of(host.noteId);
      if (!host.mounted) return;
      if (table == null) {
        await _replaceOnePdf(plan, old, copy, newDoc, relit);
      } else {
        await _replaceTableFile(plan, table, file!, copy, newDoc, relit);
      }
      // (the new file, or what was made of it, is the note's now)
      used = true;
      if (table != null) newDoc = null;
      if (sheet != null && slideOf.keys.any((k) => k < sheet.pages)) await sheets.setPages(host.noteId, sheetPagesAfter(plan, sheet.pages));
      if (host.mounted) _tellReplaced();
    } catch (e) {
      host.pdfEditMessage(e);
    } finally {
      unawaited(oldDoc?.dispose());
      unawaited(newDoc?.dispose());
      final made = fresh;
      if (!used && made != null) {
        host.tableDocs.remove(made.path);
        File(made.path).delete().catchError((Object _) => File(made.path));
      }
      unawaited(temp?.delete(recursive: true).catchError((Object _) => temp!));
      if (host.mounted) host.updateState(() => host.pdfEditBusy = false);
    }
  }

  /// The pages of the note with something of the person's on them, or that record their learning. [texts]: what each page says.
  Future<Set<int>> _pagesWithMine(Map<int, String> texts) async {
    final db = host.repository.database;
    final records = await pagesWithRecords(
      host.repository,
      host.noteId,
      cards: host.cards ?? CardRepository(db),
      mastery: host.masteryLog ?? MasteryRepository(db),
      texts: texts,
    );
    final document = host.documentAt;
    final out = {
      // (recordings keep their marks by stroke and text box, so they are with these)
      for (final m in <Map<int, List<Object>>>[host.strokesPerPage, host.textBoxesPerPage, host.imagesPerPage, host.highlightsPerPage])
        for (final e in m.entries)
          if (e.value.isNotEmpty) e.key,
      for (final b in host.bookmarks) b.page,
      ...records,
      if (document != null && host.documentController.text.trim().isNotEmpty) document,
    };
    // (fields of a form that were filled in; a page whose fields cannot be read is kept)
    if (host.hasFormValues) {
      for (final k in texts.keys) {
        if (out.contains(k)) continue;
        try {
          if ((await host.readPageForms(k)).fields.any((f) => host.formHasValue(f.key))) out.add(k);
        } catch (_) {
          out.add(k);
        }
      }
    }
    return out;
  }

  /// The bookmarks after [plan]: the old slides that stay say so.
  List<PageBookmark> _markOldSlides(List<PageBookmark> moved, SlideReplacePlan plan) {
    final byPage = {for (final b in moved) b.page: b};
    final old = tr('old slide');
    for (final k in plan.keptOld) {
      final at = plan.page(k)!;
      final label = byPage[at]?.label ?? '';
      if (label.contains(old)) continue;
      byPage[at] = PageBookmark(at, label.isEmpty ? old : '$label ($old)');
    }
    return [for (final at in byPage.keys.toList()..sort()) byPage[at]!];
  }

  /// A note with one PDF keeps one: the new file, with the pages that stay (notebook pages, old slides) copied into it.
  Future<void> _replaceOnePdf(SlideReplacePlan plan, NotePdf old, NotePdf copy, PdfDocument copyDoc, Map<int, List<PdfHighlight>> relit) async {
    var path = copy.path, sha = copy.sha256;
    final asItIs = plan.items.length == copy.pages && [for (final (n, it) in plan.items.indexed) it.slide == n].every((same) => same);
    if (!asItIs) {
      final bytes = await combinePdfFiles(NotePdfs([copy, old], [for (final it in plan.items) it.slide != null ? PdfPageRef(0, it.slide!) : PdfPageRef(1, it.page!)]));
      path = p.join(p.dirname(old.path), '${host.noteId}-${DateTime.now().millisecondsSinceEpoch}.pdf');
      await File(path).writeAsBytes(bytes, flush: true);
      sha = await sha256OfFile(path);
    }
    final doc = await openPdfFile(path);
    if (!host.mounted) {
      doc.dispose();
      return;
    }
    host.pdfShaped.addAll([old.path, path, copy.path]);
    host.discardEditedPdfs(keep: null);
    host.closePdfEditor();
    final oldName = old.name, newName = copy.name;
    final native = host.moveNativePages({for (final k in host.nativePages) ?plan.page(k)}, plan.page);
    host.importedPdfName = newName;
    host.reshapePages(
      plan.page,
      relit: relit,
      marks: (moved) => _markOldSlides(moved, plan),
      onUndo: () {
        native.undo();
        host.importedPdfName = oldName;
        unawaited(host.swapPdfFile(old.path, old.sha256));
      },
      onRedo: () {
        native.redo();
        host.importedPdfName = newName;
        unawaited(host.swapPdfFile(path, sha));
      },
    );
    host.showPdf(path, sha, doc);
    if (host.mode == CanvasInteractionMode.document) unawaited(host.openPdfEditor());
    host.scheduleSave();
  }

  /// In a note with several PDFs only file [file] changes; when old slides of it stay, the old file stays with the note for them.
  Future<void> _replaceTableFile(SlideReplacePlan plan, NotePdfs table, int file, NotePdf copy, PdfDocument copyDoc, Map<int, List<PdfHighlight>> relit) async {
    final old = table.files[file];
    final keep = plan.keptOld.isNotEmpty;
    final files = [
      for (var f = 0; f < table.files.length; f++) f == file ? copy : table.files[f],
      if (keep) NotePdf(name: tr('{name} (old slides)', {'name': old.name}), path: old.path, sha256: old.sha256, pages: old.pages),
    ];
    PdfPageRef ref(ReplaceItem it) {
      if (it.slide != null) return PdfPageRef(file, it.slide!);
      final was = table.layout[it.page!];
      return !was.isBlank && was.file == file ? PdfPageRef(files.length - 1, was.page) : was;
    }

    final next = NotePdfs(files, [for (final it in plan.items) ref(it)]);
    host.tableDocs[copy.path] = copyDoc;
    final native = host.moveNativePages({for (final k in host.nativePages) ?plan.page(k)}, plan.page);
    host.reshapePages(
      plan.page,
      relit: relit,
      marks: (moved) => _markOldSlides(moved, plan),
      onUndo: () {
        native.undo();
        unawaited(host.applyTable(table));
      },
      onRedo: () {
        native.redo();
        unawaited(host.applyTable(next));
      },
    );
    await host.applyTable(next);
  }

  /// Says it is done, and when the note is in a study plan that the new slides are not: a plan is not changed unasked.
  void _tellReplaced() {
    final plans = [for (final plan in host.planner?.plans ?? const <StudyPlanEntry>[]) if (plan.units.any((u) => u.noteId == host.noteId)) plan.name];
    host.showPageMessage(plans.isEmpty
        ? tr('The slides were replaced.')
        : tr('The slides were replaced. New slides are not in the study plan “{name}” yet: open it and choose “Read the note again”.', {'name': plans.first}));
  }

  // ---------------------------------------------------------------------------
  // Document files (pictures, import, export, print preview)
  // ---------------------------------------------------------------------------

  /// Asks for a picture and puts it into the document at the caret.
  Future<void> insertDocumentPicture() async {
    final context = host.context;
    try {
      final file = await FilePicker.pickFile(type: FileType.image);
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (!host.mounted) return;
      final isJpeg = bytes.length > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8;
      final isGif = bytes.length > 3 && bytes[0] == 0x47 && bytes[1] == 0x49;
      final target = await DocumentImages.keep(host.noteId, bytes, isJpeg ? 'jpeg' : (isGif ? 'gif' : 'png'));
      if (!host.mounted) return;
      final alt = file.name.replaceAll(RegExp(r'\.[^.]*$'), '').replaceAll(RegExp(r'[\[\]|]'), '');
      host.documentController.value = insertText(host.documentController.value, '![$alt]($target)');
      host.updateState(() {});
    } catch (e) {
      if (host.mounted && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Could not add the picture: {error}', {'error': userMessage(e)}))));
      }
    }
  }

  /// A picture the keyboard put in (a sticker, a GIF): it is kept with the note and written into the document at the caret.
  Future<void> insertKeyboardPicture(KeyboardInsertedContent content) async {
    final context = host.context;
    try {
      final data = content.data;
      if (data == null || data.isEmpty) throw tr('the keyboard sent no picture');
      final picture = await DocumentImages.forKeeping(data);
      final target = await DocumentImages.keep(host.noteId, picture.bytes, picture.ext);
      if (!host.mounted) return;
      host.documentController.value = insertText(host.documentController.value, '![${tr('Picture')}]($target)');
      host.updateState(() {});
    } catch (e) {
      if (host.mounted && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Could not add the picture: {error}', {'error': userMessage(e)}))));
      }
    }
  }

  /// Asks for a file (Word, web page, Markdown, plain text or PDF) and reads it into the written document (in place of an empty one,
  /// else after it).
  Future<void> importWordDocument() async {
    final context = host.context;
    try {
      final file = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: documentImportExtensions);
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (!host.mounted) return;
      final read = await importDocumentFile(file.name, bytes, keepPicture: (b, ext) => DocumentImages.keep(host.noteId, b, ext));
      if (!host.mounted) return;
      readIntoDocument(read);
    } on FormatException catch (e) {
      if (host.mounted && context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr(e.message))));
    } catch (e) {
      if (host.mounted && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Could not read the file: {error}', {'error': userMessage(e)}))));
      }
    }
  }

  /// Puts what was read from a Word document into the written document.
  void readIntoDocument(DocxImport read) {
    final c = host.documentController;
    final empty = c.text.trim().isEmpty;
    final at = empty ? 0 : c.text.length + 2;
    final text = empty ? read.text : '${c.text}\n\n${read.text}';
    final spans = [if (!empty) ...c.attributes.map((a) => a.copy()), for (final s in read.spans) s.moved(s.start + at, s.end + at)];
    c.text = text;
    c.attributes
      ..clear()
      ..addAll(spans);
    c.selection = TextSelection.collapsed(offset: text.length);
    host.updateState(() => host.mode = CanvasInteractionMode.document);
  }

  /// How the pages of the document are, for an export.
  DocumentPages get documentPages => DocumentPages(
        format: host.pageFormat.isInfinite ? PageFormat.a4 : host.pageFormat,
        landscape: host.landscape,
        marginLeft: host.marginLeft,
        marginRight: host.marginRight,
        marginTop: host.marginTop,
        marginBottom: host.marginBottom,
        title: host.titleController.text.trim(),
        date: DateTime.now(),
      );

  /// The bytes of the pictures in the document, by where they are.
  Future<Map<String, Uint8List>> _documentPictures() async {
    final out = <String, Uint8List>{};
    for (final b in parseMarkdown(host.documentController.text)) {
      for (final r in b.runs) {
        final target = r.image;
        if (target == null || out.containsKey(target)) continue;
        final bytes = await DocumentImages.read(target);
        if (bytes != null) out[target] = bytes;
      }
    }
    return out;
  }

  /// Shows the pages of the document as they will be printed, to print or save them.
  Future<void> printPreview() async {
    final context = host.context;
    try {
      host.setLoadingPdf(true);
      final written = originCopy(host.documentController, await originFootnotes(host.repository, host.noteId));
      final text = written.text;
      final pictures = await _documentPictures();
      if (!host.mounted || !context.mounted) return;
      final math = await renderMathImages(context, mathIn([text]), fontSize: DocumentSheet.fontSize);
      final bytes = await documentPdf(
        written,
        documentPages,
        fontSize: DocumentSheet.fontSize,
        math: math,
        citations: host.citationsFor(text),
        pictures: pictures,
        blockPictures: await renderBlockPictures(text, width: documentPages.textWidth),
      );
      if (!host.mounted || !context.mounted) return;
      host.setLoadingPdf(false);
      await PrintPreview.show(context, noteId: host.noteId, pdf: bytes, title: host.titleController.text.trim(), onSave: () => unawaited(_saveDocumentFile(bytes, 'pdf')));
    } catch (e) {
      if (host.mounted && context.mounted) {
        host.setLoadingPdf(false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Could not export the document: {error}', {'error': userMessage(e)}))));
      }
    }
  }

  /// Exports the written document as [kind]: `pdf` (cut into pages), `docx`, `html`, `md`, `tex`, or `txt`.
  Future<void> exportDocument(String kind) async {
    if (kind == 'preview') return printPreview();
    final context = host.context;
    try {
      host.setLoadingPdf(true);
      final cites = host.citationsFor(host.documentController.text);
      final written = originCopy(host.documentController, await originFootnotes(host.repository, host.noteId));
      final text = written.text;
      final pages = documentPages;
      final pictures = kind == 'md' || kind == 'txt' ? const <String, Uint8List>{} : await _documentPictures();
      final blockPictures = kind == 'md' || kind == 'txt' ? const <String, BlockPicture>{} : await renderBlockPictures(text, width: pages.textWidth, png: kind == 'docx');
      if (!host.mounted || !context.mounted) return;
      final Uint8List bytes;
      var extension = kind;
      switch (kind) {
        case 'pdf':
          final math = await renderMathImages(context, mathIn([text]), fontSize: DocumentSheet.fontSize);
          bytes = await documentPdf(written, pages, fontSize: DocumentSheet.fontSize, math: math, citations: cites, pictures: pictures, blockPictures: blockPictures);
        case 'docx':
          bytes = documentDocx(text, written.attributes, pages, citations: cites, pictures: pictures, blockPictures: blockPictures);
        case 'html':
          bytes = utf8.encode(documentHtml(text, written.attributes, title: pages.title, citations: cites, pictures: pictures, blockPictures: blockPictures));
        case 'md':
          bytes = utf8.encode(documentMarkdown(text));
        case 'tex':
          // (a ZIP of the file and its pictures when there are any)
          final packed = documentLatex(text, written.attributes, title: pages.title, citations: cites, pictures: pictures, blockPictures: blockPictures)
              .pack(_safeFileName(host.titleController.text));
          bytes = packed.bytes;
          extension = packed.extension;
        default:
          bytes = utf8.encode(documentPlainText(text, citations: cites));
      }
      if (host.mounted) host.setLoadingPdf(false);
      await _saveDocumentFile(bytes, extension);
    } catch (e) {
      host.exportError = userMessage(e);
      if (host.mounted && context.mounted) {
        host.setLoadingPdf(false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Could not export the document: {error}', {'error': userMessage(e)}))));
      }
    }
  }

  Future<void> _saveDocumentFile(Uint8List bytes, String ext) async {
    final context = host.context;
    final target = host.exportTo;
    if (target != null) {
      await File(target).writeAsBytes(bytes);
      return;
    }
    final savePath = await saveWithDialog(
      dialogTitle: tr('Export the document'),
      fileName: '${_safeFileName(host.titleController.text)}.$ext',
      extension: ext,
      bytes: bytes,
    );
    if (savePath == null) return;
    if (host.mounted && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Successfully exported to {path}', {'path': savePath}))));
    }
  }

  /// [title] as the name of a file (what a file name cannot hold is made an underscore).
  String _safeFileName(String title) => (title.trim().isEmpty ? 'Document' : title.trim()).replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

  // ---------------------------------------------------------------------------
  // Document word selection & highlighting
  // ---------------------------------------------------------------------------

  /// Reads the words of the document again when it, or the way it is laid out, has changed. Not while it is written, and not on a canvas.
  void readDocumentWords() {
    final at = host.documentAt;
    if (at == null || host.mode != CanvasInteractionMode.selectText || host.isInfinite || !host.hasDocument) return;
    final signature = Object.hash(
      Object.hashAll([for (final p in host.readPieces.shown) identityHashCode(p)]),
      Object.hashAll(host.docBreaks),
      host.paperWidth,
      host.documentController.text.length,
    );
    final notifier = host.wordsNotifier(at);
    if (signature == _docWordsSignature && notifier.value != null) return;
    _docWordsSignature = signature;
    final run = ++_docWordsRun;
    void step() {
      if (!host.mounted || run != _docWordsRun) return;
      final context = host.documentMeasureKey.currentContext, box = context?.findRenderObject();
      if (context == null || box is! RenderBox || !box.hasSize) return;
      final words = host.docWordReader.read(
        view: box,
        context: context,
        edges: [0.0, ...host.docBreaks],
        origin: Offset(host.marginLeft, host.marginTop),
        step: host.basePageHeight + host.sheetGap,
        pageWidth: host.paperWidth,
        pageHeight: host.shownPageHeight(at),
        budget: const Duration(milliseconds: 6),
      );
      if (words != null) {
        notifier.value = words;
      } else if (host.docWordReader.unfinished) {
        // (a long document is read a little at a time: the page goes on being drawn)
        WidgetsBinding.instance.addPostFrameCallback((_) => step());
        WidgetsBinding.instance.ensureVisualUpdate();
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => step());
  }

  /// Which stretches of the document text the selection on [pageIndex] covers (a stretch for each line; those that only a space apart
  /// are one). [text] is what was selected, empty when there is none.
  List<(int, int)> selectedDocumentRanges(int pageIndex, String? text) {
    final words = host.wordsOf[pageIndex]?.value;
    if (words == null || text == null || text.trim().isEmpty) return const [];
    final spans = host.selectedSpans(pageIndex, words, text);
    final ranges = <(int, int)>[
      for (final (line, from, to) in spans ?? const <(PdfTextLine, int, int)>[])
        if (line is DocumentTextLine && to > from) line.documentRange(from, to),
    ];
    final merged = <(int, int)>[];
    final all = host.documentController.text;
    for (final r in ranges) {
      if (merged.isNotEmpty && r.$1 >= merged.last.$2 && all.substring(merged.last.$2, r.$1).trim().isEmpty) {
        merged[merged.length - 1] = (merged.last.$1, r.$2);
      } else {
        merged.add(r);
      }
    }
    return merged;
  }

  /// The place in the document text of the character under [at] (a place on the page), or null when no word is there.
  int? documentOffsetAt(int pageIndex, Offset at) {
    final words = host.wordsOf[pageIndex]?.value;
    if (words == null) return null;
    for (final line in words.lines) {
      if (line is! DocumentTextLine || at.dy < line.yMin || at.dy > line.yMax || at.dx < line.xMin || at.dx > line.xMax) continue;
      for (final w in line.words) {
        if (at.dx >= w.xMin && at.dx <= w.xMax) {
          final f = w.xMax > w.xMin ? (at.dx - w.xMin) / (w.xMax - w.xMin) : 0.0;
          final c = (w.startIndex + ((w.endIndex - w.startIndex) * f).floor()).clamp(w.startIndex, w.endIndex - 1);
          return line.at[c];
        }
      }
    }
    return null;
  }

  /// The highlights (looks of the text, and `==marked==` text) that touch the stretches [ranges].
  bool documentHighlighted(List<(int, int)> ranges) {
    final c = host.documentController;
    for (final (a, b) in ranges) {
      if (c.attributes.any((x) => x.type == AttributeType.highlight && x.end > a && x.start < b)) return true;
      if (_markedPairs(a, b).isNotEmpty) return true;
    }
    return false;
  }

  /// The `==marks==` of the text that reach into [from] to [to].
  List<MdMarkup> _markedPairs(int from, int to) => [
        for (final b in parsedMarkdown(host.documentController))
          for (final m in b.markup)
            if (m.kind == MdMarkupKind.pair && m.innerStart - m.start == 2 && host.documentController.text.startsWith('==', m.start) && m.innerEnd > from && m.innerStart < to) m,
      ];

  /// Marks the selected text of the document in the colour for highlights, or comments on it.
  Future<void> markDocumentSelection(int pageIndex, String? text, {required bool comment}) async {
    final ranges = selectedDocumentRanges(pageIndex, text);
    if (ranges.isEmpty) return;
    final c = host.documentController;
    if (comment) {
      final said = await showCommentDialog(host.context);
      if (said == null || said.isEmpty || !host.mounted) return;
      final (a, b) = (ranges.first.$1, ranges.last.$2);
      if (b > c.text.length) return;
      c.setDirectly(addComment(TextEditingValue(text: c.text, selection: TextSelection(baseOffset: a, extentOffset: b)), said));
      return;
    }
    // (on paper: the colour the PDF's mark shows through its own lightness)
    final colour = TextSpanAttribute.hexOf(onPaper(host.highlightColor));
    for (final (a, b) in ranges) {
      c.selection = TextSelection(baseOffset: a, extentOffset: b);
      c.setAttribute(AttributeType.highlight, colour);
    }
    c.selection = TextSelection.collapsed(offset: ranges.last.$2);
    host.scheduleSave();
  }

  /// Takes the highlights off the selected text of the document.
  void removeDocumentHighlight(int pageIndex, String? text) {
    final ranges = selectedDocumentRanges(pageIndex, text);
    if (ranges.isEmpty) return;
    _unmarkDocument(ranges);
  }

  void _unmarkDocument(List<(int, int)> ranges) {
    final c = host.documentController;
    final pairs = <MdMarkup>{};
    for (final (a, b) in ranges) {
      pairs.addAll(_markedPairs(a, b));
      if (c.attributes.any((x) => x.type == AttributeType.highlight && x.end > a && x.start < b)) {
        c.selection = TextSelection(baseOffset: a, extentOffset: b);
        c.setAttribute(AttributeType.highlight, null);
      }
    }
    if (pairs.isNotEmpty) {
      final list = pairs.toList()..sort((x, y) => x.start.compareTo(y.start));
      c.replaceRanges([
        for (final m in list) ...[
          (start: m.start, end: m.innerStart, text: ''),
          (start: m.innerEnd, end: m.end, text: ''),
        ],
      ]);
    }
    host.scheduleSave();
  }

  /// A tap on a highlight of the document: offers the other colours and taking it away. Returns whether there was a highlight under [at].
  bool editDocumentHighlightAt(int pageIndex, Offset at, Offset globalAt) {
    final offset = documentOffsetAt(pageIndex, at);
    if (offset == null) return false;
    final c = host.documentController;
    final look = c.attributes.where((x) => x.type == AttributeType.highlight && x.start <= offset && x.end > offset).lastOrNull;
    final pair = _markedPairs(offset, offset + 1).where((m) => m.innerStart <= offset && offset < m.innerEnd).firstOrNull;
    if (look == null && pair == null) return false;
    final size = MediaQuery.sizeOf(host.context);
    showMenu<Color?>(
      context: host.context,
      position: RelativeRect.fromLTRB(globalAt.dx, globalAt.dy, size.width - globalAt.dx, size.height - globalAt.dy),
      items: [
        if (look != null)
          for (final (name, color) in highlightColors)
            PopupMenuItem(value: color, child: Row(children: [Icon(Symbols.circle, color: color.withValues(alpha: 1), size: 16), const SizedBox(width: 8), Text.verbatim(host.highlightName(name, color))])),
        PopupMenuItem(value: Colors.transparent, child: Row(children: [const Icon(Symbols.format_color_reset, size: 16), const SizedBox(width: 8), Text(tr('Remove highlight'))])),
      ],
    ).then((picked) {
      if (picked == null || !host.mounted) return;
      if (picked == Colors.transparent) {
        _unmarkDocument([(look?.start ?? pair!.innerStart, look?.end ?? pair!.innerEnd)]);
        return;
      }
      // (the colour is the next highlights' too, as for a PDF)
      host.updateState(() => host.highlightColor = picked);
      c.selection = TextSelection(baseOffset: look!.start, extentOffset: look.end);
      c.setAttribute(AttributeType.highlight, TextSpanAttribute.hexOf(onPaper(picked)));
      c.selection = TextSelection.collapsed(offset: look.end);
      host.scheduleSave();
    });
    return true;
  }
}

/// Lights up the places of the lines that are being said at this moment of the sound.
class _FollowPainter extends CustomPainter {
  final List<Rect> rects;
  final Color color;
  const _FollowPainter(this.rects, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    // (one path, so that boxes that overlap are not darker where they do)
    final path = Path();
    for (final r in rects) {
      path.addRRect(RRect.fromRectAndRadius(r.inflate(2), const Radius.circular(6)));
    }
    canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.16));
    canvas.drawPath(
      path,
      Paint()
        ..color = color.withValues(alpha: 0.7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_FollowPainter old) => !listEquals(old.rects, rects) || old.color != color;
}
