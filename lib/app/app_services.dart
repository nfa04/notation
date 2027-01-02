import '../ai/text_provider.dart';
import '../ai/openai_provider.dart';
import '../ai/ai_service.dart';
import '../ai/note_knowledge.dart';
import '../ai/student_context.dart';
import '../core/data_plot_blocks.dart';
import '../ai/ai_switch.dart';
import '../ai/study_makers.dart';
import '../graph/graph_service.dart';
import '../jobs/job_runner.dart';
import '../web_search/web_search_settings.dart';
import '../automations/automation_service.dart';
import '../review/ai_role.dart';
import '../review/course.dart';
import '../review/focus.dart';
import '../review/timetable.dart';
import '../review/mastery_repository.dart';
import '../review/mastery_service.dart';
import '../review/mock_paper.dart';
import '../review/study_planner.dart';
import '../search/background_ink_reader.dart' show UserActivity;
import '../citations/citation_service.dart';
import '../collab/collab_service.dart';
import '../data/bookmark_repository.dart';
import '../capture/capture_service.dart';
import '../review/weekly_review_service.dart';
import '../data/audio_repository.dart';
import '../data/card_repository.dart';
import '../data/link_repository.dart';
import '../data/tag_repository.dart';
import '../data/note_file_service.dart';
import '../data/note_repository.dart';
import '../data/event_repository.dart';
import '../data/task_repository.dart';
import '../devicesync/device_sync_service.dart';
import '../extensions/extension_service.dart';
import '../features/feature.dart';
import '../reminders/reminder_service.dart';
import '../history/note_history.dart';
import '../ink/handwriting_service.dart';
import '../ink/math_service.dart';
import '../llm/embedding_service.dart';
import '../llm/llm_service.dart';
import '../llm/model_memory.dart';
import '../llm/model_registry.dart';
import '../mcp/mcp_service.dart';
import '../lock/note_lock_service.dart';
import '../profile/user_profile.dart';
import '../images/subject_service.dart';
import '../scan/ocr_service.dart';
import '../speech/speech_to_text.dart';
import '../transcript/recording_transcription.dart';
import '../spelling/spell_service.dart';
import '../shortcuts/shortcut_service.dart';
import '../style/accessibility.dart';
import '../style/app_theme.dart';
import '../export/note_export_service.dart';
import '../export/note_publisher.dart';
import '../style/style_service.dart';
import 'package:flutter/widgets.dart';
import '../markdown/note_embed_view.dart' show EmbedScope;
import '../markdown/note_embeds.dart';
import '../navigation/navigation_requests.dart';
import '../previews/note_preview.dart';
import '../review/study_material_reader.dart';
import '../review/study_generate.dart';
import '../review/study_topics.dart';
import '../style/stylus_settings.dart';
import '../sync/caldav_service.dart';
import '../sync/device_calendar_service.dart';
import '../sync/ics_service.dart';
import '../sync/task_calendar_mirror.dart';
import '../util/startup_loads.dart';

/// The notes and what is kept with them: repositories, files, history, locks, tags, links, audio, capture, automations, the profile and the tools that are on.
class CoreServices {
  final NoteRepository repository;

  final TaskRepository tasks;

  final NoteFileService? noteFiles;

  final NoteHistory? history;

  /// The tags of notes; null: no tags.
  final TagRepository? tags;

  /// Bookmarked pages; null: not offered.
  final BookmarkRepository? bookmarks;

  /// Finds which notes refer to a note; null: not offered.
  final LinkRepository? links;

  /// Sound kept with notes (recordings, notes read aloud); null: not offered.
  final AudioRepository? audio;

  /// Quick notes, clipped pages and what other apps share; null: not offered.
  final CaptureService? capture;

  /// Locked notes; null: notes cannot be locked.
  final NoteLockService? locks;

  final AutomationService? automations;

  /// Exports a note from what is stored, with no editor; null in tests that do not need it.
  final NoteExportService? exporter;

  /// Publishes a note as a web page (a folder, or the person's own Nextcloud); null: not offered.
  final NotePublisher? publisher;

  /// Who the person is; null: nobody asked.
  final UserProfile? profile;

  /// Which tools are on; null: all of them.
  final FeatureSettings? features;

  final StyleService style;

  /// The library of sources notes cite and the style they are cited in; null: no citations.
  final CitationService? citations;

