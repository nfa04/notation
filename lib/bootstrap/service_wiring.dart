import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show GestureBinding;
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;

import '../ai/student_context.dart';
import '../app_services.dart';
import '../audio/lecture_recorder.dart';
import '../collab/network_watch.dart';
import '../collab/webrtc_transport.dart' show RtcChannel;
import '../data/app_secure_storage.dart';
import '../data/brush_library.dart';
import '../data/card_repository.dart';
import '../data/file_gc.dart';
import '../data/link_repository.dart';
import '../data/locked_outgoing.dart';
import '../data/reminder_repository.dart';
import '../devicesync/blob_exchange.dart' show BlobStore;
import '../events/event_sources.dart';
import '../export/note_publisher.dart';
import '../extensions/extension_store.dart';
import '../ink/note_ink_reader.dart';
import '../reminders/local_notification_sink.dart';
import '../reminders/reminder_service.dart';
import '../review/ai_role.dart';
import '../review/course.dart';
import '../review/focus.dart';
import '../review/mastery_repository.dart';
import '../review/mastery_service.dart';
import '../review/mock_paper.dart';
import '../review/study_calendar.dart';
import '../review/study_material_reader.dart';
import '../review/study_planner.dart';
import '../review/timetable.dart';
import '../review/weekly_review.dart' show ReviewEvent;
import '../review/weekly_review_service.dart';
import '../screens/focus_widgets.dart';
import '../screens/graph_study.dart';
import '../search/background_ink_reader.dart';
import '../sync/caldav_remote.dart' show DayEvent;
import '../sync/local_events.dart';
import '../sync/task_calendar_mirror.dart';
import '../util/error_log.dart';
import '../util/startup_loads.dart';
import 'database_cleanup_schedule.dart';
import 'deferred_start.dart';
import 'platform_init.dart';
import 'storage_init.dart';
import 'modules/agent_module.dart';
import 'modules/calendar_module.dart';
import 'modules/look_module.dart';
import 'modules/person_module.dart';
import 'modules/ink_module.dart';
import 'modules/ai_module.dart';
import 'modules/models_module.dart';
import 'modules/extensions_module.dart';
import 'modules/library_module.dart';
import 'modules/background_module.dart';
import 'modules/automation_module.dart';
import 'modules/sharing_module.dart';

/// Result of wiring all application services before the first frame.
typedef WiredApp = ({AppServices services, Future<void> Function() startLate, VoidCallback dispose});

