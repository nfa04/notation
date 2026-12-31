import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show GestureBinding;
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;

import '../ai/student_context.dart';
import '../ai/text_provider.dart' show ProviderState;
import '../app_services.dart';
import '../audio/lecture_recorder.dart';
import '../automations/automation.dart' show AutomationEvent;
import '../automations/automation_service.dart';
import '../automations/note_sorter.dart';
import '../capture/capture_service.dart';
import '../cloudsync/cloud_sync_service.dart';
import '../cloudsync/server_devices.dart';
import '../collab/cloud_share.dart';
import '../collab/collab_service.dart';
import '../collab/defaults.dart';
import '../collab/dropbox_storage.dart';
import '../collab/google_drive_storage.dart';
import '../collab/ice_settings.dart';
import '../collab/live_marker.dart';
import '../collab/network_watch.dart';
import '../collab/nextcloud_storage.dart';
import '../collab/notation_server_account.dart';
import '../collab/notation_server_storage.dart' show NotationServerStorage;
import '../collab/oauth.dart';
import '../collab/onedrive_storage.dart';
import '../collab/reconnecting_socket.dart' show ReconnectingSocket;
import '../collab/s3_storage.dart';
import '../collab/share_crypto.dart';
import '../collab/share_storage.dart';
import '../collab/webrtc_transport.dart' show RtcChannel;
import '../data/app_secure_storage.dart';
import '../data/bookmark_repository.dart';
import '../data/brush_library.dart';
import '../data/card_repository.dart';
import '../data/file_gc.dart';
import '../data/link_repository.dart';
import '../data/locked_outgoing.dart';
import '../data/reminder_repository.dart';
import '../data/tag_repository.dart';
import '../devicesync/app_accounts.dart';
import '../devicesync/blob_exchange.dart' show BlobStore;
import '../devicesync/device_sync_service.dart';
import '../devicesync/live_notes.dart';
import '../devicesync/profile_sync.dart';
import '../devicesync/server_profile_adoption.dart' show ProfileAdoption, adoptServerProfile;
import '../devicesync/sync_devices.dart';
import '../devicesync/sync_keys.dart' show SyncSecret;
import '../devicesync/sync_library.dart';
import '../events/event_bus.dart';
import '../events/event_sources.dart';
import '../export/note_export_service.dart';
import '../export/note_publisher.dart';
import '../extensions/extension_service.dart';
import '../extensions/extension_store.dart';
import '../features/feature.dart';
import '../ink/ink_recognizer.dart' show HandwritingStatus;
import '../ink/note_ink_reader.dart';
import '../l10n/language.dart';
import '../nativeshare/dropbox_shares.dart';
import '../nativeshare/native_share_service.dart';
import '../nativeshare/nextcloud_shares.dart';
import '../nativeshare/notation_server_shares.dart';
import '../nativeshare/onedrive_shares.dart';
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
import '../screens/collab_ui.dart' show showJoinAttempt;
import '../screens/focus_widgets.dart';
import '../screens/graph_study.dart';
import '../screens/notation_server_settings.dart' show NotationServerSection;
import '../screens/share_storage_settings.dart' show storageAccountSection;
import '../search/background_ink_reader.dart';
import '../search/ink_indexer.dart' show inkIndexSetting;
import '../sync/caldav_remote.dart' show DayEvent;
import '../sync/caldav_service.dart';
import '../sync/local_events.dart';
import '../sync/task_calendar_mirror.dart';
import '../templates/templates.dart';
import '../transcript/recording_transcriber.dart';
import '../transcript/recording_transcription.dart';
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
  // (what happens before the rules are read - a shared page, the start of the app itself - waits for them)
  final events = EventBus()..hold();
  final extensions = ExtensionService(settings.get, settings.set, bus: events, addTask: (title, due) async {
    await tasks.createTask(title, dueDate: due, auto: true);
  });
  final s3 = S3Storage(settings);
  final notationServer = NotationServerStorage(settings);
  ReconnectingSocket.tokenFor = notationServer.tokenFor;
  // services that need an app registration: always listed; the registration is the build's (collab/defaults.dart)
  // or one the person enters in the settings
  final dropbox = DropboxStorage(appKey: dropboxAppKey, fullAccess: dropboxFullAccess, settings: settings);
  final onedrive = OneDriveStorage(clientId: oneDriveClientId, settings: settings);
  final googleRegistration = googleDriveRegistration();
  final googledrive = GoogleDriveStorage(clientId: googleRegistration.id, clientSecret: googleRegistration.secret, settings: settings);
  final oauthStorages = <OAuthShareStorage>[dropbox, onedrive, googledrive];
  // the relay for connections that cannot be made directly (a mobile network, say); per device, the password in the keystore
  final ice = IceSettings(settings: settings, secret: const KeystoreSecretStore(appSecureStorage, 'ice_relay'));
  final AiModule(:aiSwitch, :embeddings, :summaryModel, :cloudModel, :llm, :ai, :graphs, :knowledge) = AiModule(settings: settings, repository: repository, citations: citations);
  final ModelsModule(:memory, :models) = ModelsModule(speech: speech, math: math, handwriting: handwriting, subject: subject, llm: llm, summaryModel: summaryModel, embeddings: embeddings);
  final cards = CardRepository(db, settings: settings);
  final mastery = MasteryRepository(db);
  final courses = CourseRepository(settings);
  final aiRoles = AiRoleRepository(settings)..load();
  final focus = FocusService(settings);
  final timetable = TimetableRepository(settings, folderNames: () async => {for (final f in await repository.listFolders()) f.id: f.name});
  final planner = StudyPlanner(settings, cards, tasks, calendar: AppStudyCalendar(caldav: caldav, device: device, ics: ics), readNote: (id) => readNoteShape(db, id, texts: repository.text))
    ..lockedNotes = (() => LockedOutgoing.lockedNotes(db))
    ..noteRepository = repository;
  locks.addListener(() => unawaited(planner.hideLocked()));
  // (before the mirror's first run, which is after the planner is loaded: the to-dos of study sessions are kept off its calendar)
  final mirror = TaskCalendarMirror(settings, tasks, caldav: caldav, device: device)..keepOff = planner.ownsTask;
  final nextcloud = NextcloudStorage(caldav, settings: settings);
  final shareStorages = <ShareStorage>[nextcloud, s3, ...oauthStorages];
  final collab = CollabService(repository, ice: ice, authorship: authorship, history: history);
  final share = CloudShare(
    noteFiles,
    shareStorages,
    markers: LiveMarkers(
      shareStorages,
      const KeystoreSecretStore(appSecureStorage, 'live_markers'),
      // the copies up there are kept up to date with the note
      editedOf: (id) async => (await repository.noteTimes(id))?.edited,
      exportOf: (id, withHistory) => noteFiles.exportBytes(id, shared: true, withHistory: withHistory),
    ),
  );
  collab.attachShare(share);
  collab.useProfile(profile);
  // a note that is open on two of the person's devices, or on a device of someone it is shared with, is worked on live
  final liveNotes = CollabLiveNotes(collab);
  CloudSyncService? cloudSync;
  NativeShareService? nativeSharesRef;
  // what arrives from another device takes a note's place only after what was here is kept in its history
  Future<void> keepBeforeSync(String id) async {
    try {
      if ((await history.list(id)).isNotEmpty) await history.snapshot(id);
    } catch (e) {
      debugPrint('[history] no version was made before a note was synced: $e');
    }
  }

  final sync = DeviceSyncService(
    settings: settings,
    keys: const KeystoreSyncKeys(),
    library: SyncLibrary(db, repository, noteFiles, settings)
      ..beforeContent = keepBeforeSync
      ..afterContent = history.markArrived
      ..onLockChanged = (id, {required locked}) async {
        // a note that was locked on another device is out of this one's database now: what is kept beside it goes too
        if (locked) {
          await history.forgetNote(id);
          await audio.removeAllFor(id);
        }
        await locks.lockReplacedBySync(id);
      },
    profile: ProfileSync(profile),
    serverOf: () => collab.server,
    iceServers: () => ice.servers,
    changes: repository.changes,
    history: history,
    live: liveNotes,
    accounts: AppAccounts(settings: settings, caldav: caldav, s3: s3, dropbox: dropbox, onedrive: onedrive, googledrive: googledrive),
    onSettingsChanged: () {
      // what a sync changed is read again where it is held in memory
      profile.load();
      appTheme.load();
      accessibility.load();
      stylus.load();
      AppLanguage.instance.load();
      features.load();
      citations.load();
      cloudSync?.load();
      nativeSharesRef?.load();
    },
  );
  locks.devicesWithoutLocks = () => [for (final p in sync.peers) if (sync.library.peerLocks.value[p.id] case final Object reads when reads != true) p.name];
  // the devices signed in to the same Notation server account find each other there (see ServerDeviceDirectory)
  final serverDevices = ServerDeviceDirectory(settings: settings, folder: () => notationServer.folderFor(''), available: () => notationServer.available);
  Future<void> exchangeServerDevices() => serverDevices.exchangeFor(sync, cloudSync!);
  // (a sealed account keeps its files sealed when no other device says otherwise)
  Future<void> useServerForCloud() =>
      serverDevices.useForCloud(sync, cloudSync!, providerId: 'notation-server', encryptedWhenAlone: notationServer.mode == 'blind' ? true : null);

  sync.cloud = cloudSync = CloudSyncService(
    settings,
    sync,
    [
      CloudProvider(id: 'nextcloud', label: 'Nextcloud', available: () => nextcloud.available, folderFor: nextcloud.folderFor, changes: nextcloud, capabilities: NextcloudStorage.capabilities,
      setup: (_) => storageAccountSection(nextcloud),),
      CloudProvider(id: 's3', label: tr('S3 storage'), available: () => s3.available, folderFor: s3.folderFor, changes: s3,
      setup: (_) => storageAccountSection(s3),),
      CloudProvider(
        id: 'notation-server',
        label: 'Notation server',
        available: () => notationServer.available,
        folderFor: notationServer.folderFor,
        changes: notationServer,
        capabilities: NotationServerStorage.capabilities,
        beforeRun: exchangeServerDevices,
        setup: (_) => NotationServerSection(
          storage: notationServer,
          profileSecret: () => sync.profileSecret?.bytes,
          deviceName: () => sync.deviceName,
          adoptProfile: (secret, confirm) => adoptServerProfile(
            secret: secret,
            current: sync.profileSecret?.bytes,
            confirmReplace: confirm,
            leave: sync.leave,
            join: (s) async {
              await sync.joinWithSecret(SyncSecret(s), '', '');
            },
          ),
          useForSync: sync.useSignalServer,
          syncServer: () => sync.signalServer,
          releaseSync: sync.releaseSignalServer,
          useForCloud: useServerForCloud,
          cloudInUse: () => cloudSync?.enabled == true && cloudSync?.providerId == 'notation-server',
          ensureProfile: sync.ensureProfile,
          afterSignIn: (taken) async {
            if (taken == ProfileAdoption.kept) return null; // (this device stays in a profile of its own: its sync stays as it is)
            await useServerForCloud();
            return tr('Your notes now sync through this server.');
          },
          collab: collab,
          showJoin: showJoinAttempt,
        ),
      ),
      for (final o in oauthStorages)
        CloudProvider(
          id: o.redirectName,
          label: o.label,
          available: () => o.available,
          folderFor: o.folderFor,
          changes: o,
        setup: (_) => storageAccountSection(o),
        ),
    ],
    changes: repository.changes
  );
  final nativeShares = NativeShareService(
    db: db,
    settings: settings,
    library: sync.library,
    providers: [
      NextcloudShares(nextcloud),
      OneDriveShares(onedrive),
      DropboxShares(dropbox),
      NotationServerShares(notationServer, profileSecret: () async => sync.profileSecret?.bytes),
    ],
    deviceId: () => sync.deviceId,
    deviceName: () => sync.deviceName,
    changes: repository.changes,
    identity: () => sync.identity,
    serverOf: () => collab.server,
    iceServers: () => ice.servers,
    live: liveNotes,
    onReceived: (s) => events.emit(AppEvent(AutomationEvent.shareReceived.name, title: s.name, data: {'name': s.name, 'kind': s.kind.name, 'owner': s.owner})),
  );
  collab.serverRoom = ServerRoomLink(
    offered: () =>
        cloudSync!.serverRoomsOfferedNow(roomsPossible: notationServer.roomsPossible) ||
        (notationServer.roomsPossible && nativeShares.hasWritableServerShare),
    pathOf: (id) async {
      if (notationServer.roomsPossible) {
        final shared = await nativeShares.serverShareForNote(id);
        if (shared != null) {
          return shared.share.outgoing
              ? '${shared.share.place}/${shared.relPath}'
              : 'share:${shared.share.providerShareId}:${shared.relPath}';
        }
      }
      return cloudSync!.serverPathOf(id, roomsPossible: notationServer.roomsPossible);
    },
    join: (path, id) async {
      if (notationServer.roomsPossible) {
        final shared = await nativeShares.serverShareForNote(id);
        if (shared != null) {
          final s = shared.share;
          final blindOnly = s.isSealed || shared.relPath.startsWith('blind/');
          Uint8List? roomSecret;
          if (s.isSealed) {
            roomSecret = await deriveSharedBlindRoomKey(unb64u(s.shareKey!), id);
          } else if (shared.relPath.startsWith('blind/') && s.liveSecret != null) {
            roomSecret = await deriveSharedBlindRoomKey(
              Uint8List.fromList(base64.decode(s.liveSecret!)),
              id,
            );
          }
          return collab.joinServerRoom(
            notationServer,
            s.outgoing ? '${s.place}/${shared.relPath}' : shared.relPath,
            intoNoteId: id,
            shareId: s.outgoing ? null : s.providerShareId,
            blindOnly: blindOnly,
            roomSecret: roomSecret,
          );
        }
      }
      return collab.joinServerRoom(notationServer, path, intoNoteId: id, blindKey: cloudSync!.key);
    },
  );
  collab.nativeShares = nativeShares;
  nativeSharesRef = nativeShares;
  final tags = TagRepository(db);
  final capture = CaptureService(
    repository: repository,
    supportDirectory: noteFiles.supportDirectory,
    onCaptured: (c) async {
      final info = await repository.noteInfo(c.noteId);
      await events.emit(AppEvent(AutomationEvent.captureReceived.name,
          noteId: c.noteId, title: c.title, folderId: info?.folderId, data: eventVars({'kind': c.kind, 'url': c.url, 'site': c.site})));
    },
  );
  final reminders = ReminderService(reminders: ReminderRepository(db), tasks: tasks, sink: LocalNotificationSink(), read: settings.get, write: settings.set)
    ..studyStart = planner.startOfTask // (a session's to-do is announced at the session's start)
    ..eventAlarms = ((from, to) async => [...await localEventAlarms(eventRepository, from, to), ...timetable.alarms(from, to)]);
  eventRepository.changes.listen((_) => unawaited(reminders.reconcile())); // (an event with alarms was made, moved or deleted)
  planner.focusMinutes = focus.log.minutesForSession; // (the minutes of the focus timer count as time spent in a session)
  focus.announce = (end) => announceFocusPhase(end, reminders, navigation);
  timetable.addListener(() => unawaited(reminders.reconcile())); // (a course asked for reminders before its slots)
  planner.addListener(() => unawaited(reminders.reconcile())); // (the plans' sessions change after their to-dos are made)
  // lifted app-level singletons (previously owned by MainShellNavigation)
  final userActivity = UserActivity.shared;
  final masteryService = MasteryService(cards: cards, log: mastery);
  final studentContext = StudentContextSource(notes: repository, mastery: masteryService, cards: cards, planner: planner);
  // exports a note from what is stored (a closed note, a lot of notes, an automation, an agent); the shell gives it a place to draw on
  final exporter = NoteExportService(
    repository,
    citations: citations,
    stylus: stylus,
    readInk: (strokes) => aiSwitch.enabled ? handwriting.recognize(strokes) : throw StateError('The AI features are turned off.'),
    inkReady: () => aiSwitch.enabled && features.on(Feature.handwriting) && handwriting.status == HandwritingStatus.installed,
  );
  final automations = AutomationService(
    exporter: exporter,
    repository,
    tasks,
    settings: settings,
    noteFiles: noteFiles,
    sorter: NoteSorter(repository, embeddings, ready: () => aiSwitch.enabled && embeddings.installed),
    smartTitle: (text) => aiSwitch.enabled ? llm.shortTitle(text) : Future.value(null),
    readInk: (strokes) => aiSwitch.enabled ? handwriting.recognize(strokes) : throw StateError('The AI features are turned off.'),
    inkReady: () => aiSwitch.enabled && handwriting.status == HandwritingStatus.installed,
    extensions: extensions,
    ai: ai,
    cards: cards,
    tags: tags,
    citations: citations,
    templates: TemplateService(repository, noteFiles),
    reminders: reminders,
    authorship: authorship,
    aiReady: () => aiSwitch.enabled && ai.provider?.state == ProviderState.ready,
    // (a calendar that cannot be read is left out)
    upcomingEvents: (from, to) async {
      final lists = await Future.wait([
        if (caldav.isConnected) caldav.events(from, to).catchError((Object _) => <DayEvent>[]),
        device.events(from, to).catchError((Object _) => <DayEvent>[]),
        ics.events(from, to).catchError((Object _) => <DayEvent>[]),
      ]);
      return [for (final l in lists) for (final e in l) UpcomingEvent(e.title, e.start, allDay: e.allDay, end: e.end, uid: e.uid.isEmpty ? null : e.uid)];
    },
    cloudAccounts: () => cloudSync?.providers ?? const [],
    bus: events,
  );
  final bookmarks = BookmarkRepository(db);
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
  // (and after them the lecture recordings are written down, under the same rule; neither runs beside the other)
  late final BackgroundInkReading inkReading;
  final transcription = RecordingTranscription(
    audio: audio,
    transcriber: WhisperRecordingTranscriber(speech),
    wanted: () async => aiSwitch.enabled && features.on(Feature.audio) && await repository.settings.get(transcribeRecordingsSetting) == '1',
    busy: () => NoteInkReader.anyOpen || LectureRecorder.anyRecording || inkReading.running,
    activity: userActivity,
  );
  inkReading = BackgroundInkReading(
    repository: repository,
    editorOpen: () => NoteInkReader.anyOpen || transcription.running,
    read: handwriting.recognize,
    readMath: math.recognize,
    mathReady: () => math.status == HandwritingStatus.installed,
    readerTag: handwriting.readerTag,
    canRead: () => aiSwitch.enabled && features.on(Feature.handwriting) && handwriting.status == HandwritingStatus.installed,
    wanted: () async => await repository.settings.get(inkIndexSetting) != '0',
    activity: userActivity,
  )..start();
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