  /// Shared pointer/keyboard idle tracker for background readers; null falls back to [UserActivity.shared].
  final UserActivity? activity;

  const CoreServices({
    required this.repository,
    required this.tasks,
    this.noteFiles,
    this.history,
    this.tags,
    this.bookmarks,
    this.links,
    this.audio,
    this.capture,
    this.locks,
    this.automations,
    this.exporter,
    this.publisher,
    this.profile,
    this.features,
    required this.style,
    this.citations,
    this.activity,
  });
}

/// The AI features: models, the assistant, and reading handwriting, pictures and speech.
class AiServices {
  final LlmService? llm;

  final EmbeddingService? embeddings;

  final AiService? ai;

  /// The kill switch for every AI feature; null means always on.
  final AiSwitch? aiSwitch;

  /// Keeps the models in memory within what the device can spare, and lets idle ones go when the system is short of memory; null in tests.
  final ModelMemoryCoordinator? memory;

  /// Central catalog of downloadable on-device models (disk usage, installed status, coordinated unload); null in tests.
  final ModelRegistry? models;

  final HandwritingService? handwriting;

  final MathService? math;

  /// Reads the text in pictures; null: no text reading.
  final OcrService? ocr;

  /// Finds the subject of a picture, to take the background out; null: only the background colour can be removed.
  final SubjectService? subject;

  /// Writes down what is said (Whisper); null: not offered.
  final SpeechToText? speech;

  /// Writes the recordings of notes down; null: not offered.
  final RecordingTranscription? transcription;

  /// Passages index for answering across all notes; null falls back to a shell-owned instance.
  final NoteKnowledge? knowledge;

  const AiServices({
    this.llm,
    this.embeddings,
    this.ai,
    this.aiSwitch,
    this.memory,
    this.models,
    this.handwriting,
    this.math,
    this.ocr,
    this.subject,
    this.speech,
    this.transcription,
    this.knowledge,
  });
}

/// Syncing with the person's other devices, sharing with other people, and the door for an AI agent beside the app.
class SyncServices {
  /// Syncs the profile with the person's other devices; null: not offered.
  final DeviceSyncService? sync;

  final CollabService? collab;

  /// Lets an AI agent on this computer use the notes; null on a phone (see `mcpSupported`).
  final McpService? mcp;

  const SyncServices({
    this.sync,
    this.collab,
    this.mcp,
  });
}

/// Learning: flashcards, study plans, courses, past papers and the weekly review.
class StudyServices {
  /// Flashcards kept for spaced repetition; null: not offered.
  final CardRepository? cards;

  /// The evidence log of what quizzes and mock exams showed is known (see MasteryService); null: not offered.
  final MasteryRepository? mastery;

  /// Plans for exams: sessions on the calendar worked out from the cards; null: not offered.
  final StudyPlanner? planner;

  /// The folders that are courses (their details and grades); null: not offered.
  final CourseRepository? courses;

  /// Finds the PDF notes of a course and draws their pages (for a practice exam made of a past paper); null: not offered.
  final PaperReader? papers;

  /// The weekly review; null: not offered.
  final WeeklyReviewService? review;

  /// The focus timer and its log; null: not offered.
  final FocusService? focus;

  /// The weekly timetables of the courses; null: not offered.
  final TimetableRepository? timetable;

  /// How the assistant takes part in each course; one for the app, so that a change is known everywhere. Null: asked for when needed.
  final AiRoleRepository? aiRoles;

  /// Knowledge graphs service shared across the shell and study planner; null falls back to a shell-owned instance.
  final GraphService? graphs;

  /// Combined mastery model derived from cards and quiz evidence; null falls back to a shell-owned instance.
  final MasteryService? masteryService;

  /// Student context summary fed to tutors; null falls back to a shell-owned instance.
  final StudentContextSource? studentContext;

  const StudyServices({
    this.aiRoles,
    this.cards,
    this.mastery,
    this.planner,
    this.courses,
    this.papers,
    this.review,
    this.focus,
    this.timetable,
    this.graphs,
    this.masteryService,
    this.studentContext,
  });
}

/// Calendars, the app's own events, and reminders.
class CalendarServices {
  /// The app's own calendars and events; null in tests that do not need them.
  final EventRepository? events;

  final CalDavService caldav;

  final DeviceCalendarService device;

  final IcsCalendarService? ics;