/// Phases D/E/F: constructs feature services, loads what the first frame is drawn from, starts background sources, and returns `startLate`
/// for everything else (after the first frame).
Future<WiredApp> wireAppServices(BootstrapStorage storage, {required void Function(String step) mark}) async {
  final db = storage.db;
  final navigation = storage.navigation;
  final tasks = storage.tasks;
  final settings = storage.settings;
  final repository = storage.repository;
  final history = storage.history;
  final noteFiles = storage.noteFiles;
  final audio = storage.audio;
  final locks = storage.locks;
  final loads = StartupLoads();

  // (the many settings the services below read before the first frame: from one read of the table. Nothing writes it past the repository
  // until [dropReadAhead]: the syncs start after the first frame)
  await settings.readAhead();

  final CalendarModule(:caldav, :device, :ics, :eventRepository) = CalendarModule(db: db, settings: settings, tasks: tasks);
  final LookModule(:appTheme, :accessibility, :stylus, :shortcuts, :style, :spell, :updates) = LookModule(db: db, settings: settings);
  final PersonModule(:authorship, :profile, :features, :citations) = PersonModule(db: db, settings: settings, repository: repository);
  final InkModule(:speech, :math, :ocr, :handwriting, :subject, :followDictionaries) = InkModule(settings: settings, repository: repository, spell: spell);
  final ExtensionsModule(:events, :extensions) = ExtensionsModule(settings: settings, tasks: tasks);
  final AiModule(:aiSwitch, :embeddings, :summaryModel, :cloudModel, :llm, :ai, :graphs, :knowledge) = AiModule(settings: settings, repository: repository, citations: citations);
  final ModelsModule(:memory, :models) = ModelsModule(speech: speech, math: math, handwriting: handwriting, subject: subject, llm: llm, summaryModel: summaryModel, embeddings: embeddings);
  final cards = CardRepository(db, settings: settings);
  final mastery = MasteryRepository(db);
  final courses = CourseRepository(settings);
  final aiRoles = AiRoleRepository(settings)..load();
  final focus = FocusService(settings);
  final timetable = TimetableRepository(settings, folderNames: () async => {for (final f in await repository.listFolders()) f.id: f.name});
  final planner = StudyPlanner(
    settings,
    cards,
    tasks,
    calendar: AppStudyCalendar(caldav: caldav, device: device, ics: ics),
    readNote: (id) => readNoteShape(db, id, texts: repository.text),
    lockedNotes: () => LockedOutgoing.lockedNotes(db),
    noteRepository: repository,
    focusMinutes: focus.log.minutesForSession, // (the minutes of the focus timer count as time spent in a session)
  );
  locks.addListener(() => unawaited(planner.hideLocked()));
  // (before the mirror's first run, which is after the planner is loaded: the to-dos of study sessions are kept off its calendar)
  final mirror = TaskCalendarMirror(settings, tasks, caldav: caldav, device: device, keepOff: planner.ownsTask);
  final SharingModule(:s3, :notationServer, :oauthStorages, :ice, :nextcloud, :collab, :share, :sync, :cloudSync, :nativeShares) = SharingModule(db: db, settings: settings, repository: repository, noteFiles: noteFiles, history: history, audio: audio, locks: locks, authorship: authorship, profile: profile, features: features, citations: citations, appTheme: appTheme, accessibility: accessibility, stylus: stylus, caldav: caldav, events: events);
  final LibraryModule(:tags, :capture, :exporter, :bookmarks) = LibraryModule(db: db, repository: repository, noteFiles: noteFiles, events: events, citations: citations, stylus: stylus, handwriting: handwriting, aiSwitch: aiSwitch, features: features);
  final reminders = ReminderService(
    reminders: ReminderRepository(db),
    tasks: tasks,
    sink: LocalNotificationSink(),
    read: settings.get,
    write: settings.set,
    studyStart: planner.startOfTask, // (a session's to-do is announced at the session's start)
    eventAlarms: (from, to) async => [...await localEventAlarms(eventRepository, from, to), ...timetable.alarms(from, to)],
  );
  eventRepository.changes.listen((_) => unawaited(reminders.reconcile())); // (an event with alarms was made, moved or deleted)
  focus.announce = (end) => announceFocusPhase(end, reminders, navigation);
  timetable.addListener(() => unawaited(reminders.reconcile())); // (a course asked for reminders before its slots)
  planner.addListener(() => unawaited(reminders.reconcile())); // (the plans' sessions change after their to-dos are made)
  // lifted app-level singletons (previously owned by MainShellNavigation)
  final userActivity = UserActivity.shared;
  final masteryService = MasteryService(cards: cards, log: mastery);
  final studentContext = StudentContextSource(notes: repository, mastery: masteryService, cards: cards, planner: planner);
  final AutomationModule(:automations) = AutomationModule(exporter: exporter, repository: repository, tasks: tasks, settings: settings, noteFiles: noteFiles, embeddings: embeddings, aiSwitch: aiSwitch, llm: llm, handwriting: handwriting, extensions: extensions, ai: ai, cards: cards, tags: tags, citations: citations, reminders: reminders, authorship: authorship, caldav: caldav, device: device, ics: ics, cloudAccounts: () => cloudSync?.providers ?? const [], events: events);
  final AgentModule(:mcp) = AgentModule(repository: repository, tasks: tasks, tags: tags, history: history, navigation: navigation, exporter: exporter, settings: settings, cards: cards, bookmarks: bookmarks, caldav: caldav, device: device, ics: ics, reminders: reminders, authorship: authorship);
  // A failure in one part is logged and leaves the others alone.
  Future<void> step(String part, Future<void> Function() body) async {
    try {
      await body();
    } catch (e, stack) {
      debugPrint('$part could not start: $e');
      unawaited(ErrorLog.instance.record(e, stack, context: 'start: $part'));
    }
  }

  // Before the first frame: what it is drawn from, and what only reads settings and the database (answered from memory, so none of it is
  // worth a screen that does not know it yet). Nothing here may touch the keystore, a model's files or the network.
  await Future.wait([
    caldav.load(), // (the account's address; its password is read from the keystore when it is used)
    device.load(),
    ics.load(),
    appTheme.load(),
    accessibility.load(),
    stylus.load(),
    shortcuts.load(),
    style.load(),
    profile.load(),
    features.load(),
    BrushLibrary(settings).load(),
    aiSwitch.load(),
    ai.load(),
    reminders.load(),
    if (updates != null) updates.load().then((_) => unawaited(updates.checkIfDue())),
  ]);
  settings.dropReadAhead();
  if (!kIsWeb) {
    // the store's updates and revocations: a look a short while after start-up, then every few hours (the service only goes to the store once a day)
    Future<void> lookInStore() async {
      try {
        await extensions.checkStoreUpdates(await ExtensionStoreClient.forSettings());
      } catch (_) {}
    }
    Timer(const Duration(seconds: 45), () => unawaited(lookInStore()));
    Timer.periodic(const Duration(hours: 6), (_) => unawaited(lookInStore()));
    // (files in images/ and pdfs/ that no row refers to any more: two minutes after start-up, so after the first frame, then every day)
    FileGc.schedule(db, noteFiles.supportDirectory);
  }
  NoteEventSource(repository, automations.bus).start();
  IdleSource(repository, automations.bus).start();
  // (the notes that were never opened with the reader installed are read while the app is left alone, and a phone or a tablet charges)
  // (one shared activity tracker for background ink reading, transcription, graph reading and adapter training)
  GestureBinding.instance.pointerRouter.addGlobalRoute((_) => userActivity.touch());
  HardwareKeyboard.instance.addHandler((_) {
    userActivity.touch();
    return false;
  });
  final BackgroundModule(:transcription, :inkReading) = BackgroundModule(audio: audio, speech: speech, repository: repository, aiSwitch: aiSwitch, features: features, handwriting: handwriting, math: math, userActivity: userActivity);
  inkReading.start();
  transcription.start();
  ActivitySource(repository, automations.bus, tasks: tasks, audio: audio).start();
  MinuteSource(automations.bus).start();
  TickSource(automations.bus).start();
  mark('services');

  // (the keystore of a browser is made ready first, see warmUpSecureStorage)
  StartStep kept(String part, Future<void> Function() load) => () => step(part, () async {
        await warmUpSecureStorage();
        await withKeystore(part, load());
      });

  // What is not on the first screen is loaded after it is up (see runDeferredStart for the order).
  Future<void> startLate() async {
    // (once per library, at a quiet moment: the database is rewritten, see DatabaseCleanup; what else uses it waits meanwhile)
    scheduleDatabaseCleanup(db, quiet: () {
      final front = WidgetsBinding.instance.lifecycleState;
      return (front == null || front == AppLifecycleState.resumed || front == AppLifecycleState.inactive) &&
          userActivity.since >= const Duration(seconds: 30) &&
          !NoteInkReader.anyOpen &&
          navigation.heldNotes().isEmpty &&
          !LectureRecorder.anyRecording &&
          sync.run.active == 0 &&
          !(cloudSync?.running ?? false) &&
          !nativeShares.running;
    });
    await runDeferredStart(
      loads: loads,
      editor: [
        () => step('The handwriting reader', handwriting.load),
        () => step('The formula reader', math.load),
        () => step('The extensions', extensions.load),
        () => step('The chat model', summaryModel.load), // (the assistant of the note)
      ],
      local: [
        () => step('The speech model', speech.load),
        () => step('The spelling', () => spell.load().then((_) => followDictionaries(), onError: (Object e) {
              handwriting.glm.stopWaitingForPrompt();
              debugPrint('The spelling could not start: $e');
            })),
        () => step('The text reader of pictures', ocr.load),
        () => step('The subject model', subject.load),
        () => step('The title model', llm.load),
        () => step('The sentence model', embeddings.load),
        // (what an agent deleted more than 30 days ago is gone for good)
        () => step('Emptying the old trash of tasks and reminders', () async {
              await tasks.purgeTrashed();
              await reminders.reminders.purgeTrashed();
            }),
      ],
      keystore: [
        kept('The S3 storage', s3.load),
        kept('The Notation Server account', notationServer.load),
        for (final s in oauthStorages) kept(s.label, s.load),
        kept('The relay for connections', ice.load),
        kept('The AI provider in the cloud', cloudModel.load),
        if (mcp != null) kept('The agent connection', mcp.load),
      ],
      automations: () => step('The automations', automations.load),
      release: events.release,
      later: [
      () => step('The citations', citations.load),
      () => step('The courses', courses.load),
      () => step('The focus timer', focus.load),
      () => step('The timetables', timetable.load),
      // the plans, then what needs them: the calendar mirror (its first run keeps the to-dos of study sessions off the calendar)
      // and the reminders (a session's to-do is announced at the session's start)
      () => step('The study plans', () async {
        await planner.load();
        planner.start();
        await mirror.load();
        caldav.addListener(mirror.runSoon); // after a sync: what came from the server may be due
        mirror.runSoon();
        await reminders.start();
      }),
      // the live sessions, the folder sync, the sync of devices and the shares, in this order, once the storages are known
      () => step('The sharing and the sync', () async {
        await loads.keystore.done;
        await withKeystore('The markers of live sessions', share.markers.load());
        await withKeystore('The live sessions', collab.load());
        await withKeystore('The sync through a cloud folder', cloudSync!.load());
        await withKeystore('The sync of devices', sync.load());
        await withKeystore('The shares', nativeShares.load());
        unawaited(nativeShares.refreshIncoming());
        // a move to another network (mobile network to Wi-Fi) ends every direct connection at once: new ones are made right away,
        // instead of waiting for the old ones to time out
        NetworkWatch.guarded(() => Connectivity().onConnectivityChanged.map((kinds) => {for (final k in kinds) k.name}), () {
          RtcChannel.dropAll();
          collab.wake();
          sync.wake();
          nativeShares.wake(); // (and the rooms of the shares the person works on live)
        });
      }),
      ],
    );
    if (!kIsWeb) await step('Sweeping the files left of the sync', () async => BlobStore.sweep(await noteFiles.supportDirectory()));
    mark('late');
    debugPrint('The app was ready in ${startupMarks['late']} ms: ${startupMarks.entries.map((e) => '${e.key} ${e.value}').join(', ')}');
  }

  final services = AppServices(
    loads: loads,
    navigation: navigation,
    repository: repository,
    tasks: tasks,
    activity: userActivity,
    events: eventRepository,
    caldav: caldav,
    device: device,
    ics: ics,
    style: style,
    appTheme: appTheme,
    handwriting: handwriting,
    math: math,
    aiSwitch: aiSwitch,
    automations: automations,
    exporter: exporter,
    publisher: NotePublisher(exporter, settings, cloud: nextcloud),
    llm: llm,
    embeddings: embeddings,
    memory: memory,
    models: models,
    knowledge: knowledge,
    noteFiles: noteFiles,
    collab: collab,
    history: history,
    profile: profile,
    features: features,
    citations: citations,
    spell: spell,
    ocr: ocr,
    subject: subject,
    accessibility: accessibility,
    stylus: stylus,
    shortcuts: shortcuts,
    locks: locks,
    extensions: extensions,
    ai: ai,
    mirror: mirror,
    speech: speech,
    transcription: transcription,
    sync: sync,
    cards: cards,
    mastery: mastery,
    masteryService: masteryService,
    graphs: graphs,
    studentContext: studentContext,
    planner: planner,
    courses: courses,
    focus: focus,
    timetable: timetable,
    aiRoles: aiRoles,
    papers: PaperReader(db),
    tags: tags,
    bookmarks: bookmarks,
    links: LinkRepository(db),
    reminders: reminders,
    audio: audio,
    capture: capture,
    mcp: mcp,
    review: WeeklyReviewService(
      repository: repository,
      tasks: tasks,
      cards: cards,
      ai: ai,
      aiEnabled: () => aiSwitch.enabled,
      // the week ahead from every calendar there is; one that cannot be read is left out
      events: (from, to) async {
        final lists = await Future.wait([
          if (caldav.isConnected) caldav.events(from, to).catchError((Object _) => <DayEvent>[]),
          device.events(from, to).catchError((Object _) => <DayEvent>[]),
          ics.events(from, to).catchError((Object _) => <DayEvent>[]),
        ]);
        return [for (final l in lists) for (final e in l) ReviewEvent(e.title, e.start, allDay: e.allDay)]..sort((a, b) => a.start.compareTo(b.start));
      },
    ),
  );
  // (GraphStudyFacts lives under screens/ so it is attached here rather than in AppServices._connect)
  planner.facts ??= GraphStudyFacts(graphs, mastery: mastery);
  return (
    services: services,
    startLate: startLate,
    dispose: () {
      knowledge.stopIndexing();
      studentContext.dispose();
      masteryService.dispose();
      graphs.dispose();
    },
  );
}
