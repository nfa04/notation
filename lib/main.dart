import 'ai/ai_texts.dart';
import 'util/user_message.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory;
import 'package:path/path.dart' as p;
import 'data/locked_study.dart';
import 'data/brush_library.dart';
import 'models/authorship.dart';
import 'models/brush_desc.dart';
import 'spelling/spell_service.dart';
import 'images/subject_service.dart';
import 'scan/ocr_service.dart';
import 'shortcuts/shortcut_service.dart';
import 'review/mastery_repository.dart';
import 'review/course.dart';
import 'review/focus.dart';
import 'screens/focus_widgets.dart';
import 'review/timetable.dart';
import 'review/mock_paper.dart';
import 'review/study_calendar.dart';
import 'review/study_material_reader.dart';
import 'review/study_planner.dart';
import 'style/accessibility.dart';
import 'style/paper_look.dart';
import 'templates/templates.dart';
import 'style/refresh_rate.dart';
import 'style/stylus_settings.dart';
import 'lock/note_lock_service.dart';
import 'extensions/extension_service.dart';
import 'extensions/extension_store.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show GestureBinding;
import 'package:flutter/services.dart' show HardwareKeyboard, rootBundle;
import 'web/temporary_session.dart';
import 'package:pdfrx/pdfrx.dart' show pdfrxFlutterInitialize;
import 'package:flutter_localizations/flutter_localizations.dart';

import 'l10n/language.dart';
import 'l10n/dates.dart';