  /// Puts tasks on a calendar as events; null: not offered.
  final TaskCalendarMirror? mirror;

  /// Tells the person when a reminder is due; null: no reminders.
  final ReminderService? reminders;

  const CalendarServices({
    this.events,
    required this.caldav,
    required this.device,
    this.ics,
    this.mirror,
    this.reminders,
  });
}

/// How the app looks and is operated on this device: theme, accessibility, the pen, shortcuts, spelling and extensions.
class PlatformServices {
  final AppTheme appTheme;

  /// Larger text, more contrast, less motion; null hides the settings for it.
  final AccessibilitySettings? accessibility;

  /// How the pen is used; null: the usual.
  final StylusSettings? stylus;

  /// Which keys do what; null: the default shortcuts, which cannot be changed.
  final ShortcutService? shortcuts;

  /// The spelling dictionaries and the words the person added; null: no spell checking.
  final SpellService? spell;

  /// The extensions (scripts the person installed); null: none.
  final ExtensionService? extensions;

  const PlatformServices({
    required this.appTheme,
    this.accessibility,
    this.stylus,
    this.shortcuts,
    this.spell,
    this.extensions,
  });
}

/// Every service of the app, made once in `main` and handed down in six bundles ([coreServices], [aiServices], [syncServices],
/// [studyServices], [calendarServices], [platformServices]) by [AppScope]. A service that is null is not offered (tests leave out
/// what they do not need). The flat getters below read through the bundles; [AppServices.new] builds the bundles from the services
/// by name, which is what most tests do.
class AppServices {
  final CoreServices coreServices;
  final AiServices aiServices;
  final SyncServices syncServices;
  final StudyServices studyServices;
  final CalendarServices calendarServices;
  final PlatformServices platformServices;

  /// Where services publish what the window should show, and what the window answers while it is there (see [NavigationRequests]).
  final NavigationRequests navigation;

  /// What is still being loaded after the first frame; null: everything is there (tests).
  final StartupLoads? loads;

  /// What is waited for before [provider] is said to be missing: one in the cloud has its key in the system's keystore, one on the
  /// device its files. Null: it is there (tests).
  Loaded? loadingOf(TextModelProvider? provider) => provider is OpenAiProvider ? loads?.keystore : loads?.editor;

  AppServices.grouped({
    required this.coreServices,
    this.aiServices = const AiServices(),
    this.syncServices = const SyncServices(),
    this.studyServices = const StudyServices(),
    required this.calendarServices,
    required this.platformServices,
    NavigationRequests? navigation,
    this.loads,
  }) : navigation = navigation ?? NavigationRequests() {
    _connect();
  }

  AppServices({
    required NoteRepository repository,
    required TaskRepository tasks,
    NoteFileService? noteFiles,
    NoteHistory? history,
    TagRepository? tags,
    BookmarkRepository? bookmarks,
    LinkRepository? links,
    AudioRepository? audio,
    CaptureService? capture,
    NoteLockService? locks,
    AutomationService? automations,
    NoteExportService? exporter,
    NotePublisher? publisher,
    UserProfile? profile,
    FeatureSettings? features,
    required StyleService style,
    CitationService? citations,
    UserActivity? activity,
    LlmService? llm,
    EmbeddingService? embeddings,
    AiService? ai,
    AiSwitch? aiSwitch,
    ModelMemoryCoordinator? memory,
    ModelRegistry? models,
    HandwritingService? handwriting,
    MathService? math,
    OcrService? ocr,
    SubjectService? subject,
    SpeechToText? speech,
    RecordingTranscription? transcription,
    NoteKnowledge? knowledge,
    DeviceSyncService? sync,
    CollabService? collab,
    McpService? mcp,
    CardRepository? cards,
    MasteryRepository? mastery,
    MasteryService? masteryService,
    GraphService? graphs,
    StudentContextSource? studentContext,
    StudyPlanner? planner,
    CourseRepository? courses,
    PaperReader? papers,
    WeeklyReviewService? review,
    FocusService? focus,
    TimetableRepository? timetable,
    AiRoleRepository? aiRoles,
    EventRepository? events,
    required CalDavService caldav,
    required DeviceCalendarService device,
    IcsCalendarService? ics,
    TaskCalendarMirror? mirror,
    ReminderService? reminders,
    required AppTheme appTheme,
    AccessibilitySettings? accessibility,
    StylusSettings? stylus,
    ShortcutService? shortcuts,
    SpellService? spell,
    ExtensionService? extensions,
    NavigationRequests? navigation,
    StartupLoads? loads,
  }) : this.grouped(
          coreServices: CoreServices(repository: repository, tasks: tasks, noteFiles: noteFiles, history: history, tags: tags, bookmarks: bookmarks, links: links, audio: audio, capture: capture, locks: locks, automations: automations, exporter: exporter, publisher: publisher, profile: profile, features: features, style: style, citations: citations, activity: activity),
          aiServices: AiServices(llm: llm, embeddings: embeddings, ai: ai, aiSwitch: aiSwitch, memory: memory, models: models, handwriting: handwriting, math: math, ocr: ocr, subject: subject, speech: speech, transcription: transcription, knowledge: knowledge),
          syncServices: SyncServices(sync: sync, collab: collab, mcp: mcp),
          studyServices: StudyServices(cards: cards, mastery: mastery, masteryService: masteryService, graphs: graphs, studentContext: studentContext, planner: planner, courses: courses, papers: papers, review: review, focus: focus, timetable: timetable, aiRoles: aiRoles),
          calendarServices: CalendarServices(events: events, caldav: caldav, device: device, ics: ics, mirror: mirror, reminders: reminders),
          platformServices: PlatformServices(appTheme: appTheme, accessibility: accessibility, stylus: stylus, shortcuts: shortcuts, spell: spell, extensions: extensions),
          navigation: navigation,
          loads: loads,
        );

