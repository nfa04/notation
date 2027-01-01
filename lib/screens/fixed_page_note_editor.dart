import '../web_search/web_search.dart';
import '../ai/student_context.dart';
import '../ai/study_makers.dart';
import 'job_desk.dart';
import 'tutor_wiring.dart';
import '../coach/coach_controller.dart';
import '../coach/coach_lesson.dart';
import '../coach/coach_quotes.dart';
import '../coach/coach_state.dart';
import 'coach_panel.dart';
import 'written_answer.dart';
import '../review/step_questions.dart';
import '../automations/note_sorter.dart';
import '../data/note_text_repository.dart';
import '../models/brush_build.dart';
import '../util/user_message.dart';
import 'package:material_symbols_icons/symbols.dart';
import '../style/favourite_star.dart';
import 'bulk_note_actions.dart' show trashNotes;
import '../widgets/bounded_image.dart';
import '../widgets/save_state_label.dart';
import '../pdf/open_pdf.dart';
import '../web/picked_file.dart';
import '../web/web_files.dart';
import '../ink/apple_pencil.dart';
import '../ink/palm.dart';
import 'dart:async';
import '../export/note_publisher.dart' show NotePublisher;
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

export '../models/page_format.dart' show basePageWidth;
import '../data/file_digest.dart';
import '../data/note_pdfs.dart';
import '../pdf/note_pdf_document.dart';
import '../pdf/note_pdf_editor.dart';
import '../export/file_dialogs.dart';
import '../export/export_scene.dart';
import '../export/note_pictures.dart' show picturePage;
export '../export/note_pdf_export.dart' show exportBoxHeight;
import '../export/image_export.dart';
import 'card_from_selection.dart';
import 'quiz_launch.dart';
import 'selection_actions.dart';
import 'selection_card_controller.dart';
import 'selection_card_actions.dart';
import 'selection_card.dart';
import 'card_editor.dart' show writeQuestion;
import '../ai/selection_reading.dart';
import '../export/pdf_ink_text.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'dart:convert' show jsonDecode, jsonEncode;
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/rendering.dart' show RenderBox, RenderEditable, RenderParagraph, RenderRepaintBoundary, ScrollCacheExtent;
import '../pdf/pdf_content_editor.dart';
import '../pdf/page_cache.dart';
import '../pdf/pdf_pages.dart';
import '../pdf/pdf_text_layer.dart';
import '../pdf/pdf_links.dart';
import 'pdf_link_layer.dart';
import 'pdf_links_controller.dart';
import '../pdf/pdf_forms.dart';
import 'pdf_form_layer.dart';
import 'pdf_forms_controller.dart';
import 'color_swatches.dart';
import '../pdf/pdf_stand_in_fonts.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData, HardwareKeyboard, KeyDownEvent, LogicalKeyboardKey;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import '../ai/agent_changes.dart';
import '../ai/ai_image_util.dart';
import '../ai/ai_prompt.dart' show AiImage, aiContextFor;
import '../citations/citation_repository.dart' show CitationRepository;
import '../citations/citation_service.dart';
import '../citations/citation_document.dart';
import '../markdown/markdown_parser.dart' show MdRun, blockAt, parsedMarkdown, withoutParagraphFormats;
import '../markdown/note_embeds.dart' show anchorOf, offsetOfFragment;
import 'document_words.dart';
import '../citations/citation_style.dart';
import '../ai/ai_service.dart';
import '../ai/assistant_chat.dart';
import '../ai/tutor.dart' show TutorDesk;
import '../ai/chat_scope.dart';
import '../ai/cite_places.dart';
import '../ai/citations.dart' show CitedSource, citedInk, quoteQuery;
import '../ai/origin.dart';
import '../editor/origin_spans.dart';
import '../margin/margin_ai.dart';
import '../ai/document_index.dart';
import '../ai/flashcards.dart' show Flashcard, RegionCard;
import '../ai/note_ai.dart';
import '../models/editor_handles.dart';
import '../mcp/agent_editable.dart';
import '../collab/collab_service.dart';
import '../collab/invite.dart';
import '../collab/replica.dart';
import '../collab/session.dart';
import '../collab/shared_pdf_files.dart';
import '../collab/transport.dart' show HostTransport;
import 'presence.dart';
import '../audio/sound_player.dart';
import '../audio/lecture_recorder.dart';
import '../audio/sound_marks.dart';
import '../data/audio_repository.dart';
import '../transcript/recording_transcription.dart';
import '../data/bookmark_repository.dart';
import '../data/page_move_repository.dart';
import '../core/page_moves.dart';
import '../data/card_repository.dart';
import '../data/link_repository.dart';
import '../reminders/reminder.dart';
import '../reminders/reminder_service.dart';
import 'reminders_screen.dart';
import '../ai/text_provider.dart';
import '../data/note_data.dart';
import '../data/note_file_service.dart';
import '../data/text_sources.dart';
import '../data/brush_library.dart';
import 'brush_designer.dart';
import '../data/note_repository.dart';
import '../data/repo_changes.dart';
import '../extensions/draw_result.dart';
import '../extensions/extension_host.dart';
import '../extensions/library_api.dart';
import '../extensions/manage_notes_api.dart';
import '../extensions/more_api.dart';
import '../ai/extension_agent_tools.dart';
import 'extension_dialogs.dart';
import 'extension_commands.dart';
import '../extensions/extension_doors.dart' show CommandPlace, ExtensionExporter;
import '../extensions/notes_read_api.dart';
import '../extensions/extension_manifest.dart';
import '../extensions/extension_service.dart';
import '../extensions/note_format.dart';
import '../extensions/pdf_text.dart';
import 'add_to_note.dart';
import 'transcript_import.dart';
import 'generated_panel.dart';
import '../ai/note_agent.dart';
import '../ai/study_plans_api.dart';
import '../ai/note_knowledge.dart';
import '../ai/search_passages.dart';
import '../export/note_markdown.dart';
import '../ai/note_lookup.dart';
import '../extensions/shared_api.dart';
import '../features/feature.dart';
import '../features/toolbar_profiles.dart';
import '../data/tag_repository.dart';
import '../data/task_repository.dart';
import '../sync/calendar_access.dart';
import '../history/note_history.dart';
import '../ink/ink_clusters.dart';
import '../ink/math_marks.dart' show MathMark;
import '../ink/ink_prefetcher.dart';
import '../ink/ink_recognizer.dart';
import '../ink/fast_ink.dart';
import '../ink/ink_predictor.dart';
import '../ink/ink_spelling.dart';
import '../data/ink_read.dart' show sameInkReader;
import '../ink/note_ink_reader.dart';
import '../block_editor/block_editor.dart';
import '../l10n/dates.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import '../lock/note_lock_service.dart';
import '../markdown/markdown_table.dart';
import '../markdown/markdown_formatting.dart';
import '../markdown/writing_shortcuts.dart';
import '../markdown/markdown_view.dart';
import '../models/arrange.dart';
import '../models/authorship.dart';
import '../models/bezier.dart';
import '../models/brush.dart';
import '../models/canvas_models.dart';
import '../models/gradient.dart';
import '../models/stroke_cut.dart';
import '../models/canvas_view.dart';
import '../models/collage.dart';
import '../models/free_transform.dart';
import '../models/ink_link.dart';
import 'audio_controller.dart';
import 'collab_editor_controller.dart';
import 'document_layout_controller.dart';
import 'editor_save_controller.dart';
import 'ink_reader_controller.dart';
import 'layer_controller.dart';
import 'pdf_edit_controller.dart';
import 'zoom_box_controller.dart';
import 'package:flutter/rendering.dart' show BoxHitTestResult, RenderProxyBox;
import 'selection_controller.dart';
import 'text_box_controller.dart';
import 'text_chain.dart';
import 'page_view_controller.dart';
import 'panel_controller.dart';
import 'tool_controller.dart';
import '../models/region_fill.dart';
import '../models/connector.dart';
import '../images/picture_edit.dart';
import '../models/align_snap.dart';
import '../models/guides.dart';
import '../models/image_item.dart';
import '../models/layers.dart';
import 'layers_dialog.dart';
import 'palette_dialog.dart';
import 'picture_edit_dialog.dart';
import '../models/page_background.dart';
import '../models/page_format.dart';
import '../models/pdf_models.dart';
import '../editor/rich_text_controller.dart';
import '../editor/text_box_editing.dart';
import '../models/rich_text.dart';
import '../models/shape_ops.dart';
import '../models/shapes.dart';
import '../models/shape_snap.dart';
import '../models/stabilizer.dart';
import '../models/symmetry.dart';
import '../models/straighten.dart';
import '../models/undo_stack.dart';
import '../painters/canvas_painters.dart';
import '../painters/onion_skin.dart';
import '../painters/align_lines_painter.dart';
import '../painters/guides_painter.dart';
import '../painters/symmetry_painter.dart';
import '../pdf/page_jobs.dart';
import '../pdf/pdf_page_loader.dart';
import '../images/subject_service.dart';
import '../scan/ocr_service.dart';
import '../search/ink_indexer.dart';
import '../search/search_query.dart';
import '../speech/mic_recorder.dart';
import '../speech/read_aloud.dart';
import '../speech/speakable_text.dart';
import '../speech/speech_to_text.dart';
import '../spelling/spell_menu.dart';
import '../spelling/spell_service.dart';
import '../style/motion.dart';
import '../style/color_names.dart';
import '../shortcuts/shortcut_action.dart';
import '../shortcuts/shortcut_service.dart';
import '../style/stylus_settings.dart';
import 'page_arrange_dialog.dart';
import 'assistant_panel.dart';
import 'unread_ink_line.dart';
import 'collab_ui.dart';
import 'color_wheel_dialog.dart';
import 'document_sheet.dart';
import 'document_sheets.dart';
import '../app_services.dart';
import '../navigation_requests.dart';
import '../review/quiz.dart';
import '../review/quiz_generate.dart' show QuizModel;
import '../review/vocabulary.dart';
import '../review/focus.dart';
import 'focus_widgets.dart';
import '../review/mastery_repository.dart' show MasteryEntry, MasteryRepository;
import '../review/study_planner.dart' show StudyPlanner;
import '../review/mastery_service.dart' show MasteryService;
import '../margin/margin_cards.dart';
import '../margin/margin_marks.dart';
import '../ai/work_check.dart';
import '../margin/margin_overlay.dart';
import '../margin/margin_prefs.dart';
import '../margin/margin_read.dart';
import '../margin/margin_question.dart';
import '../margin/margin_changed.dart';
import '../widgets/shown_ink_text.dart';
import '../ink/question_mark.dart';
import '../margin/margin_echo_recall.dart';
import '../markdown/live_markdown.dart';
import '../style/tool_columns.dart';
import '../style/zoomed_selection.dart';
import 'page_list.dart';
import '../markdown/document_images.dart';
import 'element_drag_detector.dart';
import 'image_item_widget.dart';
import 'lookup_panel.dart';
import 'margin_ruler.dart';
import 'note_ai_sheet.dart';
import 'board_controller.dart';
import 'page_scrollbar.dart';
import 'plot_dialog.dart';
import 'shape_style_dialog.dart';
import 'speech_recorder.dart';
import 'table_editor.dart';
import 'onnx_places.dart';
import 'text_box_style_dialog.dart';
import '../style/platform_dialog.dart';
import 'what_ai_read.dart';
import '../data/cited_places_repository.dart';
import '../data/learning_repository.dart';
import '../margin/margin_said.dart';
import '../transcript/said_around.dart';
import '../margin/margin_used.dart';
import 'sources_made.dart';
import '../style/touch_size.dart';
import '../style/platform_look.dart';
import '../widgets/paper.dart';
import '../widgets/overflow_strip.dart';
import '../widgets/pen_tip.dart';
import 'review_bar.dart';

import '../editor/canvas_arrange_ops.dart' hide boundsOfPoints;
import '../editor/drawing_tools_controller.dart';
export '../editor/drawing_tools_controller.dart' show exportStudyTapeSetting, measuredBoxHeight;
import 'editor/editor_chrome_widgets.dart';
export 'editor/editor_chrome_widgets.dart' show ClipboardContent, readSystemClipboard;
import 'editor/editor_export_coordinator.dart';
import 'editor/editor_ink_features.dart';
import '../editor/editor_document_session.dart';
import 'editor/editor_math_coordinator.dart';
import 'editor/editor_media_coordinator.dart';
import 'editor/editor_panel_actions.dart';
import 'editor/editor_reference_coordinator.dart';
import 'editor/editor_semantics_coordinator.dart';
import 'editor/editor_study_tools.dart';
import 'editor/editor_text_chain_coordinator.dart';
part 'editor_selection.dart';
part 'editor_comments.dart';
part 'editor_assistant.dart';
part 'editor_margin.dart';
part 'editor_margin_places.dart';
part 'editor_origin.dart';
part 'editor_zoom.dart';
part 'editor_images.dart';
part 'editor_undo.dart';
part 'editor_pages.dart';
part 'editor_draw_bar.dart';
part 'editor_layers.dart';
part 'editor_coach.dart';
part 'editor_pdf_pages.dart';
part 'editor_pdf_edit.dart';
part 'editor_agent_changes.dart';
part 'editor_text_boxes.dart';
part 'editor_shortcuts.dart';
part 'editor_page_tile.dart';
part 'editor_collab.dart';
part 'editor_keyboard.dart';
part 'editor_extensions.dart';
part 'editor_find.dart';
part 'editor_connectors.dart';
part 'editor_layout.dart';
part 'editor_toolbar.dart';
part 'editor_canvas.dart';
part 'editor_pen_tool.dart';
part 'editor_zoom_box.dart';
part 'editor_free_transform.dart';
part 'editor_selection_actions.dart';
part 'editor_selection_card.dart';

// Forwarding typedef kept until Wave 4C moves editor_text_boxes.dart.
typedef _MenuOn = EditorMenuOn;

const double _bannerHeight = 190;

const double documentMargin = 56.0;
const int _maxCustomColors = 12;

const double _highlighterOpacity = highlighterOpacity;
/// Whether at least half of [rect] is inside the lasso [shape].
bool _rectMostlyInside(Rect rect, List<Offset> shape) {
  if (shape.length < 3) return false;
  var inside = 0;
  const n = 6;
  for (var i = 0; i < n; i++) {
    for (var j = 0; j < n; j++) {
      final p = Offset(rect.left + rect.width * (i + 0.5) / n, rect.top + rect.height * (j + 0.5) / n);
      if (pointInPolygon(p, shape)) inside++;
    }
  }
  return inside * 2 >= n * n;
}

/// Wide windows get a panel beside the note, narrow ones a page over it.
const _sidePanelFrom = PanelController.sidePanelFrom;


/// Pages read ahead of the scrolling (and a couple behind): the list itself
/// only builds what is nearly on screen, which is too late on a slow PDF.
const _pagesAhead = 5, _pagesBehind = 2;

bool _looksLikePng(Uint8List b) => b.length > 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47;

const double _minBoxWidth = 100;

/// The editor of a note: pages (blank, a PDF, or written text) with pen, shapes, text boxes, images, comments and the assistant.
/// Its parts are split over the `editor_*.dart` files (they share this state).
class FixedPageNoteEditor extends StatefulWidget {
  final String noteId;
  final NoteRepository repository;

  /// Reads handwriting (the lasso's "convert to text"); null where unavailable.
  final InkRecognizer? handwriting;

  /// Reads formulas as LaTeX; null where unavailable.
  final InkRecognizer? math;

  /// How a looked-up web page is shown (a web view; the tests pass a stand-in).
  final WebPageBuilder? webPage;

  /// Opens the address of a link of an imported PDF (true if it was opened); null: the system does.
  final Future<bool> Function(Uri url)? openUrl;

  /// Opens another note, when a link to it is tapped.
  final ValueChanged<String>? onOpenNote;

  /// Called when a PDF has been imported into the note.
  final VoidCallback? onPdfImported;

  /// Writes summaries of highlighted text (the AI providers); null where unavailable.
  final AiService? ai;

  /// What the notes say, read with the sentence model: the assistant finds passages of this note with it that say what was asked in
  /// other words. Null: the words alone find them.
  final NoteKnowledge? knowledge;

  /// Saving the note as a file; null hides the button.
  final NoteFileService? noteFiles;

  /// Live sessions with others; null hides the button.
  final CollabService? collab;

  /// Publishing the note as a web page; null leaves it out of the Share sheet.
  final NotePublisher? publisher;

  /// Earlier versions of the note; null hides the button.
  final NoteHistory? history;

  /// The tags of notes; the assistant gives a note tags through it. Null: it cannot.
  final TagRepository? tags;

  /// The tasks; the assistant lists, changes and ticks them off through it. Null: it cannot.
  final TaskRepository? tasks;

  /// The calendars; the assistant looks at their events and adds events through it. Null: it cannot.
  final CalendarAccess? calendar;

  /// Looks whether a newer copy of the note is in the cloud folder and takes it in if so (the callback is asked for permission at
  /// the moment the note would be replaced); true if it was. Null: the notes are not synced through a cloud folder.
  final Future<bool> Function(String noteId, bool Function() allow)? pullLatest;

  /// Which tools are on; null: all of them.
  final FeatureSettings? features;

  /// The spelling dictionaries; null: no spell checking.
  final SpellService? spell;

  /// The extensions: their tools are in the menu of selected text; null: none.
  final ExtensionService? extensions;

  /// Reads the text in pictures (the scanner and "read text from a picture"); null: scanning still works, reading does not.
  final OcrService? ocr;

  /// Finds the subject of a picture, to take its background out; null: only a colour can be taken out.
  final SubjectService? subject;

  /// How the pen is used (pressure, its button, fingers); null: the usual.
  final StylusSettings? stylus;

  /// Which keys do what in the editor; null: the default shortcuts.
  final ShortcutService? shortcuts;

  /// Locking the note; null hides the button.
  final NoteLockService? locks;

  /// Asks the screen to leave this note (it was locked and must be put away).
  final VoidCallback? onLeave;

  /// Opens another note beside this one (a split view); null hides the button.
  final ValueChanged<String>? onOpenBeside;

  /// Whether the second note would go below this one (a tall narrow window) and not beside it: the button's icon and tooltip say so.
  final bool splitBelow;

  /// Set on the note that is shown beside another: closes it (the split view ends).
  final VoidCallback? onCloseSplit;

  /// Whether this is the note that the keyboard shortcuts are for, when two notes are shown; null: it is the only one.
  final bool Function()? paneActive;

  /// A search to open the note with (from the search of all notes), and the page to start at.
  final SearchQuery? initialFind;
  final int initialPage;

  /// Adds a task (with a day) to the calendar, for the tasks the AI finds in the note; null: not offered.
  final Future<void> Function(String title, DateTime? due)? onAddTask;

  /// Reads text out loud; null: not offered.
  final ReadAloud? readAloud;

  /// Writes down what is said, for dictating into the note; null: not offered.
  final SpeechToText? speech;

  /// Flashcards kept for spaced repetition; null: not offered.
  final CardRepository? cards;

  /// What quizzes showed of what is known (a mistake in maths that needed the corrected line is kept in it); null: nothing is kept.
  final MasteryRepository? masteryLog;

  /// What is known of each place of the notes, for the recall marks in the margin; null: no recall marks.
  final MasteryService? mastery;

  /// What the tutor is told of the person (made once for the app); null: it is told nothing and starts from the page alone.
  final StudentContextSource? student;

  /// What the assistant's tools make study material with; null: it has none.
  final StudyMakers? makers;

  /// Opens the recall of the Learning hub; null: there is no way there.
  final VoidCallback? onOpenLearning;

  /// The study plans, to say when slides that were replaced belong to one; null: nothing is said.
  final StudyPlanner? planner;

  /// The bookmarked pages and the notes that link here (the Outline in the top bar); null: not offered.
  final BookmarkRepository? bookmarks;
  final LinkRepository? links;

  /// "Remind me" about this note (a bell in the top bar); null: not offered.
  final ReminderService? reminders;

  /// Sound kept with the note (the Sound button in the top bar, "keep the sound" when dictating); null: not offered.
  final AudioRepository? audio;

  /// Writes the recordings of the note down; null: not offered.
  final RecordingTranscription? transcription;

  /// Makes the player for the sounds of the note; null: the one of this system.
  final SoundPlayer Function()? soundPlayer;

  /// Told when the pen's side button is pressed and is set to run a trigger (1 to 3, see `AutomationEvent.triggerPressed`); null: nothing.
  final void Function(int trigger)? onTrigger;

  /// Makes the microphone for recording while writing (the lecture button); null: the one of this system.
  final MicRecorder Function()? lectureMic;

  /// Where a lecture note's recording is offered from (see `AtRecordingOffer`); null: never.
  final NavigationRequests? navigation;

  /// Opens another note at a page (zero-based); without it [onOpenNote] is used and the page is ignored.
  final void Function(String noteId, int? page)? onOpenNoteAt;

  /// Opens another note at a passage an answer cites, lit up ([correct]: and asks what its handwriting says).
  final void Function(String noteId, int? page, {String? quote, bool correct})? onOpenCited;

  /// Opens another note and plays a moment of one of its recordings.
  final void Function(String noteId, String audioId, int ms)? onOpenMoment;

  /// How long the writing has to be left alone before it is read ahead of time.
  final Duration inkIdle;

  /// Reads what is on the clipboard when the person pastes (the tests pass a stand-in).
  final Future<ClipboardContent> Function()? readClipboard;

  /// Who is using this device, for what the person adds to the note; null (tests): nobody in particular.
  final Authorship? authorship;

  const FixedPageNoteEditor({
    super.key,
    required this.noteId,
    required this.repository,
    this.handwriting,
    this.math,
    this.webPage,
    this.openUrl,
    this.onOpenNote,
    this.onPdfImported,
    this.ai,
    this.knowledge,
    this.noteFiles,
    this.publisher,
    this.collab,
    this.history,
    this.tags,
    this.tasks,
    this.calendar,
    this.pullLatest,
    this.features,
    this.spell,
    this.extensions,
    this.ocr,
    this.authorship,
    this.subject,
    this.stylus,
    this.shortcuts,
    this.locks,
    this.planner,
    this.onLeave,
    this.onOpenBeside,
    this.splitBelow = false,
    this.onCloseSplit,
    this.paneActive,
    this.initialFind,
    this.initialPage = 0,
    this.onAddTask,
    this.readAloud,
    this.speech,
    this.cards,
    this.masteryLog,
    this.student, this.makers,
    this.onOpenLearning,
    this.mastery,
    this.bookmarks,
    this.links,
    this.reminders,
    this.audio,
    this.transcription,
    this.soundPlayer,
    this.lectureMic,
    this.navigation,
    this.onTrigger,
    this.onOpenNoteAt,
    this.onOpenCited,
    this.onOpenMoment,
    this.inkIdle = const Duration(milliseconds: 2500),
    this.readClipboard,
  });

  @override
  State<FixedPageNoteEditor> createState() => _FixedPageNoteEditorState();
}

class _FixedPageNoteEditorState extends State<FixedPageNoteEditor> with WidgetsBindingObserver implements NoteEditorHandle, StoreRefreshable, InkPreparer, TitleSetter, ImageExporter, PdfExportStarter, AgentEditable, CardOfferOnLeave, ActiveFileReporter {
  /// Who adds what in this note (see [FixedPageNoteEditor.authorship]).
  late final Authorship _authorship = widget.authorship ?? Authorship();

  /// Reads the writing of the note in the background: ahead of time, line by line for the maths check, and for the search (see
  /// `editor/editor_ink_features.dart`).
  late final NoteInkReader _reader = NoteInkReader(
    noteId: widget.noteId,
    handwriting: widget.handwriting,
    math: widget.math,
    idle: widget.inkIdle,
    strokes: () => _strokesPerPage,
    visiblePage: () => _visiblePage().$1,
    isQuiet: _inkFeatures.inkQuiet,
    isOpen: () => mounted,
    isLocked: () => _lockMode != LockMode.none,
    ready: () => _ready.future,
    // (read behind the writing when the search wants it, and also when the exported PDFs carry the text: the export then finds it read)
    indexWanted: () async =>
        _inSettings(Feature.handwriting) &&
        widget.handwriting != null &&
        (await widget.repository.settings.get(inkIndexSetting) != '0' || await widget.repository.settings.get(pdfInkTextSetting) != '0' || _inkFeatures.spellInkOn),
    saveIndex: (noteId, read, alive) => _saveCtrl.enqueue(() async {
      await widget.repository.text.saveInkText(noteId, read, alive);
      if (noteId == widget.noteId) await _refreshDbStamp();
    }),
    saveReads: (id, reads) => widget.repository.text.saveInkReads(id, reads, reader: _reader.readerTag),
    loadSaved: (id) async {
      // (what another reader made, before a new adapter was trained or the old one removed, is not taken: it is read again when needed;
      // the person's corrections stay, they are theirs and not the reader's)
      final tag = await widget.handwriting?.readerTag() ?? '';
      final texts = [for (final t in await widget.repository.text.inkTexts(id)) if (t.corrected || sameInkReader(t.reader, tag)) t];
      return (
        texts: {for (final t in texts) t.key: t.text},
        unsure: {for (final t in texts) if (t.unsure.isNotEmpty) t.key: t.unsure},
        reads: await widget.repository.text.inkReads(id, reader: tag),
      );
    },
    loadCorrected: (id) async => {for (final t in await widget.repository.text.inkTexts(id)) if (t.corrected) t.key: t.ids},
    onProgress: _inkFeatures.inkProgressed,
    // (in a live session the host reads and tells the guests; a guest reads for itself only while it has no host to read for it)
    readsHere: _inkReadsHere,
    // (the maths check of a guest reads nothing either: the host reads by lines for it, unless it cannot read formulas)
    checkReadsHere: () => _inkReadsHere() || !(_live?.hostReadsMaths ?? false),
    othersCheck: () => _live?.othersCheckMaths ?? false,
    share: (r) => _live?.announceReadings(r),
    shareFix: (r) => _live?.sendReadingFix(r),
  );

  /// Whether the writing of this note is read here in the background (false for a guest that has a host).
  bool _inkReadsHere() => _live?.readsInk ?? true;

  /// Who reads what as it was last seen (to see when that changes: a host that left, a guest that was left by its host, a guest that
  /// switched its maths check on, a host that can or cannot read formulas).
  (bool, bool, bool) get _inkWasReadingHere => _collab.readingHere;
  set _inkWasReadingHere((bool, bool, bool) v) => _collab.readingHere = v;

  /// What is shown of the handwriting reader's work: the marks of the maths check, the underlines of misspelled words and the timers
  /// and flags that bring them up to date (see [InkReaderController]).
  final _inkView = InkReaderController();
  Map<String, List<InkMisspelling>> get _inkSpellByBlock => _inkView.spellByBlock;
  bool get _inkChipHidden => _inkView.chipHidden;
  int get _inkSeen => _inkView.seen;
  set _inkSeen(int v) => _inkView.seen = v;

  /// What the page tiles listen to besides the selection: the layers and what is shown of the readings.
  late final Listenable _tileExtras = Listenable.merge([_lay, _inkView]);