import 'data/app_database.dart';
import 'data/bookmark_repository.dart';
import 'sync/calendar_access.dart';
import 'capture/capture_service.dart';
import 'review/weekly_review.dart' show ReviewEvent;
import 'review/weekly_review_service.dart';
import 'data/audio_repository.dart';
import 'data/card_repository.dart';
import 'data/link_repository.dart';
import 'data/reminder_repository.dart';
import 'reminders/local_notification_sink.dart';
import 'reminders/reminder_service.dart';
import 'data/tag_repository.dart';
import 'collab/network_watch.dart';
import 'collab/webrtc_transport.dart' show RtcChannel;
import 'collab/cloud_share.dart';
import 'citations/citation_repository.dart';
import 'citations/citation_service.dart';
import 'collab/collab_service.dart';
import 'collab/defaults.dart';
import 'collab/ice_settings.dart';
import 'collab/dropbox_storage.dart';
import 'collab/live_marker.dart';
import 'collab/nextcloud_storage.dart';
import 'collab/notation_server_account.dart';
import 'collab/share_crypto.dart';
import 'collab/share_storage.dart';
import 'collab/oauth.dart';
import 'collab/google_drive_storage.dart';
import 'collab/onedrive_storage.dart';
import 'collab/s3_storage.dart';
import 'data/note_file_service.dart';
import 'data/note_repository.dart';
import 'data/settings_repository.dart';
import 'data/event_repository.dart';
import 'sync/local_events.dart';
import 'data/task_repository.dart';
import 'data/style_repository.dart';
import 'automations/automation.dart' show AutomationEvent;
import 'automations/automation_service.dart';
import 'search/background_ink_reader.dart';
import 'search/ink_indexer.dart' show inkIndexSetting;
import 'events/event_bus.dart';
import 'nativeshare/native_share_service.dart';
import 'nativeshare/dropbox_shares.dart';
import 'nativeshare/notation_server_shares.dart';
import 'nativeshare/nextcloud_shares.dart';
import 'nativeshare/onedrive_shares.dart';
import 'events/event_sources.dart';
import 'ink/adapter_auto_training.dart';
import 'ink/glm_adapter_trainer.dart' show glmMayTrainNow;
import 'ink/handwriting_service.dart';
import 'ink/glm_ocr_service.dart';
import 'ink/hand_synth.dart' show HandProfile;
import 'screens/hand_calibration_screen.dart' show currentHandProfile;
import 'ink/ink_training.dart' show RepositoryGlmTrainingPairs;
import 'ink/glm_word_bias.dart';
import 'ink/paddle_vl_service.dart';
import 'ink/ink_recognizer.dart' show HandwritingStatus;
import 'ink/math_service.dart';
import 'ai/ai_service.dart';
import 'ai/ai_switch.dart';
import 'ai/openai_provider.dart';
import 'ai/text_provider.dart' show ProviderState;
import 'llm/onnx_acceleration_setting.dart' show applyOnnxAcceleration, applyOnnxPadding;
import 'automations/note_sorter.dart';
import 'llm/embedding_service.dart';
import 'llm/llm_service.dart';
import 'llm/model_memory.dart';
import 'llm/onnx_chat_provider.dart';
import 'style/app_theme.dart';
import 'style/platform_look.dart';
import 'widgets/notation_logo.dart' show BrandAccent;
import 'style/style_service.dart';
import 'sync/caldav_remote.dart' show DayEvent;
import 'sync/caldav_service.dart';
import 'sync/task_calendar_mirror.dart';
import 'cloudsync/cloud_sync_service.dart';
import 'devicesync/app_accounts.dart';
import 'devicesync/device_sync_service.dart';
import 'devicesync/live_notes.dart';
import 'devicesync/profile_sync.dart';
import 'devicesync/sync_devices.dart';
import 'devicesync/sync_library.dart';
import 'speech/speech_to_text.dart';
import 'audio/lecture_recorder.dart';
import 'ink/note_ink_reader.dart';
import 'transcript/recording_transcriber.dart';
import 'transcript/recording_transcription.dart';
import 'sync/device_calendar_service.dart';
import 'sync/ics_service.dart';
import 'app_services.dart';
import 'navigation_requests.dart';
import 'screens/advanced_section.dart';
import 'screens/dashboard_view.dart' show welcomeNoteKey;
import 'screens/main_shell.dart';
import 'screens/share_storage_settings.dart' show storageAccountSection;
import 'screens/notation_server_settings.dart' show NotationServerSection;
import 'collab/notation_server_storage.dart' show NotationServerStorage;
import 'cloudsync/server_devices.dart';
import 'collab/reconnecting_socket.dart' show ReconnectingSocket;
import 'devicesync/server_profile_adoption.dart' show ProfileAdoption, adoptServerProfile;
import 'devicesync/sync_keys.dart' show SyncSecret;
import 'screens/collab_ui.dart' show showJoinAttempt;
import 'history/note_history.dart';
import 'previews/note_preview.dart' show NotePreviews;
import 'mcp/mcp_notes.dart';
import 'mcp/mcp_service.dart';
import 'mcp/mcp_support.dart';
import 'data/file_gc.dart';
import 'data/content_store.dart';
import 'devicesync/blob_exchange.dart' show BlobStore;
import 'profile/user_profile.dart';
import 'algebra/chemistry.dart' show chemistryChecking;
import 'features/feature.dart';
import 'export/note_export_service.dart';
import 'export/note_publisher.dart';
import 'screens/intro_screen.dart';
import 'screens/intro_look.dart';
import 'screens/intro_models.dart';
import 'templates/welcome_note.dart';
import 'legal/bundled_licenses.dart';
import 'web/web_files_io.dart' if (dart.library.js_interop) 'web/web_files_web.dart';
import 'data/app_secure_storage.dart';
import 'net/extra_roots.dart';
import 'app_version.dart';
import 'util/error_log.dart';
import 'util/update_check.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await trustBundledRoots(); // (Windows: before the first request, see there)
  await warmUpSecureStorage(); // (before anything writes to the keystore: see there)
  await wipeEndedTemporarySession(); // (a browser whose temporary session was closed forgets it before anything is opened)
  registerBundledLicenses();
  try {
    appVersion = parseAppVersion(await rootBundle.loadString('pubspec.yaml'));
  } catch (e) {
    debugPrint('The version of the app could not be read: $e');
  }
  // (the error log of the device: looks at how the run before ended; see ErrorLog)
  await ErrorLog.instance.start();
  // errors go to the log in a release build too (adb logcat -s flutter), and a widget that fails says why instead of going blank
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    if (kReleaseMode) debugPrint('${userMessage(details.exception)}\n${details.stack}');
    unawaited(ErrorLog.instance.record(details.exception, details.stack, context: details.library));
  };
  ErrorWidget.builder = (details) => Material(
        color: Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Text('Something went wrong here:\n${userMessage(details.exception)}', style: const TextStyle(color: Colors.red, fontSize: 12)),
        ),
      );
  // a future nobody waits for that fails ends up here: it is logged, and the app goes on
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('Unhandled error: $error\n$stack');
    unawaited(ErrorLog.instance.record(error, stack, context: 'unhandled'));
    return true;
  };
  try {
    final setUp = Stopwatch()..start();
    await _start();
    // (in the log of a release build too: how long the app took to be ready, on a device that is not a fast desktop)
    debugPrint('The app was set up in ${setUp.elapsedMilliseconds} ms');
  } catch (e, stack) {
    // (the database would not open, a service would not load: say so, instead of a window that stays empty)
    debugPrint('The app could not start: $e\n$stack');
    unawaited(ErrorLog.instance.record(e, stack, context: 'start'));
    runApp(_StartFailed(error: userMessage(e)));
  }
}