  NoteRepository get repository => coreServices.repository;

  /// What makes study material, for the assistant and the jobs: one for the app; null: no cards or no AI here.
  late final AppStudyMakers? makers = cards == null || ai == null
      ? null
      : AppStudyMakers(notes: repository, ai: ai!, cards: cards!, log: mastery, planner: planner, enabled: () => aiSwitch?.enabled ?? true);

  /// Whether the assistant offers Web, and where it searches. One for the app.
  late final WebSearchSettings webSearch = WebSearchSettings(settings: repository.settings, ai: ai)..load();

  /// What the embeds (`![[Note]]`) and `[[links]]` of the written document ask: finding a note, opening one at a place in it, the picture
  /// of its first page, the note being written in. One for the app; made when first asked.
  late final EmbedResolver embeds = () {
    final previews = NotePreviews(repository, context: navigation.context);
    return EmbedResolver(
      lookup: links?.embedTarget,
      open: (id, fragment) => navigation.publish(OpenNoteRequest(id, fragment: fragment)),
      preview: (id, changed) => previews.of(id, changed),
      active: navigation.activeNote,
    );
  }();
  TaskRepository get tasks => coreServices.tasks;
  NoteFileService? get noteFiles => coreServices.noteFiles;
  NoteHistory? get history => coreServices.history;
  TagRepository? get tags => coreServices.tags;
  BookmarkRepository? get bookmarks => coreServices.bookmarks;
  LinkRepository? get links => coreServices.links;
  AudioRepository? get audio => coreServices.audio;
  CaptureService? get capture => coreServices.capture;
  NoteLockService? get locks => coreServices.locks;
  AutomationService? get automations => coreServices.automations;
  NoteExportService? get exporter => coreServices.exporter;
  NotePublisher? get publisher => coreServices.publisher;
  UserProfile? get profile => coreServices.profile;
  FeatureSettings? get features => coreServices.features;
  StyleService get style => coreServices.style;
  CitationService? get citations => coreServices.citations;
  UserActivity? get activity => coreServices.activity;
  LlmService? get llm => aiServices.llm;
  EmbeddingService? get embeddings => aiServices.embeddings;
  AiService? get ai => aiServices.ai;
  AiSwitch? get aiSwitch => aiServices.aiSwitch;
  ModelMemoryCoordinator? get memory => aiServices.memory;
  ModelRegistry? get models => aiServices.models;
  HandwritingService? get handwriting => aiServices.handwriting;
  MathService? get math => aiServices.math;
  OcrService? get ocr => aiServices.ocr;
  SubjectService? get subject => aiServices.subject;
  SpeechToText? get speech => aiServices.speech;
  RecordingTranscription? get transcription => aiServices.transcription;
  NoteKnowledge? get knowledge => aiServices.knowledge;
  DeviceSyncService? get sync => syncServices.sync;
  CollabService? get collab => syncServices.collab;
  McpService? get mcp => syncServices.mcp;
  CardRepository? get cards => studyServices.cards;
  MasteryRepository? get mastery => studyServices.mastery;
  MasteryService? get masteryService => studyServices.masteryService;
  GraphService? get graphs => studyServices.graphs;
  StudentContextSource? get studentContext => studyServices.studentContext;
  StudyPlanner? get planner => studyServices.planner;
  CourseRepository? get courses => studyServices.courses;
  PaperReader? get papers => studyServices.papers;
  AiRoleRepository? get aiRoles => studyServices.aiRoles;
  WeeklyReviewService? get review => studyServices.review;
  FocusService? get focus => studyServices.focus;
  TimetableRepository? get timetable => studyServices.timetable;