  /// The dictionaries changed (a word added, a language on or off): every block is checked again. A method of the state, not of an
  /// extension, so that it is the same listener when it is taken off again.
  void _inkDictionaryChanged() {
    _inkSpellByBlock.clear();
    _inkFeatures.refreshInkSpelling();
    if (mounted) setState(() {}); // (the marks of right words come and go with the setting)
  }

  @override
  Future<String> prepareInk({required bool text, required bool math}) => _reader.prepare(text: text, math: math);

  /// Whether a tool is on in the settings (all are when the person was never asked).
  bool _inSettings(Feature f) => widget.features?.on(f) ?? true;

  /// Whether a tool is on here: on in the settings, and used by the toolbar profile in use. A profile only ever leaves out tools
  /// of the settings; a tool that is off there is off in every profile.
  bool _on(Feature f) => _inSettings(f) && (_toolbarProfiles.where((p) => p.id == _activeToolbarProfile).firstOrNull?.tools.contains(f) ?? true);

  final Completer<void> _ready = Completer<void>();

  late final _exports = EditorExportCoordinator(_ExportHost(this));
  late final _studyTools = EditorStudyTools(_StudyHost(this));
  late final _math = EditorMathCoordinator(_MathHost(this));
  late final _refs = EditorReferenceCoordinator(_ReferenceHost(this));
  late final _panelActions = EditorPanelActions(_PanelActionsHost(this));
  late final _inkFeatures = EditorInkFeatures(_InkFeaturesHost(this));
  late final _media = EditorMediaCoordinator(_MediaHost(this));
  late final _semantics = EditorSemanticsCoordinator(_SemanticsHost(this));
  late final _textChains = EditorTextChainCoordinator(_TextChainHost(this));

  // Forwarding shims for extracted coordinators.
  Widget _pageSemanticsLayer(int pageIndex, double pageHeight) => _semantics.pageSemanticsLayer(pageIndex, pageHeight);
  bool _mayChain(TextBoxWidgetModel box) => _textChains.mayChain(box);
  bool _isLastFrame(TextBoxWidgetModel box) => _textChains.isLastFrame(box);
  Future<void> _continueOnNextPage(TextBoxWidgetModel box, {bool fill = false, double overshoot = 0}) => _textChains.continueOnNextPage(box, fill: fill, overshoot: overshoot);
  void _splitIfPastPageEnd(TextBoxWidgetModel box) => _textChains.splitIfPastPageEnd(box);
  bool _deleteChainFrame(TextBoxWidgetModel box) => _textChains.deleteChainFrame(box);
  void _caretToFrame(TextBoxWidgetModel frame, int offset) => _textChains.caretToFrame(frame, offset);

  // Forwarding shims kept until Wave 4C moves editor_text_boxes.dart.
  bool get _isBoard => _panelActions.isBoard;
  Widget? _boardCardBody(TextBoxWidgetModel box, bool isSelected) => _panelActions.boardCardBody(box, isSelected);
  Future<void> _editCitation(TextEditingController controller, MdRun run) => _refs.editCitation(controller, run);
  void _echoesSoon(String Function() text) => _refs.echoesSoon(text);
  Future<void> _openLink(String target) => _refs.openLink(target);
  Widget _calculateMenu(EditorMenuOn state, TextEditingController controller) => _refs.calculateMenu(state, controller);
  void _applyState(VoidCallback fn) => setState(fn);
  String? get _exportTo => _exports.exportTo;
  set _exportError(String? v) => _exports.exportError = v;
  Set<String> _commentBoxIds() => _exports.commentBoxIds();
  Future<Uint8List> _picturePage(int i, ImagePreset preset, {required bool seeThrough, String? only, double? across, Rect? area}) =>
      _exports.renderPicturePage(i, preset, seeThrough: seeThrough, only: only, across: across, area: area);
  Future<String?> _exportPdf({String? to, void Function()? prepared, List<int>? onlyPages, bool? handwritingText, String? name, void Function()? saved}) =>
      _exports.exportPdf(to: to, prepared: prepared, onlyPages: onlyPages, handwritingText: handwritingText, name: name, saved: saved);
  Widget _exportButton() => _exports.exportButton();
  Widget? _shareButton() => _exports.shareButton();

  @override
  Future<void> get ready => _ready.future;

  /// Done once the look for a newer copy in the cloud folder is over (see [_lookForNewerCopy]).
  final Completer<void> _looked = Completer<void>();

  /// The note is loaded and, as far as can be known soon, the newest copy: a session started here starts from that. A session on the
  /// screen keeps a newer copy from replacing the note, and the folder may be slow or out of reach, so this waits a little at most.
  Future<void> _upToDate() async {
    await ready;
    await _looked.future.timeout(const Duration(seconds: 10), onTimeout: () {});
  }

  @override
  String get noteTitle => _titleController.text.trim();

  @override
  Future<void> saveNow() => _saveNow();

  @override
  ExtensionApi get agentApi => _EditorAgentApi(this);

  @override
  Future<void> agentSetDocument(String text) => _aiWrite(() async => _agentEdit(() {
        if (!_isBlank || _infinite) throw ExtensionError('This note has no written document: it is a PDF or an infinite canvas.');
        _documentController.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
      }));

  @override
  void setNoteTitle(String title) {
    if (!mounted) return;
    setState(() => _titleController.text = title); // (a change like any other: it is saved a moment later)
  }

  @override
  Future<List<String>> pdfTextLines() async {
    await ready;
    final doc = _pdfDocument;
    if (doc == null) return const [];
    final lines = <String>[];
    // a long document is read from its start: dates are mostly up front
    for (var i = 0; i < doc.pages.length && i < 200 && mounted && identical(doc, _pdfDocument); i++) {
      try {
        final text = await doc.pages[i].loadStructuredText();
        final page = linesOf(text.fragments.map((f) => PdfFragment(f.text, [for (final r in f.charRects) r.toRect(page: doc.pages[i])])));
        lines.addAll(page.map((l) => l.text));
      } catch (e) {
        debugPrint('reading the text of page $i failed: $e');
      }
    }
    return lines;
  }

  /// Makes a picture (PNG) of every page in the size of [preset] and saves them in the folder [dir], named after the note (and the
  /// page when there are several). Says what it did.
  @override
  Future<String> exportImagesInto(String dir, ImagePreset preset) => _exports.exportImagesInto(dir, preset);

  /// Makes pictures of the pages in the size of [preset] and saves them at [path] (a PNG for one page, else a ZIP of them); null, or
  /// what went wrong.
  Future<String?> exportImagesTo(String path, {ImagePreset preset = ImagePreset.web, bool allPages = false, bool seeThrough = false}) =>
      _exports.exportImagesTo(path, preset: preset, allPages: allPages, seeThrough: seeThrough);

  /// Saves the whole note as Markdown at [path] (a ZIP when it has pictures); null, or what went wrong.
  Future<String?> exportMarkdownTo(String path) => _exports.exportMarkdownTo(path);

  /// Saves the page as an OpenRaster file with layers at [path] (a ZIP of them for several pages); null, or what went wrong.
  Future<String?> exportOraTo(String path, {bool allPages = false, bool seeThrough = false, ImagePreset preset = ImagePreset.web}) =>
      _exports.exportOraTo(path, allPages: allPages, seeThrough: seeThrough, preset: preset);

  /// Saves the pages as SVG at [path] (an SVG for one page, else a ZIP of them); null, or what went wrong.
  Future<String?> exportSvgTo(String path, {bool allPages = false, bool seeThrough = false}) =>
      _exports.exportSvgTo(path, allPages: allPages, seeThrough: seeThrough);

  @override
  Future<String?> exportPdfTo(String path) => _exports.exportPdfTo(path);

  @override
  Future<Future<String?>> startPdfExport(String path) => _exports.startPdfExport(path);


  /// Banner at the top of the note (a copy of a picture in the app's storage).
  String? _themeImage;

  /// The folder's banner, shown while the note has none of its own.
  String? _folderThemeImage;
  String? get _bannerImage => _themeImage ?? _folderThemeImage;


  /// Distance from the top of the scrolling content to the first page: the
  /// banner (it scrolls away with the pages) and a gap.
  double get _bannerExtent =>
      (_bannerImage == null ? 0 : _bannerHeight) + 16; // + the gap above page 1

  PageFormat _pageFormat = PageFormat.a4;
  bool _landscape = false;

  /// The width of a page in the page space: the size of the paper of the blank notebook (an A4 sheet is 800 across, an A5 one
  /// narrower, an A3 one wider), and always 800 for the pages of an imported PDF, which are fitted to it.
  /// An infinite canvas has one page, the whole surface ([canvasExtent] across), shown through a window that is moved and zoomed
  /// (editor_canvas.dart) instead of pages that scroll.
  double get _paperWidth => _infinite
      ? canvasExtent
      : (_pdfFilePath != null ? basePageWidth : (_pageless ? _pagelessWidth : _pageFormat.widthUnits(landscape: _landscape)));

  /// The pageless paper ([PageFormat.pageless]): no sheets, as wide as the window (minus the room kept for comments).
  double get _pagelessHeight => _viewportH - _rulerExtent - 24;
  bool get _pageless => _pageFormat.isPageless && _pdfFilePath == null;
  double get _pagelessWidth {
    final room = _pageRoom;
    return math.max(320.0, (_viewportW - room.left - room.right).floorToDouble());
  }

  /// Height of a page of the blank notebook (and a placeholder until a PDF
  /// page's real size is known).
  double get basePageHeight => _infinite ? canvasExtent : (_pageless ? math.max(320.0, _pagelessHeight) : _paperWidth * _pageFormat.aspect(landscape: _landscape));

  /// Real displayed height per page: a PDF page is [basePageWidth] wide
  /// and keeps the aspect ratio of the original PDF page.
  final Map<int, double> _pageHeights = {};

  double _heightOf(int pageIndex) {
    if (_isDocumentPage(pageIndex)) {
      return math.max(
        basePageHeight,
        _documentContentHeight + _marginTop + _marginBottom,
      );
    }
    return _pageHeights[pageIndex] ?? basePageHeight;
  }

  /// The page that carries the written document (see [_documentAt]).
  bool _isDocumentPage(int pageIndex) => _hasDocument && pageIndex == _documentAt;

  /// The space between the sheets a long written document is shown on (the same as between pages).
  static const double _sheetGap = 24;

  /// How tall page [pageIndex] is on screen. A written document that is longer than a page is shown as the sheets it is, a gap between
  /// each (while it is written, `DocumentSheet` has them); any other page is [_heightOf].
  double _shownPageHeight(int pageIndex) {
    if (_isDocumentPage(pageIndex) && _sheetsOfDocument > 1) return _sheetsOfDocument * basePageHeight + (_sheetsOfDocument - 1) * _sheetGap;
    return _heightOf(pageIndex);
  }

  /// How many sheets the written document is on while it is written, as `DocumentSheet` has it.
  int get _writtenSheets => _docLayout.writtenSheets;
  set _writtenSheets(int v) => _docLayout.writtenSheets = v;
  final GlobalKey<BlockEditorState> _documentEditor = GlobalKey();

  /// Takes the screen to the place [at] of the written document.
  void _jumpToText(int at) {
    final writing = _documentEditor.currentState;
    writing != null ? writing.goTo(at) : _readHeading(at);
  }

  /// How many sheets the written document is on as it is shown now.
  int get _sheetsOfDocument => !_hasDocument || _pageless ? 1 : (_mode == CanvasInteractionMode.document ? _writtenSheets : _documentSheets);

  /// How many stops the scrollbar has: what is a page to the reader, so each sheet of the written document and each other page.
  int get _scrollStops => _pageCount + _sheetsOfDocument - 1;

  /// Scrolls to stop [stop] of the scrollbar.
  void _jumpToStop(int stop) {
    final (page, sheet) = _stopAt(stop);
    if (sheet == null || sheet == 0 || !_pageScroll.hasClients) return _jumpToPage(page);
    _pageScroll.jumpTo((_pageTop(page) + _rulerExtent + sheet * (basePageHeight + _sheetGap) * _pageScale).clamp(0.0, _pageScroll.position.maxScrollExtent));
  }

  /// The page stop [stop] of the scrollbar is on, and which sheet of the written document it is when it is one (null: a page).
  (int, int?) _stopAt(int stop) => _docLayout.stopAt(stop, documentAt: _hasDocument ? _documentAt : null, sheets: _sheetsOfDocument);

  /// The stop of the scrollbar for [page] (its first sheet, for the page of the written document), and [sheet] of the document's.
  int _stopOf(int page, [int sheet = 0]) => _docLayout.stopOf(page, sheet, documentAt: _hasDocument ? _documentAt : null, sheets: _sheetsOfDocument);

  /// How far the pages scroll at the zoom there is now, which the list may not have been laid out for yet (once it is, it says the same).
  double _scrollReach() => math.max(0.0, _pageTop(_pageCount) + 16 - (_pageScroll.hasClients ? _pageScroll.position.viewportDimension : 0.0));

  /// Where [y], a distance down the text of the written document, is on page 1 as it is laid out (below the sheets before it).
  double _documentY(double y) => _documentSheets <= 1 ? y : _docLayout.documentY(y, basePageHeight: basePageHeight, sheetGap: _sheetGap);

  /// The entry of the table of contents for the heading at [at] in the written document, tapped while it is only read: the screen goes
  /// there. Where the heading is comes from the piece it is in once that is laid out (a piece begins where the one before it ended, a
  /// line break after); until then, from how far down the text it is.
  void _readHeading(int at) {
    final length = _documentController.text.length;
    if (length == 0) return;
    _scrollTo(_documentAt ?? 0, _documentY(_readTextY(at) ?? _documentContentHeight * at / length));
  }

  /// The pieces the written document is shown in while it is read, each with where its text begins and how far down the text it is; empty
  /// until they are laid out. Kept until the text or its layout is another.
  List<(int, RenderParagraph, double)> _readParagraphs() {
    final context = _documentMeasureKey.currentContext, box = context?.findRenderObject();
    if (context == null || box is! RenderBox || !box.hasSize) return const [];
    final signature = Object.hash(identityHashCode(_documentController.text), box, box.size, identityHashCode(_docBreaks), _readPieces.shown.length, _readPieces.working);
    if (signature == _readParagraphsOf && _readParagraphsKept.every((p) => p.$2.attached)) return _readParagraphsKept;
    final paragraphs = <int, RenderParagraph>{};
    void look(Element e) {
      if (e.widget.key case LivePieceKey(:final value,) when e.renderObject is RenderParagraph) paragraphs[value] = e.renderObject as RenderParagraph;
      e.visitChildren(look);
    }

    (context as Element).visitChildren(look);
    final out = <(int, RenderParagraph, double)>[];
    var from = 0;
    for (final i in paragraphs.keys.toList()..sort()) {
      final paragraph = paragraphs[i]!;
      if (!paragraph.hasSize) return const [];
      out.add((from, paragraph, paragraph.localToGlobal(Offset.zero, ancestor: box).dy));
      from += paragraph.text.toPlainText(includeSemanticsLabels: false).length + 1;
    }
    _readParagraphsOf = signature;
    return _readParagraphsKept = out;
  }

  int _readParagraphsOf = 0;
  List<(int, RenderParagraph, double)> _readParagraphsKept = const [];

  /// How far down the text the place [at] is, as the document is shown while it is read; null: not laid out.
  double? _readTextY(int at) {
    final pieces = _readParagraphs();
    if (pieces.isEmpty) return null;
    final (from, paragraph, top) = pieces.lastWhere((p) => p.$1 <= at, orElse: () => pieces.first);
    final length = paragraph.text.toPlainText(includeSemanticsLabels: false).length;
    return top + paragraph.getOffsetForCaret(TextPosition(offset: (at - from).clamp(0, length)), Rect.zero).dy;
  }

  /// How many sheets the written document is shown on.
  int get _documentSheets => _mode == CanvasInteractionMode.document || _pageless ? 1 : _docBreaks.length + 1;

  /// How far from the left of the page the part on screen starts (a page is always seen from its left edge).
  double get _visibleLeft => _infinite ? _viewCorner.dx : 0.0;

  /// How much of the list page [index] takes up at [scale]: the ruler above it, the page, and the gap below it.
  double _pageExtent(int index, double scale) => _rulerExtent + (_shownPageHeight(index) + 24) * scale;

  /// Distance from the top of the list to the top of page [index].
  double _pageTop(int index) {
    final scale = _pageScale;
    var top = _bannerExtent;
    for (var i = 0; i < index; i++) {
      top += _pageExtent(i, scale);
    }
    return top;
  }

  /// The page that is at [y] down the list, and how far down it, in units of the page.
  (int, double) _placeInPages(double y) {
    final scale = _pageScale;
    var top = _bannerExtent;
    for (var i = 0; i < _pageCount - 1; i++) {
      final next = top + _pageExtent(i, scale);
      if (y < next) return (i, (y - top - _rulerExtent) / scale);
      top = next;
    }
    return (math.max(0, _pageCount - 1), (y - top - _rulerExtent) / scale);
  }

  void _jumpToPage(int index) {
    if (_infinite) return _fitCanvas();
    if (!_pageScroll.hasClients) return;
    _pageScroll.jumpTo(
      (index == 0 ? 0.0 : _pageTop(index)).clamp(
        0.0,
        _pageScroll.position.maxScrollExtent,
      ),
    );
  }


  /// Written-document layout, margins, measurement cache, and sheet pagination (see [DocumentLayoutController]).
  final _docLayout = DocumentLayoutController(
    marginLeft: documentMargin,
    marginRight: documentMargin,
    marginTop: documentMargin,
    marginBottom: documentMargin,
  );
  double get _marginLeft => _docLayout.marginLeft;
  set _marginLeft(double v) => _docLayout.marginLeft = v;
  double get _marginRight => _docLayout.marginRight;
  set _marginRight(double v) => _docLayout.marginRight = v;
  double get _marginTop => _docLayout.marginTop;
  set _marginTop(double v) => _docLayout.marginTop = v;
  double get _marginBottom => _docLayout.marginBottom;
  set _marginBottom(double v) => _docLayout.marginBottom = v;
  GlobalKey get _documentMeasureKey => _docLayout.measureKey;
  double get _documentContentHeight => _docLayout.contentHeight;
  set _documentContentHeight(double v) => _docLayout.contentHeight = v;

  /// Where the sheets of the written document end, down from the top of its text: each at the end of a line (or at a page break), a
  /// sheet's height without its margins after the one before. Empty while the text fits on one.
  List<double> get _docBreaks => _docLayout.breaks;

  /// Where each piece of the written document begins, down from the top of its text (see `liveMarkdownPieces`).
  List<double> get _docPieceTops => _docLayout.pieceTops;

  /// Reads the words of the written document that is only read (see `EditorMediaCoordinator.readDocumentWords`).
  final DocumentWordReader _docWordReader = DocumentWordReader();

  /// The pieces of the written document that is only read: the first are there when the note opens, the others follow (see [LivePieces]).
  late final LivePieces _readPieces = LivePieces(atOnce: widget.initialFind != null || widget.initialPage > 0)..addListener(_morePieces);
  final Stopwatch _sinceMeasured = Stopwatch()..start();

  /// Which sheets of the written document show their text, the first and the last: a document can have hundreds, and the page is one item.
  ValueNotifier<(int, int)> get _sheetsNear => _docLayout.sheetsNear;
  late final Listenable _readSheets = Listenable.merge([_readPieces, _sheetsNear]);

  bool _lookingSoon = false;