/// Shown when the app could not start (see [main]).
class _StartFailed extends StatelessWidget {
  final String error;

  const _StartFailed({required this.error});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Notation',
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Symbols.error_outline, size: 40),
                      const SizedBox(height: 16),
                      Text('Notation could not start', style: Theme.of(context).textTheme.headlineSmall),
                      const SizedBox(height: 8),
                      const Text('Nothing was deleted. Close the app and open it again; if this keeps happening, '
                          'make sure the device has free storage and that this is not an older version of the app than the one that last ran.'),
                      const SizedBox(height: 16),
                      SelectableText(error, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

/// Loads a part of the app that keeps its secrets in the system's keystore. Without a keystore (a desktop with no keyring running, say)
/// the part stays off for this run, as if it had never been set up, and nothing of it is written; the notes must open all the same.
Future<void> _withKeystore(String part, Future<void> load) => load.catchError((Object e) => debugPrint('$part stays off, its secrets could not be read: $e'));

/// How long the start took, by step (milliseconds since `main` began): `database` (open and upgraded), `settings` (language, date and
/// locked-note settings read), `services` (everything the first screen needs is loaded), `first-frame` (the window is up) and `late`
/// (the services that are not on the first screen are ready). tool/profile_app.dart prints them.
final Map<String, int> startupMarks = {};

/// Opens the database, makes the services and starts the app.
///
/// In two waves before the first frame (the settings the first screen is drawn from, then everything else, each wave's loads side by
/// side), then, after the first frame, the services that are not on the first screen (citations, courses, study plans and the
/// calendar mirror, live sessions, sync through a cloud folder, sync between devices, shares). Those tell their listeners when they
/// are ready; until then they are empty or off, and what they would show the window asks for goes to [NavigationRequests].
Future<void> _start() async {
  final clock = Stopwatch()..start();
  void mark(String step) => startupMarks[step] = clock.elapsedMilliseconds;
  installWebFiles(); // (on the web: files that live in memory; elsewhere: nothing)
  // (the PDF engine of the web is a WebAssembly module that has to be loaded before any PDF is opened; elsewhere the widgets do it)
  if (kIsWeb) await pdfrxFlutterInitialize();
  AppDatabase.initFfi();
  final db = await AppDatabase.open();
  if (!kIsWeb) await ContentStore.install(db); // (big blobs live in files named by their SHA-256; the web keeps them in SQLite)
  if (kIsWeb) await keepWebFiles(db); // (puts back the PDFs and pictures that were kept in the browser)
  mark('database');
  final navigation = NavigationRequests();
  final tasks = TaskRepository(db);
  final settings = SettingsRepository(db);
  // (a brush that comes with a line in a live session is kept, so that the line looks right after a restart)
  CustomBrushes.keeper = BrushLibrary(settings).keep;
  CustomBrushes.extensionKeeper = BrushLibrary(settings).keepExtensionBrush;
  AppLanguage.instance = AppLanguage(settings);
  FirstWeekday.instance = FirstWeekday(settings);
  final repository = NoteRepository(db);
  final history = NoteHistory(db, repository)..start();
  final noteFiles = NoteFileService(repository);
  // sound kept with notes lives beside the pictures; it travels in a note's file, and an encrypted note leaves none of it lying about
  final audio = AudioRepository(db, root: () async => Directory(p.join((await noteFiles.supportDirectory()).path, 'audio')));
  noteFiles.audio = audio;
  noteFiles.history = history;
  unawaited(audio.purgeOrphans().catchError((Object _) => 0));
  final locks = NoteLockService(repository, noteFiles, onSealed: (id) async {
    await history.forgetNote(id, wipe: true);
    await audio.removeAllFor(id, wipe: true);
    await NotePreviews.forget(id, supportDirectory: noteFiles.supportDirectory);
  });
  unawaited(applyRefreshRate(settings.get)); // (on Android: the fast rate of the screen, if it was asked for)
  // First wave: what has to be there before anything is made or drawn. The language first (what the services say while they load is in
  // it), the first weekday, the model runtime's settings, and the notes that were open when the app stopped have their content taken
  // out of the database again (the encrypted copy is current).
  await Future.wait([
    AppLanguage.instance.load(),
    FirstWeekday.instance.load(),
    applyOnnxAcceleration(settings.get), // (cpu only, if the person chose that)
    applyOnnxPadding(settings.get),
    AdvancedScope.preload(settings), // (whether the settings page shows its advanced settings: read here, not each time it opens)
    locks.startup().catchError((Object e) => debugPrint('Locked notes left open could not be put away: $e')),
  ]);
  mark('settings');
  final caldav = CalDavService(settings, tasks);
  final device = DeviceCalendarService.forPlatform(settings);
  final ics = IcsCalendarService(db);
  final speech = SpeechToText(settings: settings);
  final appTheme = AppTheme(settings);
  final accessibility = AccessibilitySettings(settings);
  final stylus = StylusSettings(settings);
  final shortcuts = ShortcutService(settings);
  final style = StyleService(StyleRepository(db), settings, appTheme);
  final math = MathService(readSetting: settings.get, writeSetting: settings.set);
  // who the person is (a name and an id of their own), and which tools they want
  final authorship = Authorship();
  final profile = UserProfile(settings.get, settings.set, authorship: authorship);
  final features = FeatureSettings(settings.get, settings.set);
  // the chemistry pack of the maths checker follows the use area (the sciences)
  features.addListener(() => chemistryChecking = features.chemistry);
  final spell = SpellService(settings.get, settings.set);
  final citations = CitationService(
    CitationRepository(settings, legacy: db),
    enabled: () => features.on(Feature.citations),
    // the folders a note is in, nearest first, for the style a folder chooses
    folderChain: (noteId) async {
      final folders = {for (final f in await repository.listFolders()) f.id: f.parentId};
      final chain = <String>[];
      for (var id = (await repository.noteInfo(noteId))?.folderId; id != null && !chain.contains(id); id = folders[id]) {
        chain.add(id);
      }
      return chain;
    },
    // where each source is cited, for the library
    citedIn: (isSource) async {
      final titles = {for (final n in await repository.listNotes()) n.id: n.title};
      final out = <String, List<NoteRef>>{};
      for (final e in (await repository.knowledge.noteCitations(isSource: isSource)).entries) {
        for (final key in e.value) {
          (out[key] ??= []).add((id: e.key, title: titles[e.key] ?? ''));
        }
      }
      return out;
    },
  );
  final ocr = OcrService(settings.get, settings.set);
  // (the corrected lines for training the reader on the person's hand: the readings the person corrected)
  AdapterAutoTraining? autoTraining;
  final handwriting = HandwritingService(paddle: PaddleVlService(), glm: GlmOcrService(), readSetting: settings.get, writeSetting: settings.set, trainingPairs: RepositoryGlmTrainingPairs(repository.text), mayTrainNow: () => autoTraining?.mayRun() ?? glmMayTrainNow());
  // the personal adapter trains by itself once enough corrections came, while charging and quiet (see AdapterAutoTraining)
  autoTraining = handwriting.auto = AdapterAutoTraining(trainer: () => handwriting.trainer, lines: handwriting.trainingLines, readSetting: settings.get, writeSetting: settings.set)..start();
  HardwareKeyboard.instance.addHandler((_) {
    AppActivity.touch();
    return false;
  });
  // the words the handwriting reader keeps to: what the person typed (twice at least, so a slip is not learnt), their dictionary words
  // and the common words of the languages they turned on
  // the question the reader asks follows the spelling dictionaries (German, English, else the plain one); a change makes the readings of
  // the lines come again a burst at a time, like a new adapter (the reader's tag has the prompt in it)
  void followDictionaries() => handwriting.glm.usePromptFor(spell.enabled);
  handwriting.glm.waitForPrompt(); // (no reading, no judging of old ones, until the dictionaries are known: see waitForPrompt)
  spell.addListener(followDictionaries);
  handwriting.glm.personalWords = () async => [...GlmWordBias.wordsOf(await repository.text.typedTexts()), ...await spell.knownWords()];
  // the dictionary re-pick of unsure words (see GlmRepick): null for a word the spell check knows (or while no dictionary is on), else
  // its suggestions; a handwritten noun in a German dictionary may be written small, so the capitalised form counts as known too
  handwriting.glm.wordCheck = (letters) async {
    if (!spell.active) return null;
    final checker = spell.checker;
    if (checker.isCorrect(letters) || checker.isCorrect(letters[0].toUpperCase() + letters.substring(1).toLowerCase())) return null;
    return checker.suggestions(letters, max: 16);
  };
  // the person's hand for "Write in my hand" (the editor's button follows it; the calibration sheet sets it anew), read once here and not
  // from the editor's build, where the read would queue the note's saves behind it
  unawaited(settings.get(HandProfile.settingsKey).then((t) => currentHandProfile.value = HandProfile.fromJsonText(t), onError: (Object _) {}));
  final subject = SubjectService();
  final events = EventBus();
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
  final llm = LlmService();
  final embeddings = EmbeddingService(settings: settings);
  final summaryModel = OnnxChatProvider(settings: settings);
  // the models that load and let go of themselves share one budget of memory (the others open per use and are not counted: the
  // formula reader of Pix2Text, PaddleOCR and PaddleOCR-VL)
  final memory = ModelMemoryCoordinator();
  summaryModel.joinMemory(memory, 'chat model');
  llm.joinMemory(memory, 'title model');
  embeddings.joinMemory(memory, 'sentence model');
  speech.joinMemory(memory, 'speech model');
  math.joinMemory(memory, 'formula model');
  handwriting.glm.joinMemory(memory, 'handwriting model');
  subject.joinMemory(memory, 'subject model');
  final cloudModel = OpenAiProvider(settings: settings, secret: const KeystoreSecretStore(appSecureStorage, 'ai_openai_key'), secretFor: (id) => KeystoreSecretStore(appSecureStorage, 'ai_openai_key_$id'));
  final aiSwitch = AiSwitch(settings);
  final cards = CardRepository(db, settings: settings);
  final mastery = MasteryRepository(db);
  final courses = CourseRepository(settings);
  final focus = FocusService(settings);
  final timetable = TimetableRepository(settings, folderNames: () async => {for (final f in await repository.listFolders()) f.id: f.name});
  final planner = StudyPlanner(settings, cards, tasks, calendar: AppStudyCalendar(caldav: caldav, device: device, ics: ics), readNote: (id) => readNoteShape(db, id, texts: repository.text))
    ..lockedNotes = (() => LockedStudy.closedNotes(db))
    ..noteRepository = repository;
  locks.addListener(() => unawaited(planner.hideLocked()));
  // (before the mirror's first run, which is after the planner is loaded: the to-dos of study sessions are kept off its calendar)
  final mirror = TaskCalendarMirror(settings, tasks, caldav: caldav, device: device)..keepOff = planner.ownsTask;
  final nextcloud = NextcloudStorage(caldav, settings: settings);
  final shareStorages = <ShareStorage>[nextcloud, s3, ...oauthStorages];
  final collab = CollabService(repository, ice: ice, authorship: authorship);
  final share = CloudShare(noteFiles, shareStorages, markers: LiveMarkers(shareStorages, const KeystoreSecretStore(appSecureStorage, 'live_markers')));
  // the copies up there are kept up to date with the note
  share.markers
    ..editedOf = ((id) async => (await repository.noteTimes(id))?.edited)
    ..exportOf = ((id, withHistory) => noteFiles.exportBytes(id, shared: true, withHistory: withHistory));
  collab.attachShare(share);
  collab.history = history;
  collab.useProfile(profile);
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
      CloudProvider(id: 'nextcloud', label: 'Nextcloud', available: () => nextcloud.available, folderFor: nextcloud.folderFor, changes: nextcloud, seesFolderChanges: true,
      setup: (_) => storageAccountSection(nextcloud),),
      CloudProvider(id: 's3', label: tr('S3 storage'), available: () => s3.available, folderFor: s3.folderFor, changes: s3,
      setup: (_) => storageAccountSection(s3),),
      CloudProvider(
        id: 'notation-server',
        label: 'Notation server',
        available: () => notationServer.available,
        folderFor: notationServer.folderFor,
        changes: notationServer,
        seesFolderChanges: true,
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
  final liveNotes = CollabLiveNotes(collab);
  sync.live = liveNotes; // a note that is open on two of the person's devices is worked on live
  nativeShares.live = liveNotes; // and one that is open on a device of someone it is shared with
  final tags = TagRepository(db);
  final capture = CaptureService(repository: repository, supportDirectory: noteFiles.supportDirectory)
    ..onCaptured = (c) async {
      final info = await repository.noteInfo(c.noteId);
      await events.emit(AppEvent(AutomationEvent.captureReceived.name,
          noteId: c.noteId, title: c.title, folderId: info?.folderId, data: eventVars({'kind': c.kind, 'url': c.url, 'site': c.site})));
    };
  final eventRepository = EventRepository(db);
  final reminders = ReminderService(reminders: ReminderRepository(db), tasks: tasks, sink: LocalNotificationSink(), read: settings.get, write: settings.set)
    ..studyStart = planner.startOfTask // (a session's to-do is announced at the session's start)
    ..eventAlarms = ((from, to) async => [...await localEventAlarms(eventRepository, from, to), ...timetable.alarms(from, to)]);
  eventRepository.changes.listen((_) => unawaited(reminders.reconcile())); // (an event with alarms was made, moved or deleted)
  planner.focusMinutes = focus.log.minutesForSession; // (the minutes of the focus timer count as time spent in a session)
  focus.announce = (end) => announceFocusPhase(end, reminders, navigation);
  timetable.addListener(() => unawaited(reminders.reconcile())); // (a course asked for reminders before its slots)
  planner.addListener(() => unawaited(reminders.reconcile())); // (the plans' sessions change after their to-dos are made)
  final ai = AiService(settings: settings, providers: [summaryModel, cloudModel]);
  // turning AI off also lets go of the models in memory
  aiSwitch.addListener(() {
    if (!aiSwitch.enabled) {
      llm.unload();
      summaryModel.unload();
      embeddings.unload();
    }
  });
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
  nativeShares.onReceived = (s) => automations.bus.emit(AppEvent(AutomationEvent.shareReceived.name, title: s.name, data: {'name': s.name, 'kind': s.kind.name, 'owner': s.owner}));
  final bookmarks = BookmarkRepository(db);
  // an AI agent beside the app can work with the notes, on a computer; the phones' builds leave all of it out
  final mcpNotes = !mcpSupported
      ? null
      : McpNotes(
            repository: repository,
            tasks: tasks,
            tags: tags,
            history: history,
            editorOf: navigation.editorOf, // (the window says which editor has a note open)
            exporter: exporter,
            exportFolder: () => settings.get(mcpExportFolderSetting),
            cards: cards,
            bookmarks: bookmarks,
            calendar: CalendarAccess.of(caldav: caldav, device: device, ics: ics),
            reminders: reminders,
            authorship: authorship,
        );
  if (mcpNotes != null) listMcpTools(mcpNotes.tools);
  final mcp = mcpNotes == null
      ? null
      : McpService(
          notes: mcpNotes,
          read: settings.get,
          write: settings.set,
          secret: const KeystoreSecretStore(appSecureStorage, 'mcp_token'),
        );
  // (the opt-in check for a newer version of a sideloaded build: nothing is asked unless the person turned it on, and not in a store build)
  final UpdateCheck? updates = updateCheckExists() ? (UpdateCheck.instance = UpdateCheck(settings.get, settings.set)) : null;

  // Second wave: everything else the first screen is made of. What each of these keeps (settings, model files, the keystore) is read
  // at the same time: none of them needs another to start (the AI service after the two models it offers).
  await Future.wait([
    _withKeystore('The calendar account', caldav.load()),
    device.load(),
    ics.load(),
    speech.load(),
    appTheme.load(),
    accessibility.load(),
    stylus.load(),
    shortcuts.load(),
    style.load(),
    handwriting.load(),
    math.load(),
    profile.load(),
    features.load(),
    spell.load().then((_) => followDictionaries(), onError: (Object _) => handwriting.glm.stopWaitingForPrompt()),
    ocr.load(),
    subject.load(),
    extensions.load(),
    BrushLibrary(settings).load(),
    _withKeystore('The S3 storage', s3.load()),
    _withKeystore('The Notation Server account', notationServer.load()),
    for (final s in oauthStorages) _withKeystore(s.label, s.load()),
    _withKeystore('The relay for connections', ice.load()),
    llm.load(),
    embeddings.load(),
    Future.wait([summaryModel.load(), _withKeystore('The AI provider in the cloud', cloudModel.load())]).then((_) => ai.load()),
    aiSwitch.load(),
    automations.load(),
    mcp?.load() ?? Future<void>.value(),
    reminders.load(),
    // (what an agent deleted more than 30 days ago is gone for good)
    () async {
      try {
        await tasks.purgeTrashed();
        await reminders.reminders.purgeTrashed();
      } catch (e) {
        debugPrint('emptying the old trash of tasks and reminders failed: $e');
      }
    }(),
    if (updates != null) updates.load().then((_) => unawaited(updates.checkIfDue())),
  ]);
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
    unawaited(BlobStore.sweep(await noteFiles.supportDirectory()));
  }
  NoteEventSource(repository, automations.bus).start();
  IdleSource(repository, automations.bus).start();
  // (the notes that were never opened with the reader installed are read while the app is left alone, and a phone or a tablet charges)
  final userActivity = UserActivity();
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

  // What is not on the first screen starts after it is up. A failure in one part is logged and leaves the others alone.
  Future<void> step(String part, Future<void> Function() body) async {
    try {
      await body();
    } catch (e, stack) {
      debugPrint('$part could not start: $e');
      unawaited(ErrorLog.instance.record(e, stack, context: 'start: $part'));
    }
  }

  Future<void> startLate() async {
    await Future.wait([
      step('The citations', citations.load),
      step('The courses', courses.load),
      step('The focus timer', focus.load),
      step('The timetables', timetable.load),
      // the plans, then what needs them: the calendar mirror (its first run keeps the to-dos of study sessions off the calendar)
      // and the reminders (a session's to-do is announced at the session's start)
      step('The study plans', () async {
        await planner.load();
        planner.start();
        await mirror.load();
        caldav.addListener(mirror.runSoon); // after a sync: what came from the server may be due
        mirror.runSoon();
        await reminders.start();
      }),
      // the live sessions, the folder sync, the sync of devices and the shares, in this order
      step('The sharing and the sync', () async {
        await _withKeystore('The markers of live sessions', share.markers.load());
        await _withKeystore('The live sessions', collab.load());
        await _withKeystore('The sync through a cloud folder', cloudSync!.load());
        await _withKeystore('The sync of devices', sync.load());
        await _withKeystore('The shares', nativeShares.load());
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
    ]);
    mark('late');
    debugPrint('The app was ready in ${startupMarks['late']} ms: ${startupMarks.entries.map((e) => '${e.key} ${e.value}').join(', ')}');
  }

  runApp(NotationApp(
    services: AppServices(
      navigation: navigation,
      repository: repository,
      tasks: tasks,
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
      planner: planner,
      courses: courses,
      focus: focus,
      timetable: timetable,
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
    ),
  ));
  WidgetsBinding.instance.addPostFrameCallback((_) {
    mark('first-frame');
    unawaited(startLate());
  });
}

/// The app: the theme, language and accessibility settings around the first screen (the intro, then [MainShellNavigation]).
/// Every service is made in [main] and handed down from here, so tests can build the app with fakes.
class NotationApp extends StatelessWidget {
  final AppServices services;

  const NotationApp({super.key, required this.services});

  AppTheme get appTheme => services.appTheme;
  AccessibilitySettings? get accessibility => services.accessibility;

  ColorScheme _scheme(Brightness b) => accessibility?.scheme(appTheme.accent, b) ?? ColorScheme.fromSeed(seedColor: appTheme.accent, brightness: b);

  /// [t] in the look of the platform (iOS or Material) and then with the accessibility settings, which come last so they win.

  ThemeData _themed(ThemeData t) {
    t = paperLook(t, highContrast: accessibility?.highContrast ?? false);
    if (appTheme.look.isIos) t = iosLook(t);
    return accessibility?.theme(t) ?? t;
  }

  @override
  Widget build(BuildContext context) {
    // the accent colour the user picked colours the whole app
    return AppScope(
      services: services,
      child: ListenableBuilder(
      listenable: Listenable.merge([appTheme, AppLanguage.instance, ?accessibility]),
      builder: (context, _) => MaterialApp(
      title: 'Notation',
      locale: AppLanguage.instance.locale,
      supportedLocales: AppLanguage.supportedLocales,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      debugShowCheckedModeBanner: false,
      builder: (context, child) {
        var page = child!;
        if (accessibility != null) page = MediaQuery(data: accessibility!.apply(MediaQuery.of(context)), child: page);
        final citations = services.citations;
        page = Listener(behavior: HitTestBehavior.translucent, onPointerDown: (_) => AppActivity.touch(), onPointerMove: (_) => AppActivity.touch(), onPointerSignal: (_) => AppActivity.touch(), child: page); // (the training of the adapter waits for quiet)
        return citations == null ? page : CitationScope(service: citations, child: page);
      },
      theme: _themed(ThemeData(
        useMaterial3: true,
        colorScheme: _scheme(Brightness.light),
            extensions: [BrandAccent(appTheme.accent)],
      )),
      darkTheme: _themed(ThemeData(
        useMaterial3: true,
        colorScheme: _scheme(Brightness.dark),
            extensions: [BrandAccent(appTheme.accent)],
      )),
      home: ListenableBuilder(
        listenable: services.profile ?? appTheme,
        builder: (context, _) {
          final profile = services.profile, features = services.features;
          return profile != null && features != null && !profile.introDone
              // the first time the app opens: a name, what it is used for, the tools
              ? IntroScreen(profile: profile, features: features, sync: services.sync, settings: services.repository.settings, smart: _introSmart(services), look: IntroLook(theme: services.appTheme, stylus: services.stylus), welcome: (tools) => _welcomeNote(services, tools, firstStart: !profile.introSeen))
              : const MainShellNavigation();
        },
      ),
      ),
      ),
    );
  }
}

/// Whether the device is on mobile data only (no Wi-Fi, no cable). A system that cannot tell (Linux without NetworkManager, say) says no.
Future<bool> _onMobileData() async {
  try {
    final kinds = await Connectivity().checkConnectivity();
    return kinds.contains(ConnectivityResult.mobile) && !kinds.contains(ConnectivityResult.wifi) && !kinds.contains(ConnectivityResult.ethernet);
  } catch (_) {
    return false;
  }
}

/// What the intro asks about the AI features: the switch and the models that can be downloaded for them (null: no switch).
IntroSmart? _introSmart(AppServices services) {
  final aiSwitch = services.aiSwitch;
  if (aiSwitch == null) return null;
  final chat = services.ai?.providers.whereType<OnnxChatProvider>().firstOrNull;
  return IntroSmart(aiSwitch: aiSwitch, onMobileData: _onMobileData, models: [
    if (services.handwriting != null)
      IntroModel(
        id: 'handwriting',
        title: 'Handwriting to text',
        description: 'Turns what you write by hand into text, to search and copy.',
        icon: Symbols.text_snippet,
        service: services.handwriting!,
        wantedFor: const {Feature.handwriting},
      ),
    if (services.math != null)
      IntroModel(
        id: 'maths',
        title: 'Formulas and maths check',
        description: 'Reads handwritten formulas and marks your working line by line.',
        icon: Symbols.rule,
        service: services.math!,
        wantedFor: const {Feature.checkMaths},
      ),
    // (the model the assistant really uses: the chat model on the device, not the small one that titles tasks)
    if (chat != null)
      IntroModel(
        id: 'assistant',
        title: 'Assistant',
        description: 'Answers questions about a note and summarises it. A big download, so it is only on if you tick it.',
        icon: Symbols.auto_awesome,
        service: chat,
      ),
  ]);
}

/// The note of the intro that shows the tools (it is there in the list when the app opens).
Future<void> _welcomeNote(AppServices services, Set<Feature> tools, {bool firstStart = false}) async {
  final repository = services.repository;
  // (at the first start a device that already has notes (linked to another, or filled by an import) does not get one more)
  if (firstStart && (await repository.listNotes()).isNotEmpty) return;
  final id = await repository.createNote(title: tr('Welcome to Notation'));
  final note = (await repository.loadNote(id))!;
  fillWelcomeNote(note, tools);
  await repository.saveNote(note);
  await repository.settings.set(welcomeNoteKey, id); // (the dashboard greets a first visit, not a "welcome back", while it is the only note)
}