  /// Runs the jobs of several steps (see [JobRunner]); it goes on when the screen that started one is gone. One for the app.
  late final JobRunner? jobs = () {
    final makers = this.makers;
    return makers == null ? null : JobRunner(makers: makers, settings: repository.settings, lockChanges: repository.locks.hidden.changes, noteChanges: repository.changes);
  }();
  EventRepository? get events => calendarServices.events;
  CalDavService get caldav => calendarServices.caldav;
  DeviceCalendarService get device => calendarServices.device;
  IcsCalendarService? get ics => calendarServices.ics;
  TaskCalendarMirror? get mirror => calendarServices.mirror;
  ReminderService? get reminders => calendarServices.reminders;
  AppTheme get appTheme => platformServices.appTheme;
  AccessibilitySettings? get accessibility => platformServices.accessibility;
  StylusSettings? get stylus => platformServices.stylus;
  ShortcutService? get shortcuts => platformServices.shortcuts;
  SpellService? get spell => platformServices.spell;
  ExtensionService? get extensions => platformServices.extensions;

  /// Hands the window's questions and requests to the services that need them (see [NavigationRequests]). The services keep working
  /// when there is no window: they get "none" and the requests wait.
  void _connect() {
    final nav = navigation;
    automations?.openEditor = nav.editorOf; // (a note that is open is changed through its editor)
    sync?.library.busy = nav.heldNotes; // (a sync does not replace a note under an editor that has it open)
    exporter?.host = nav.context; // (text and formulas are drawn out of sight in the window for a note that is not open)
    reminders?.onOpen = (kind, id) => nav.publish(ReminderTappedRequest(kind, id)); // (a tap on a reminder's notification)
    jobs?.ready.ignore(); // (the kept ones are read and looked through for locked notes; nothing is run until the person says so)
    final planner = this.planner;
    if (planner != null) {
      if (masteryService != null) {
        planner.mastery ??= masteryService;
      }
      bool aiOn() => aiSwitch?.enabled ?? true;
      // (runs of pages cut by their topics, and the summaries and cards of a plan's parts, where the person asks for them)
      planner.topics ??= StudyTopicSplitter(pageTexts: (id) => readPageTexts(repository.text, id), model: () => ai?.provider, enabled: aiOn);
      planner.maker ??= StudyMaterialMaker(
        pageTexts: (id) => readPageTexts(repository.text, id),
        documentText: (id) async => withoutDataPlots((await planner.readNote?.call(id))?.documentText ?? ''),
        model: () => ai?.provider,
        enabled: aiOn,
      );
    }
  }
}

/// Hands the services down the widget tree: a screen reads what it needs with `AppScope.of(context)` (or `maybeOf`, in a screen that
/// also runs without it) instead of taking the services as constructor arguments. Tests put an [AppScope] with fake services above
/// the screen.
class AppScope extends InheritedWidget {
  final AppServices services;

  AppScope({super.key, required this.services, required Widget child}) : super(child: _provide(services, child));

  /// What the layers below the app read of the services, each only as far as it needs it.
  static Widget _provide(AppServices services, Widget child) => NavigationScope(
      navigation: services.navigation,
      child: FeatureScope(features: services.features, child: EmbedScope.lazy(source: services, make: () => services.embeds, child: child)));

  static AppServices of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'No AppScope above this widget');
    return scope!.services;
  }

  static AppServices? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppScope>()?.services;

  /// The services never change for a running app.
  @override
  bool updateShouldNotify(AppScope old) => !identical(old.services, services);
}