  void _lookForSheets() {
    if (!_pageScroll.hasClients) return;
    // (told while the tree is being built or laid out, the sheets' builder cannot be marked: look once the frame is done)
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks) {
      if (_lookingSoon) return;
      _lookingSoon = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _lookingSoon = false;
        if (mounted) _lookForSheets();
      });
      return;
    }
    final step = (basePageHeight + _sheetGap) * _pageScale;
    if (step <= 0) return;
    // (the sheets are counted from the top of the page with the written document, which in a note from a PDF is far down the list)
    final at = _documentAt;
    final top = at == null ? 0.0 : _pageTop(at) + _rulerExtent;
    final first = ((_pageScroll.offset - top) / step).floor();
    _sheetsNear.value = (first - 2, first + (_pageScroll.position.viewportDimension / step).ceil() + 2);
  }

  // (working out where the sheets end again for each piece that comes in would take as long as making them)
  void _morePieces() {
    if (!_readPieces.working || _sinceMeasured.elapsedMilliseconds >= 250) _measureDocument();
  }

  /// What is known of the lines of the pieces, for the width they were measured at.
  Map<InlineSpan, List<double>> get _docLines => _docLayout.docLines;
  double get _docLinesWidth => _docLayout.docLinesWidth;
  set _docLinesWidth(double v) => _docLayout.docLinesWidth = v;

  /// Measures the written document as it is shown (one piece, however many sheets it is on) and works out where its sheets end.
  void _measureDocument() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _lookForSheets();
      final context = _documentMeasureKey.currentContext;
      if (context == null || !context.mounted) return;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      final h = box.size.height;
      if (box.size.width != _docLinesWidth) _docLines.clear();
      _docLinesWidth = box.size.width;
      _sinceMeasured.reset();
      final (:breaks, :pieceTops) = documentSheetBreaks(box, context, basePageHeight - _marginTop - _marginBottom, _docLines);
      if (_docLayout.updateMeasurement(height: h, breaks: breaks, pieceTops: pieceTops)) {
        setState(() {});
      }
      _media.readDocumentWords();
    });
  }

  late TextEditingController _titleController;

  CanvasInteractionMode _mode = CanvasInteractionMode.selectText;

  /// The mode this note was left in ('draw' or 'select'; null: never chosen), and whether a pen has ever touched this device
  /// (then a blank note opens in Draw: the pen writes at once).
  String? _savedMode;

  /// A two-finger tap undoes: when the two fingers came down, and how far they moved since.
  DateTime? _twoTapAt;
  double _twoTapTravel = 0;
  bool _penSeen = false;
  bool _modeSettingsRead = false;
  String? _modeWritten;
  bool _penSeenWritten = false;
  bool _startModeDone = false;

  String? _importedPdfName;

  /// The style this note is cited in when it is not the one for every note: its own, else its folder's (null: the one for every note).
  CitationStyle? _citationStyle;

  /// The style this note has chosen for itself (null: none).
  CitationStyle? _ownCitationStyle;
  String? _pdfFilePath;
  int _totalPages = 0;

  // editing the imported PDF itself in document mode (editor_pdf_edit.dart, see [PdfEditController])
  final _pdfEdit = PdfEditController();
  NotePdfEditor? get _pdfEditor => _pdfEdit.editor;
  set _pdfEditor(NotePdfEditor? v) => _pdfEdit.editor = v;
  bool get _pdfEditOpening => _pdfEdit.opening;
  set _pdfEditOpening(bool v) => _pdfEdit.opening = v;
  bool get _pdfEditBusy => _pdfEdit.busy;
  set _pdfEditBusy(bool v) => _pdfEdit.busy = v;
  Future<void>? get _pdfEditWork => _pdfEdit.work;
  set _pdfEditWork(Future<void>? v) => _pdfEdit.work = v;
  Map<int, List<PdfEditObject>> get _pdfEditObjects => _pdfEdit.objects;
  Set<int> get _pdfEditLoading => _pdfEdit.loading;
  (int, PdfEditObject)? get _pdfEditSelected => _pdfEdit.selected;
  set _pdfEditSelected((int, PdfEditObject)? v) => _pdfEdit.selected = v;
  (int, PdfEditObject, TextEditingController, FocusNode)? get _pdfInline => _pdfEdit.inline;
  set _pdfInline((int, PdfEditObject, TextEditingController, FocusNode)? v) => _pdfEdit.inline = v;
  ({String family, double factor, TextStyle style})? get _pdfInlineFit => _pdfEdit.inlineFit;
  set _pdfInlineFit(({String family, double factor, TextStyle style})? v) => _pdfEdit.inlineFit = v;
  /// Where the picked object is while it is dragged or resized (in screen units); null when it is at rest.
  ValueNotifier<Rect?> get _pdfEditBox => _pdfEdit.box;
  ValueNotifier<double?> get _pdfEditTurn => _pdfEdit.turn;
  Offset get _pdfTurnMoved => _pdfEdit.turnMoved;
  set _pdfTurnMoved(Offset v) => _pdfEdit.turnMoved = v;
  Rect? get _pdfResizeStart => _pdfEdit.resizeStart;
  set _pdfResizeStart(Rect? v) => _pdfEdit.resizeStart = v;
  Offset get _pdfResizeMoved => _pdfEdit.resizeMoved;
  set _pdfResizeMoved(Offset v) => _pdfEdit.resizeMoved = v;
  PdfEditObject? get _pdfEditInfoFor => _pdfEdit.infoFor;
  set _pdfEditInfoFor(PdfEditObject? v) => _pdfEdit.infoFor = v;
  Future<PdfFontInfo>? get _pdfEditInfo => _pdfEdit.info;
  set _pdfEditInfo(Future<PdfFontInfo>? v) => _pdfEdit.info = v;

  /// The files the PDF was in before each edit (path, checksum) and the file the edit made, latest last, to take edits back.
  List<(String, String?, String)> get _pdfEditUndo => _pdfEdit.undo;

  /// For a file of a note with several PDFs that an edit replaced: the file it is now, by the path it had (so a step that is taken back or done
  /// again later, which has the table as it was, still finds the file as it is).
  Map<String, NotePdf> get _fileHeads => _pdfEdit.fileHeads;

  /// The pages of the PDF that are notebook pages (added ones): the paper of the note shows on them, not the file.
  Set<int> _nativePages = {};

  /// The page a note from a PDF keeps for its written document (see `NoteData.documentPage`); it moves with the pages.
  int? _documentPageKept;

  /// The files the PDF was in before and after its pages were changed, kept for taking that back and doing it again.
  final Set<String> _pdfShaped = {};

  /// Counts the swaps of the PDF for another file, so that only the last one asked for happens.
  int _pdfSwapTurn = 0;

  /// Waits a moment after a change of what the PDFs contain before telling the live session (a run of edits sends the files once).
  Timer? _pdfContentTimer;

  /// Pages of the blank notebook shown while no PDF is imported.
  final LiveMarkdownController _documentController = LiveMarkdownController();
  final UndoHistoryController _documentUndo = UndoHistoryController();

  /// Whether there is a written document at all, which is what the pages around it go by while it is being written.
  ValueNotifier<bool> get _documentThere => _docLayout.documentThere;

  /// Whether the written document has anything but white space (which is what holds its page: [_hasDocument]); the page menu follows it,
  /// as typing does not build the editor.
  ValueNotifier<bool> get _documentHeld => _docLayout.documentHeld;

  void _documentHeldChanged() {
    final held = _documentController.text.trim().isNotEmpty;
    if (held == _documentHeld.value) return;
    _documentHeld.value = held;
    if (held) return;
    // (the document was taken out: what was worked out for its old text must not stay, or the next text appears on its sheets - blank
    // pages that only the third mode shows the text on)
    _docLayout.resetEmpty();
    _readPieces
      ..shown = const []
      ..whole = false
      ..working = false;
    if (mounted) setState(() {});
  }

  /// What the list of pages follows: every change of the text while the text on them is only shown; while it is written, what is typed
  /// is the business of the editor (a key would otherwise build all of the page again around it).
  Listenable get _textChanges => _mode == CanvasInteractionMode.document && _documentAt != null ? _documentThere : _documentController;
  PageBackground _background = PageBackground.blank;
  bool get _hasDocument => _documentAt != null && _documentController.text.trim().isNotEmpty;

  /// The page the written document is on: the first page of a notebook; in a note made from a PDF, the first of the pages added after
  /// the PDF's last page (null: none was added; a canvas has none either). See [documentPageOf].
  int? get _documentAt => documentPageOf(isBlank: _isBlank, infinite: _infinite, nativePages: _nativePages, pageCount: _isBlank ? 1 : _totalPages, kept: _documentPageKept);

  /// In a note made from a PDF: whether the page in view is one of the pages added to it (anywhere, not only after the PDF's last page),
  /// where the third mode writes the document instead of changing the PDF. Followed as the pages scroll.
  bool _onWrittenPages = false;

  void _followWrittenPages() {
    if (_isBlank || _infinite) return;
    final v = _visiblePage().$1, on = _nativePages.contains(v);
    if (on && _mode == CanvasInteractionMode.document && v != _documentAt && _documentController.text.trim().isEmpty) {
      // (an empty document follows the added page it is written on)
      if (mounted) {
        setState(() {
          _documentPageKept = v;
          _onWrittenPages = true;
        });
      }
      return;
    }
    if (on != _onWrittenPages && mounted) setState(() => _onWrittenPages = on);
  }

  /// Called when the third mode is chosen in a note from a PDF on an added page: an empty document is moved to that page (it is
  /// written where the person is); one with text stays where it is, and the view goes to it unless it runs on from this page.
  void _documentToViewedPage() {
    if (_isBlank || _infinite) return;
    final v = _visiblePage().$1, at = _documentAt;
    if (!_nativePages.contains(v) || v == at) return;
    if (_documentController.text.trim().isEmpty) {
      _documentPageKept = v;
    } else if (at != null && !(v > at && [for (var i = at; i <= v; i++) i].every(_nativePages.contains))) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToPage(at));
    }
  }

  /// Whether the written document is being typed: the third mode in a notebook, and in a note from a PDF on the pages after it.
  bool get _writesDocument => _mode == CanvasInteractionMode.document && (_isBlank ? !_infinite : _onWrittenPages);
  bool get _isBlank => _pdfFilePath == null;

  /// The note is an infinite canvas: no pages, no paper, no PDF.
  bool get _infinite => _pageFormat.isInfinite && _isBlank;
  int get _pageCount => _infinite ? 1 : (_isBlank ? _lastUsedBlankPage + 2 : _totalPages);

  /// Whether anything was placed on notebook page [i] (the document counts for
  /// the first page).
  bool _blankPageHasContent(int i) =>
      _isDocumentPage(i) ||
      (_strokesPerPage[i] ?? []).isNotEmpty ||
      (_textBoxesPerPage[i] ?? []).isNotEmpty ||
      (_highlightsPerPage[i] ?? []).isNotEmpty ||
      (_imagesPerPage[i] ?? []).isNotEmpty;

  /// Index of the last notebook page with content, -1 if none. The notebook
  /// always shows one empty page after it.
  int get _lastUsedBlankPage {
    final indices = {
      ..._strokesPerPage.keys,
      ..._textBoxesPerPage.keys,
      ..._highlightsPerPage.keys,
      ..._imagesPerPage.keys,
      0,
    };
    var last = -1;
    for (final i in indices) {
      if (i > last && _blankPageHasContent(i)) last = i;
    }
    return last;
  }

  /// The open PDF (renders pages, extracts their text). Same on all platforms.
  NotePdfDocument? _pdfDocument;

  /// A note with several PDFs: the files and which page of which each page is (null: one file, see [_pdfFilePath]). Then [_pdfFilePath], [_importedPdfName]
  /// and [_pdfSha256] are the first file's.
  NotePdfs? _pdfTable;

  /// The files of [_pdfTable] that were opened, by path, kept open until the editor closes (a file taken out of the note can be taken back).
  final Map<String, PdfDocument> _tableDocs = {};
  bool _isLoadingPdf = false;
  /// Only while a PDF is being picked and imported (the import button spins for that, not for exports, which also set [_isLoadingPdf]).
  bool _importingPdf = false;

  String? _currentSelectedText;

  /// The colour the next highlight of text gets.
  Color _highlightColor = highlightColors.first.$2;
  int? _currentSelectedPageIndex;

  final Map<int, Future<PdfPageData>> _pageFutures = {};

  /// The pages of [_pageFutures] that are read. The editor holds the handle of each one's picture and lets go of it when the page is
  /// far from the one in view and the pages kept take too much (see [pagesToDrop]), or when the PDF changes.
  final Map<int, PdfPageData> _pagesRead = {};

  /// Counts the times the pages were forgotten, to tell a page that was read before from one read for the PDF as it is.
  int _pagesEpoch = 0;

  /// The pen's colour, widths, brush and what it does (draws, highlights, erases, selects) are in [_tools]; the names below read and write it.
  final _tools = ToolController();
  Color get _selectedPenColor => _tools.penColor;
  set _selectedPenColor(Color v) => _tools.penColor = v;

  /// Colours the user added with the wheel (saved with the app settings).
  List<Color> _customColors = [];

  /// The order of the toolbar's sections and the ones the user hid (saved with the app settings).
  List<String> _toolbarOrder = [];
  List<String> _toolbarBottom = [];
  Set<String> _toolbarHidden = {};

  /// The named arrangements of the toolbars (none until the user makes a second one) and the one in use.
  List<ToolbarProfile> _toolbarProfiles = [];
  String? _activeToolbarProfile;

  /// This device keeps its own toolbars (the setting toolbarScopeKey): they are saved under keys that are not synced.
  bool _toolbarPerDevice = false;

  /// Lines drawn nearly straight come out straight (a setting, on by default).
  bool _straighten = true;

  /// How readily lines and shapes are corrected (the setting straightenStrengthSetting): 0.5 only very neat ones .. 2 rough ones too.
  double _straightenLooseness = 1;

  /// The draw bar shows its rarely used tools (guides, stabiliser, symmetry, straightening, clearing the page, a plot).
  bool _moreTools = false;

  /// The tools that stand in the drawing row of a phone (null: the ones that are there until the person chooses; saved as draw_phone_pins).
  List<String>? _phonePins;

  /// The person chose the page view for the written document on a phone, where the text view is the one that is shown (see [_textView]).
  bool _pageViewChosen = false;

  /// How steady the line is kept (0: the pen as it is, 1: a long string; saved with the settings), and the stabiliser of the line
  /// being drawn.
  double _stabiliserStrength = 0;
  LineStabiliser? _stabiliser;

  /// Guesses where the pen goes next, for the line being drawn (null when none is: see [_startPredictor]).
  InkPredictor? _predictor;

  /// Whether the line being drawn is drawn by the native low-latency ink layer (the setting "Fast ink", `fast_ink.dart`) instead of by
  /// Flutter.
  bool _fastInkLine = false;

  StreamSubscription<ApplePencilEvent>? _pencilSub;

  /// Transient state for eyedropper, fill bucket, insert-space, study tape, shapes, symmetry copies, and guide snapper.
  final _drawTools = DrawingToolsController();

  /// The guides: an overlay (thirds...), the vanishing points of a perspective drawing (as parts of the page, so that they are the same on
  /// every page), a ruler or set square on one page, whether lines follow them, and what the line being drawn follows.
  GuideSnapper? get _snapper => _drawTools.snapper;
  set _snapper(GuideSnapper? v) => _drawTools.snapper = v;

  /// The layers of the note, and the one new lines are drawn on (see `layers.dart`).
  final _lay = LayerController();
  LayerStack get _layers => _lay.stack;
  set _layers(LayerStack v) => _lay.stack = v;
  String get _activeLayer => _lay.active;
  set _activeLayer(String v) => _lay.active = v;

  /// What a line is repeated as (see [Symmetry]) and the repeats of the line being drawn, which are lines of their own.
  List<DrawingStroke> get _symmetryCopies => _drawTools.symmetryCopies;
  set _symmetryCopies(List<DrawingStroke> v) => _drawTools.symmetryCopies = v;

  /// Where the mirror or the centre of the turns is, as a part of the page's width and height (the middle to begin with); it is
  /// pulled by its handle on the page.

  /// The line the pen for curves is making (null: none), the page it is on, what is being pulled at, where the pen was last and where
  /// it hovers.
  CurvedPath? _penPath;
  int _penPage = 0;
  ({int node, PathPart part, bool created})? _penGrab;
  Offset _penLast = Offset.zero;
  Offset? _penHover;

  /// The line whose points are being bent again with the pen for curves (it stays on the page, but is not drawn while its points are
  /// shown), or null.
  DrawingStroke? _penEditing;

  double get _strokeWidth => _tools.strokeWidth;
  set _strokeWidth(double v) => _tools.strokeWidth = v;

  /// Highlighter: a wide, see-through pen in the chosen colour.
  bool get _highlighter => _tools.highlighter;
  set _highlighter(bool v) => _tools.highlighter = v;
  double get _highlighterWidth => _tools.highlighterWidth;

  /// The brush the pen draws with, by [Brush.id]: the pen, the roller, or one from an extension.
  String get _brush => _tools.brush;
  set _brush(String v) => _tools.brush = v;

  /// The drawing tool of an extension that is chosen: a drag with the pen is handed to it, which draws in its place.
  ({InstalledExtension extension, ExtensionDrawTool tool})? _chosenDrawTool;

  /// The chosen drawing tool, if its extension is still on and may draw.
  ({InstalledExtension extension, ExtensionDrawTool tool})? get _activeDrawTool {
    final chosen = _chosenDrawTool;
    if (chosen == null || _erasing || _lassoing || _highlighter) return null;
    for (final t in widget.extensions?.drawTools ?? const <({InstalledExtension extension, ExtensionDrawTool tool})>[]) {
      if (t.extension.id == chosen.extension.id && t.tool.id == chosen.tool.id) return t;
    }
    return null;
  }

  /// What the editor's own build shows of the tools (the pen tool for curves, connectors, the bucket and the drawing tool of an extension
  /// depend on whether the pen erases or selects; the line of the curve and the loupe are in the pen's colour). The draw bar and the ring
  /// at the pen listen to [_tools] themselves; the editor is built only when this changes.
  Object? _toolsLook() => (
    _connecting,
    _penToolOn,
    _bucketOn,
    _activeDrawTool?.tool.id,
    _penPath != null || _picking ? (_tools.penColor.toARGB32(), _tools.strokeWidth) : null,
  );
  Object? _toolsSeen;

  void _toolsChanged() {
    if (!mounted) return;
    final look = _toolsLook();
    if (look == _toolsSeen) return;
    _toolsSeen = look;
    setState(() {});
  }

  Object? _panelsSeen;

  /// A panel was opened or shut: the buttons that show it and the page area are built again. Dragging a panel's width is not this: the
  /// row that holds the panels listens to [_panels] for that.
  void _panelsChanged() {
    if (!mounted) return;
    if (_coach != null && !_panels.isOpen(SidePanel.coach)) _endCoach();
    final look = _panels.look;
    if (look == _panelsSeen) return;
    _panelsSeen = look;
    setState(() {});
  }

  /// The brushes or the drawing tools there are changed (an extension was switched on or off, or given leave).
  void _onBrushesChanged() {
    if (!mounted) return;
    setState(() {
      if (Brushes.byId(_brush) == null) _brush = penBrushId;
    });
  }

  /// Eraser instead of pen: removes the strokes it touches, nothing else.
  bool get _erasing => _tools.erasing;
  set _erasing(bool v) => _tools.erasing = v;

  /// The eyedropper is on: the pointer that picks, where it is, the picture of the area it reads
  /// (and its taking, while under way), and the ring that shows the colour.
  bool get _picking => _drawTools.picking;
  set _picking(bool v) => _drawTools.picking = v;
  int get _pickPointer => _drawTools.pickPointer;
  set _pickPointer(int v) => _drawTools.pickPointer = v;
  Offset get _pickAt => _drawTools.pickAt;
  set _pickAt(Offset v) => _drawTools.pickAt = v;
  EyedropperShot? get _pickShot => _drawTools.pickShot;
  set _pickShot(EyedropperShot? v) => _drawTools.pickShot = v;
  Future<void>? get _pickShooting => _drawTools.pickShooting;
  set _pickShooting(Future<void>? v) => _drawTools.pickShooting = v;
  ValueNotifier<EyedropperLoupeState?> get _pickLoupe => _drawTools.pickLoupe;

  /// The fill bucket is on, and how big a gap in the lines it still closes.
  bool get _bucket => _drawTools.bucket;
  set _bucket(bool v) => _drawTools.bucket = v;

  /// The insert-space tool is on, and the drag that is under way (null when none).
  bool get _gapTool => _drawTools.gapTool;
  set _gapTool(bool v) => _drawTools.gapTool = v;

  /// The study-tape tool is on, and whether exports hold the tape that is still on.
  bool get _tapeTool => _drawTools.tapeTool;
  set _tapeTool(bool v) => _drawTools.tapeTool = v;
  bool get _exportTape => _drawTools.exportTape;
  set _exportTape(bool v) => _drawTools.exportTape = v;
  GapDrag? get _gapDrag => _drawTools.gapDrag;
  set _gapDrag(GapDrag? v) => _drawTools.gapDrag = v;
  ValueNotifier<GapGuideState?> get _gapGuide => _drawTools.gapGuide;
  FillGap get _fillGap => _drawTools.fillGap;
  set _fillGap(FillGap v) => _drawTools.fillGap = v;

  /// The onion skin: how many earlier pages show through, and whether the next one does.
  int get _onionBack => _lay.onionBack;
  set _onionBack(int v) => _lay.onionBack = v;
  bool get _onionNext => _lay.onionNext;
  set _onionNext(bool v) => _lay.onionNext = v;

  /// The pages (or the canvas) as they are shown, without the tools over them: what the eyedropper reads.
  final GlobalKey _surfaceKey = GlobalKey();

  /// What a drag with the pen draws (a line of the hand, or a shape), and where it began.
  ShapeTool get _shape => _drawTools.shape;
  set _shape(ShapeTool v) => _drawTools.shape = v;

  /// How the next shapes look besides the pen's colour and width: dashes and the colour inside.
  StrokeDash get _shapeDash => _drawTools.shapeDash;
  set _shapeDash(StrokeDash v) => _drawTools.shapeDash = v;
  Color? get _shapeFill => _drawTools.shapeFill;
  set _shapeFill(Color? v) => _drawTools.shapeFill = v;

  /// Whether the fill of the next shapes runs to another colour (see `gradient.dart`).
  FillGradient? get _shapeGradient => _drawTools.shapeGradient;
  set _shapeGradient(FillGradient? v) => _drawTools.shapeGradient = v;

  /// How the next connectors run; the item and side the connector being drawn began at, the item it is over now, and (for each
  /// connector) what the items were like when it was last made, to see when they have moved.
  ConnectorRoute _connectorRoute = ConnectorRoute.elbow;
  _ConnectHit? _connectFrom, _connectOver;
  final Map<String, int> _connectorSeen = {};

  /// An end of the selected connector being pulled to another item (or let go): the line, which end, and how it was.
  ({DrawingStroke stroke, bool start, StrokeLink link, List<Offset> points})? _endGrab;

  /// When a box was last grown from the side of another one (see [_growBoxFrom]).
  DateTime? get _grewBoxAt => _boxes.grewAt;
  set _grewBoxAt(DateTime? v) => _boxes.grewAt = v;
  Offset get _shapeStart => _drawTools.shapeStart;
  set _shapeStart(Offset v) => _drawTools.shapeStart = v;

  /// A pen/mouse is on the page: the list must not scroll under it. Set without a setState when the pen goes down and lifts (a build of
  /// the whole editor at each would be most of the cost of a line): only the scrolling list listens.
  bool get _penDown => _penDownNote.value;
  set _penDown(bool v) => _penDownNote.value = v;
  final _penDownNote = ValueNotifier<bool>(false);

  /// How many pages the page list was last built with: a line that changes that (the first on the last page, which brings an empty
  /// page after it) needs a build of the editor.
  int? _shownPageCount;

  /// Goes up when the finished lines of a page change without a build of the editor (a line written, see [_inkChanged]): the ink
  /// layers of that page listen to it, and nothing else is built.
  final Map<int, ValueNotifier<int>> _inkRevisions = {};
  ValueNotifier<int> _inkRevisionOf(int page) => _inkRevisions.putIfAbsent(page, () => ValueNotifier(0));

  /// The lines of [page] changed, and nothing else that is shown: its ink layers are built again, and the change is saved as every
  /// setState's is.
  void _inkChanged(int page) {
    _inkRevisions[page]?.value++;
    _scheduleSave();
    _media.observeLecture();
  }
  /// The pointer that set [_penDown]; whichever way it ends (even where the widget that took it is gone) the flag is cleared.
  int _penPointer = -1;

  /// The pressure of the pen a moment ago (smoothed), and where it hovers, for the ring that shows the size of the line.
  double? _lastPressure;
  final ValueNotifier<({int page, Offset at, double radius, bool erasing})?> _hover = ValueNotifier(null);

  /// Once a stylus has touched the screen, fingers and palms no longer draw
  /// (they only scroll).
  bool _stylusSeen = false;
  final _palms = PalmFilter();

  /// The pen itself (not a finger or palm) is touching the screen.
  bool _stylusDown = false;

  /// A drawing picked with a short tap: it can be dragged or deleted.
  /// (the drawings, text boxes and pictures that are picked, the resize and free transform that are going on, the align lines, the
  /// guides and the symmetry are in [_sel]; the names below read and write it)
  final _sel = SelectionController();
  List<DrawingStroke> get _selection => _sel.strokes;
  set _selection(List<DrawingStroke> v) => _sel.strokes = v;
  int get _selectedStrokePage => _sel.page;
  set _selectedStrokePage(int v) => _sel.page = v;
  List<AlignLine> get _alignLines => _sel.alignLines;
  set _alignLines(List<AlignLine> v) => _sel.alignLines = v;
  int get _alignPage => _sel.alignPage;
  set _alignPage(int v) => _sel.alignPage = v;
  List<TextBoxWidgetModel> get _groupBoxes => _sel.boxes;
  set _groupBoxes(List<TextBoxWidgetModel> v) => _sel.boxes = v;
  List<ImageItem> get _groupImages => _sel.images;
  set _groupImages(List<ImageItem> v) => _sel.images = v;
  TransformSession? get _xform => _sel.transform;
  set _xform(TransformSession? v) => _sel.transform = v;
  GuideOverlay get _guideOverlay => _sel.overlay;
  set _guideOverlay(GuideOverlay v) => _sel.overlay = v;
  List<Offset> get _vanishing => _sel.vanishing;
  set _vanishing(List<Offset> v) => _sel.vanishing = v;
  DrawingAid? get _aid => _sel.aid;
  set _aid(DrawingAid? v) => _sel.aid = v;
  bool get _snapToGuides => _sel.snapToGuides;
  set _snapToGuides(bool v) => _sel.snapToGuides = v;
  Symmetry get _symmetry => _sel.symmetry;
  set _symmetry(Symmetry v) => _sel.symmetry = v;
  Offset get _symmetryAt => _sel.symmetryAt;
  set _symmetryAt(Offset v) => _sel.symmetryAt = v;


  /// The lasso tool: a shape drawn around drawings selects them.
  bool get _lassoing => _tools.lassoing;
  set _lassoing(bool v) => _tools.lassoing = v;
  List<Offset>? _lassoPath;
  int _lassoPage = -1;
  bool _draggingStroke = false;

  Offset _downAt = Offset.zero;
  DateTime _downTime = DateTime.now();
  double _travel = 0;

  ElementDrag? _drag;
  Offset _dragGlobal = Offset.zero;
  Timer? _dragScroll;
  PointerRoute? _dragRoute;
  int _lastPointerDown = -1;

  /// The selection's menu opened by the editor itself: on a computer when the mouse lets go of a selection (Flutter opens it only on a
  /// right click). [_menuOnUp]: whether the press that is down began a selection with the left button.
  final _mouseMenu = ContextMenuController();
  bool _menuOnUp = false;

  /// The page under [global] and the point on it in page units. Above the first
  /// page and below the last one, those pages.
  ({int page, Offset local})? _pageAt(Offset global) {
    if (_pageCount == 0) return null;
    final p = _localInArea(global);
    if (_infinite) return (page: 0, local: _areaToCanvas(p));
    final scale = _pageScale;
    final y =
        (_pageScroll.hasClients ? _pageScroll.offset : 0.0) +
        p.dy -
        _bannerExtent;
    var top = 0.0, page = 0;
    for (var i = 0; i < _pageCount; i++) {
      page = i;
      final h = _heightOf(i) * scale;
      if (y < top + _rulerExtent + h + 12 * scale || i == _pageCount - 1) {
        break; // pages own half of the gap below them
      }
      top += _rulerExtent + h + 24 * scale;
    }
    final scrolled = _hScroll.hasClients ? _hScroll.offset : 0.0;
    final left = _pagesLeft - scrolled;
    return (
      page: page,
      local: Offset((p.dx - left) / scale, (y - top - _rulerExtent) / scale),
    );
  }

  /// The word(s) being looked up in the side panel, if any.
  ({String term, LookupSource source, Uri? address})? get _lookup => _panels.lookup;



  final Map<int, List<DrawingStroke>> _strokesPerPage = {};
  DrawingStroke? _currentActiveStroke;

  /// The handwriting shown as text (see [InkLook] and `editor/editor_ink_features.dart`).
  final Map<String, InkLook> _inkLooks = {};

  /// The strokes the eraser leaves until it is lifted (their ink had not been seen when it came to them).
  final Set<DrawingStroke> _eraseKept = Set.identity();

  /// Ticks at every move of the pen while a line (or the lasso) is drawn: only what is being drawn is painted again, nothing is
  /// built (a page full of writing, or of the words of a PDF, would make every move slow).
  final _inkTick = ValueNotifier<int>(0);

  /// The zoom writing box (see `editor_zoom_box.dart`): where its target is on the pages,.
  final _zoomBox = ZoomBoxController();

  final Map<int, List<TextBoxWidgetModel>> _textBoxesPerPage = {};
  late final _boxes = TextBoxController(boxesOf: () => _textBoxesPerPage, contextOf: () => mounted ? context : null, onCaretMoved: _caretToFrame);
  TextBoxWidgetModel? get _activeSelectedBox => _boxes.active;
  set _activeSelectedBox(TextBoxWidgetModel? v) => _boxes.active = v;

  final Map<int, List<PdfHighlight>> _highlightsPerPage = {};
  final Map<int, List<ImageItem>> _imagesPerPage = {};
  ImageItem? _selectedImage;
  final _ZoomScrollController _pageScroll = _ZoomScrollController();
  final ScrollController _textScroll = ScrollController();
  final _ZoomScrollController _hScroll = _ZoomScrollController();
  final GlobalKey _areaKey = GlobalKey();

  /// The card with the helpers on a selection, while one is open (see editor_selection_card.dart).
  _OpenCard? _card;

  /// The render box of each page's tile, to find where something on a page is on the screen.
  final Map<int, GlobalKey> _tileKeys = {};

  /// Zoom of the pages, 1 = as wide as fits (at most [_paperWidth] wide).
  final _view = PageViewController();
  double get _zoom => _view.zoom;
  set _zoom(double v) => _view.zoom = v;
  bool get _zoomLocked => _view.zoomLocked;
  set _zoomLocked(bool v) => _view.zoomLocked = v;
  bool get _pinching => _view.pinching;
  set _pinching(bool v) => _view.pinching = v;

  /// Two fingers are down (in any mode): they scroll and zoom, and draw or drag nothing, until every finger is up.
  bool _touchGesture = false;
  Offset _pinchLastMid = Offset.zero;
  double _viewportW = 800;

  double get _fitWidth {
    final room = _pageRoom;
    return PageViewController.fitWidth(paperWidth: _paperWidth, viewportWidth: _viewportW, roomLeft: room.left, roomRight: room.right);
  }

  /// Room kept free beside the pages for the bubbles of comments: on both sides in a wide window (the pages stay in the
  /// middle), only on the right in a narrow one such as a tablet held upright, and none on a phone, where the page would get too small.
  ({double left, double right}) get _commentRoom {
    if (_infinite || _viewportW < 480 || _commentBoxIds().isEmpty) return (left: 0.0, right: 0.0);
    return _viewportW >= 700 ? (left: 210.0, right: 210.0) : (left: 0.0, right: 180.0);
  }

  /// Room kept beside the pages: comments when there are any, plus room for the page's move/delete pill so it always stays left of the page (never on it), even when zoomed in.
  ({double left, double right}) get _pageRoom {
    final c = _commentRoom;
    final side = _showPageSideControls ? _pageSideGutter : 0.0;
    if (side == 0.0) return c;
    return (left: math.max(c.left, side), right: c.right > 0 ? c.right : side);
  }

  /// Screen pixels per page unit. On an infinite canvas a zoom of 1 shows 800 units across, as wide as a page would be.
  double get _pageScale => PageViewController.pageScale(
      infinite: _infinite, zoom: _zoom, paperWidth: _paperWidth, fitWidth: _infinite ? 0.0 : _fitWidth, viewportWidth: _viewportW, basePageWidth: basePageWidth);

  /// How many pixels of the screen a unit of a page is. Null on an infinite canvas, whose lines are never made into pixels.
  double? get _inkPixelScale => _infinite ? null : _pageScale * MediaQuery.devicePixelRatioOf(context);

  /// About half a pixel on the screen, in page units: points of a line closer than this to where it already goes show nothing
  /// (zoomed in, it is less, so writing small and close up stays as fine as it was drawn).
  double get _inkTolerance => (0.5 / (_pageScale <= 0 ? 1 : _pageScale)).clamp(0.05, 0.5);

  /// Width of what scrolls sideways: the pages, or the screen if they are narrower. Zoomed in, the room kept for
  /// the bubbles of comments and the page controls is kept beside the pages too, so that they stay next to the page instead of going onto it.
  double get _contentWidth {
    final room = _pageRoom;
    return math.max(_viewportW, _paperWidth * _pageScale + room.left + room.right);
  }

  /// Where the pages start in what scrolls sideways: in the middle of it, apart from the room kept beside them.
  double get _pagesLeft {
    final room = _pageRoom;
    return room.left + (_contentWidth - room.left - room.right - _paperWidth * _pageScale) / 2;
  }

  bool get _canZoom =>
      !_zoomLocked &&
      !_penDown &&
      (_mode != CanvasInteractionMode.draw || _fingersScroll);

  // two fingers pinch, a trackpad pinches, Ctrl and the wheel zoom
  final Map<int, Offset> _touches = {};
  double _pinchStartDistance = 1, _pinchStartZoom = 1;
  double _panZoomStartZoom = 1;
  bool _zoomLaidOutSoon = false;

  Offset _areaDownAt = Offset.zero;
  DateTime _areaDownTime = DateTime.now();
  double _areaTravel = 0;

  /// What is on screen of each page, rendered as sharp as the current zoom needs, over the normal picture. Each page listens to
  /// its own: a sharp picture that comes redraws that page, not the editor (see [_sharpNotifier]).
  final Map<int, ValueNotifier<_SharpPatch?>> _hiRes = {};
  final Set<int> _hiResPending = {};

  /// Pixel width the whole of a page would have at the current zoom; 0 = the normal picture will do.
  int _hiResWidth = 0;
  Timer? _zoomSettle;
  Timer? _sharpenTimer;

  /// Everything PDFium is asked to do for the pages, one thing at a time and what is on screen first (see [PageJobs]).
  late final PageJobs _jobs = PageJobs(ranker: _jobRanker, hold: _flingingPast);

  /// The pages that are built now (on screen or about to be), with how many places show each: their work is never dropped.
  final Map<int, int> _builtPages = {};

  /// The links of the pages of the PDF, read after their words; each page's link layer listens to its own, and a tap on one is followed here.
  late final PdfLinksController _pdfLinks = PdfLinksController(
    loader: _readPageLinks,
    jumpTo: _jumpToPage,
    pageOf: (from, dest) => _pdfDocument?.shownPageOf(from, dest),
    openUrl: widget.openUrl,
  );

  /// The form fields of the pages of the PDF and what was filled into them; each page's form layer listens to its own page, and a value
  /// that is changed is saved with the note.
  late final PdfFormsController _forms = PdfFormsController(loader: _readPageForms, onChanged: _scheduleSave);

  /// The words of the pages, read after their pictures; each page's text layer listens to its own.
  final Map<int, ({Future<PdfPageWords> future, bool urgent})> _wordFutures = {};
  final Map<int, ValueNotifier<PdfPageWords?>> _wordsOf = {};

  /// Small pictures of pages for the preview beside the scrollbar, and the page it shows now (only that one is worth making).
  final Map<int, Future<PdfPageData>> _thumbFutures = {};
  final Map<int, PdfPageData> _thumbs = {};
  int? _thumbWanted;

  /// The resolution of the settings (the most a page is rendered at), read once.
  late final Future<int> _dpiSetting = pdfRenderDpi(widget.repository)..then((d) => _dpi = d, onError: (Object _) {});
  int _dpi = 200;

  /// The screen's pixels per logical pixel, as the pages were last laid out.
  double _devicePixelRatio = 1;

  /// Which way the pages were last scrolled: what is ahead is read before what is behind.
  bool _scrollingBack = false;
  double _lastScrollOffset = 0;
  Timer? _scrollLook;
  Timer? _pageSaveTimer;
  int? _currentPage;
  int? _lastSavedPage;

  /// The page scrolled to, for the tutor's starters.
  final _tutorPage = ValueNotifier<int>(0);

  String get _lastPageKey => 'note_page_${widget.noteId}';

  void _scheduleSavePage() {
    if (!_loaded || _infinite || !_pageScroll.hasClients) return;
    _currentPage = _tutorPage.value = _visiblePage().$1;
    _pageSaveTimer?.cancel();
    _pageSaveTimer = Timer(const Duration(milliseconds: 300), _saveLastPage);
  }

  void _saveLastPage() {
    if (!_loaded || _infinite) return;
    final page = _pageScroll.hasClients ? _visiblePage().$1 : _currentPage;
    if (page == null || page == _lastSavedPage) return;
    _lastSavedPage = page;
    unawaited(_saveCtrl.enqueue(() => widget.repository.settings.set(_lastPageKey, '$page').catchError((Object _) {})));
  }

  /// Page that is mostly on screen, and how far down it the screen starts.
  (int, double) _visiblePage() {
    if (_infinite) return (0, _viewCorner.dy);
    return PageViewController.visiblePage(
      offset: _pageScroll.hasClients ? _pageScroll.offset : 0.0,
      scale: _pageScale,
      pageCount: _pageCount,
      shownHeight: _shownPageHeight,
      bannerExtent: _bannerExtent,
      rulerExtent: _rulerExtent,
    );
  }

  /// Where the window on an infinite canvas is: the point of the surface at the top left of the area, in page units, and
  /// whether it was put at the start yet. [_viewTick] says that it moved (only the ruling and the position are drawn again).
  Offset _viewTopLeft = canvasOrigin;
  bool _viewPlaced = false;
  double _viewportH = 600;
  final _viewTick = ValueNotifier<int>(0);

  /// The pointer that pans the canvas with the middle button of the mouse, and what the fingers that pinch it started from.
  int _middlePan = -1;
  double _scaleBaseZoom = 1;
  int _scaleCount = 0;

  /// How far the canvas is turned on the screen (radians, clockwise), about the middle of the window; what two fingers turned it
  /// from, and what a trackpad's turn started from. Only the view turns: nothing on the canvas changes.
  double _viewTurn = 0;
  double _scaleBaseTurn = 0;
  double _panZoomStartTurn = 0;
  bool _scaleGo = false;
  double _panZoomLastScale = 1;

  bool _loaded = false;
  Object? _loadError;
  String? _pdfSha256;
  final _saveCtrl = EditorSaveController();

  /// Whether what is on screen is written (the word beside the title); [_changes] counts the changes, so that a save that
  /// finishes after a newer change does not say "Saved".
  final _saveState = ValueNotifier(NoteSaveState.saved);
  int _changes = 0;

  /// The newest change known to be in what is written (or being written), and the saves under way.
  int _confirmedChanges = 0, _writing = 0;
  int? _queuedSignature;
  bool _refreshingFromStore = false;
  Timer? _inkCheckTimer;
  final Set<String> _undoImagePaths = {};

  void _rememberImagePath(String? path) {
    if (path != null && path.isNotEmpty) _undoImagePaths.add(path);
  }

  void _rememberCurrentImagePaths() {
    if (_imagesPerPage.isEmpty) return;
    for (final list in _imagesPerPage.values) {
      for (final m in list) {
        _rememberImagePath(m.path);
      }
    }
  }

  @override
  Set<String> activeFilePaths() {
    final paths = <String>{};
    if (_pdfFilePath != null && _pdfFilePath!.isNotEmpty) paths.add(_pdfFilePath!);
    final table = _pdfTable;
    if (table != null) {
      for (final f in table.files) {
        if (f.path.isNotEmpty) paths.add(f.path);
      }
    }
    for (final (oldPath, _, newPath) in _pdfEditUndo) {
      if (oldPath.isNotEmpty) paths.add(oldPath);
      if (newPath.isNotEmpty) paths.add(newPath);
    }
    for (final path in _pdfShaped) {
      if (path.isNotEmpty) paths.add(path);
    }
    for (final path in _tableDocs.keys) {
      if (path.isNotEmpty) paths.add(path);
    }
    for (final list in _imagesPerPage.values) {
      for (final m in list) {
        if (m.path.isNotEmpty) paths.add(m.path);
      }
    }
    paths.addAll(_undoImagePaths);
    return paths;
  }

  void _settleSaveState() {
    if (mounted && _writing == 0 && _saveFailures == 0 && _confirmedChanges == _changes) _saveState.value = NoteSaveState.saved;
  }
  Future<void> get _saveChain => _saveCtrl.chain;
  int? get _lastSavedSignature => _saveCtrl.lastSavedSignature;
  set _lastSavedSignature(int? v) => _saveCtrl.lastSavedSignature = v;

  /// Tracks the database's last-edited timestamp and performs TOCTOU-safe saves with conflict-copy creation.
  late final _session = EditorDocumentSession(repository: widget.repository, noteId: widget.noteId);

  /// When the database's copy was last edited, as far as this editor knows (what it loaded or wrote).
  DateTime? get _dbStamp => _session.dbStamp;
  set _dbStamp(DateTime? value) => _session.dbStamp = value;

  /// How many saves failed one after the other (0: the last one went through).
  int get _saveFailures => _saveCtrl.failures;
  set _saveFailures(int v) => _saveCtrl.failures = v;
  /// The live session this note takes part in, and what was last told to the others (see [CollabEditorController]).
  final _collab = CollabEditorController();
  CollabSession? get _live => _collab.session;
  set _live(CollabSession? v) => _collab.session = v;
  int get _announcedPeople => _collab.announcedPeople;
  set _announcedPeople(int v) => _collab.announcedPeople = v;
  int? get _announcedPage => _collab.announcedPage;
  set _announcedPage(int? v) => _collab.announcedPage = v;
  int get _announcedSheet => _collab.announcedSheet;
  set _announcedSheet(int v) => _collab.announcedSheet = v;
  SessionState? get _lastLiveState => _collab.lastState;
  set _lastLiveState(SessionState? v) => _collab.lastState = v;
  /// The extensions whose brushes the note has lines of and that were told about already (once for each, as long as the editor is open).
  final _toldAboutExtensions = <String>{};
  EditorHooks? _hooks;

  @override
  void initState() {
    super.initState();
    ApplePencil.install();
    _pencilSub = ApplePencil.events.listen(_onApplePencilEvent);
    _media.listenForRecordingOffer();
    unawaited(DocumentImages.init().catchError((Object _) {}));
    _pageScroll.addListener(_schedulePrefetch);
    _pageScroll.addListener(_announceView);
    _pageScroll.addListener(_lookForSheets);
    _pageScroll.addListener(_refs.echoesOnView);
    _initMargin();
    _listenForCitations();
    unawaited(_refs.readColourNames());
    _pageScroll.addListener(_followWrittenPages);
    _pageScroll.addListener(_scheduleSavePage);
    Brushes.changes.addListener(_onBrushesChanged);
    _toolsSeen = _toolsLook();
    _tools.addListener(_toolsChanged);
    _panelsSeen = _panels.look;
    _panels.addListener(_panelsChanged);
    widget.extensions?.addListener(_onBrushesChanged);
    _refs.loadTranslatePrefs();
    _shortcuts.addHandler(_onShortcut);
    WidgetsBinding.instance.addObserver(this);
    widget.features?.addListener(_math.syncMathCheck);
    widget.spell?.addListener(_inkDictionaryChanged);
    _math.syncMathCheck();
    _documentController.useSpelling(widget.spell);
    _titleController = TextEditingController();
    _documentController.addListener(_scheduleSave);
    _documentController.addListener(() => _documentThere.value = _documentController.text.isNotEmpty);
    _documentController.addListener(_documentHeldChanged);
    _initOrigin();
    _documentController.addListener(() => _refs.echoesSoon(() => withoutParagraphFormats(_documentController.text)));
    if (widget.ai != null) _assistant = _newAssistant();
    if (widget.collab != null) {
      // someone opened a copy of this note: the session is started here, with the note as it is on screen
      widget.collab!.registerEditor(
          widget.noteId,
          _hooks = EditorHooks(
            start: (invite) async {
              await _upToDate();
              if (mounted) await _startLive(invite);
            },
            startOwn: (invite, transport) async {
              await _upToDate();
              if (mounted) await _startLive(invite, transport, true);
            },
            bind: () {
              if (mounted) _bindLive();
            },
            merge: (ops) async {
              await ready;
              if (mounted) _mergeOffline(ops);
            },
            save: () async {
              await ready;
              if (mounted) await _saveNow();
            },
          ));
    }
    _loadCustomColors();
    _load();
  }

  // ---- comments beside the page

  AssistantChat? _assistant;

  /// Coach mode (editor_coach.dart): the walk that is going on, the lines lit on its page, the way back to the session that asked for
  /// it, and the share of a narrow screen the dock takes.
  CoachController? _coach;
  ({int page, List<String> quotes, Map<int, List<Rect>> ink})? _coachLit;
  void Function(BuildContext context, bool finished)? _coachBack;
  bool _coachSkipGiven = false;
  double _coachShare = 0.45;

  /// Which panel stands beside the pages, and how wide (see [_EditorSidePanels]); the names below read it.
  final _panels = PanelController();
  bool get _assistantOpen => _panels.assistantOpen;
  bool get _historyOpen => _panels.historyOpen;
  bool get _layersOpen => _panels.layersOpen;
  bool get _outlineOpen => _panels.outlineOpen;
  bool get _quotesOpen => _panels.isOpen(SidePanel.quotes);
  bool get _audioOpen => _panels.audioOpen;

  /// The stamp library is open beside the note.
  bool get _stampsOpen => _panels.stampsOpen;

  /// The picture being edited in the panel beside the note, and what waits for the answer.
  ({Uint8List bytes, Completer<PictureEditResult?> done})? _pictureEditing;

  /// [_generatedTick] counts up when what the AI made of the note changed; [_assistantMade]: the assistant shows that ("Made") rather than the conversation.
  final _generatedTick = ValueNotifier<int>(0);
  final _assistantMade = ValueNotifier<bool>(false);

  /// What was selected and is asked about next ("Ask about this"): the assistant shows it above its field.
  final _assistantQuote = ValueNotifier<SelectionReading?>(null);

  @override
  void didUpdateWidget(FixedPageNoteEditor old) {
    super.didUpdateWidget(old);
    _marginWidgetUpdated(old);
    if (old.spell != widget.spell) {
      old.spell?.removeListener(_inkDictionaryChanged);
      widget.spell?.addListener(_inkDictionaryChanged);
      _inkDictionaryChanged();
      _documentController.useSpelling(widget.spell);
      for (final boxes in _textBoxesPerPage.values) {
        for (final b in boxes) {
          b.controller.useSpelling(null); // (a box that is edited again takes it up again)
        }
      }
    }
    if (old.features != widget.features) {
      old.features?.removeListener(_math.syncMathCheck);
      widget.features?.addListener(_math.syncMathCheck);
    }
    if (old.extensions != widget.extensions) {
      old.extensions?.removeListener(_onBrushesChanged);
      widget.extensions?.addListener(_onBrushesChanged);
    }
    if (old.features != widget.features || old.math != widget.math || old.handwriting != widget.handwriting) _math.syncMathCheck();
    // the AI was switched off or on while the note is open
    if (widget.ai == null && _assistant != null) {
      final gone = _assistant!;
      _assistant = null;
      _panels.close(SidePanel.assistant);
      _assistantMade.value = false;
      gone.stop();
      // the panel that shows it is still in this frame
      WidgetsBinding.instance.addPostFrameCallback((_) => gone.dispose());
    } else if (widget.ai != null && _assistant == null) {
      _assistant = _newAssistant();
    }
  }

  /// The text of each PDF page, read once (it does not change).
  List<String>? _pdfPageTexts;

  // undoing every kind of change (editor_undo.dart)
  _Meta? _metaBase;
  Timer? _metaTimer;
  bool _recordingMeta = false;
  bool _favorite = false;

  /// The sounds of the note: the player (made when first needed), the recording that goes on while the note is written (the lecture
  /// button), where each element was written in the recordings and the lines lit at this moment of the sound that plays.
  late final _audio = AudioController(makePlayer: () => widget.soundPlayer?.call() ?? SoundPlayer(), recordingOf: _media.recordingOfFile, onLit: _media.litChanged);
  LectureRecorder? get _lecture => _audio.lecture;
  Map<String, SoundPoint> get _soundMarks => _audio.marks;

  /// Where the text the assistant put into the note came from (see editor_origin.dart).
  Map<String, OriginRecord> _originRecords = const {};
  Map<String, String> _originNames = const {};
  Set<String> _originStaleIds = const {};
  final _originChecked = <String>{}, _originDue = <String>{};
  String _originNamesFor = '';
  final _originAsked = <String>{};
  bool _originShown = false, _originLoading = false, _originLoadAgain = false;
  Timer? _originTimer;
  // ignore: cancel_subscriptions
  StreamSubscription<String>? _originSaves; // (cancelled in _disposeOrigin)
  // ignore: cancel_subscriptions
  StreamSubscription<RepoChange>? _originLocks; // (the same)
  late final OriginMemory _originMemory = OriginMemory(_originTexts);

  /// For what adds its own marks to the margin (see [DocBlock]), in the tests.
  @visibleForTesting
  void debugAddMarginProvider(MarginProvider provider) {
    _marginRegistry.register(provider);
    _margin.refresh();
  }

  /// The margin beside the pages (marks of reading, echoes, recall; the lens): see editor_margin.dart.
  /// What cites this note, for the "Used in" marks.
  List<UsedIn> _usedIn = const [];
  final _usedSubs = <StreamSubscription<Object?>>[];

  /// The marked recordings of this note with what was said in them, and the writing of the pages that were written during them (for the
  /// margin's "Said").
  List<MarkedRecording> _heard = const [];

  final MarginRegistry _marginRegistry = MarginRegistry();
  late final MarginModel _margin = MarginModel(_marginRegistry);
  late final Listenable _marginView = Listenable.merge([_pageScroll, _textScroll, _hScroll, _view, _docPlaces]);

  /// Goes up when a block of the written document with a mark at it has moved (see editor_margin_places.dart), and what was last seen.
  final ValueNotifier<int> _docPlaces = ValueNotifier(0);
  int _docPlacesSeen = 0;
  String? _docAnchorsOf;
  final Map<String, int?> _docAnchors = {};
  // ignore: cancel_subscriptions
  StreamSubscription<String>? _marginPrefsSub; // (cancelled in _disposeMargin)

  @override
  Future<String?>? cardOfferOnLeave() => _studyTools.offerCardsOnLeave();

  /// The note is being presented: its pages are not drawn here (the presentation draws them, with the same keys).
  bool _presenting = false;

  /// The bookmarked pages of the note.
  final ValueNotifier<List<PageBookmark>> _bookmarks = ValueNotifier(const []);

  /// What the note cards of a board show of their notes (see `editor_board.dart`).
  late final BoardController _boardCards = BoardController(widget.repository);
  LockMode _lockMode = LockMode.none;

  /// Comments beside the page: whether the settled ones are shown, the one a reply is being written under, and the reply.
  bool _showResolved = false;
  String? _replyingTo;
  final TextEditingController _replyController = TextEditingController();

  /// The note was encrypted and its content taken out of the database: nothing of it may be written back.
  bool _sealedAway = false;
  final ValueNotifier<int> _undoTick = ValueNotifier(0);

  // finding words in the note (editor_find.dart)
  bool get _findOpen => _panels.findOpen;
  set _findOpen(bool v) => _panels.findOpen = v;
  SearchQuery _findQuery = const SearchQuery('');
  List<_FindMatch> _found = const [];
  int _foundAt = -1;
  String? _findNote;
  final TextEditingController _findField = TextEditingController();
  final FocusNode _findFocus = FocusNode();
  bool _replaceOpen = false;
  final TextEditingController _replaceField = TextEditingController();
  final FocusNode _replaceFocus = FocusNode();
  /// The handwriting an answer cites, outlined for a moment (see [_showCitation]).
  ({int page, Rect area})? _cited;
  Timer? _citedTimer;
  StreamSubscription<Destination>? _destinationSub;

  Timer? _findDebounce;
  int _findRun = 0;

  Future<bool> _load({bool reload = false, int? expectedSignature}) async {
    try {
      final stamp = (await widget.repository.noteTimes(widget.noteId))?.edited;
      final note = await widget.repository.loadNote(widget.noteId);
      if (note == null) {
        throw StateError('note ${widget.noteId} no longer exists');
      }

      var pdfPath = note.pdfPath;
      String? warning;
      NotePdfDocument? doc;
      var table = note.pdfs;
      final opened = <String, PdfDocument>{};
      if (pdfPath != null && table != null) {
        // a note with several PDFs: all of them must be there, as the pages are drawn from each
        try {
          for (final file in table.files) {
            if (!await File(file.path).exists()) throw StateError(tr('The PDF of this note is missing ({name}); its annotations were kept.', {'name': file.name}));
            final d = await openPdfFile(file.path);
            opened[file.path] = d;
            if (d.pages.length != file.pages) throw StateError('${file.name}: ${d.pages.length} pages, not ${file.pages}');
          }
          doc = NotePdfDocument.table([for (final file in table.files) opened[file.path]!], table.layout);
        } catch (e) {
          for (final d in opened.values) {
            d.dispose();
          }
          opened.clear();
          warning = userMessage(e);
          table = null;
          pdfPath = null;
        }
      } else if (pdfPath != null && !await File(pdfPath).exists()) {
        warning = tr('The PDF of this note is missing ({name}); its annotations were kept.', {'name': note.pdfName});
        pdfPath = null;
      } else if (pdfPath != null) {
        try {
          doc = NotePdfDocument.single(await openPdfFile(pdfPath));
        } catch (e) {
          warning = tr('The PDF of this note could not be opened: {error}', {'error': userMessage(e)});
          pdfPath = null;
        }
      }

      int savedPage = 0;
      if (!reload && widget.initialFind == null && widget.initialPage == 0 && widget.navigation?.pending<AtCitation>(widget.noteId) == null) {
        final raw = await widget.repository.settings.get(_lastPageKey);
        savedPage = int.tryParse(raw ?? '') ?? 0;
      }
      if (!mounted) {
        doc?.dispose();
        for (final d in opened.values) {
          d.dispose();
        }
        return false;
      }
      if (reload && (_writing > 0 || (expectedSignature != null && _signature() != expectedSignature))) {
        doc?.dispose();
        for (final d in opened.values) {
          d.dispose();
        }
        return false;
      }
      final oldDoc = reload ? _pdfDocument : null;
      final oldTableDocs = List.of(_tableDocs.values);
      final oldBoxes = reload ? [for (final list in _textBoxesPerPage.values) ...list] : const <TextBoxWidgetModel>[];
      setState(() {
        // (read with the note itself: a locked note is never taken for an open one, not even for a moment)
        _lockMode = widget.locks == null ? LockMode.none : LockMode.of(note.lockMode);
        _titleController.text = note.title;
        _background = note.background;
        _layers = note.layers;
        _pageFormat = note.pageFormat;
        _themeImage = note.themeImage;
        _folderThemeImage = note.folderThemeImage;
        _landscape = note.landscape;
        _nativePages = Set.of(note.nativePages);
        _documentPageKept = note.documentPage;
        _marginLeft = note.marginLeft;
        _marginRight = note.marginRight;
        _marginTop = note.marginTop;
        _marginBottom = note.marginBottom;
        _documentController.text = note.documentText;
        _documentController.attributes
          ..clear()
          ..addAll(note.documentSpans);
        _undoStack.clear();
        _undoImagePaths.clear();
        _strokesPerPage
          ..clear()
          ..addAll(note.strokes);
        _highlightsPerPage
          ..clear()
          ..addAll(note.highlights);
        _imagesPerPage
          ..clear()
          ..addAll(note.images);
        _rememberCurrentImagePaths();
        _textBoxesPerPage
          ..clear()
          ..addAll(note.textBoxes);
        if (reload && oldBoxes.contains(_activeSelectedBox)) _activeSelectedBox = null;
        for (final boxes in note.textBoxes.values) {
          boxes.forEach(_attachBox);
        }
        _boxes.layouts.clear();
        _boxes.reflowAll(); // (the frames of a text that runs on from page to page get their parts)
        _importedPdfName = pdfPath == null ? null : note.pdfName;
        _pdfFilePath = pdfPath;
        _pdfSha256 = note.pdfSha256;
        _pdfDocument = doc;
        _pdfTable = table;
        _forms.useSource(PdfFormSource.forNote(table: table, path: pdfPath));
        _forms.replaceValues(note.formValues);
        _inkLooks
          ..clear()
          ..addAll(note.inkLooks);
        _inkFeatures.clearLookCache();
        _inkFeatures.lookPeek = null;
        _tableDocs
          ..clear()
          ..addAll(opened);
        _totalPages = doc?.pages.length ?? 0;
        if (doc != null) _applyPageSizes(doc);
        _loaded = true;
        _originChanged();
        _applyStartMode();
        if (!_ready.isCompleted) _ready.complete();
        _lastSavedSignature = _signature();
        _dbStamp = stamp;
        _metaBase = _captureMeta();
        _refs.readCitationStyle();
        _media.loadSoundMarks();
        widget.repository.isFavorite(widget.noteId).then((v) {
          if (mounted && v != _favorite) setState(() => _favorite = v);
        });
        widget.bookmarks?.list(widget.noteId).then((marks) {
          if (mounted) _bookmarks.value = marks;
        });
        _undoStack.onPush = () {
          _rememberCurrentImagePaths();
          _absorbMeta();
          _undoTick.value++; // (the undo buttons follow it: a line written is no setState)
        };
      });
      if (oldDoc != null || oldTableDocs.isNotEmpty || oldBoxes.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          oldDoc?.dispose();
          for (final d in oldTableDocs) {
            d.dispose();
          }
          for (final box in oldBoxes) {
            box.dispose();
          }
        });
      }
      if (kIsWeb) await _holdPictures(); // (a live session and a copy of a picture read them at once)
      if (!mounted) return false;
      _warnMissingExtensionBrushes();
      if (reload) return true;
      if (widget.collab != null) _bindLive();
      unawaited(_lookForNewerCopy());
      unawaited(_reader.restore().then((_) => _reader.startIndex()));
      final find = widget.initialFind;
      if (find != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _openFind(query: find, page: math.max(0, widget.initialPage)) : null);
      } else {
        final target = widget.initialPage > 0 ? widget.initialPage : savedPage;
        _lastSavedPage = target;
        if (target > 0) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _jumpToPage(target.clamp(0, math.max(0, _pageCount - 1)));
          });
        }
      }
      if (warning != null && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(warning)));
      }
      return true;
    } catch (e, st) {
      // (the screen shows only the error: where it came from goes to the log)
      debugPrint('The note ${widget.noteId} could not be opened: $e\n$st');
      if (!reload && mounted) setState(() => _loadError = e);
      if (!_ready.isCompleted) _ready.complete();
      if (!_looked.isCompleted) _looked.complete();
      return false;
    }
  }

  void Function()? _releasePictures;

  /// Keeps the note's pictures loaded while it is open (in a browser, files are loaded when they are wanted).
  Future<void> _holdPictures() async {
    final release = await holdWebFiles([for (final list in _imagesPerPage.values) for (final m in list) m.path]);
    if (!mounted) return release();
    _releasePictures?.call();
    _releasePictures = release;
  }

  /// The tab of this note is shown again after it was out of sight: what came to the note meanwhile is taken (a newer copy from the
  /// cloud or a share, or what another device wrote into the database), unless there is something here that is not saved, or a live
  /// session is on.
  @override
  Future<void> refreshFromStore() async {
    if (!mounted || !_loaded || _sealedAway || _live != null || _refreshingFromStore) return;
    _refreshingFromStore = true;
    try {
      await _saveChain;
      if (!mounted || !_loaded || _sealedAway || _live != null) return;
      if (_writing > 0 || _signature() != _lastSavedSignature) {
        await _saveNow(); // (what is here wins)
        return;
      }
      final before = _lastSavedSignature;
      await _lookForNewerCopy();
      if (!mounted || _live != null || _writing > 0 || _signature() != _lastSavedSignature || _lastSavedSignature != before) return;
      final t = await widget.repository.noteTimes(widget.noteId);
      if (!mounted || _live != null || _writing > 0 || _signature() != _lastSavedSignature) return;
      if (!_session.hasExternalUpdate(t?.edited)) return;
      final reloaded = await _load(reload: true, expectedSignature: _signature());
      if (reloaded && mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(tr('Updated: a newer copy of this note came from the cloud'))));
    } finally {
      _refreshingFromStore = false;
    }
  }

  /// The note is on the screen as it is here; a look whether the cloud folder has a newer copy, which replaces it if the person has not
  /// started on the note by then (nor a live session) - the note never waits for this.
  Future<void> _lookForNewerCopy() async {
    final pull = widget.pullLatest;
    if (pull == null) {
      if (!_looked.isCompleted) _looked.complete();
      return;
    }
    final before = _lastSavedSignature;
    try {
      final taken = await pull(widget.noteId, () => mounted && _live == null && _writing == 0 && _lastSavedSignature == before && _signature() == before);
      if (!taken || !mounted || _writing > 0 || _signature() != before) return;
      final reloaded = await _load(reload: true, expectedSignature: before);
      if (reloaded && mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(tr('Updated: a newer copy of this note came from the cloud'))));
    } catch (e) {
      debugPrint('[cloud] newer copy of ${widget.noteId}: $e');
    } finally {
      if (!_looked.isCompleted) _looked.complete();
    }
  }

  /// Every setState is a possible change: save shortly after the last one.
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _scheduleSave();
    _media.observeLecture();
    // a line of the pen for curves is finished when the pen is put down (another tool, another mode)
    if (_penPath != null && !_penToolOn && _penGrab == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _penPath != null && !_penToolOn) _finishPenPath();
      });
    }
  }

  void _scheduleSave() {
    if (!_loaded) return;
    _changes++; // (the word changes only when something is really written: opening a note asks for saves that find nothing new)
    _saveCtrl.scheduleDebounce(const Duration(milliseconds: 800), _saveNow);
    _metaSoon(); // so is what changed that is not a stroke, for the undo button
    _originHeld();
    if (_inkFeatures.ink != null) {
      _inkCheckTimer?.cancel();
      final wait = widget.inkIdle < const Duration(milliseconds: 250) ? widget.inkIdle : const Duration(milliseconds: 250);
      _inkCheckTimer = Timer(wait, () {
        if (mounted) _inkMaybeChanged(); // the writing that changed is read again, a moment later
      });
    }
    if (_questionMarksOn || _math.workMarks.hasMarks) _margin.refreshSoon(); // (a question mark or a checked line written, erased or undone)
    _inkFeatures.refreshInkSpellingSoon();
    if (_inkFeatures.checkOn) _math.scheduleRefreshMarks(const Duration(milliseconds: 300));
    _live?.localChanged(); // what changed goes to the others, a moment later
  }

  /// Tells the reader only when the writing is not what it was: every setState comes here, and one that restarts the reader's idle wait
  /// for a tool switch or a selection would keep it from ever starting (a repeating setState used to starve it).
  void _inkMaybeChanged() {
    final ink = _inkFeatures.ink;
    if (ink == null) return;
    final stamp = Object.hash(
      _layers.fingerprint,
      _pdfFilePath,
      _totalPages,
      Object.hashAll(_nativePages),
      Object.hashAll([for (final e in _strokesPerPage.entries) for (final s in e.value) Object.hash(e.key, s.stamp)]),
    );
    if (stamp == _inkSeen) return;
    _inkSeen = stamp;
    ink.changed();
  }

  NoteData _snapshot() => NoteData(
    id: widget.noteId,
    title: _titleController.text,
    background: _background,
    layers: _layers,
    pageFormat: _pageFormat,
    landscape: _landscape,
    marginLeft: _marginLeft,
    marginRight: _marginRight,
    marginTop: _marginTop,
    marginBottom: _marginBottom,
    documentText: _documentController.text,
    documentSpans: List.of(_documentController.attributes),
    pdfName: _pdfFilePath == null ? null : _importedPdfName,
    pdfPath: _pdfFilePath,
    pdfSha256: _pdfFilePath == null ? null : _pdfSha256,
    pdfPageCount: _pdfFilePath == null ? null : _totalPages,
    pdfs: _pdfFilePath == null ? null : _pdfTable,
    nativePages: _pdfFilePath == null ? null : Set.of(_nativePages),
    documentPage: _pdfFilePath == null ? null : _documentPageKept,
    formValues: {for (final e in _forms.values.entries) e.key: List.of(e.value)},
    inkLooks: Map.of(_inkLooks),
    strokes: {for (final e in _strokesPerPage.entries) e.key: List.of(e.value)},
    textBoxes: {
      for (final e in _textBoxesPerPage.entries) e.key: [for (final b in e.value) b.frozenCopy()],
    },
    highlights: {for (final e in _highlightsPerPage.entries) e.key: List.of(e.value)},
    images: {for (final e in _imagesPerPage.entries) e.key: List.of(e.value)},
  );

  /// Live mutable view of the editor's current collections (for collab sync and history restore).
  NoteData _liveNote() => NoteData(
    id: widget.noteId,
    title: _titleController.text,
    background: _background,
    layers: _layers,
    pageFormat: _pageFormat,
    landscape: _landscape,
    marginLeft: _marginLeft,
    marginRight: _marginRight,
    marginTop: _marginTop,
    marginBottom: _marginBottom,
    documentText: _documentController.text,
    documentSpans: _documentController.attributes,
    pdfName: _pdfFilePath == null ? null : _importedPdfName,
    pdfPath: _pdfFilePath,
    pdfSha256: _pdfFilePath == null ? null : _pdfSha256,
    pdfPageCount: _pdfFilePath == null ? null : _totalPages,
    pdfs: _pdfFilePath == null ? null : _pdfTable,
    nativePages: _pdfFilePath == null ? null : _nativePages,
    documentPage: _pdfFilePath == null ? null : _documentPageKept,
    formValues: _forms.values,
    inkLooks: _inkLooks,
    strokes: _strokesPerPage,
    textBoxes: _textBoxesPerPage,
    highlights: _highlightsPerPage,
    images: _imagesPerPage,
  );

  /// Cheap fingerprint of everything that is saved, so that UI-only setStates
  /// (mode switches, selections) do not rewrite the note.
  int _signature() => Object.hashAll([
    _titleController.text,
    _background,
    _layers.fingerprint,
    _pageFormat,
    _landscape,
    _marginLeft,
    _marginRight,
    _marginTop,
    _marginBottom,
    _documentController.text,
    ..._documentController.attributes.map(
      (a) => a.fingerprint
    ),
    _pdfFilePath == null ? null : _importedPdfName,
    _pdfFilePath,
    _pdfFilePath == null ? null : _pdfSha256,
    _pdfTable?.toJsonText(),
    _totalPages,
    _forms.signature,
    for (final l in _inkLooks.values) Object.hash(l.id, l.at, l.shown, l.text, l.print, l.x, l.y, l.beside.length),
    ..._nativePages,
    _documentPageKept,
    for (final e in _strokesPerPage.entries)
      for (final s in e.value)
        Object.hash(e.key, s.stamp),
    for (final e in _textBoxesPerPage.entries)
      for (final b in e.value)
        Object.hash(
          e.key,
          b.id,
          b.layer,
          b.group,
          b.author,
          b.chainId,
          b.chainOrder,
          b.position,
          b.size,
          b.fontSize,
          b.style,
          b.text,
          Object.hashAll(
            b.attributes.map(
              (a) => a.fingerprint
            )
          ),
        ),
    for (final e in _highlightsPerPage.entries)
      for (final h in e.value) Object.hash(e.key, h.id, h.rect, h.color, h.commentBox, h.author),
    for (final e in _imagesPerPage.entries)
      for (final m in e.value) Object.hash(e.key, m.id, m.path, m.layer, m.group, m.author, m.position, m.size),
  ]);

  @visibleForTesting
  int debugSignature() => _signature();

  @visibleForTesting
  NoteData debugSnapshot() => _snapshot();

  @visibleForTesting
  Map<int, List<DrawingStroke>> get debugStrokesPerPage => _strokesPerPage;

  @visibleForTesting
  ValueNotifier<PdfPageWords?> debugWordsOf(int page) => _wordsNotifier(page);

  @visibleForTesting
  String debugVisibleEchoText() => _refs.visibleEchoText();

  @visibleForTesting
  void debugEchoesOnView() => _refs.echoesOnView();

  @visibleForTesting
  Map<int, List<TextBoxWidgetModel>> get debugTextBoxesPerPage => _textBoxesPerPage;

  @visibleForTesting
  Map<int, List<PdfHighlight>> get debugHighlightsPerPage => _highlightsPerPage;

  @visibleForTesting
  Map<int, List<ImageItem>> get debugImagesPerPage => _imagesPerPage;

  @visibleForTesting
  int get debugWriting => _writing;

  @visibleForTesting
  NoteSaveState get debugSaveState => _saveState.value;

  @visibleForTesting
  Future<void> debugSaveNow() => _saveNow();

  @visibleForTesting
  Future<bool> debugReload({int? expectedSignature}) => _load(reload: true, expectedSignature: expectedSignature);

  @visibleForTesting
  List<(String, String?, String)> get debugPdfEditUndo => _pdfEditUndo;

  @visibleForTesting
  Set<String> get debugPdfShaped => _pdfShaped;

  @visibleForTesting
  void debugRecordImagePath(String path) => _rememberImagePath(path);

  @visibleForTesting
  Map<String, InkLook> get debugInkLooks => _inkLooks;

  @visibleForTesting
  void debugSetLooks(Map<String, InkLook> after) => _inkFeatures.setLooks(after);

  @visibleForTesting
  bool debugUndo() => _undoStack.undo();

  @visibleForTesting
  DateTime? get debugDbStamp => _dbStamp;

  @visibleForTesting
  set debugDbStamp(DateTime? value) => _dbStamp = value;

  @visibleForTesting
  Future<void> debugRefreshDbStamp() => _refreshDbStamp();

  /// Refreshes [_dbStamp] from the database after an internal auxiliary write
  /// (theme image, kept AI output, handwriting correction, lock metadata) so
  /// subsequent saves and [refreshFromStore] see our own stamp.
  Future<void> _refreshDbStamp() => _session.refreshDbStamp(isAlive: () => mounted);

  Future<void> _saveNow() {
    _rememberCurrentImagePaths();
    final sig = _signature();
    // (the mode a note was left in is a setting, kept even when the note itself has nothing new to write, or is encrypted)
    if (_loaded && _modeSettingsChanged && (_sealedAway || (_writing == 0 && sig == _lastSavedSignature))) {
      unawaited(_writeModeSettings().catchError((Object e) => debugPrint('saving mode settings failed: $e')));
    }
    if (_sealedAway) return _saveChain; // (an encrypted note is not written back)
    final changes = _changes;
    final skip = !_loaded ||
        (_writing == 0 && sig == _lastSavedSignature) ||
        (_writing > 0 && sig == _queuedSignature);
    if (skip) {
      // (nothing new to write: once what is being written is through, it is all saved; no step is added to the chain)
      if (_loaded && _writing == 0) {
        _confirmedChanges = changes;
        _settleSaveState();
      }
      return _saveChain;
    }
    _writing++;
    _queuedSignature = sig;
    if (mounted) _saveState.value = NoteSaveState.saving;
    final note = _snapshot();
    // one save at a time, in order
    return _saveCtrl.enqueue(() async {
      var committed = false;
      try {
        final result = await _session.saveWithConflictResolution(
          note: note,
          conflictCopyTitle: (remoteTitle) => '${remoteTitle.isEmpty ? tr('Untitled') : remoteTitle} (${tr('conflict copy')})',
        );
        switch (result.status) {
          case EditorSaveStatus.committed:
            committed = true;
            if (changes > _confirmedChanges) _confirmedChanges = changes;
            _savedNow();
            _saveCtrl.recordSuccess(sig);
            if (result.madeCopy && mounted) {
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                SnackBar(content: Text(tr('This note was changed elsewhere; the other version was kept as a copy.'))),
              );
            }
          case EditorSaveStatus.deleted:
            _saveCtrl.recordFailure();
            if (mounted) _saveState.value = NoteSaveState.failed;
            _noteDeletedElsewhere();
          case EditorSaveStatus.secondConflict:
            _saveCtrl.recordFailure();
            if (mounted) _saveState.value = NoteSaveState.failed;
            _saveFailed(StateError('conflict'));
        }
      } catch (e) {
        _saveCtrl.recordFailure(); // try again on the next change
        debugPrint('saving note failed: $e');
        if (mounted) _saveState.value = NoteSaveState.failed;
        _saveFailed(e);
      } finally {
        _writing--;
        if (_writing == 0) _queuedSignature = null;
        _settleSaveState();
      }
      if (committed) {
        // (only when there is something to write: one more step in this chain is one more the tests' fake clock has to turn)
        if (_modeSettingsChanged) {
          try {
            await _writeModeSettings();
          } catch (e) {
            debugPrint('saving mode settings after save failed: $e');
          }
        }
      }
    });
  }

  /// Tells the person once when the note was deleted externally; does not resurrect or retry endlessly.
  void _noteDeletedElsewhere() {
    _saveCtrl.cancelTimers();
    if (!mounted) {
      _saveFailures++;
      return;
    }
    if (_saveFailures == 0) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(tr('This note was deleted elsewhere.'))),
      );
    }
    _saveFailures++;
  }

  /// A save did not go through (no room left on the device, the database is locked): the person is told, once, and it is tried again
  /// after 3 seconds, then 10, then every 30, for as long as the note is open, and not only when something changes.
  void _saveFailed(Object e) {
    if (!mounted) {
      _saveFailures++;
      return;
    }
    _saveCtrl.scheduleRetry(() => unawaited(_saveNow()));
    if (_saveFailures == 1) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        duration: const Duration(seconds: 30),
        content: Text.verbatim(tr('The note could not be saved: {error}. It is tried again.', {'error': userMessage(e)})),
        action: SnackBarAction(label: tr('Try now'), onPressed: () => unawaited(_saveNow())),
      ));
    }
  }

  /// A save went through; after failed ones, the person is told that the note is safe.
  void _savedNow() {
    if (_saveFailures == 0) return;
    _saveFailures = 0;
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(tr('The note is saved again'))));
  }

  /// A system that moves the app out of sight may stop it without warning (Android does, to free
  /// memory): what was drawn in the last moments is written now, not when the timer would fire.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _saveCtrl.cancelTimers();
      _saveNow();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // (asking for the library makes this run again when it changes: after a sync, or a folder was given a style)
    if (CitationScope.maybeOf(context) != null && _loaded) _refs.readCitationStyle();
  }

  @override
  void dispose() {
    _releasePictures?.call();
    _endFastInk(cancel: true);
    _inkCheckTimer?.cancel();
    _pencilSub?.cancel();
    _studyTools.dispose();
    _math.dispose();
    _refs.dispose();
    _panelActions.dispose();
    _inkFeatures.dispose();
    _media.dispose();
    _mouseMenu.remove();
    _pdfContentTimer?.cancel();
    _audio.dispose();
    _collab.dispose();
    _inkView.dispose();
    _disposeMargin();
    _disposeOrigin();
    _agentChanges.dispose(); // (before the texts it listens to)
    _agentLaidOut.dispose();
    _card?.dispose();
    _card = null;
    _media.finishLectureOnClose();
    _bookmarks.dispose();
    _boardCards.dispose();
    _exports.dispose();
    _tutorPage.dispose();
    Brushes.changes.removeListener(_onBrushesChanged);
    widget.extensions?.removeListener(_onBrushesChanged);
    if (_hooks != null) widget.collab?.unregisterEditor(widget.noteId, _hooks!);
    _releaseLive();
    WidgetsBinding.instance.removeObserver(this);
    _shortcuts.removeHandler(_onShortcut);
    widget.readAloud?.stop(); // (the reading stops with the note)
    _assistant?.dispose();
    _generatedTick.dispose();
    _assistantMade.dispose();
    _assistantQuote.dispose();
    _endPictureEdit(null);
    widget.features?.removeListener(_math.syncMathCheck);
    _reader.dispose();
    _saveCtrl.dispose();
    _pageSaveTimer?.cancel();
    _saveLastPage();
    _scrollLook?.cancel();
    _sharpenTimer?.cancel();
    _jobs.dispose();
    _pdfLinks.dispose();
    _pageScroll.removeListener(_schedulePrefetch);
    _pageScroll.removeListener(_refs.echoesOnView);
    _pageScroll.removeListener(_announceView);
    _pageScroll.removeListener(_lookForSheets);
    _pageScroll.removeListener(_scheduleSavePage);
    _pageScroll.dispose();
    _textScroll.dispose();
    _view.dispose();
    _hScroll.dispose();
    _findDebounce?.cancel();
    _citedTimer?.cancel();
    _destinationSub?.cancel();
    _hover.dispose();
    _inkTick.dispose();
    _zoomBox.dispose();
    _sel.dispose();
    _boxes.dispose();
    _lay.dispose();
    _panels.removeListener(_panelsChanged);
    _coach?.dispose();
    _coach = null;
    _panels.dispose();
    _tools.removeListener(_toolsChanged);
    _tools.dispose();
    _viewTick.dispose();
    widget.spell?.removeListener(_inkDictionaryChanged);
    _metaTimer?.cancel();
    _undoTick.dispose();
    _penDownNote.dispose();
    _drawTools.dispose();
    for (final n in _inkRevisions.values) {
      n.dispose();
    }
    _findField.dispose();
    _findFocus.dispose();
    _replaceField.dispose();
    _replaceFocus.dispose();
    _zoomSettle?.cancel();
    _dragScroll?.cancel();
    _stopWatchingDrag();
    for (final shown in _hiRes.values) {
      shown.value?.dispose();
      shown.dispose();
    }
    for (final words in _wordsOf.values) {
      words.dispose();
    }
    for (final data in _thumbs.values) {
      data.release();
    }
    _closePdfEditor();
    // (the files the PDF was in before its edits and page changes go once the note is saved with the one it is in now: if that save
    // fails, the note still has a file to open)
    final keep = _pdfFilePath;
    final inUse = {for (final file in _pdfTable?.files ?? const <NotePdf>[]) file.path};
    // (files that were added to the note and then taken back, or taken out of it, are not kept)
    final superseded = [for (final (path, _, _) in _pdfEditUndo) path, ..._pdfShaped, ..._tableDocs.keys].where((path) => path != keep && !inUse.contains(path)).toList();
    _pdfEditUndo.clear();
    _pdfShaped.clear();
    _pdfEdit.dispose();
    for (final data in _pagesRead.values) {
      data.release();
    }
    _pagesRead.clear();
    _pdfDocument?.dispose();
    for (final d in _tableDocs.values) {
      d.dispose();
    }
    _tableDocs.clear();
    // flush, and only free the controllers once the save has read them
    _saveNow().whenComplete(() async {
      final canDelete = _lastSavedSignature != null;
      _titleController.dispose();
      _replyController.dispose();
      for (var pageBoxes in _textBoxesPerPage.values) {
        for (var box in pageBoxes) {
          box.dispose();
        }
      }
      _documentController.dispose();
      _documentUndo.dispose();
      _readPieces.dispose();
      if (!canDelete) return;
      for (final path in superseded) {
        try {
          if (!await widget.repository.fileInUse(path)) {
            await File(path).delete();
          }
        } catch (_) {
          // already gone, or DB closed during teardown
        }
      }
    });
    _docLayout.dispose();
    _forms.dispose();
    _saveState.dispose();
    super.dispose();
  }


  final Map<int, GlobalKey<SelectionAreaState>> _areaKeys = {};

  /// The text layer of each page of a PDF (see [PdfTextLayer]).
  final Map<int, GlobalKey> _layerKeys = {};

  /// Whether this is a computer with a mouse (a double tap is for touch screens).
  bool get _desktop =>
      !kIsWeb && (defaultTargetPlatform == TargetPlatform.linux || defaultTargetPlatform == TargetPlatform.windows || defaultTargetPlatform == TargetPlatform.macOS);

  String? get _lastClipboardProblem => _boxes.lastClipboardProblem;
  set _lastClipboardProblem(String? v) => _boxes.lastClipboardProblem = v;

  void _setLoadingPdf(bool v) => setState(() => _isLoadingPdf = v);

  Widget _titleBox(bool phone, double width, Widget field) => phone ? Expanded(child: field) : SizedBox(width: width, child: field);

  /// Save-state icon placed inside the title field's suffix slot on phones too narrow to give the icon a place of its own: nothing is
  /// shown once the note is saved.
  Widget _narrowSaveState() => ValueListenableBuilder<NoteSaveState>(
        valueListenable: _saveState,
        builder: (context, state, _) =>
            state == NoteSaveState.saved ? const SizedBox.shrink() : SaveStateLabel(state: _saveState, compact: true, onRetry: _saveNow),
      );

  @override
  Widget build(BuildContext context) {
    _studyTools.watchSheetPdf();
    _toolsSeen = _toolsLook();
    if (!_loaded) {
      if (_loadError != null) {
        return Scaffold(
          appBar: AppBar(
            leading: widget.onLeave != null
                ? IconButton(
                    key: const ValueKey('editor-error-back'),
                    tooltip: tr('Back'),
                    icon: const BackButtonIcon(),
                    onPressed: widget.onLeave,
                  )
                : null,
          ),
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text.verbatim(
                    tr('Could not open the note: {error}', {'error': userMessage(_loadError!)}),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton(
                        key: const ValueKey('editor-retry'),
                        onPressed: () {
                          setState(() => _loadError = null);
                          _load();
                        },
                        child: Text(tr('Try again')),
                      ),
                      if (widget.onLeave != null || Navigator.canPop(context))
                        OutlinedButton(
                          key: const ValueKey('editor-close'),
                          onPressed: widget.onLeave ?? () => Navigator.of(context).maybePop(),
                          child: Text(tr('Close')),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      }
      return const Scaffold(
        body: Center(child: CircularProgressIndicator.adaptive()),
      );
    }
    // the title gets the room it needs (up to half the width); the buttons take the rest and scroll sideways if it is too little
    final screenWidth = MediaQuery.sizeOf(context).width;
    final titlePainter = TextPainter(
      text: TextSpan(text: _titleController.text.isEmpty ? tr('Note title...') : _titleController.text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w400)),
      textDirection: Directionality.of(context),
      maxLines: 1,
    )..layout();
    final titleWidth = (titlePainter.width + 24).clamp(140.0, math.max(140.0, screenWidth * 0.32)).toDouble();
    titlePainter.dispose();
    final buttons = _toolbarButtons(context);
    // (the title and the buttons share one line everywhere there is room: the buttons scroll sideways when they are too many)
    // (on a phone the title row holds no tools, in any mode: they are below the page)
    final phone = _phoneBars;
    final narrow = phone && screenWidth < 390; // (the title needs the room of the save icon)
    return CitationStyleScope(
      style: _citationStyle,
      wholeText: _refs.noteCitationText,
      child: FocusTraversalGroup(policy: OrderedTraversalPolicy(), child: Scaffold(
      appBar: FingerBar(
        theme: phone ? _fingerTheme(context) : null,
        child: AppBar(
        toolbarHeight: phone ? 48 : kToolbarHeight,
        // on a phone the note has the whole screen, so the way back to the notes is here
        leading: widget.onLeave != null && MediaQuery.sizeOf(context).width < 600
            ? IconButton(key: const ValueKey('editor-back'), tooltip: tr('Back'), icon: const BackButtonIcon(), onPressed: widget.onLeave)
            : null,
        // (not centred: a centred title only gets the room that is free on both sides, so the actions on the right would eat it twice)
        centerTitle: phone ? false : null,
        titleSpacing: phone ? 4 : 16,
        title: _focusGroup(1, Row(children: [
         _titleBox(phone, titleWidth, TextField(
            controller: _titleController,
            onChanged: (_) {
              _scheduleSave();
              setState(() {}); // the field grows with the title
            },
            style: phone ? Theme.of(context).textTheme.titleLarge : const TextStyle(fontSize: 18, fontWeight: FontWeight.w400),
            // (a plain title, not a box: the theme's field border is switched off in every state)
            decoration: InputDecoration(
              hintText: tr('Note title...'),
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              disabledBorder: InputBorder.none,
              isDense: true,
              // (a finger needs the 48 dp of the bar to land in)
              contentPadding: EdgeInsets.symmetric(vertical: fingerFriendly(context) ? 10.5 : 0),
              suffixIcon: narrow ? _narrowSaveState() : null,
              suffixIconConstraints: narrow ? const BoxConstraints(minWidth: 0, minHeight: 0) : null,
            ),
          )),
         // (the tools follow the title directly and scroll sideways when they are too many)
         // (whether it is saved: a quiet icon, the word in its tooltip)
         if (!narrow) Padding(padding: const EdgeInsetsDirectional.only(start: 8), child: SaveStateLabel(state: _saveState, compact: true, onRetry: _saveNow)),
         if (AppScope.maybeOf(context)?.focus case final focus?) FocusChip(focus: focus),
         if (!phone) Expanded(child: Padding(padding: const EdgeInsetsDirectional.only(start: 12), child: _topLine(buttons))),
        ])),
        actions: [
          // (beside the buttons, so that it is always in reach)
          _focusGroup(2, _undoRedoButtons()),
          if (_openBesideButton() case final beside?) _focusGroup(2, beside),
          if (phone) _focusGroup(2, _modeMenuButton()),
          if (phone) _focusGroup(2, _phoneToolbarMenu()) else ...[if (_toolbarProfileMenu() case final menu?) _focusGroup(2, menu), _focusGroup(2, _customizeToolbarButton())],
        ],
      )),
      // formatting bar for whatever Markdown is being edited right now
      bottomNavigationBar: switch (_bottomBars()) { final bars? => _focusGroup(7, phone ? Theme(data: _fingerTheme(context), child: bars) : bars), null => null },
      body: _withDrawBar(
        Column(
          children: [
            if (_studyTools.sheet case final sheet? when !_presenting) _studyTools.sheetStrip(sheet),
            if (_findOpen && !_panelActions.roomForSidePanel) _findBar(),
            Expanded(
              child: Stack(
                key: _areaKey,
                children: [
                  _CanvasKeyboardArea(child: RepaintBoundary(key: _surfaceKey, child: LayoutBuilder(builder: (context, box) => _infinite ? _canvasArea(box) : _pagesArea(box)))),
                  Positioned.fill(child: _agentMarks()),
                  if (!_textView) PositionedDirectional(start: 8, top: 8, child: _buildZoomControls()),
                  if (!_inkChipHidden) PositionedDirectional(end: 56, top: 8, child: _inkFeatures.inkProgressChip()),
                  // (over the zoom buttons: near the top of the page they would lie on the tools of what is selected)
                  ..._toolsOverSurface(),
                  if (!_infinite && !_textView)
                  PositionedDirectional(
                    end: 0,
                    top: 0,
                    bottom: 0,
                    width: 40,
                    child: AnimatedBuilder(
                      animation: Listenable.merge([_textChanges, _collab]),
                      builder: (context, _) => PageScrollbar(
                        controller: _pageScroll,
                        pageCount: _scrollStops,
                        onJumpToPage: _jumpToStop,
                        previewBuilder: _stopPreview,
                        markers: _presenceMarkers(),
                      ),
                    ),
                  ),
                  if (!_infinite && !_presenting) _marginOverlay(),
                  if (_card != null) Positioned.fill(child: _selectionCardLayer()),
                  if (_pickingOn) _eyedropperLayer(),
                  _eyedropperLoupe(),
                ],
              ),
            ),
            _zoomBoxStrip(),
            _agentReviewBar(),
            if (_coachOpen && !_panelActions.roomForSidePanel) _coachDock(),
          ],
        ),
      ),
      ),
      ),
    );
  }

  final UndoStack _undoStack = UndoStack();

  /// What the assistant changed and the person has not yet kept or taken back (see editor_agent_changes.dart).
  late final AgentChanges _agentChanges = AgentChanges()
    ..order = _compareAgentChanges
    ..there = _agentHas;
  final ValueNotifier<int> _agentLaidOut = ValueNotifier(0);
  _AgentSeen? _agentSeen;
  bool _agentPages = false;
  final List<({int page, List<DrawingStroke> strokes})> _agentStrokeSteps = [];

  /// The text the assistant left in each text box it added (to tell whether the person changed it since).
  final Expando<String> _agentBoxText = Expando<String>();

  /// Strokes rubbed out during the current stroke of the eraser, with where
  /// they were; one gesture is one step.
  final List<({int page, int index, DrawingStroke stroke})> _erased = [];

  /// The pieces the pixel eraser left of lines in the gesture that is going on, by page.
  final Map<int, List<DrawingStroke>> _cutPieces = {};

  /// Where the eraser was at the event before, while it is down (see `_eraseAt`).
  ({int page, Offset at})? _eraseLast;

  /// Where the drawings being moved were, to take the move back.
  ({
    List<DrawingStroke> strokes,
    List<List<Offset>> points,
    List<TextBoxWidgetModel> boxes,
    List<Offset> boxAt,
    List<ImageItem> images,
    List<Offset> imageAt,
    int page,
  })? _strokeDragStart;


  /// The shape of each text box as it is drawn, to export it as big as it is here.
  Map<String, GlobalKey> get _boxKeys => _boxes.keys;

  /// Where a pull on the corner handle of [box] started: its height then.
  double? get _resizeFrom => _boxes.resizeFrom;
  set _resizeFrom(double? v) => _boxes.resizeFrom = v;


}

class _ExportHost implements EditorExportHost {
  final _FixedPageNoteEditorState _s;
  const _ExportHost(this._s);

  @override
  BuildContext get context => _s.context;
  @override
  bool get mounted => _s.mounted;
  @override
  Future<void> get ready => _s.ready;
  @override
  bool get isLoadingPdf => _s._isLoadingPdf;
  @override
  void setLoadingPdf(bool loading) => _s._setLoadingPdf(loading);
  @override
  Future<void> saveNow() => _s._saveNow();
  @override
  VisualDensity get barDensity => _s._barDensity;
  @override
  String get noteId => _s.widget.noteId;
  @override
  String get title => _s._titleController.text;
  @override
  NoteRepository get repository => _s.widget.repository;
  @override
  InkRecognizer? get handwriting => _s.widget.handwriting;
  @override
  double get stylusSensitivity => _s.widget.stylus?.effectiveSensitivity ?? 0.6;
  @override
  CollabEditorController get collab => _s._collab;
  @override
  CollabService? get collabService => _s.widget.collab;
  @override
  NotePublisher? get publisher => _s.widget.publisher;
  @override
  NoteFileService? get noteFiles => _s.widget.noteFiles;
  @override
  CardRepository? get cards => _s.widget.cards;
  @override
  ExtensionService? get extensions => _s.widget.extensions;
  @override
  bool featureOn(Feature feature) => _s._on(feature);
  @override
  bool inSettings(Feature feature) => _s._inSettings(feature);
  @override
  bool get isLocked => _s._lockMode != LockMode.none;
  @override
  bool get exportTape => _s._exportTape;
  @override
  bool get isBlank => _s._isBlank;
  @override
  bool get infinite => _s._infinite;
  @override
  bool get hasDocument => _s._hasDocument;
  @override
  bool get hasOriginSpans => _s._hasOriginSpans;
  @override
  bool get isBoard => _s._isBoard;
  @override
  PageBackground get background => _s._background;
  @override
  LayerStack get layers => _s._layers;
  @override
  double get paperWidth => _s._paperWidth;
  @override
  double get basePageHeight => _s.basePageHeight;
  @override
  double get marginLeft => _s._marginLeft;
  @override
  double get marginRight => _s._marginRight;
  @override
  double get marginTop => _s._marginTop;
  @override
  double get marginBottom => _s._marginBottom;
  @override
  LiveMarkdownController get documentController => _s._documentController;
  @override
  Set<int> get nativePages => _s._nativePages;
  @override
  int? get keptDocumentPage => _s._documentPageKept;
  @override
  Map<int, List<DrawingStroke>> get strokesPerPage => _s._strokesPerPage;
  @override
  Map<String, InkLook> get inkLooks => _s._inkLooks;
  @override
  Map<int, List<TextBoxWidgetModel>> get textBoxesPerPage => _s._textBoxesPerPage;
  @override
  Map<String, ChainLayout> get boxLayouts => _s._boxes.layouts;
  @override
  Map<int, List<PdfHighlight>> get highlightsPerPage => _s._highlightsPerPage;
  @override
  Map<int, List<ImageItem>> get imagesPerPage => _s._imagesPerPage;
  @override
  int get totalPages => _s._totalPages;
  @override
  NotePdfDocument? get pdfDocument => _s._pdfDocument;
  @override
  NotePdfs? get pdfTable => _s._pdfTable;
  @override
  String? get pdfFilePath => _s._pdfFilePath;
  @override
  String? get importedPdfName => _s._importedPdfName;
  @override
  PdfFormsController get forms => _s._forms;
  @override
  BoardController get boardCards => _s._boardCards;
  @override
  InkPrefetcher? get inkPrefetcher => _s._reader.prefetcher;
  @override
  int get visiblePage => _s._visiblePage().$1;
  @override
  double heightOf(int page) => _s._heightOf(page);
  @override
  double? shownHeight(TextBoxWidgetModel box) => _s._shownHeight(box);
  @override
  bool inGutter(TextBoxWidgetModel box) => _s._inGutter(box);
  @override
  CitationDocument? citationsFor(String text) => _s._refs.citationsFor(text);
  @override
  Future<Uint8List> pagePng(int page) => _s._pagePng(page);
  @override
  Future<void> exportDocument(String kind) => _s._media.exportDocument(kind);
  @override
  Future<void> exportWithExtension(ExtensionService service, ({InstalledExtension extension, ExtensionExporter exporter}) choice) =>
      _s._exportWithExtension(service, choice);
  @override
  void openLivePanel() => _s._openLivePanel();
}

class _StudyHost implements EditorStudyHost {
  final _FixedPageNoteEditorState _s;
  const _StudyHost(this._s);

  @override
  BuildContext get context => _s.context;
  @override
  bool get mounted => _s.mounted;
  @override
  String get noteId => _s.widget.noteId;
  @override
  bool get loaded => _s._loaded;
  @override
  bool get isBlank => _s._isBlank;
  @override
  bool get infinite => _s._infinite;
  @override
  double get paperWidth => _s._paperWidth;
  @override
  double heightOf(int page) => _s._heightOf(page);
  @override
  int get totalPages => _s._totalPages;
  @override
  int get pageCount => _s._pageCount;
  @override
  CanvasInteractionMode get mode => _s._mode;
  @override
  (int, double) visiblePage() => _s._visiblePage();
  @override
  double get visibleLeft => _s._visibleLeft;
  @override
  bool isOn(Feature feature) => _s._on(feature);
  @override
  LockMode get lockMode => _s._lockMode;
  @override
  bool get hasLecture => _s._lecture != null;
  @override
  bool get hasSoundMarks => _s._soundMarks.isNotEmpty;
  @override
  bool get marginShowsCards => _s._margin.prefs.shows('cards');
  @override
  void refreshMarginSoon() => _s._margin.refreshSoon();
  @override
  NoteRepository get repository => _s.widget.repository;
  @override
  CardRepository? get cards => _s.widget.cards;
  @override
  AiService? get ai => _s.widget.ai;
  @override
  MasteryRepository? get masteryLog => _s.widget.masteryLog;
  @override
  InkRecognizer? get mathReader => _s.widget.math;
  @override
  InkPrefetcher? get ink => _s._inkFeatures.ink;
  @override
  EditorSaveController get saveCtrl => _s._saveCtrl;
  @override
  Future<void> refreshDbStamp() => _s._refreshDbStamp();
  @override
  TextEditingController get titleController => _s._titleController;
  @override
  LiveMarkdownController get documentController => _s._documentController;
  @override
  bool get hasDocument => _s._hasDocument;
  @override
  int? get documentAt => _s._documentAt;
  @override
  LayerStack get layers => _s._layers;
  @override
  bool get drawingLayerEditable => _s._drawingLayer.editable;
  @override
  void layerBlocked() => _s._layerBlocked();
  @override
  String get placeLayer => _s._placeLayer;
  @override
  String? get currentAuthor => _s._authorship.current;
  @override
  Color get selectedPenColor => _s._selectedPenColor;
  @override
  double get strokeWidth => _s._strokeWidth;
  @override
  String get brush => _s._brush;
  @override
  Map<int, List<DrawingStroke>> get strokesPerPage => _s._strokesPerPage;
  @override
  Map<int, List<TextBoxWidgetModel>> get textBoxesPerPage => _s._textBoxesPerPage;
  @override
  Map<int, List<ImageItem>> get imagesPerPage => _s._imagesPerPage;
  @override
  List<DrawingStroke> get selection => _s._selection;
  @override
  List<TextBoxWidgetModel> get groupBoxes => _s._groupBoxes;
  @override
  List<ImageItem> get groupImages => _s._groupImages;
  @override
  TextBoxWidgetModel? get activeSelectedBox => _s._activeSelectedBox;
  @override
  int get selectedStrokePage => _s._selectedStrokePage;
  @override
  Rect? selectionBounds() => _s._selectionBounds();
  @override
  String? get currentSelectedText => _s._currentSelectedText;
  @override
  bool get mayMakeTableFromInk => _s._inkFeatures.mayMakeTableFromInk;
  @override
  bool boxEditable(TextBoxWidgetModel box) => _s._boxEditable(box);
  @override
  int? pageOfBox(TextBoxWidgetModel box) => _s._pageOfBox(box);
  @override
  void attachBox(TextBoxWidgetModel box) => _s._attachBox(box);
  @override
  void addTextBoxAt(int page, Offset position, {String initialText = '', double? width}) =>
      _s._addTextBoxAt(page, position, initialText: initialText, width: width ?? 260);
  @override
  void setDiagramSelection({
    required List<DrawingStroke> strokes,
    required List<TextBoxWidgetModel> groupBoxes,
    required int selectedStrokePage,
  }) {
    _s._selection = strokes;
    _s._groupBoxes = groupBoxes;
    _s._activeSelectedBox = null;
    _s._selectedImage = null;
    _s._selectedStrokePage = selectedStrokePage;
  }
  @override
  void clearSelection() => _s._clearSelection();
  @override
  NotePdfDocument? get pdfDocument => _s._pdfDocument;
  @override
  String? get pdfFilePath => _s._pdfFilePath;
  @override
  bool get canShapePages => _s._canShapePages;
  @override
  Future<void> insertPage(int at) => _s._insertPage(at);
  @override
  Future<String?> exportPdf({List<int>? onlyPages, String? name, VoidCallback? saved}) =>
      _s._exportPdf(onlyPages: onlyPages, name: name, saved: saved);
  @override
  Future<Uint8List> picturePage(int page, ImagePreset preset, {required bool seeThrough, Rect? area, double? across}) =>
      _s._picturePage(page, preset, seeThrough: seeThrough, area: area, across: across);
  @override
  Future<DocumentIndex> documentIndex() => _s._documentIndex();
  @override
  Future<List<WorkRow>> workRows(int page, Rect? area, AiCancel? cancel) => _s._math.workRows(page, area, cancel);
  @override
  Future<AiImage?> workPicture(int page, Rect area) => _s._math.workPicture(page, area);
  @override
  Future<bool> workMaySend() => _s._math.workMaySend();
  @override
  Future<void> keepColours(List<Color> colours) => _s._keepColours(colours);
  @override
  void addAnswerToNote(String text) => _s._addAnswerToNote(text);
  @override
  void showAdded(String message) => _s._showAdded(message);
  @override
  void showPageMessage(String message) => _s._showPageMessage(message);
  @override
  void scrollTo(int page, double y) => _s._scrollTo(page, y);
  @override
  void jumpToPage(int page) => _s._jumpToPage(page);
  @override
  void mutate(VoidCallback fn) => _s._applyState(fn);
  @override
  void inkShows(VoidCallback fn) => _s._inkFeatures.inkShows(fn);
  @override
  void pushUndo(UndoStep step) => _s._undoStack.push(step);
  @override
  void scheduleSave() => _s._scheduleSave();
}

class _MathHost implements EditorMathHost {
  final _FixedPageNoteEditorState _s;
  const _MathHost(this._s);

  @override
  BuildContext get context => _s.context;
  @override
  bool get mounted => _s.mounted;
  @override
  Future<void> get ready => _s.ready;
  @override
  String get noteId => _s.widget.noteId;
  @override
  bool get infinite => _s._infinite;
  @override
  double get paperWidth => _s._paperWidth;
  @override
  double heightOf(int page) => _s._heightOf(page);
  @override
  int get pageCount => _s._pageCount;
  @override
  CanvasInteractionMode get mode => _s._mode;
  @override
  (int, double) visiblePage() => _s._visiblePage();
  @override
  double pageTop(int page) => _s._pageTop(page);
  @override
  double get rulerExtent => _s._rulerExtent;
  @override
  double get pageScale => _s._pageScale;
  @override
  ScrollController get pageScroll => _s._pageScroll;
  @override
  bool isOn(Feature feature) => _s._on(feature);
  @override
  LockMode get lockMode => _s._lockMode;
  @override
  NoteRepository get repository => _s.widget.repository;
  @override
  CardRepository? get cards => _s.widget.cards;
  @override
  AiService? get ai => _s.widget.ai;
  @override
  MasteryRepository? get masteryLog => _s.widget.masteryLog;
  @override
  InkRecognizer? get mathReader => _s.widget.math;
  @override
  NoteInkReader get reader => _s._reader;
  @override
  InkPrefetcher? get ink => _s._inkFeatures.ink;
  @override
  Map<int, List<DrawingStroke>> get strokesPerPage => _s._strokesPerPage;
  @override
  List<DrawingStroke> get selection => _s._selection;
  @override
  int get selectedStrokePage => _s._selectedStrokePage;
  @override
  Future<void> startInk() => _s._inkFeatures.startInk();
  @override
  void wantLiveMathCheck(bool want) => _s._inkFeatures.checkOn = want;
  @override
  void inkShows(VoidCallback fn) => _s._inkFeatures.inkShows(fn);
  @override
  Future<Uint8List> picturePage(int page, ImagePreset preset, {required bool seeThrough, Rect? area, double? across}) =>
      _s._picturePage(page, preset, seeThrough: seeThrough, area: area, across: across);
  @override
  MarginModel get margin => _s._margin;
  @override
  void scrollTo(int page, double y) => _s._scrollTo(page, y);
  @override
  bool get assistantOpen => _s._assistantOpen;
  @override
  bool get roomForSidePanel => _s._panelActions.roomForSidePanel;
  @override
  void toggleAssistant() => _s._toggleAssistant();
  @override
  AssistantChat? get assistant => _s._assistant;
  @override
  Widget truthTableButton(String latex) => _s._studyTools.truthTableButton(latex);
}

class _ReferenceHost implements EditorReferenceHost {
  final _FixedPageNoteEditorState _s;
  const _ReferenceHost(this._s);

  @override
  BuildContext get context => _s.context;
  @override
  bool get mounted => _s.mounted;
  @override
  void setState(VoidCallback fn) => _s._applyState(fn);
  @override
  String get noteId => _s.widget.noteId;
  @override
  NoteRepository get repository => _s.widget.repository;
  @override
  Future<void> get ready => _s.ready;
  @override
  bool get loaded => _s._loaded;
  @override
  AiService? get ai => _s.widget.ai;
  @override
  NoteKnowledge? get knowledge => _s.widget.knowledge;
  @override
  NoteHistory? get history => _s.widget.history;
  @override
  OcrService? get ocr => _s.widget.ocr;
  @override
  SpellService? get spell => _s.widget.spell;
  @override
  CardRepository? get cards => _s.widget.cards;
  @override
  WebPageBuilder? get webPage => _s.widget.webPage;
  @override
  NavigationRequests? get navigation => _s.widget.navigation;
  @override
  ValueChanged<String>? get onOpenNote => _s.widget.onOpenNote;
  @override
  void Function(String noteId, int? page)? get onOpenNoteAt => _s.widget.onOpenNoteAt;
  @override
  ValueChanged<String>? get onOpenBeside => _s.widget.onOpenBeside;
  @override
  bool isFeatureOn(Feature feature) => _s._on(feature);
  @override
  CanvasInteractionMode get mode => _s._mode;
  @override
  bool get isBlank => _s._isBlank;
  @override
  bool get infinite => _s._infinite;
  @override
  bool get hasDocument => _s._hasDocument;
  @override
  int? get documentAt => _s._documentAt;
  @override
  bool get writesDocument => _s._writesDocument;
  @override
  bool get textView => _s._textView;
  @override
  bool get pageViewChosen => _s._pageViewChosen;
  @override
  set pageViewChosen(bool value) => _s._pageViewChosen = value;
  @override
  LiveMarkdownController get documentController => _s._documentController;
  @override
  GlobalKey<BlockEditorState> get documentEditor => _s._documentEditor;
  @override
  TextEditingController get titleController => _s._titleController;
  @override
  TextBoxWidgetModel? get activeSelectedBox => _s._activeSelectedBox;
  @override
  Map<int, List<TextBoxWidgetModel>> get textBoxesPerPage => _s._textBoxesPerPage;
  @override
  Map<int, List<PdfHighlight>> get highlightsPerPage => _s._highlightsPerPage;
  @override
  Map<int, List<DrawingStroke>> get strokesPerPage => _s._strokesPerPage;
  @override
  Set<int> get nativePages => _s._nativePages;
  @override
  Map<int, ValueNotifier<PdfPageWords?>> get wordsOf => _s._wordsOf;
  @override
  Iterable<({InkCluster block, String? text, String? latex})> get inkReadings => _s._inkFeatures.ink?.readings() ?? const [];
  @override
  String? get importedPdfName => _s._importedPdfName;
  @override
  String? get pdfFilePath => _s._pdfFilePath;
  @override
  String? get pdfSha256 => _s._pdfSha256;
  @override
  bool get pdfEditable => _s._pdfEditable;
  @override
  int get totalPages => _s._totalPages;
  @override
  NotePdfs? get pdfTable => _s._pdfTable;
  @override
  Map<String, PdfDocument> get tableDocs => _s._tableDocs;
  @override
  CitationStyle? get citationStyle => _s._citationStyle;
  @override
  set citationStyle(CitationStyle? value) => _s._citationStyle = value;
  @override
  CitationStyle? get ownCitationStyle => _s._ownCitationStyle;
  @override
  set ownCitationStyle(CitationStyle? value) => _s._ownCitationStyle = value;
  @override
  (int page, double scrolled) visiblePage() => _s._visiblePage();
  @override
  (int first, int last) screenPages() => _s._screenPages();
  @override
  double get visibleLeft => _s._visibleLeft;
  @override
  double get viewportW => _s._viewportW;
  @override
  double get viewportH => _s._viewportH;
  @override
  double get pageScale => _s._pageScale;
  @override
  Offset get viewCorner => _s._viewCorner;
  @override
  bool get roomForSidePanel => _s._panelActions.roomForSidePanel;
  @override
  bool get quotesOpen => _s._quotesOpen;
  @override
  PanelController get panels => _s._panels;
  @override
  MarginModel get margin => _s._margin;
  @override
  UndoStack get undoStack => _s._undoStack;
  @override
  void addTextBoxAt(int page, Offset position, {String initialText = '', String? id, double? width}) =>
      _s._addTextBoxAt(page, position, initialText: initialText, id: id, width: width ?? 260);
  @override
  void jumpToPage(int page) => _s._jumpToPage(page);
  @override
  void jumpToText(int offset) => _s._jumpToText(offset);
  @override
  void flushMeta() => _s._flushMeta();
  @override
  void recordMeta() => _s._recordMeta();
  @override
  void scheduleSave() => _s._scheduleSave();
  @override
  Future<void> saveNow() => _s._saveNow();
  @override
  Future<bool> documentPageAfterPdf() => _s._documentPageAfterPdf();
  @override
  void toggleSidePanel(SidePanel panel) => _s._panelActions.toggleSidePanel(panel);
  @override
  void closeSidePanels() => _s._panelActions.closeSidePanels();
  @override
  void closeFindForPanel() => _s._closeFindForPanel();
  @override
  Widget? noteToolsButton() => _s._noteToolsButton();
  @override
  void insertTable() => _s._insertTable();
  @override
  Future<void> insertDocumentPicture() => _s._media.insertDocumentPicture();
  @override
  Future<void> importWordDocument() => _s._media.importWordDocument();
  @override
  Future<void> openOriginLink(String id, int n) => _s._openOriginLink(id, n);
  @override
  Future<void> placeImage(Uint8List bytes) => _s._placeImage(bytes);
  @override
  void closePdfEditor() => _s._closePdfEditor();
  @override
  void showPdf(String path, String sha, PdfDocument doc) => _s._showPdf(path, sha, doc);
  @override
  void showTableFile(int index, NotePdf file, PdfDocument doc) => _s._showTableFile(index, file, doc);
  @override
  void announcePdfContent() => _s._announcePdfContent();
  @override
  Future<void> openPdfEditor() => _s._openPdfEditor();
  @override
  void pdfEditMessage(Object error) => _s._pdfEditMessage(error);
  @override
  EditorCardAnchor atMenu(Offset primary, Offset? secondary) => _s._atMenu(primary, secondary);
  @override
  EditorCardAnchor onWords(RichInlineTextController controller, int start, int end, EditorCardAnchor fallback) =>
      _s._onWords(controller, start, end, fallback);
  @override
  List<ContextMenuButtonItem> sharedMenuItems(
    SelectionReading reading,
    VoidCallback hide, {
    FutureOr<void Function(String summary)> Function()? prepare,
    String around = '',
    int start = 0,
    int end = 0,
    EditorCardAnchor? anchor,
    EditorTextPlace? replace,
  }) =>
      _s._sharedMenuItems(
        reading,
        hide,
        prepare: prepare,
        around: around,
        start: start,
        end: end,
        anchor: anchor,
        replace: replace,
      );
  @override
  List<ContextMenuButtonItem> extensionItems(TextEditingController controller, TextSelection selection, VoidCallback hide) =>
      _s._extensionItems(controller, selection, hide);
  @override
  Future<void> helpWith(
    SelectionReading reading,
    SelectionHelp help, {
    FutureOr<void Function(String summary)> Function()? prepare,
    String around = '',
    int start = 0,
    int end = 0,
    EditorCardAnchor? anchor,
  }) =>
      _s._helpWith(
        reading,
        help,
        prepare: prepare,
        around: around,
        start: start,
        end: end,
        anchor: anchor,
      );
}

class _PanelActionsHost implements EditorPanelActionsHost {
  final _FixedPageNoteEditorState _s;
  const _PanelActionsHost(this._s);

  @override
  BuildContext get context => _s.context;
  @override
  bool get mounted => _s.mounted;
  @override
  void setState(VoidCallback fn) => _s._applyState(fn);
  @override
  String get noteId => _s.widget.noteId;
  @override
  NoteRepository get repository => _s.widget.repository;
  @override
  Future<void> get ready => _s.ready;
  @override
  NoteLockService? get locks => _s.widget.locks;
  @override
  NoteHistory? get history => _s.widget.history;
  @override
  BookmarkRepository? get bookmarks => _s.widget.bookmarks;
  @override
  LinkRepository? get links => _s.widget.links;
  @override
  AudioRepository? get audio => _s.widget.audio;
  @override
  OcrService? get ocr => _s.widget.ocr;
  @override
  StylusSettings? get stylus => _s.widget.stylus;
  @override
  VoidCallback? get onLeave => _s.widget.onLeave;
  @override
  ValueChanged<String>? get onOpenNote => _s.widget.onOpenNote;
  @override
  void Function(String noteId, int? page)? get onOpenNoteAt => _s.widget.onOpenNoteAt;
  @override
  ValueChanged<String>? get onOpenBeside => _s.widget.onOpenBeside;
  @override
  EditorSaveController get saveCtrl => _s._saveCtrl;
  @override
  int get saveFailures => _s._saveFailures;
  @override
  Future<void> saveNow() => _s._saveNow();
  @override
  Future<void> refreshDbStamp() => _s._refreshDbStamp();
  @override
  void scheduleSave() => _s._scheduleSave();
  @override
  void flushMeta() => _s._flushMeta();
  @override
  void recordMeta() => _s._recordMeta();
  @override
  LockMode get lockMode => _s._lockMode;
  @override
  set lockMode(LockMode value) => _s._lockMode = value;
  @override
  bool get sealedAway => _s._sealedAway;
  @override
  set sealedAway(bool value) => _s._sealedAway = value;
  @override
  CollabSession? get live => _s._live;
  @override
  AgentChanges get agentChanges => _s._agentChanges;
  @override
  PanelController get panels => _s._panels;
  @override
  void closeFindForPanel() => _s._closeFindForPanel();
  @override
  void endPictureEdit(Object? reason) => _s._endPictureEdit(reason as PictureEditResult?);
  @override
  bool get outlineOpen => _s._outlineOpen;
  @override
  bool get stampsOpen => _s._stampsOpen;
  @override
  bool get isBlank => _s._isBlank;
  @override
  PageFormat get pageFormat => _s._pageFormat;
  @override
  bool get infinite => _s._infinite;
  @override
  bool get hasDocument => _s._hasDocument;
  @override
  int? get documentAt => _s._documentAt;
  @override
  int get pageCount => _s._pageCount;
  @override
  double get paperWidth => _s._paperWidth;
  @override
  double heightOf(int page) => _s._heightOf(page);
  @override
  bool isDocumentPage(int page) => _s._isDocumentPage(page);
  @override
  double get visibleLeft => _s._visibleLeft;
  @override
  (int page, double scrolled) visiblePage() => _s._visiblePage();
  @override
  ScrollController get pageScroll => _s._pageScroll;
  @override
  TextEditingController get titleController => _s._titleController;
  @override
  LiveMarkdownController get documentController => _s._documentController;
  @override
  NotePdfDocument? get pdfDocument => _s._pdfDocument;
  @override
  Set<int> get nativePages => _s._nativePages;
  @override
  ValueNotifier<List<PageBookmark>> get bookmarksList => _s._bookmarks;
  @override
  Map<int, List<DrawingStroke>> get strokesPerPage => _s._strokesPerPage;
  @override
  Map<int, List<TextBoxWidgetModel>> get textBoxesPerPage => _s._textBoxesPerPage;
  @override
  Map<int, List<ImageItem>> get imagesPerPage => _s._imagesPerPage;
  @override
  Map<String, GlobalKey> get boxKeys => _s._boxKeys;
  @override
  List<DrawingStroke> get selection => _s._selection;
  @override
  set selection(List<DrawingStroke> value) => _s._selection = value;
  @override
  set selectedStrokePage(int value) => _s._selectedStrokePage = value;
  @override
  set activeSelectedBox(TextBoxWidgetModel? value) => _s._activeSelectedBox = value;
  @override
  void clearSelection() => _s._clearSelection();
  @override
  UndoStack get undoStack => _s._undoStack;
  @override
  Authorship get authorship => _s._authorship;
  @override
  NoteLayer get drawingLayer => _s._drawingLayer;
  @override
  String get placeLayer => _s._placeLayer;
  @override
  void layerBlocked() => _s._layerBlocked();
  @override
  BoardController get boardCards => _s._boardCards;
  @override
  bool get presenting => _s._presenting;
  @override
  set presenting(bool value) => _s._presenting = value;
  @override
  set lookPeek(String? value) => _s._inkFeatures.lookPeek = value;
  @override
  int get onionBack => _s._onionBack;
  @override
  bool get onionNext => _s._onionNext;
  @override
  void onionSelected(String value) => _s._onionSelected(value);
  @override
  List<PopupMenuEntry<String>> onionItems() => _s._onionItems();
  @override
  void pageBuilt(int index, bool shown) => _s._pageBuilt(index, shown);
  @override
  Future<PdfPageData> getOrLoadPage(int index) => _s._getOrLoadPage(index);
  @override
  Widget buildDocumentEditorPage(int index) => _s._buildDocumentEditorPage(index);
  @override
  Widget buildPageTile(int index, PdfPageData? data) => _s._buildPageTile(index, data);
  @override
  NoteData snapshot() => _s._snapshot();
  @override
  NoteData liveNote() => _s._liveNote();
  @override
  Future<void> takeHistoryPages(PdfPagesChange pages) => _s._takeHistoryPages(pages);
  @override
  void attachBox(TextBoxWidgetModel box) => _s._attachBox(box);
  @override
  void takeNoteField(String key, Map<String, Object?> value) => _s._takeNoteField(key, value);
  @override
  void jumpToPage(int page) => _s._jumpToPage(page);
  @override
  void jumpToText(int offset) => _s._jumpToText(offset);
  @override
  Future<void> openLink(String target) => _s._refs.openLink(target);
  @override
  void addTextBoxAt(int page, Offset position, {String initialText = '', String? id, double? width}) =>
      _s._addTextBoxAt(page, position, initialText: initialText, id: id, width: width ?? 260);
  @override
  void deleteTextBox(TextBoxWidgetModel box) => _s._deleteTextBox(box);
  @override
  Future<ImageItem?> placeImage(Uint8List bytes, {bool isPng = true, bool isJpeg = false, double maxWidth = 400}) =>
      _s._placeImage(bytes, isPng: isPng, isJpeg: isJpeg, maxWidth: maxWidth);
}

extension _EditorDrawingToolWiring on _FixedPageNoteEditorState {
  // Align
  Offset _alignMoved(int page, Rect moving, {required Set<Object> exclude}) {
    if (!_on(Feature.arrange) || HardwareKeyboard.instance.isAltPressed) {
      _alignLines = const [];
      return Offset.zero;
    }
    final targets = collectAlignTargets(
      boxes: _textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[],
      images: _imagesPerPage[page] ?? const <ImageItem>[],
      strokes: _strokesPerPage[page] ?? const <DrawingStroke>[],
      exclude: exclude,
      boxRect: _boxRect,
      inGutter: _inGutter,
      strokeEditable: _layers.editable,
    );
    final snap = alignWhileMoving(moving, targets, Size(_paperWidth, _heightOf(page)));
    _alignLines = snap.lines;
    _alignPage = page;
    return snap.delta;
  }

  Widget _alignLinesLayer(double pageHeight) => IgnorePointer(
        child: CustomPaint(
          key: const ValueKey('align-lines'),
          painter: AlignLinesPainter(_alignLines),
          size: Size(_paperWidth, pageHeight),
        ),
      );

  // Arrange
  bool get _mayArrange => _on(Feature.arrange) && _selection.length + _groupBoxes.length + _groupImages.length >= 2;

  List<ArrangeUnit> _arrangeUnits() => buildArrangeUnits(
        strokes: _selection,
        boxes: _groupBoxes,
        images: _groupImages,
        boxRect: _boxRect,
      );

  void _arrangeSelection({AlignTo? to, bool? horizontal}) {
    final plan = planArrangeUnits(_arrangeUnits(), to: to, horizontal: horizontal);
    if (plan == null) return;
    setState(() => applyArrangeDeltas(plan.units, plan.deltas));
    void put(ArrangeSnapshot at) {
      setState(() => restoreArrangeSnapshot(plan.strokes, plan.boxes, plan.images, at));
    }

    _undoStack.push(UndoStep(() => put(plan.before), () => put(plan.after)));
    _scheduleSave();
  }

  Widget _arrangeButton() {
    PopupMenuEntry<String> item(String name, IconData icon, String label, {bool enabled = true}) => PopupMenuItem(
          key: ValueKey('arrange-$name'),
          value: name,
          enabled: enabled,
          child: Row(children: [Icon(icon, size: 20), const SizedBox(width: 12), Flexible(child: Text(tr(label), overflow: TextOverflow.ellipsis))]),
        );
    return PopupMenuButton<String>(
      key: const ValueKey('arrange-selection'),
      tooltip: tr('Align and distribute'),
      icon: const Icon(Symbols.align_horizontal_left),
      padding: EdgeInsets.zero,
      iconSize: 24,
      onSelected: (name) {
        final to = AlignTo.values.where((a) => a.name == name).firstOrNull;
        if (to != null) return _arrangeSelection(to: to);
        _arrangeSelection(horizontal: name == 'spaceAcross');
      },
      itemBuilder: (context) {
        final units = _arrangeUnits().length;
        return [
          item('left', Symbols.align_horizontal_left, 'Align left', enabled: units >= 2),
          item('centre', Symbols.align_horizontal_center, 'Align centres', enabled: units >= 2),
          item('right', Symbols.align_horizontal_right, 'Align right', enabled: units >= 2),
          item('top', Symbols.align_vertical_top, 'Align tops', enabled: units >= 2),
          item('middle', Symbols.align_vertical_center, 'Align middles', enabled: units >= 2),
          item('bottom', Symbols.align_vertical_bottom, 'Align bottoms', enabled: units >= 2),
          const PopupMenuDivider(),
          item('spaceAcross', Symbols.horizontal_distribute, 'Space evenly across', enabled: units >= 3),
          item('spaceDown', Symbols.vertical_distribute, 'Space evenly down', enabled: units >= 3),
        ];
      },
    );
  }

  // Groups
  bool get _groupsOn => _on(Feature.arrange);

  void _takeWholeGroups(int page) {
    if (!_groupsOn || _selectedStrokePage != page) return;
    final groups = selectedGroupIds(strokes: _selection, boxes: _groupBoxes, images: _groupImages);
    final extra = missingGroupMembers(
      groups: groups,
      pageStrokes: _strokesPerPage[page] ?? const <DrawingStroke>[],
      pageBoxes: _textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[],
      pageImages: _imagesPerPage[page] ?? const <ImageItem>[],
      selectedStrokes: _selection,
      selectedBoxes: _groupBoxes,
      selectedImages: _groupImages,
      strokeEditable: _layers.editable,
      boxEditable: _boxEditable,
      imageEditable: _imageEditable,
    );
    _selection.addAll(extra.strokes);
    for (final b in extra.boxes) {
      _groupBoxes.add(b);
      if (identical(_activeSelectedBox, b)) _activeSelectedBox = null;
    }
    for (final m in extra.images) {
      _groupImages.add(m);
      if (identical(_selectedImage, m)) _selectedImage = null;
    }
  }

  bool _selectGroupOf({TextBoxWidgetModel? box, ImageItem? image}) {
    final id = box?.group ?? image?.group ?? noGroup;
    if (!_groupsOn || id == noGroup) return false;
    final page = box != null ? _pageOfBox(box) : _pageOfImage(image!);
    if (page == null) return false;
    final bundle = collectGroupMembers(
      groupId: id,
      pageStrokes: _strokesPerPage[page] ?? const <DrawingStroke>[],
      pageBoxes: _textBoxesPerPage[page] ?? const <TextBoxWidgetModel>[],
      pageImages: _imagesPerPage[page] ?? const <ImageItem>[],
      strokeEditable: _layers.editable,
      boxEditable: _boxEditable,
      imageEditable: _imageEditable,
    );
    _activeSelectedBox = null;
    _selectedImage = null;
    _selection = bundle.strokes;
    _groupBoxes = bundle.boxes;
    _groupImages = bundle.images;
    _selectedStrokePage = page;
    return true;
  }

  bool get _mayGroup => _groupsOn && mayGroupElements(strokes: _selection, boxes: _groupBoxes, images: _groupImages);
  bool get _mayUngroup => _groupsOn && mayUngroupElements(strokes: _selection, boxes: _groupBoxes, images: _groupImages);

  void _setSelectionGroup(String id) {
    final plan = planGroupChange(strokes: _selection, boxes: _groupBoxes, images: _groupImages, groupId: id);
    void put(GroupSnapshot snapshot) => setState(() => applyGroupSnapshot(plan.strokes, plan.boxes, plan.images, snapshot));
    put(plan.after);
    _undoStack.push(UndoStep(() => put(plan.before), () => put(plan.after)));
    _scheduleSave();
  }

  List<Widget> _groupButtons() => [
        if (_mayGroup)
          IconButton(
            key: const ValueKey('group-selection'),
            icon: const Icon(Symbols.workspaces),
            tooltip: tr('Group: keep these together'),
            visualDensity: VisualDensity.compact,
            onPressed: () {
              if (_mayGroup) _setSelectionGroup(newElementId());
            },
          ),
        if (_mayUngroup)
          IconButton(
            key: const ValueKey('ungroup-selection'),
            icon: const Icon(Symbols.workspaces),
            tooltip: tr('Ungroup'),
            visualDensity: VisualDensity.compact,
            onPressed: () {
              if (_mayUngroup) _setSelectionGroup(noGroup);
            },
          ),
      ];

  // Duplicate
  ElementBundle _duplicate(
    int page, {
    List<DrawingStroke> strokes = const [],
    List<TextBoxWidgetModel> boxes = const [],
    List<ImageItem> images = const [],
  }) {
    final made = duplicateElements(
      pageSize: Size(_paperWidth, _heightOf(page)),
      boxRect: _boxRect,
      strokes: strokes,
      boxes: boxes,
      images: images,
      author: _authorship.current,
    );
    made.boxes.forEach(_attachBox);
    void addAll() {
      _strokesPerPage.putIfAbsent(page, () => []).addAll(made.strokes);
      _textBoxesPerPage.putIfAbsent(page, () => []).addAll(made.boxes);
      _imagesPerPage.putIfAbsent(page, () => []).addAll(made.images);
    }

    addAll();
    _undoStack.push(UndoStep(
      () {
        for (final s in made.strokes) {
          _strokesPerPage[page]?.remove(s);
        }
        for (final b in made.boxes) {
          _textBoxesPerPage[page]?.remove(b);
        }
        for (final m in made.images) {
          _imagesPerPage[page]?.remove(m);
        }
      },
      addAll,
    ));
    _scheduleSave();
    return made;
  }

  void _duplicateSelection() {
    if (!_hasSelection) return;
    final page = _selectedStrokePage;
    setState(() {
      final made = _duplicate(page, strokes: List.of(_selection), boxes: List.of(_groupBoxes), images: List.of(_groupImages));
      _selection = made.strokes;
      _groupBoxes = made.boxes;
      _groupImages = made.images;
      _activeSelectedBox = null;
      _selectedImage = null;
    });
  }

  void _duplicateImage(int page, ImageItem item) {
    setState(() => _selectedImage = _duplicate(page, images: [item]).images.single);
  }

  void _duplicateTextBox(TextBoxWidgetModel box) {
    final page = _pageOfBox(box);
    if (page == null) return;
    setState(() => _activeSelectedBox = _duplicate(page, boxes: [box]).boxes.single);
  }

  // Shape ops
  bool get _mayCombine =>
      _on(Feature.shapes) && selectedClosedShapes(_strokesPerPage[_selectedStrokePage] ?? const <DrawingStroke>[], _selection).length >= 2;

  void _combineSelected(ShapeOp op) {
    final page = _selectedStrokePage;
    final list = _strokesPerPage.putIfAbsent(page, () => []);
    final plan = planCombineShapes(pageStrokes: list, selection: _selection, op: op, author: _authorship.current);
    if (plan == null) return;
    void apply() {
      setState(() {
        applyCombineShapes(list, plan);
        _selection = List.of(plan.made);
      });
    }

    apply();
    _undoStack.push(UndoStep(
      () {
        undoCombineShapes(list, plan);
        _selection = List.of(plan.shapes);
      },
      apply,
    ));
  }

  Widget _combineButton() => PopupMenuButton<ShapeOp>(
        key: const ValueKey('combine-shapes'),
        tooltip: tr('Put the shapes together'),
        icon: const Icon(Symbols.join_full),
        padding: EdgeInsets.zero,
        iconSize: 24,
        onSelected: _combineSelected,
        itemBuilder: (_) => [
          for (final op in ShapeOp.values) PopupMenuItem(key: ValueKey('combine-${op.name}'), value: op, child: Text(tr(op.label))),
        ],
      );

  // Neaten
  bool get _mayNeaten => _on(Feature.neaten) && _selection.any((s) => s.link == null && s.points.length >= 2);

  void _neatenSelection() {
    final plan = planNeatenStrokes(_selection);
    if (plan == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text.verbatim(tr('Nothing to neaten'))));
      return;
    }
    final page = _selectedStrokePage;
    void put(List<List<Offset>> points) {
      setState(() => applyNeatenPoints(plan.strokes, points));
      _sel.changed(page);
      _scheduleSave();
    }

    put(plan.after);
    _undoStack.push(UndoStep(() => put(plan.before), () => put(plan.after)));
  }

  // Symmetry
  bool get _repeatsLines => _on(Feature.symmetry) && !_symmetry.isOff && _activeDrawTool == null && _shape != ShapeTool.connector && !_connecting;
  Offset _symmetryCentre(double pageHeight) => _sel.symmetryCentre(_paperWidth, pageHeight);

  Widget _symmetryHandle(double pageHeight) {
    final c = _symmetryCentre(pageHeight);
    const half = 22.0;
    final color = Theme.of(context).colorScheme.primary;
    return Positioned(
      left: c.dx - half,
      top: c.dy - half,
      width: 2 * half,
      height: 2 * half,
      child: ElementDragDetector(
        key: const ValueKey('symmetry-handle'),
        onDragUpdate: (delta) {
          _sel.moveSymmetry(c + delta, _paperWidth, pageHeight);
          _sel.changed();
        },
        onTap: () {
          if (_sel.tapSymmetryHandle(DateTime.now())) _sel.changed();
        },
        child: Tooltip(
          message: tr('Drag to move the centre of the symmetry'),
          child: CustomPaint(painter: SymmetryHandlePainter(color)),
        ),
      ),
    );
  }

  void _startSymmetry(DrawingStroke stroke, Offset centre) =>
      _drawTools.startSymmetry(stroke, centre, _symmetry, enabled: _repeatsLines);
  void _extendSymmetry(DrawingStroke stroke) => _drawTools.extendSymmetry(stroke);
  void _remakeSymmetry(DrawingStroke stroke, [List<DrawingStroke>? copies]) => _drawTools.remakeSymmetry(stroke, copies);

  // Guides
  bool get _guidesOn => _on(Feature.guides);
  bool get _guidesShown => _guidesOn && _sel.guidesShown;
  List<Offset> _vanishingOn(Size size) => _sel.vanishingOn(size);

  GuideSnapper? _startSnapper(int page, Offset start, Size size) => _drawTools.startSnapper(
        guidesOn: _guidesOn,
        snapToGuides: _snapToGuides,
        page: page,
        start: start,
        pageSize: size,
        aid: _aid,
        vanishingPoints: _vanishing.isEmpty ? const [] : _vanishingOn(size),
        hasActiveDrawTool: _activeDrawTool != null,
      );

  Offset _guided(DrawingStroke stroke, Offset pen) => _drawTools.guided(stroke, pen);

  void _placeAid(AidKind kind) {
    final (page, scrolled) = _visiblePage();
    setState(() => _aid = createDrawingAid(kind, page, _paperWidth, scrolled));
  }

  List<Widget> _guideHandles(int pageIndex, double pageHeight) {
    if (!_guidesOn || _mode != CanvasInteractionMode.draw || _currentActiveStroke != null) return const [];
    final size = Size(_paperWidth, pageHeight);
    final color = Theme.of(context).colorScheme.primary;
    final out = <Widget>[];
    Widget handle(Key key, Offset at, IconData icon, void Function(Offset delta) onDrag, {double radius = 16}) => Positioned(
          left: at.dx - radius,
          top: at.dy - radius,
          width: 2 * radius,
          height: 2 * radius,
          child: ElementDragDetector(
            key: key,
            onDragUpdate: (d) {
              onDrag(d);
              _sel.changed();
            },
            child: Container(
              decoration: BoxDecoration(color: color.withValues(alpha: 0.14), shape: BoxShape.circle, border: Border.all(color: color.withValues(alpha: 0.8), width: 1.5)),
              child: Icon(icon, size: radius, color: color),
            ),
          ),
        );
    for (var i = 0; i < _vanishing.length; i++) {
      final at = Offset(_vanishing[i].dx * size.width, _vanishing[i].dy * size.height);
      out.add(handle(ValueKey('vanishing-$i'), at, Symbols.adjust, (d) => _sel.moveVanishing(i, at + d, size), radius: 14));
    }
    final aid = _aid;
    if (aid != null && aid.page == pageIndex) {
      out.add(handle(const ValueKey('aid-pivot'), aid.origin, Symbols.open_with, (d) => _sel.moveAid(aid.origin + d, size)));
      out.add(handle(const ValueKey('aid-turn'), aid.handle, Symbols.rotate_right, (d) => _sel.turnAid(aid.handle + d)));
    }
    return out;
  }

  Widget _guidesLayer(int pageIndex, double pageHeight) {
    final size = Size(_paperWidth, pageHeight);
    final scheme = Theme.of(context).colorScheme;
    return IgnorePointer(
      child: CustomPaint(
        key: const ValueKey('guides-layer'),
        painter: GuidesPainter(
          overlay: _guideOverlay,
          vanishing: _vanishingOn(size),
          aid: _aid != null && _aid!.page == pageIndex ? _aid : null,
          color: scheme.primary,
          paper: Colors.white,
        ),
        size: size,
      ),
    );
  }

  Widget _guidesButton() {
    final scheme = Theme.of(context).colorScheme;
    final on = _guidesShown;
    PopupMenuItem<String> header(String text) => PopupMenuItem(enabled: false, height: 32, child: Text(tr(text), style: Theme.of(context).textTheme.labelSmall));
    return PopupMenuButton<String>(
      key: const ValueKey('guides-picker'),
      tooltip: tr('Guides and rulers'),
      position: PopupMenuPosition.under,
      onSelected: (v) {
        if (v.startsWith('o:')) {
          setState(() => _guideOverlay = GuideOverlay.values.byName(v.substring(2)));
        } else if (v.startsWith('p:')) {
          setState(() => _vanishing = defaultVanishingPoints(int.parse(v.substring(2))));
        } else if (v.startsWith('a:')) {
          final name = v.substring(2);
          if (name == 'none') {
            setState(() => _aid = null);
          } else {
            _placeAid(AidKind.values.byName(name));
          }
        } else if (v == 'snap') {
          setState(() => _snapToGuides = !_snapToGuides);
        }
      },
      itemBuilder: (context) => [
        header('Composition'),
        for (final o in GuideOverlay.values) CheckedPopupMenuItem(key: ValueKey('guide-overlay-${o.name}'), value: 'o:${o.name}', checked: _guideOverlay == o, child: Text(tr(o.label))),
        const PopupMenuDivider(),
        header('Perspective'),
        for (var n = 0; n <= 3; n++)
          CheckedPopupMenuItem(
            key: ValueKey('guide-perspective-$n'),
            value: 'p:$n',
            checked: _vanishing.length == n,
            child: Text(n == 0 ? tr('None') : tr(n == 1 ? '{n} vanishing point' : '{n} vanishing points', {'n': '$n'})),
          ),
        const PopupMenuDivider(),
        header('Ruler and set squares'),
        CheckedPopupMenuItem(key: const ValueKey('guide-aid-none'), value: 'a:none', checked: _aid == null, child: Text(tr('None'))),
        for (final k in AidKind.values) CheckedPopupMenuItem(key: ValueKey('guide-aid-${k.name}'), value: 'a:${k.name}', checked: _aid?.kind == k, child: Text(tr(k.label))),
        const PopupMenuDivider(),
        CheckedPopupMenuItem(key: const ValueKey('guide-snap'), value: 'snap', checked: _snapToGuides, child: Text(tr('Lines follow the guides'))),
      ],
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(shape: BoxShape.circle, color: on ? scheme.secondaryContainer : null),
        child: Icon(Symbols.straighten, size: 20, color: on ? scheme.onSecondaryContainer : null),
      ),
    );
  }

  // Onion skin
  bool get _onionOn => _mode == CanvasInteractionMode.draw && !_infinite && _on(Feature.present) && (_onionBack > 0 || _onionNext);

  List<Widget> _onionLayers(int pageIndex, double pageHeight) {
    if (!_onionOn) return const [];
    final ghosts = onionGhostsForPage(pageIndex, _strokesPerPage, back: _onionBack, next: _onionNext);
    if (ghosts.isEmpty) return const [];
    return [
      IgnorePointer(
        child: RepaintBoundary(
          child: CustomPaint(
            key: ValueKey('onion-skin-$pageIndex'),
            painter: OnionSkinPainter(ghosts, layers: _layers, pressureSensitivity: widget.stylus?.effectiveSensitivity ?? 0.6),
            size: Size(_paperWidth, pageHeight),
          ),
        ),
      ),
    ];
  }

  void _setOnion({int? back, bool? next}) {
    setState(() {
      if (back != null) _onionBack = back.clamp(0, 3);
      if (next != null) _onionNext = next;
    });
    widget.repository.settings.set('onion_back', '$_onionBack');
    widget.repository.settings.set('onion_next', _onionNext ? '1' : '0');
  }

  List<PopupMenuEntry<String>> _onionItems() => [
        PopupMenuItem<String>(
          enabled: false,
          height: 32,
          child: Text(tr('Onion skin: show the pages before and after this one faintly, to draw the frames of an animation'), style: Theme.of(context).textTheme.bodySmall),
        ),
        for (var n = 0; n <= 3; n++)
          CheckedPopupMenuItem(
            key: ValueKey('onion-back-$n'),
            value: 'onion-$n',
            checked: _onionBack == n,
            child: Text(n == 0 ? tr('No earlier page') : trCount(n, '1 earlier page (red)', '{n} earlier pages (red)')),
          ),
        CheckedPopupMenuItem(key: const ValueKey('onion-next'), value: 'onion-next', checked: _onionNext, child: Text(tr('The next page (green)'))),
      ];

  void _onionSelected(String v) => v == 'onion-next' ? _setOnion(next: !_onionNext) : _setOnion(back: int.parse(v.substring('onion-'.length)));

  // Eyedropper
  bool get _pickingOn => _picking && _mode == CanvasInteractionMode.draw;
  bool _picksWith(PointerEvent e) => _barrelHeld(e) && _barrelAction == BarrelAction.pickColor;

  void _toggleEyedropper() {
    if (_mode != CanvasInteractionMode.draw) _selectMode(CanvasInteractionMode.draw);
    setState(() {
      if (_drawTools.toggleEyedropper()) _lassoPath = null;
    });
  }

  Widget _eyedropperLayer() => Positioned.fill(
        child: Listener(
          key: const ValueKey('eyedropper-layer'),
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) => _pickDown(e.position, e.pointer),
          onPointerMove: (e) {
            if (e.pointer == _pickPointer) _pickMove(e.position);
          },
          onPointerUp: (e) {
            if (e.pointer == _pickPointer) unawaited(_pickUp());
          },
          onPointerCancel: (e) {
            if (e.pointer == _pickPointer) _drawTools.resetPick();
          },
          child: const MouseRegion(cursor: SystemMouseCursors.precise, child: SizedBox.expand()),
        ),
      );

  Widget _eyedropperLoupe() => Positioned.fill(
        child: IgnorePointer(
          child: LayoutBuilder(
            builder: (context, box) => ValueListenableBuilder(
              valueListenable: _pickLoupe,
              builder: (context, loupe, _) => loupe == null ? const SizedBox.shrink() : Stack(children: [_loupeAt(loupe, box.biggest)]),
            ),
          ),
        ),
      );

  Widget _loupeAt(EyedropperLoupeState loupe, Size room) {
    const size = 76.0;
    final top = loupe.at.dy - size - 28 < 0 ? loupe.at.dy + 28 : loupe.at.dy - size - 28;
    final left = (loupe.at.dx - size / 2).clamp(0.0, math.max(0.0, room.width - size)).toDouble();
    return Positioned(
      left: left,
      top: top,
      child: CustomPaint(
        key: const ValueKey('eyedropper-loupe'),
        size: const Size.square(size),
        painter: LoupePainter(loupe.color, _selectedPenColor, Theme.of(context).colorScheme.outline),
      ),
    );
  }

  void _pickDown(Offset global, int pointer) {
    _pickPointer = pointer;
    _pickShot = null;
    final shooting = _shootSurface();
    _pickShooting = shooting;
    unawaited(shooting.then((_) {
      if (mounted && _pickPointer == pointer) _pickMove(global);
    }));
    _pickMove(global);
  }

  void _pickMove(Offset global) {
    final at = _localInArea(global);
    _pickAt = global;
    _pickLoupe.value = (at: at, color: sampleEyedropperShot(_pickShot, global, ground: Theme.of(context).scaffoldBackgroundColor));
  }

  Future<void> _pickUp() async {
    final pointer = _pickPointer;
    await _pickShooting;
    if (!mounted || pointer != _pickPointer) return;
    final picked = sampleEyedropperShot(_pickShot, _pickAt, ground: Theme.of(context).scaffoldBackgroundColor);
    _drawTools.resetPick();
    if (picked != null) _usePickedColor(picked);
  }

  Future<void> _shootSurface() async {
    final boundary = _surfaceKey.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return;
    final shot = await captureEyedropperShot(boundary, devicePixelRatio: _devicePixelRatio, isStillMounted: () => mounted);
    if (shot != null) _pickShot = shot;
  }

  void _usePickedColor(Color color) {
    final known = [...drawColors, ..._customColors].any((c) => c.toARGB32() == color.toARGB32());
    setState(() {
      _selectedPenColor = color;
      _picking = false;
      _erasing = false;
      _lassoing = false;
      if (!known) {
        _customColors.add(color);
        if (_customColors.length > _maxCustomColors) _customColors.removeAt(0);
      }
    });
    if (!known) unawaited(widget.repository.settings.setPenColors(_customColors));
  }

  // Fill bucket
  bool get _bucketOn => _bucket && _mode == CanvasInteractionMode.draw && !_erasing && !_lassoing && _on(Feature.fillBucket);

  void _toggleBucket() {
    if (_mode != CanvasInteractionMode.draw) _selectMode(CanvasInteractionMode.draw);
    setState(() {
      if (_drawTools.toggleBucket()) {
        _erasing = false;
        _lassoing = false;
        _lassoPath = null;
        _highlighter = false;
        _brush = penBrushId;
        _chosenDrawTool = null;
      }
    });
  }

  void _fillAt(int pageIndex, Offset at, Size paper) {
    if (!_drawingLayer.editable) return _layerBlocked();
    final list = _strokesPerPage.putIfAbsent(pageIndex, () => []);
    final result = planFillBucket(
      pageStrokes: list,
      at: at,
      paper: paper,
      infinite: _infinite,
      fillGap: _fillGap,
      fillColor: _selectedPenColor,
      layer: _placeLayer,
      strokeVisible: (s) => _layers.byId(s.layer).visible,
      author: _authorship.current,
    );
    final plan = result.plan;
    if (plan == null) {
      ScaffoldMessenger.maybeOf(context)
        ?..clearSnackBars()
        ..showSnackBar(SnackBar(key: const ValueKey('fill-bucket-message'), content: Text(tr(fillBucketProblemMessage(result.problem!)))));
      return;
    }
    void apply() => setState(() => applyFillBucket(list, plan));
    apply();
    _undoStack.push(UndoStep(() => undoFillBucket(list, plan), apply));
  }

  Widget _fillGapButton() => PopupMenuButton<FillGap>(
        key: const ValueKey('fill-gap'),
        tooltip: tr('Gap closing: how big a gap in the lines still closes an area'),
        padding: EdgeInsets.zero,
        iconSize: 20,
        icon: const Icon(Symbols.hdr_strong, size: 20),
        onSelected: (gap) => setState(() => _fillGap = gap),
        itemBuilder: (_) => [
          for (final gap in FillGap.values) CheckedPopupMenuItem(key: ValueKey('fill-gap-${gap.name}'), value: gap, checked: gap == _fillGap, child: Text(tr(gap.label))),
        ],
      );

  // Insert space
  bool get _gapOn => _gapTool && _mode == CanvasInteractionMode.draw && !_erasing && !_lassoing && _on(Feature.insertSpace);

  void _toggleGapTool() {
    if (_mode != CanvasInteractionMode.draw) _selectMode(CanvasInteractionMode.draw);
    setState(() {
      if (_drawTools.toggleGapTool()) {
        _erasing = false;
        _lassoing = false;
        _lassoPath = null;
        _highlighter = false;
        _brush = penBrushId;
        _chosenDrawTool = null;
      }
    });
  }

  void _gapDown(int pageIndex, Offset at) {
    _gapDrag = buildGapDrag(
      pageIndex: pageIndex,
      at: at,
      pageHeight: _heightOf(pageIndex),
      infinite: _infinite,
      pageBoxes: _textBoxesPerPage[pageIndex] ?? const <TextBoxWidgetModel>[],
      pageImages: _imagesPerPage[pageIndex] ?? const <ImageItem>[],
      pageStrokes: _strokesPerPage[pageIndex] ?? const <DrawingStroke>[],
      commentBoxIds: _commentBoxIds(),
      boxEditable: _boxEditable,
      imageEditable: _imageEditable,
      strokeEditable: _layers.editable,
      boxHeight: (box) {
        final shown = _laidOutHeight(box);
        return math.max(shown ?? measuredBoxHeight(context, box), 30.0);
      },
    );
    _gapGuide.value = (page: pageIndex, y: at.dy, delta: 0, x: at.dx);
  }

  void _gapMove(Offset at) {
    final drag = _gapDrag;
    if (drag == null) return;
    final delta = (at.dy - drag.startY).clamp(drag.minDelta, drag.maxDelta).toDouble();
    if (delta == drag.delta) {
      final g = _gapGuide.value;
      if (g != null && g.x != at.dx) _gapGuide.value = (page: g.page, y: g.y, delta: g.delta, x: at.dx);
      return;
    }
    placeGapDrag(drag, delta);
    _gapGuide.value = (page: drag.page, y: drag.y, delta: delta, x: at.dx);
    _sel.changed(drag.page);
  }

  void _gapUp() {
    final drag = _gapDrag;
    _drawTools.clearGapDrag();
    setState(() => _penDown = false);
    if (drag == null || drag.delta == 0) return;
    final delta = drag.delta;
    _undoStack.push(UndoStep(
      () {
        placeGapDrag(drag, 0);
        _sel.changed(drag.page);
      },
      () {
        placeGapDrag(drag, delta);
        _sel.changed(drag.page);
      },
    ));
    _scheduleSave();
  }

  void _gapCancel() {
    final drag = _gapDrag;
    if (drag == null) return;
    _drawTools.clearGapDrag();
    placeGapDrag(drag, 0);
    setState(() => _penDown = false);
  }

  Widget _gapGuideLayer(int pageIndex, double pageHeight) => ValueListenableBuilder<GapGuideState?>(
        valueListenable: _gapGuide,
        builder: (context, g, _) => g == null || g.page != pageIndex
            ? const SizedBox.shrink()
            : IgnorePointer(
                child: CustomPaint(
                  key: const ValueKey('gap-guide'),
                  painter: GapGuidePainter(g.y, g.delta, g.x, Theme.of(context).colorScheme.primary),
                  size: Size(_paperWidth, pageHeight),
                ),
              ),
      );

  // Study tape
  bool get _tapeOn => _tapeTool && _mode == CanvasInteractionMode.draw && !_erasing && !_lassoing && _on(Feature.studyTape);

  void _toggleTapeTool() {
    if (_mode != CanvasInteractionMode.draw) _selectMode(CanvasInteractionMode.draw);
    setState(() {
      if (_drawTools.toggleTapeTool()) {
        _erasing = false;
        _lassoing = false;
        _lassoPath = null;
        _highlighter = false;
        _brush = penBrushId;
        _chosenDrawTool = null;
      }
    });
  }

  void _peelTape(DrawingStroke tape) {
    setState(() {
      flipStudyTape(tape);
      _undoStack.push(UndoStep(() => flipStudyTape(tape), () => flipStudyTape(tape)));
    });
    _scheduleSave();
  }

  void _tapeUp(int pageIndex, DrawingStroke stroke, bool tap) {
    final list = _strokesPerPage.putIfAbsent(pageIndex, () => []);
    if (tap) {
      final hit = hitTestStudyTape(list, _downAt, strokeVisible: (s) => _layers.byId(s.layer).visible);
      if (hit != null) _peelTape(hit);
      return;
    }
    if (!isValidTapeArea(stroke.tapeArea)) return;
    _clearSelection();
    list.add(stroke);
    _undoStack.push(UndoStep(() => _strokesPerPage[pageIndex]?.remove(stroke), () => _strokesPerPage.putIfAbsent(pageIndex, () => []).add(stroke)));
  }

  bool get _canTapeSelection => _on(Feature.studyTape) && _selectedStrokePage >= 0 && _tightSelectionBounds() != null;

  void _tapeOverSelection() {
    final page = _selectedStrokePage;
    if (page < 0) return;
    final tape = createTapeForSelection(_tightSelectionBounds(), Size(_paperWidth, _heightOf(page)), infinite: _infinite, layer: _drawingLayer.id, author: _authorship.current);
    if (tape == null) return;
    setState(() {
      _clearSelection();
      _strokesPerPage.putIfAbsent(page, () => []).add(tape);
      _undoStack.push(UndoStep(() => _strokesPerPage[page]?.remove(tape), () => _strokesPerPage.putIfAbsent(page, () => []).add(tape)));
    });
    _scheduleSave();
  }

  void _setAllTape({required bool peel}) {
    final page = _visiblePage().$1;
    final changed = applyAllStudyTapes(_strokesPerPage[page] ?? const <DrawingStroke>[], peeled: peel);
    if (changed.isEmpty) return;
    setState(() {
      _undoStack.push(UndoStep(() => applyAllStudyTapes(changed, peeled: !peel), () => applyAllStudyTapes(changed, peeled: peel)));
    });
    _scheduleSave();
  }

  bool get _canMakeTapeCards => widget.cards != null && _on(Feature.flashcards) && tapesOf(_strokesPerPage[_visiblePage().$1] ?? const <DrawingStroke>[]).isNotEmpty;

  Future<void> _makeCardsFromTape() async {
    final cards = widget.cards;
    final page = _visiblePage().$1;
    final tapes = tapesOf(_strokesPerPage[page] ?? const <DrawingStroke>[]);
    if (cards == null) return;
    final area = studyTapeCardsArea(tapes, Size(_paperWidth, _heightOf(page)), infinite: _infinite);
    if (area == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final scale = (1200 / area.width).clamp(1.0, 3.0);
    final width = (area.width * scale).round(), height = math.max(1, (area.height * scale).round());
    final Uint8List png;
    try {
      png = await picturePage(_exports.exportScene(tape: StudyTapeInExport.none), page, ImagePreset.screen, seeThrough: false, area: area, across: width.toDouble());
    } catch (e) {
      if (mounted) messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Could not make the picture: {error}', {'error': userMessage(e)}))));
      return;
    }
    if (!mounted) return;
    final picture = await cards.putPicture(png, width: width, height: height);
    final base = RegionCard(picture: picture, width: width, height: height, note: widget.noteId, page: page, area: [area.left, area.top, area.width, area.height]);
    final made = CardDraft(kind: CardDraftKind.covers, masks: tapeCovers(tapes, area), hideAll: true).cards(base);
    final added = await cards.addAll(widget.noteId, made);
    if (!mounted) return;
    messenger.showSnackBar(SnackBar(
      key: const ValueKey('cards-made'),
      content: Text.verbatim(added == 0 ? tr('These cards are kept for review already.') : trCount(added, '{n} card kept for review', '{n} cards kept for review')),
    ));
  }

  Widget _tapeMenu() => PopupMenuButton<String>(
        key: const ValueKey('study-tape-menu'),
        tooltip: tr('Study tape: hide or show all, make cards'),
        padding: EdgeInsets.zero,
        iconSize: 20,
        icon: const Icon(Symbols.more_vert, size: 20),
        onSelected: (what) {
          switch (what) {
            case 'hide':
              _setAllTape(peel: false);
            case 'show':
              _setAllTape(peel: true);
            case 'cards':
              unawaited(_makeCardsFromTape());
            case 'export':
              setState(() => _exportTape = !_exportTape);
              unawaited(widget.repository.settings.set(exportStudyTapeSetting, _exportTape ? '1' : '0'));
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(key: const ValueKey('study-tape-hide-all'), value: 'hide', child: Text(tr('Hide all'))),
          PopupMenuItem(key: const ValueKey('study-tape-show-all'), value: 'show', child: Text(tr('Show all'))),
          if (_canMakeTapeCards) PopupMenuItem(key: const ValueKey('study-tape-cards'), value: 'cards', child: Text(tr('Make cards from tape'))),
          CheckedPopupMenuItem(key: const ValueKey('study-tape-export'), value: 'export', checked: _exportTape, child: Text(tr('Include study tape'))),
        ],
      );
}

class _InkFeaturesHost implements EditorInkFeaturesHost {
  final _FixedPageNoteEditorState _s;
  const _InkFeaturesHost(this._s);

  @override
  bool get mounted => _s.mounted;
  @override
  BuildContext get context => _s.context;
  @override
  void updateState(VoidCallback fn) => _s._applyState(fn);
  @override
  String get noteId => _s.widget.noteId;
  @override
  NoteRepository get repository => _s.widget.repository;
  @override
  InkRecognizer? get handwriting => _s.widget.handwriting;
  @override
  InkRecognizer? get mathRecognizer => _s.widget.math;
  @override
  SpellService? get spell => _s.widget.spell;
  @override
  void Function(String noteId)? get onOpenNote => _s.widget.onOpenNote;
  @override
  void Function(String noteId, int? page)? get onOpenNoteAt => _s.widget.onOpenNoteAt;
  @override
  NoteInkReader get reader => _s._reader;
  @override
  InkReaderController get inkView => _s._inkView;
  @override
  Map<String, InkLook> get inkLooks => _s._inkLooks;
  @override
  Map<int, List<DrawingStroke>> get strokesPerPage => _s._strokesPerPage;
  @override
  Map<int, List<TextBoxWidgetModel>> get textBoxesPerPage => _s._textBoxesPerPage;
  @override
  Set<DrawingStroke> get eraseKept => _s._eraseKept;
  @override
  List<DrawingStroke> get selection => _s._selection;
  @override
  set selection(List<DrawingStroke> value) => _s._selection = value;
  @override
  int get selectedStrokePage => _s._selectedStrokePage;
  @override
  set selectedStrokePage(int value) => _s._selectedStrokePage = value;
  @override
  set activeSelectedBox(TextBoxWidgetModel? value) => _s._activeSelectedBox = value;
  @override
  set selectedImage(ImageItem? value) => _s._selectedImage = value;
  @override
  DrawingStroke? get currentActiveStroke => _s._currentActiveStroke;
  @override
  DrawingStroke? get penEditing => _s._penEditing;
  @override
  CanvasInteractionMode get mode => _s._mode;
  @override
  bool get presenting => _s._presenting;
  @override
  bool get isLiveHost => _s._live?.role == SessionRole.host && _s._live?.state == SessionState.live;
  @override
  double get pageScale => _s._pageScale;
  @override
  double get paperWidth => _s._paperWidth;
  @override
  int get pageCount => _s._pageCount;
  @override
  int get layersFingerprint => _s._layers.fingerprint;
  @override
  bool isLayerVisible(String layerId) => _s._layers.byId(layerId).visible;
  @override
  bool isLayerEditable(DrawingStroke stroke) => _s._layers.editable(stroke);
  @override
  bool featureOn(Feature feature) => _s._on(feature);
  @override
  bool featureInSettings(Feature feature) => _s._inSettings(feature);
  @override
  ValueListenable<int> inkRevisionOf(int page) => _s._inkRevisionOf(page);
  @override
  void inkChanged(int page) => _s._inkChanged(page);
  @override
  void marginRefreshSoon() => _s._margin.refreshSoon();
  @override
  void scheduleSave() => _s._scheduleSave();
  @override
  void pushUndo(UndoStep step) => _s._undoStack.push(step);
  @override
  void clearSelection() => _s._clearSelection();
  @override
  void showAdded(String message) => _s._showAdded(message);
  @override
  void jumpToPage(int page) => _s._jumpToPage(page);
  @override
  Future<void> openPage(Uri uri) => _s._refs.openPage(uri);
  @override
  Future<void> convertSelection(InkRecognizer reader) => _s._convertSelection(reader);
  @override
  List<MathMark> currentMarks() => _s._math.currentMarks();
  @override
  void setMathMarks(List<MathMark> marks) => _s._math.marks = marks;
  @override
  void addTextBoxAt(
    int pageIndex,
    Offset localPosition, {
    String initialText = '',
    String? id,
    double width = 260,
    double textSize = 16,
    bool runOnPages = false,
  }) =>
      _s._addTextBoxAt(
        pageIndex,
        localPosition,
        initialText: initialText,
        id: id,
        width: width,
        textSize: textSize,
        runOnPages: runOnPages,
      );
  @override
  Future<void> keepVocabulary(List<VocabularyEntry> entries, {int? page}) => _s._studyTools.keepVocabulary(entries, page: page);
}

class _MediaHost implements EditorMediaHost {
  final _FixedPageNoteEditorState _s;
  const _MediaHost(this._s);

  @override
  bool get mounted => _s.mounted;
  @override
  BuildContext get context => _s.context;
  @override
  void updateState(VoidCallback fn) => _s._applyState(fn);
  @override
  String get noteId => _s.widget.noteId;
  @override
  NoteRepository get repository => _s.widget.repository;
  @override
  AudioRepository? get audioRepo => _s.widget.audio;
  @override
  RecordingTranscription? get transcription => _s.widget.transcription;
  @override
  ReadAloud? get readAloud => _s.widget.readAloud;
  @override
  SpeechToText? get speech => _s.widget.speech;
  @override
  MicRecorder Function()? get lectureMic => _s.widget.lectureMic;
  @override
  CardRepository? get cards => _s.widget.cards;
  @override
  MasteryRepository? get masteryLog => _s.widget.masteryLog;
  @override
  AiService? get ai => _s.widget.ai;
  @override
  NoteLockService? get locks => _s.widget.locks;
  @override
  NavigationRequests? get navigation => _s.widget.navigation;
  @override
  StudyPlanner? get planner => _s.widget.planner;
  @override
  AudioController get audio => _s._audio;
  @override
  Future<void> get readyFuture => _s._ready.future;
  @override
  bool get audioOpen => _s._audioOpen;
  @override
  bool get roomForSidePanel => _s._panelActions.roomForSidePanel;
  @override
  bool get canAskAi => _s._canAskAi;
  @override
  bool get hasLiveSession => _s._live != null;
  @override
  LockMode get lockMode => _s._lockMode;
  @override
  ValueNotifier<int> get generatedTick => _s._generatedTick;
  @override
  TextEditingController get titleController => _s._titleController;
  @override
  LiveMarkdownController get documentController => _s._documentController;
  @override
  Map<int, List<DrawingStroke>> get strokesPerPage => _s._strokesPerPage;
  @override
  Map<int, List<TextBoxWidgetModel>> get textBoxesPerPage => _s._textBoxesPerPage;
  @override
  Map<int, List<ImageItem>> get imagesPerPage => _s._imagesPerPage;
  @override
  Map<int, List<PdfHighlight>> get highlightsPerPage => _s._highlightsPerPage;
  @override
  List<DrawingStroke> get selection => _s._selection;
  @override
  List<PageBookmark> get bookmarks => _s._bookmarks.value;
  @override
  List<MarkedRecording> get heard => _s._heard;
  @override
  set heard(List<MarkedRecording> value) => _s._heard = value;
  @override
  bool get isInfinite => _s._infinite;
  @override
  bool get hasDocument => _s._hasDocument;
  @override
  int? get documentAt => _s._documentAt;
  @override
  CanvasInteractionMode get mode => _s._mode;
  @override
  set mode(CanvasInteractionMode value) => _s._mode = value;
  @override
  PageFormat get pageFormat => _s._pageFormat;
  @override
  bool get landscape => _s._landscape;
  @override
  double get marginLeft => _s._marginLeft;
  @override
  double get marginRight => _s._marginRight;
  @override
  double get marginTop => _s._marginTop;
  @override
  double get marginBottom => _s._marginBottom;
  @override
  double get paperWidth => _s._paperWidth;
  @override
  double get basePageHeight => _s.basePageHeight;
  @override
  double get sheetGap => _FixedPageNoteEditorState._sheetGap;
  @override
  Color get highlightColor => _s._highlightColor;
  @override
  set highlightColor(Color value) => _s._highlightColor = value;
  @override
  String? get exportTo => _s._exportTo;
  @override
  set exportError(String? value) => _s._exportError = value;
  @override
  bool get pdfEditBusy => _s._pdfEditBusy;
  @override
  set pdfEditBusy(bool value) => _s._pdfEditBusy = value;
  @override
  bool get isLoadingPdf => _s._isLoadingPdf;
  @override
  Future<void>? get pdfEditWork => _s._pdfEditWork;
  @override
  NotePdfs? get pdfTable => _s._pdfTable;
  @override
  String? get pdfFilePath => _s._pdfFilePath;
  @override
  String? get pdfSha256 => _s._pdfSha256;
  @override
  String? get importedPdfName => _s._importedPdfName;
  @override
  set importedPdfName(String? value) => _s._importedPdfName = value;
  @override
  int get totalPages => _s._totalPages;
  @override
  Set<int> get nativePages => _s._nativePages;
  @override
  Map<String, PdfDocument> get tableDocs => _s._tableDocs;
  @override
  Set<String> get pdfShaped => _s._pdfShaped;
  @override
  bool get hasFormValues => _s._forms.values.isNotEmpty;
  @override
  bool formHasValue(String key) => _s._forms.values.containsKey(key);
  @override
  List<double> get docBreaks => _s._docBreaks;
  @override
  LivePieces get readPieces => _s._readPieces;
  @override
  GlobalKey get documentMeasureKey => _s._documentMeasureKey;
  @override
  DocumentWordReader get docWordReader => _s._docWordReader;
  @override
  Map<int, ValueNotifier<PdfPageWords?>> get wordsOf => _s._wordsOf;
  @override
  int get layerCount => _s._layers.length;
  @override
  bool isLayerShown(int index) => _s._layers.isShown(index);
  @override
  String layerIdAt(int index) => _s._layers.layers[index].id;
  @override
  bool featureOn(Feature feature) => _s._on(feature);
  @override
  SharedHandlers sharedHandlers(SelectionReading line) => _s._sharedHandlers(line);
  @override
  CitationDocument? citationsFor(String text) => _s._refs.citationsFor(text);
  @override
  String highlightName(String name, Color color) => _s._refs.highlightName(name, color);
  @override
  Future<DocumentIndex> documentIndex() => _s._documentIndex();
  @override
  Future<void> dictate() => _s._dictate();
  @override
  Future<void> readAloudToggle() => _s._readAloud();
  @override
  void toggleSidePanel(SidePanel panel) => _s._panelActions.toggleSidePanel(panel);
  @override
  void marginRefreshSoon() => _s._margin.refreshSoon();
  @override
  void scheduleSave() => _s._scheduleSave();
  @override
  void setLoadingPdf(bool loading) => _s._setLoadingPdf(loading);
  @override
  void jumpToPage(int page) => _s._jumpToPage(page);
  @override
  void showPageMessage(String message) => _s._showPageMessage(message);
  @override
  Rect boundsOf(DrawingStroke stroke) => _s._boundsOf(stroke);
  @override
  Rect boxRect(TextBoxWidgetModel box) => _s._boxRect(box);
  @override
  double shownPageHeight(int pageIndex) => _s._shownPageHeight(pageIndex);
  @override
  ValueNotifier<PdfPageWords?> wordsNotifier(int pageIndex) => _s._wordsNotifier(pageIndex);
  @override
  List<(PdfTextLine, int, int)>? selectedSpans(int pageIndex, PdfPageWords data, String text) => _s._selectedSpans(pageIndex, data, text);
  @override
  void endPdfInlineEdit({required bool apply}) => _s._endPdfInlineEdit(apply: apply);
  @override
  Future<(NotePdf, PdfDocument)> takePdfCopy(String source) => _s._takePdfCopy(source);
  @override
  Future<PdfPageForms> readPageForms(int pageIndex) => _s._readPageForms(pageIndex);
  @override
  void discardEditedPdfs({required String? keep}) => _s._discardEditedPdfs(keep: keep);
  @override
  void closePdfEditor() => _s._closePdfEditor();
  @override
  Future<void> openPdfEditor() => _s._openPdfEditor();
  @override
  void pdfEditMessage(Object error) => _s._pdfEditMessage(error);
  @override
  void showPdf(String path, String sha, PdfDocument doc) => _s._showPdf(path, sha, doc);
  @override
  Future<void> swapPdfFile(String path, String sha) => _s._swapPdfFile(path, sha);
  @override
  Future<void> applyTable(NotePdfs? given) => _s._applyTable(given);
  @override
  ({VoidCallback undo, VoidCallback redo}) moveNativePages(Set<int> after, int? Function(int page) to) => _s._moveNativePages(after, to);
  @override
  void reshapePages(
    int? Function(int page) to, {
    VoidCallback? onUndo,
    VoidCallback? onRedo,
    Map<int, List<PdfHighlight>> relit = const {},
    List<PageBookmark> Function(List<PageBookmark> moved)? marks,
  }) =>
      _s._reshapePages(to, onUndo: onUndo, onRedo: onRedo, relit: relit, marks: marks);
}

class _SemanticsHost implements EditorSemanticsHost {
  final _FixedPageNoteEditorState _s;
  const _SemanticsHost(this._s);

  @override
  Listenable inkRevisionOf(int pageIndex) => _s._inkRevisionOf(pageIndex);
  @override
  Listenable get selectionListenable => _s._sel;
  @override
  Listenable get boxesListenable => _s._boxes;
  @override
  Listenable get inkViewListenable => _s._inkView;
  @override
  double get paperWidth => _s._paperWidth;
  @override
  bool get infinite => _s._infinite;
  @override
  Map<int, List<DrawingStroke>> get strokesPerPage => _s._strokesPerPage;
  @override
  Map<int, List<TextBoxWidgetModel>> get textBoxesPerPage => _s._textBoxesPerPage;
  @override
  Map<int, List<ImageItem>> get imagesPerPage => _s._imagesPerPage;
  @override
  int? get selectedStrokePage => _s._selectedStrokePage;
  @override
  List<DrawingStroke> get selection => _s._selection;
  @override
  TextBoxWidgetModel? get activeSelectedBox => _s._activeSelectedBox;
  @override
  List<TextBoxWidgetModel> get groupBoxes => _s._groupBoxes;
  @override
  ImageItem? get selectedImage => _s._selectedImage;
  @override
  List<ImageItem> get groupImages => _s._groupImages;
  @override
  Rect boundsOf(DrawingStroke stroke) => _s._boundsOf(stroke);
  @override
  List<({InkCluster block, String? text, String? latex})> inkReadings() =>
      _s._inkFeatures.ink?.readings() ?? const <({InkCluster block, String? text, String? latex})>[];
}

class _TextChainHost implements EditorTextChainHost {
  final _FixedPageNoteEditorState _s;
  const _TextChainHost(this._s);

  @override
  bool get mounted => _s.mounted;
  @override
  bool get infinite => _s._infinite;
  @override
  bool get isBoard => _s._isBoard;
  @override
  bool get isBlank => _s._isBlank;
  @override
  int get pageCount => _s._pageCount;
  @override
  bool get canShapePages => _s._canShapePages;
  @override
  double get marginTop => _s._marginTop;
  @override
  double get marginBottom => _s._marginBottom;
  @override
  String? get currentAuthor => _s._authorship.current;
  @override
  Map<int, List<TextBoxWidgetModel>> get textBoxesPerPage => _s._textBoxesPerPage;
  @override
  TextBoxController get boxes => _s._boxes;
  @override
  set activeSelectedBox(TextBoxWidgetModel? box) => _s._activeSelectedBox = box;
  @override
  bool inGutter(TextBoxWidgetModel box) => _s._inGutter(box);
  @override
  int? pageOfBox(TextBoxWidgetModel box) => _s._pageOfBox(box);
  @override
  bool isDocumentPage(int page) => _s._isDocumentPage(page);
  @override
  double heightOf(int page) => _s._heightOf(page);
  @override
  double? laidOutHeight(TextBoxWidgetModel box) => _s._laidOutHeight(box);
  @override
  void attachBox(TextBoxWidgetModel box) => _s._attachBox(box);
  @override
  void flushMeta() => _s._flushMeta();
  @override
  Future<void> insertPage(int index) => _s._insertPage(index);
  @override
  void clipboardProblem(String message) => _s._clipboardProblem(message);
  @override
  void scheduleSave() => _s._scheduleSave();
  @override
  void applyState(VoidCallback fn) => _s._applyState(fn);
}
