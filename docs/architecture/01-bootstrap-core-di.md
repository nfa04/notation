# 01 — Bootstrap, Core, Dependency Injection, Navigation, Events, Style & Localization

This volume covers Notation's startup lifecycle, service container (`AppServices`), inter-service window bridge (`NavigationRequests`), pure `core/` primitives, event bus, background job runner, feature flags, utilities, theming pipeline, localization, shortcuts, and enforced architectural import boundaries.

**Key source locations:** `lib/main.dart`, `lib/bootstrap/platform_init.dart`, `lib/bootstrap/storage_init.dart`, `lib/bootstrap/service_wiring.dart`, `lib/app/app_services.dart`, `lib/core/app_version.dart`, `lib/navigation/navigation_requests.dart`, `lib/core/`, `lib/events/`, `lib/features/`, `lib/jobs/`, `lib/util/`, `lib/net/`, `lib/legal/`, `lib/l10n/`, `lib/profile/`, `lib/shortcuts/`, `lib/style/`, `test/layer_imports_test.dart`, `test/core_imports_test.dart`.

---

## 1. Six-Phase Startup Lifecycle (`lib/main.dart` & `lib/bootstrap/`)

`main()` and `_start()` delegate startup across three focused modules under `lib/bootstrap/`:
- `platform_init.dart`: `startupMarks`, `withKeystore`, `initPlatformAndErrors()` (Phase A), and `prepareDatabaseRuntime()`.
- `storage_init.dart`: `BootstrapStorage` and `openStorageAndCoreSettings()` (Phase B + Wave 1).
- `deferred_start.dart`: `runDeferredStart()`, the order of what loads after the first frame.
- `service_wiring.dart`: `WiredApp` and `wireAppServices()` (Phases D/E/F, including lifted `UserActivity`, `GraphService`, `MasteryService`, `StudentContextSource`, and `NoteKnowledge`).
- `modules/`: one class per part of the app, which makes its services from what it is handed (see Phase D).

Millisecond offsets from process start are recorded in the global `startupMarks` map (re-exported by `lib/main.dart`). `PROFILE_ONLY=startup` in `tool/profile_app.dart` prints each mark as `PERF start: <step>`.

```mermaid
sequenceDiagram
    participant M as "main()"
    participant P as "Platform & ErrorLog"
    participant DB as "AppDatabase & Stores"
    participant W1 as "Wave 1 (Settings)"
    participant SG as "Service Graph"
    participant W2 as "Before the first frame"
    participant UI as "NotationApp (First Frame)"
    participant L as "startLate (after the first frame)"

    M->>P: WidgetsFlutterBinding.ensureInitialized()
    M->>P: trustBundledRoots() (Windows only)
    M->>P: unawaited warmUpSecureStorage(), wipeEndedTemporarySession()
    M->>P: registerBundledLicenses(), parseAppVersion()
    M->>P: ErrorLog.instance.start() + install error hooks
    M->>DB: installWebFiles(), pdfrxFlutterInitialize() (web)
    M->>DB: AppDatabase.initFfi(), AppDatabase.open()
    M->>DB: ContentStore.install(db) / keepWebFiles(db)
    Note over DB: startupMarks['database']
    M->>DB: Create NavigationRequests, Task/Settings/Note repos, History, Audio, Locks
    M->>W1: Future.wait(language, firstWeekday, ONNX accel/pad, AdvancedScope, locks.startup)
    W1-->>M: Complete
    Note over W1: startupMarks['settings']
    M->>SG: settings.readAhead(), EventBus.hold(), construct all services
    M->>W2: Future.wait(settings and database loads only)
    W2-->>M: Complete, settings.dropReadAhead()
    M->>SG: Schedule extension updates, FileGc, 5 EventBus sources, BackgroundInkReading, RecordingTranscription
    Note over W2: startupMarks['services']
    M->>UI: runApp(NotationApp(services: AppServices(...)))
    UI-->>M: Post-frame callback -> mark('first-frame')
    M->>L: unawaited(startLate())
    par runDeferredStart
        L->>L: editor loads and other local loads (files, plugins)
        L->>L: keystore loads (accounts, relay, cloud model, MCP)
        L->>L: then automations.load -> events.release (keystore waited for 10 s at most)
    and Late steps
        L->>L: citations, courses, focus, timetables, study plans and reminders
        L->>L: after the keystore loads: share.markers -> collab -> cloudSync -> sync -> nativeShares -> NetworkWatch
    end
    Note over L: startupMarks['late']
```

### Phase A — Pre-`_start()` Platform & Observability Init (`main()`)
Runs sequentially before `_start()`:
1. `WidgetsFlutterBinding.ensureInitialized()`.
2. `await trustBundledRoots()` (`lib/net/extra_roots.dart`) — Windows only (`!kIsWeb && Platform.isWindows`); loads `assets/certs/ca-bundle.pem` into `SecurityContext.defaultContext` once (silently ignores errors).
3. `unawaited(warmUpSecureStorage())` (`lib/data/app_secure_storage.dart`, web only) — the one write that makes the browser keystore's key. Not waited for: the keystore loads after the first frame call it again, which is the same future.
4. `await wipeEndedTemporarySession()` (`lib/web/temporary_session.dart`) — clears leftover ephemeral browser session data if the tab closed earlier.
5. `registerBundledLicenses()` (`lib/legal/bundled_licenses.dart`) — lazily registers 16 non-pub license entries via `LicenseRegistry.addLicense`.
6. `appVersion = parseAppVersion(await rootBundle.loadString('pubspec.yaml'))` (`lib/core/app_version.dart`) — sets `({String name, String build}) appVersion` (try/catch).
7. `await ErrorLog.instance.start()` (`lib/util/error_log.dart`) — checks/creates `running.marker` and `error_log.disabled` to detect unclean prior exits (`pendingReport`). On Android and iOS `MainShell` notes in the marker whether the app is out of sight (`ErrorLog.setAway`); a run that ended there counts for `lastRunClosedProperly` as closed properly, `pendingReport` does not depend on it.
8. Global error hooks installed:
   - `FlutterError.onError`: calls `FlutterError.presentError(details)`, `debugPrint` in `kReleaseMode` with `userMessage`, `unawaited(ErrorLog.instance.record(...))`.
   - `ErrorWidget.builder`: renders red monospace `Text('Something went wrong here:\n${userMessage(details.exception)}')`.
   - `PlatformDispatcher.instance.onError`: logs + `unawaited(ErrorLog.instance.record(..., context: 'unhandled'))`, returns `true`.
9. `try { await _start(); } catch (e, stack)`: records `context: 'start'` and renders `_StartFailed(error: userMessage(e))`.

### Phase B — Database & Core Wiring (`startupMarks['database']`)
Sequential:
1. `installWebFiles()` (`web_files_io.dart` / `web_files_web.dart`).
2. `if (kIsWeb) await pdfrxFlutterInitialize()`.
3. `AppDatabase.initFfi()` and `final db = await AppDatabase.open(uncleanExit: !ErrorLog.instance.lastRunClosedProperly, onDamaged: ...)`; a failed background check is recorded in `ErrorLog` and shown by `DatabaseBanner` (`lib/widgets/database_banner.dart`). After the late start steps, `scheduleDatabaseCleanup` (`lib/bootstrap/database_cleanup_schedule.dart`) looks every 30 s for a quiet moment (app in front, no input for 30 s, no note open, no recording, no sync or share running) to run `DatabaseCleanup`, shown by the same banner.
4. `if (!kIsWeb) await ContentStore.install(db)` or `if (kIsWeb) await keepWebFiles(db)`.
5. Record `startupMarks['database']`.

Synchronous setup between Phase B and Wave 1:
- `NavigationRequests()`, `TaskRepository(db)`, `SettingsRepository(db)`.
- `CustomBrushes.keeper = BrushLibrary(settings).keep` and `CustomBrushes.extensionKeeper = BrushLibrary(settings).keepExtensionBrush`.
- `AppLanguage.instance = AppLanguage(settings)` (sets `contentTranslator = tr` and `contentLog = debugPrint`).
- `FirstWeekday.instance = FirstWeekday(settings)`.
- `NoteRepository(db)`, `NoteHistory(db, repository)..start()`.
- `AudioRepository(db, root: <supportDir>/audio)`, then `NoteFileService(repository, audio:, history:)`; `unawaited(audio.purgeOrphans().catchError((_) => 0))`.
- `NoteLockService(repository, noteFiles, onSealed: ...)` — sealing callback runs `history.forgetNote(id, wipe: true)`, `audio.removeAllFor(id, wipe: true)`, `NotePreviews.forget(...)`.
- `unawaited(applyRefreshRate(settings.get))` (Android `MethodChannel('notation/display')` only).

### Phase C — Wave 1 (`startupMarks['settings']`)
Executed in parallel via `Future.wait` so localized strings and runtime flags are ready before service construction:
1. `AppLanguage.instance.load()`
2. `FirstWeekday.instance.load()`
3. `applyOnnxAcceleration(settings.get)`
4. `applyOnnxPadding(settings.get)`
5. `AdvancedScope.preload(settings)`
6. `locks.startup().catchError(...)` (sweeps temp files, purges open locked notes left by crash, restores lockout state; it runs before anything else can read the settings or sync)

### Phase D — Synchronous Service Graph Wiring
Constructs all services without awaiting, after `settings.readAhead()` (only two fire-and-forget reads). A part of the app brings a module (`lib/bootstrap/modules/`): a class whose factory is handed what it depends on as named parameters, so the compiler checks the order, and makes its services; the wiring takes them out with an object pattern. There is no module interface and no registry: which part loads in which wave, and what is disposed, stays listed in one place (`service_wiring.dart`), because both interleave the parts. `main.dart` never calls `WiredApp.dispose`: what it lists does not run in the app. Modules: `CalendarModule`, `LookModule`, `PersonModule`, `InkModule`, `AiModule`, `ModelsModule`, `ExtensionsModule`, `LibraryModule`, `BackgroundModule`, `AutomationModule`, `SharingModule` (sharing and syncing together: what one of them gets after it was built is a cycle), `StudyModule`, `AgentModule`.
- Calendars/speech/UI: `CalDavService`, `DeviceCalendarService.forPlatform`, `IcsCalendarService`, `SpeechToText`, `AppTheme`, `AccessibilitySettings`, `StylusSettings`, `ShortcutService`, `StyleService`, `MathService`.
- Identity/features/docs: `Authorship`, `UserProfile`, `FeatureSettings` (listener sets `chemistryChecking = features.chemistry`), `SpellService`, `CitationService`.
- OCR/ink: `OcrService`, `HandwritingService(paddle: PaddleVlService(), glm: GlmOcrService(personalWords:, wordCheck:), autoTraining:)` (which makes and starts `AdapterAutoTraining`), first `HardwareKeyboard` handler calling `AppActivity.touch()`, `followDictionaries()` + `handwriting.glm.waitForPrompt()` + `spell.addListener(followDictionaries)`.
- Fire-and-forget reads: `settings.get(HandProfile.settingsKey)` -> `currentHandProfile.value`; `AiRoleRepository(settings)..load()`.
- Automation/extensions: `SubjectService`, `EventBus`, `ExtensionService`.
- Cloud/collab storage: `S3Storage`, `NotationServerStorage` (`ReconnectingSocket.tokenFor = notationServer.tokenFor`), `DropboxStorage`, `OneDriveStorage`, `GoogleDriveStorage`, `IceSettings`.
- AI & memory coordination: `LlmService`, `EmbeddingService`, `OnnxChatProvider` (`summaryModel`), `ModelMemoryCoordinator` registering 7 models (`summaryModel` `'chat model'`, `llm` `'title model'`, `embeddings` `'sentence model'`, `speech` `'speech model'`, `math` `'formula model'`, `handwriting.glm` `'handwriting model'`, `subject` `'subject model'`), `OpenAiProvider` (`cloudModel`), `AiSwitch`.
- Study: `CardRepository`, `MasteryRepository`, `CourseRepository`, `AiRoleRepository`, `FocusService`, `TimetableRepository`, `StudyPlanner(lockedNotes:, noteRepository:, focusMinutes:)` (`locks.addListener(() => unawaited(planner.hideLocked()))`), `TaskCalendarMirror(keepOff: planner.ownsTask)`.
- Sync/share: `NextcloudStorage`, `CollabService`, `CloudShare` (+ `LiveMarkers`), `DeviceSyncService` (with `onSettingsChanged` reloading `profile`, `appTheme`, `accessibility`, `stylus`, `AppLanguage.instance`, `features`, `citations`, `cloudSync`, `nativeSharesRef`), `ServerDeviceDirectory`, `CloudSyncService`, `NativeShareService` (`NextcloudShares`, `OneDriveShares`, `DropboxShares`, `NotationServerShares`), `collab.serverRoom` (`ServerRoomLink`), `CollabLiveNotes`.
- Remaining: `TagRepository`, `CaptureService` (`onCaptured` emits `AutomationEvent.captureReceived`), `EventRepository`, `ReminderService` (reconciles on `eventRepository.changes`, `timetable`, `planner`), `AiService(providers: [summaryModel, cloudModel])`, `aiSwitch` listener unloading `llm`/`summaryModel`/`embeddings` when disabled, `NoteExportService`, `AutomationService`, `BookmarkRepository`, `McpNotes`/`McpService` (only if `mcpSupported`), `UpdateCheck.instance` (only if `updateCheckExists()`, i.e. `!storeBuild && !kIsWeb`).

### Phase E — Before the first frame (`startupMarks['services']`)
Nothing here touches the keystore, a model's files or the network. `settings.readAhead()` reads the `settings` table once, so the many reads of this phase are answered from memory (`get`, `withPrefix`; writes through any `SettingsRepository` of the database are seen at once), and `settings.dropReadAhead()` ends that before the syncs start: a transaction that writes the table past the repository is not seen while it lasts. In parallel: `caldav`, `device`, `ics`, `appTheme`, `accessibility`, `stylus`, `shortcuts`, `style`, `profile`, `features`, `BrushLibrary(settings)`, `aiSwitch`, `ai`, `reminders`, `updates` (its network check is not waited for). A failure here still ends the start (`_StartFailed`).

Then, non-web: the extension store look (`Timer(45s)`, `Timer.periodic(6h)`) and `FileGc.schedule(db, noteFiles.supportDirectory)`.

Event sources & background workers started before `runApp`:
- `NoteEventSource(repository, automations.bus).start()`
- `IdleSource(repository, automations.bus).start()`
- `UserActivity.shared` + `GestureBinding.instance.pointerRouter.addGlobalRoute` + single `HardwareKeyboard.instance.addHandler` (`AppActivity` delegates to `UserActivity.shared`, so one clock serves background ink reading, transcription, graph reading, and adapter training).
- `RecordingTranscription..start()` and `BackgroundInkReading..start()` (mutually exclusive via `busy`/`editorOpen`)
- `ActivitySource(repository, automations.bus, tasks: tasks, audio: audio).start()`
- `MinuteSource(automations.bus).start()`
- `TickSource(automations.bus).start()`

Finally, `runApp(NotationApp(services: AppServices(...)))` inline-constructs `NotePublisher` and `LinkRepository(db)`. A post-frame callback logs `startupMarks['first-frame']` and fires `unawaited(startLate())`.

### Phase F — Post-First-Frame `startLate()` (`startupMarks['late']`)
`startLate` calls `runDeferredStart` (`lib/bootstrap/deferred_start.dart`). Every load is wrapped in `step(part, body)` (catches, logs, records `ErrorLog(context: 'start: $part')`); keystore loads also wait for `warmUpSecureStorage()` and are wrapped in `withKeystore`, so a missing keyring disables only that part.

| Group (`StartupLoads`) | Loads | Who waits for it |
|---|---|---|
| `editor` | `handwriting`, `math`, `extensions`, `summaryModel` | restoring the tabs, when a note tab is among them |
| `local` (with `editor`) | `speech`, `spell` (then `followDictionaries`), `ocr`, `subject`, `llm`, `embeddings`, emptying the old trash of tasks and reminders | the settings and extensions pages |
| `keystore` | `s3`, `notationServer`, the three OAuth storages, `ice`, `cloudModel`, `mcp` | the settings page, the sharing and sync step, the OAuth redirect |
| `automations` | `automations.load`, after the three above (the keystore for 10 s at most), then `events.release()` | the automations and extensions pages, the date scan, the triggers |

A page that waits is wrapped in `WhenLoaded` (`lib/widgets/when_loaded.dart`): a spinner until its parts are there, so that a service never looks off or empty while it is only not read; after 8 s it opens all the same with a notice. `AppServices.loads` is null in tests, where everything is there. The intro starts a model download only once `loads.editor` is done (`IntroSmart.loaded`): before that a model that is on the device still says it is not.

A screen that would say something is missing asks first whether it is only not read yet: `Availability` (`lib/util/availability.dart`) is `Ready`, `Loading` or `Unavailable(because)`, and `AvailabilityBuilder` (`when_loaded.dart`) shows a `LoadingLine` meanwhile, for at most 8 s. The assistant panel (`AppServices.loadingOf`: the keystore for a model in the cloud, the editor group for one on the device), making cards in the learning hub (which waits, then decides) and the two sharing panels (`loads.keystore`) do. The model step of the intro does not say loading: it shows every model with its size and box as usual and draws itself again once `IntroSmart.part` (the editor group, where all three of its models load) is done; the download waits for that, skips what is installed, and skips a model that turns out bigger than it was shown (nothing is fetched that was not on screen). Without `AppServices.loads` (tests) nothing is ever loading.

`EventBus.hold()` (at construction) keeps what is announced before the rules listen (a shared or clipped page, `appStarted`); `release()` delivers it in order, and `emit` completes only then. Closing a note does not wait for that (`AutomationService.noteClosing`): the event is kept with its title and folder but without the editor (`forgetEditor`), unless an enabled rule for closing reads from the editor (`sortIntoFolder`).

Beside the loads run the late steps:
1. Parallel: `citations.load`, `courses.load`, `focus.load`, `timetable.load`.
2. `planner.load()` -> `planner.start()` -> `mirror.load()` -> `caldav.addListener(mirror.runSoon)` -> `mirror.runSoon()` -> `reminders.start()`.
3. After the keystore loads: `share.markers.load()` -> `collab.load()` -> `cloudSync!.load()` -> `sync.load()` -> `nativeShares.load()` -> `unawaited(nativeShares.refreshIncoming())`, then `NetworkWatch.guarded(...)`.

`BlobStore.sweep` follows (non-web).

### `NotationApp` Widget Root
Wraps the app in `AppScope(services: services)` and a `ListenableBuilder` over `[appTheme, AppLanguage.instance, ?accessibility]`. `MaterialApp` receives `AppLanguage.instance.locale`, `AppLanguage.supportedLocales`, `AppLocalizations.delegate`, and Flutter global localization delegates. `builder` applies `accessibility!.apply(MediaQuery)` -> translucent `Listener` calling `AppActivity.touch()` -> optional `CitationScope`. `home` renders `IntroScreen` while `profile != null && features != null && !profile.introDone`, otherwise `MainShellNavigation`.

---

## 2. Dependency Injection & `AppServices` (`lib/app/app_services.dart`)

`AppServices` is a **service locator** ([record 0014](../decisions/0014-app-services-is-a-service-locator.md)); there is **no Riverpod/provider**. Services are constructed once in `main()`, grouped into six immutable bundles inside `AppServices`, and exposed through `AppScope` (an `InheritedWidget`). Both `AppServices.grouped(...)` and the flat `AppServices(...)` constructor (used in tests with fakes) exist; flat getters forward into the bundles. A `null` optional service hides the corresponding feature across the UI. In a built app only `mcp` can be `null` (phones, web); the others are left out only by tests. A feature that is off is said by its switch, not by a missing service.

The layers below the app do not read `AppServices`: `AppScope` puts above its child what each needs, as an inherited widget of that layer, namely `NavigationScope` (`lib/navigation/`, the block editor), `FeatureScope` (`lib/features/`, the document toolbar) and `EmbedScope` (`lib/markdown/`, embeds and links, made only when a document asks).

```mermaid
classDiagram
    class AppScope {
        +AppServices services
        +of(BuildContext) AppServices
        +maybeOf(BuildContext) AppServices
        +updateShouldNotify(old) bool
    }
    class AppServices {
        +CoreServices coreServices
        +AiServices aiServices
        +SyncServices syncServices
        +StudyServices studyServices
        +CalendarServices calendarServices
        +PlatformServices platformServices
        +NavigationRequests navigation
        +AppStudyMakers makers
        +WebSearchSettings webSearch
        +EmbedResolver embeds
        +JobRunner jobs
        -_connect() void
    }
    class CoreServices {
        +NoteRepository repository
        +TaskRepository tasks
        +StyleService style
        +NoteFileService noteFiles
        +NoteHistory history
        +TagRepository tags
        +BookmarkRepository bookmarks
        +LinkRepository links
        +AudioRepository audio
        +CaptureService capture
        +NoteLockService locks
        +AutomationService automations
        +NoteExportService exporter
        +NotePublisher publisher
        +UserProfile profile
        +FeatureSettings features
        +CitationService citations
    }
    class AiServices {
        +LlmService llm
        +EmbeddingService embeddings
        +AiService ai
        +AiSwitch aiSwitch
        +ModelMemoryCoordinator memory
        +HandwritingService handwriting
        +MathService math
        +OcrService ocr
        +SubjectService subject
        +SpeechToText speech
        +RecordingTranscription transcription
    }
    class SyncServices {
        +DeviceSyncService sync
        +CollabService collab
        +McpService mcp
    }
    class StudyServices {
        +CardRepository cards
        +MasteryRepository mastery
        +StudyPlanner planner
        +CourseRepository courses
        +PaperReader papers
        +WeeklyReviewService review
        +FocusService focus
        +TimetableRepository timetable
        +AiRoleRepository aiRoles
    }
    class CalendarServices {
        +EventRepository events
        +CalDavService caldav
        +DeviceCalendarService device
        +IcsCalendarService ics
        +TaskCalendarMirror mirror
        +ReminderService reminders
    }
    class PlatformServices {
        +AppTheme appTheme
        +AccessibilitySettings accessibility
        +StylusSettings stylus
        +ShortcutService shortcuts
        +SpellService spell
        +ExtensionService extensions
    }
    class NavigationRequests {
        +int maxQueued = 32
        +Stream~NavigationRequest~ requests
        +publish(NavigationRequest) void
        +attachShell(...) void
        +detachShell(Object owner) void
        +Stream~Destination~ destinations
        +go(Destination) void
        +pending~T~(noteId) T
        +done(Destination) void
    }

    AppScope o-- AppServices
    AppServices *-- CoreServices
    AppServices *-- AiServices
    AppServices *-- SyncServices
    AppServices *-- StudyServices
    AppServices *-- CalendarServices
    AppServices *-- PlatformServices
    AppServices *-- NavigationRequests
```

### Derived `late final` Objects & `_connect()`
- `makers` (`AppStudyMakers?`): `null` when `cards == null || ai == null`.
- `webSearch` (`WebSearchSettings`): lazily calls `..load()` on first access.
- `embeds` (`EmbedResolver`): binds `NotePreviews`, `links?.embedTarget`, `navigation.publish(OpenNoteRequest(...))`, and `navigation.activeNote`.
- `jobs` (`JobRunner?`): `null` when `makers == null`; listens to `repository.locks.hidden.changes` and `repository.changes`.
- `_connect()` wires:
  - `automations?.openEditor = nav.editorOf`
  - `sync?.library.busy = nav.heldNotes`
  - `exporter?.host = nav.context`
  - `reminders?.onOpen = (kind, id) => nav.publish(ReminderTappedRequest(kind, id))`
  - `jobs?.ready.ignore()`
  - When `planner != null`: initializes `planner.topics ??= StudyTopicSplitter(...)` and `planner.maker ??= StudyMaterialMaker(...)` (stripping `dataplot` blocks via `withoutDataPlots`).

---

## 3. Window & Service Bridge (`lib/navigation/navigation_requests.dart`)

Services never hold callbacks directly into `MainShellNavigation`'s `State`. They emit typed requests onto `NavigationRequests` and query the open shell through it.

### Sealed `NavigationRequest` Types
1. `OpenNoteRequest(String noteId, {String? fragment})` — `fragment` is `^id` or heading text.
2. `ReminderTappedRequest(ReminderKind kind, String? refId)` — lets the shell route to a note, calendar, study session, or weekly review.
3. `LaunchActionRequest(LaunchActionKind kind, {String? id})` — `LaunchActionKind { newNote, search, task }`, parsed by `parseLaunchAction(Uri)` for `notation://widget/<new|search|task?id=...>`.

### Queue Semantics
- Bounded FIFO queue (`maxQueued = 32`) backed by a broadcast `StreamController<NavigationRequest>(onListen: _deliverQueued)`.
- `publish(req)` emits immediately if a listener exists; otherwise drops oldest (`_queue.removeAt(0)`) when full and appends.
- `_deliverQueued()` drains in order inside `scheduleMicrotask` while `_controller.hasListener`.

### Destinations Inside a Note
A jump is the note (put on screen by the shell) and, when there is a place in it or something to do there, one sealed `Destination`. `go(destination)` keeps it (of each kind the latest for each note) and emits it on `destinations`; the editor of that note takes it at once or, when it is not there yet, asks `pending<T>(noteId)` when it has the note, and clears it with `done(destination)`. A new kind of jump is a new subclass.
- `AtFragment(noteId, fragment)` — the block editor, or for a quote's place the paged editor's reference coordinator
- `AtCitation(noteId, page, quote, {correct})`
- `AtCoach(noteId, {range, focusTopic, autoSkip, back})`
- `AtMoment(noteId, audioId, ms)`
- `AtRecordingOffer(noteId)`

### Shell Attachment Contract
`MainShellNavigation` calls `attachShell(owner:, editorOf:, heldNotes:, context:, activeNote:, activeFilePaths:)` in `initState` and `detachShell(owner)` in `dispose`. `detachShell` is a no-op unless `identical(_shell, owner)`, protecting a newer shell instance. While detached, queries return safe empties (`null`, `const {}`, `hasShell == false`).

> **Lifecycle:** `NavigationRequests.dispose()` closes both broadcast controllers (`_controller`, `_destinations`).

---

## 4. Core Primitives (`lib/core/`)

| File | Primary Symbols & Mechanics |
| --- | --- |
| `hlc.dart` | `Hlc` — single JS-safe integer `ms * 2048 + counter` (`perMs = 2048`, `counterMax = 2047`, safe `< 2^53` until year 2109; uses `*`, `~/`, `%`, no bit shifts). `maxSkew = 24h`, `_firstVersion = 2^42` for `norm()` migrating raw epoch ms. `tick(prev)` advances monotonically; `tickApart(prev)` adds random `0..1023` jitter; `receive(local, remote)` returns max; `clamped()` and `compare()` bound future skew. |
| `fsrs.dart` | `Fsrs` — FSRS-6 algorithm (21 `defaultWeights`, `retention = 0.9`, `minStability = 0.001`, `minDifficulty = 1.0`, `maxDifficulty = 10.0`, `maxInterval = 36500`). Methods: `retrievability`, `initialStability`, `initialDifficulty`, `nextDifficulty`, `nextStability`, `shortTermStability`, `intervalDays`, `difficultyFromEase`, `easeFromDifficulty`. |
| `spaced_repetition.dart` | `Recall { again(1), hard(2), good(3), easy(4) }`, `CardSchedule` (startingEase 2.5, minEase 1.3, learning step 10m / hardStep 15m, JSON `i/e/r/l/due/s/d/last`, auto-upgrades legacy SM-2 schedules to FSRS on next review). |
| `cloze.dart` | `clozePattern` (`{{c1::answer::hint}}`), `hasCloze`, `clozeNumbers`, `clozeSides`, `clozeFaces`, `hideAsCloze`, `clozeAround`. |
| `card_stats.dart` | `CardStats { unseen, seen, due, weak, total }`. |
| `lock_crypto.dart` | `LockKdf` (`pbkdf2` or `argon2id`, `strongArgon2id`: 47104 KiB / 2 passes / 1 lane, `standardArgon2id`: 19456 KiB in a browser; computed by libsodium, `argon2_native_io.dart`, else in Dart), `randomBytes`, `deriveKey`, `deriveKeyWithKdf`, `passcodeVerifier` (`'verify:$passcode'`), AES-256-GCM `encrypt`/`decrypt` with `aad`, constant-time `sameBytes`. Runs via `runApart` unless `platformPbkdf2On` or `platformCryptoOn && len <= 4 MiB`. |
| `native_crypto.dart` | `platformCryptoOn`, `platformPbkdf2On` (Android only, `platformCryptoMostBytes = 4 MiB`). |
| `pbkdf2_native_{io,web}.dart` | Linux OpenSSL FFI (`libcrypto.so.3/1.1/.so`: `PKCS5_PBKDF2_HMAC` + `EVP_sha256`); web stub returns `false`/`null`. |
| `argon2_native_{io,web}.dart` | Argon2id by libsodium (`crypto_pwhash`); null where the Dart code has to do it, always in a browser. |
| `page_moves.dart` | `PageMove`, `PageMoves` (`sameLiveMove = 10 min`), `pageMapBetween`, `pageMapOf` — maps historical page references across insertions/deletions/reorders. |
| `new_id.dart` | `newTimedId()` — base36 timestamp + 64 random bits hex. |
| `data_plot_blocks.dart` | `withoutDataPlots(String)` blanks `dataplot` fenced blocks preserving byte offsets/newlines. |
| `quote_keys.dart` | `quoteHeadingsPrefix` (`'quote_headings:'`), `quoteTextPrefix` (`'quote_text:'`), `quoteContentNote(key)`. |
| `setting_registry.dart` | `settingKeys`: every `settings` key or prefix declared once as a `SettingKey` (`synced`, `SettingBackup` `kept` / `never` / `keptUnlessSecretName`, one line of what it is); `settingKeyFor(key)`. What a person made is a `DocumentKind` in `documentKinds` (see [volume 02](02-data-schema-and-storage.md)). A new key must be added here (`test/core/setting_registry_test.dart` searches `lib/`). |
| `setting_policy.dart` | `SettingPolicy` & `SettingScope` (`synced`, `local`, `secret`) — answers `syncedSetting()` and `isSecretSetting()` from the registry. An undeclared key never syncs and is not written into a backup. |
| `content_text.dart` | 1-line re-export of `packages/notation_content/lib/core/content_text.dart` (`contentTr`, `contentTranslator`, `contentLog`). |

Note: `packages/notation_content/lib/data/safe_names.dart` (`isSafeId`, `safeFileId`, `safeExtension`, `extensionOfEntry`, `isInside`), `packages/notation_content/lib/data/safe_zip.dart` (`decodeZipLimited`, `defaultMaxZipEntryBytes = 128 MiB`, `defaultMaxZipTotalBytes = 256 MiB`, `strict` header/CRC verification), and `packages/notation_content/lib/util/apart.dart` are also 1-line re-exports from `packages/notation_content/`.

---

## 5. Events, Jobs, Features & Utilities

### Event Bus (`lib/events/`)
- `EventBus` (`event_bus.dart`): `register`, `unregister`, `type`, `types`, `listen` (returns unsubscribe closure), `hold`/`release` for what happens before the listeners are there, sequential `emit` isolating handler exceptions. Types carry `EventType(id, label, {hasNote, hasEditor, internal})`; payloads are `AppEvent(type, {noteId, folderId, title, data, editor})`.
- The bus is for automations and extensions; screens listen to `RepoChanges`. What happens to stored things reaches it from the repositories' own streams, which fire after the commit (`RepoChanges` itself is not a source: it also speaks of what a sync or a restore wrote, which rules do not run for).
- 5 `event_sources.dart` producers:
  - `NoteEventSource` -> `'noteCreated'` (`notes.created`)
  - `IdleSource` (default `pause: 30s`) -> `'notePaused'` (`notes.saved`)
  - `ActivitySource` -> `'pdfImported'`, `'pageAdded'`, `'highlightAdded'`, `'noteLinked'` (`notes.activity`), `'taskCompleted'` (`tasks.completed`), `'audioRecorded'` (`audio.recorded`)
  - `TickSource` (default `first: 8s`, `every: 6h`) -> `'tick'`
  - `MinuteSource` (default `every: 1m`) -> `'minute'`

### Background Jobs (`lib/jobs/`)
- `JobKind`: `asked`, `exam`, `lecture`, `studySet`, `weekly`; `JobStepState`: `waiting`, `running`, `done`, `failed`, `skipped`, `needsApproval`.
- `StudyJob.hide(Set<String> gone)` strips titles/labels/problems for locked or deleted notes.
- `JobRunner` (`settingsKey = 'study_jobs'`, keeps `_kept = 30`, local non-synced, `gather = 500ms`): holds loaded jobs in `_held` until `_sift()` confirms lock state via `makers.readable`. Supports `start`, `stop`, `resume`, `retry`, `approved`, `undo`, `dismiss`, `check`, `close`.
- `ready_jobs.dart`: pure factories `examJob`, `lectureJob`, `studySetJob`, `weeklyJob`.

### Feature Flags & Toolbar Profiles (`lib/features/`)
- 48 `Feature` enum tools across 7 `FeatureGroup`s (`writing`, `creative`, `maths`, `reading`, `note`, `ai`, `organising`), with alias migration (`straighten->shapes`, `alignLines->arrange`, `mathInk->checkMaths`, `dictate->audio`, `readAloud->audio`, `flipbook->present`).
- 9 `UseArea` profiles (`everyday`, `maths`, `sciences`, `computing`, `humanities`, `languages`, `society`, `arts`, `together`). `FeatureSettings.chemistry` tracks `UseArea.sciences`.
- `FeaturePresets`: `basics`, `minimal` (`{Feature.pdf}`), `everything`, `forAreas(areas)`.
- `toolbar_profiles.dart`: `ToolbarProfile`, `profilesForAreas`, encode/decode persisted per-device or synced toolbar layouts.

### Utilities (`lib/util/`, `lib/net/`, `lib/legal/`, `lib/profile/`)
- `ErrorLog` (`error_log.dart`): rotating `error_log.txt` / `error_log.1.txt` (`maxBytes = 256 KiB`, `maxEntryLines = 20`, memory-only on web), `running.marker` crash detection (start time, and `away` while a phone app is out of sight), `redact()` scrubbing Authorization/Bearer/Basic headers, `notation://` payloads, sensitive query params, and OS usernames; `issueUrl` capped at 7,000 chars.
- `UpdateCheck` (`update_check.dart`): opt-in daily check to GitHub `releases/latest` with generic `User-Agent: Notation-update-check`; disabled when `STORE_BUILD=true` or `kIsWeb`.
- `StreamingZipWriter` (`backup_zip.dart`): streaming ZIP writer with UTF-8 flag `0x0800`, deflate/store, and ZIP64 support (`>= 0xFFFFFFFF` bytes or `>= 65535` entries).
- `public_host.dart`: `isPrivateAddress`, `resolvePublicAddress`, `checkPublicHost`, `publicPinnedHttpClient` — DNS-pinning SSRF guard bypassing proxies.
- `request_meter.dart`: Zone-scoped AI request metering (`meteringRequests`, `aiRequestSending`).
- `TabVisibility.hidden`, `userAgentHeader` (`{}` on web for CORS), `userMessage` / `AiServiceError`, `wholeNumber` / `realNumber` (web/Wasm BigInt safety), `openInBrowser`.
- `lib/net/extra_roots.dart`: Windows Mozilla CA bundle (`assets/certs/ca-bundle.pem`).
- `lib/legal/bundled_licenses.dart`: 16 bundled non-pub license entries.
- `lib/profile/user_profile.dart`: `UserProfile` (`collab_name`, `profile_id` 16-hex, `profile_ids_before`: the ids `adopt` replaced, `intro_done`, wraps `Authorship`).

---

## 6. Four-Stage Theme Pipeline (`lib/style/`), L10n (`lib/l10n/`) & Shortcuts (`lib/shortcuts/`)

```mermaid
flowchart LR
    B["1. Base Material 3\nColorScheme.fromSeed or\naccessibility.scheme + BrandAccent"]
    P["2. paperLook()\nInter font, tabular figures,\nSymbols weight 300, NoSplash,\nflat hairlines, PaperLookMarker"]
    I["3. iosLook() (if appTheme.look.isIos)\nTargetPlatform.iOS, iOS surfaces,\nswipe-back, IosLookMarker"]
    A["4. accessibility.theme()\nbigTargets (52x52), roomyText (1.5x),\nreduceMotion, highContrast"]
    MQ["NotationApp.builder\naccessibility.apply(MediaQueryData)\ntextScale 0.8..2.0, boldText, disableAnimations"]

    B --> P --> I --> A --> MQ
```

- `paper_tokens.dart` (`Paper`): `gapS=4`, `gapM=8`, `gapL=16`, `gapXL=24`, `marginPhone=16`, `margin=24`, `radius=6`, `radiusPage=8`, `rowHeight=48`.
- `motion.dart` (`Motion`): `fast=150ms`, `medium=220ms`, `slow=320ms`, `easeOutCubic`/`easeInCubic`, returns zero duration when animations disabled.
- `platform_dialog.dart` (`PlatformAlertDialog`): Material `AlertDialog` or iOS-styled `Dialog` keeping a `Material` ancestor (never `AlertDialog.adaptive`).
- `refresh_rate.dart`: Android-only `MethodChannel('notation/display')` high-refresh & battery cutoff.
- `stylus_settings.dart`: `FingerMode { auto, scroll, draw }`, `BarrelAction { erase, lasso, pickColor, trigger1..3, none }`, pressure, curve, tilt, hover ring, prediction, `fastInk`.
- **Localization (`lib/l10n/`, `lib/l10n/arb/`, `lib/l10n/generated/`):**
  - Standard ARB JSON files (`lib/l10n/arb/app_{en,de,fr,es,it}.arb`, configured by `tool/l10n.yaml`) are the single source of truth with `@@locale`, deterministic `msg_<slug>_<hash8>` / `plural_<slug>_<hash8>` keys, `@key` placeholder metadata, and ICU plural/select entries.
  - `tool/l10n_gen.dart` (`--export-arb`, default generate, `--check`) validates all 5 ARB files and emits `lib/l10n/generated/app_localizations.g.dart` (`AppLocalizations` + `AppLocalizations.delegate` registered in `MaterialApp.localizationsDelegates`) and `app_localizations_{de,fr,es,it}.g.dart`.
  - `lib/l10n/{german,french,spanish,italian}.dart` remain thin 3-line re-export shims exposing `germanTexts`/`frenchTexts`/`spanishTexts`/`italianTexts` for backward compatibility with existing tests and tools.
  - `lib/l10n/icu_format.dart` (`formatIcuMessage`, `validateIcuMessage`, `icuPlaceholders`) evaluates `{name}`, `{n, plural, ...}` (via CLDR `Intl.pluralLogic` supporting `zero`/`one`/`two`/`few`/`many`/`other`, `=0`/`=1`, `#`), `{k, select, ...}`, nested branches, and apostrophe escaping.
  - `AppLanguage.instance` (`_key = 'app_language'`, default `'system'`), `tr()`, `trCount()`, `trPlural()`, `agoText()`.
  - `lib/l10n/text.dart` shadows Flutter's `Text` widget and subscribes to `Localizations.maybeLocaleOf(context)` so even `const` widgets rebuild on locale switch.
  - `FirstWeekday.instance` (`auto/monday/sunday/saturday`).

```mermaid
flowchart LR
    ARB["lib/l10n/arb/app_{en,de,fr,es,it}.arb"] --> GEN["tool/l10n_gen.dart"]
    GEN --> OUT["lib/l10n/generated/app_localizations*.g.dart"]
    OUT --> SHIM["lib/l10n/{german,french,spanish,italian}.dart"]
    OUT --> DEL["AppLocalizations.delegate"]
    SHIM --> LANG["AppLanguage.instance"]
    DEL --> APP["MaterialApp (lib/main.dart)"]
    LANG --> ICU["icu_format.dart (Intl.pluralLogic)"]
    ICU --> API["tr(), trCount(), trPlural(), text.dart"]
```
- **Shortcuts (`lib/shortcuts/`)**: `KeyCombo` (canonical encoded strings like `'ctrl+shift+97'`), 8 `ShortcutGroup`s (`navigation`, `note`, `edit`, `tools`, `colors`, `insert`, `view`, `extensions`), `ShortcutService` registered via `FocusManager.instance.addEarlyKeyEventHandler` (skips plain keys inside `EditableText`/`BlockEditor`, preserves saved bindings for inactive extensions, repeats only for `edit.nudge*`).

---

## 7. Deliberate Global State Registry

Notation avoids hidden mutable singletons. All deliberate process-level globals are listed below:

| Symbol | File | Purpose |
| --- | --- | --- |
| `AppLanguage.instance` | `lib/l10n/language.dart` | Active locale and translation lookup |
| `FirstWeekday.instance` | `lib/l10n/dates.dart` | Calendar/week start preference |
| `ErrorLog.instance` | `lib/util/error_log.dart` | Crash/error hooks and rotating log |
| `UpdateCheck.instance` | `lib/util/update_check.dart` | Opt-in daily GitHub release check |
| `RepoChanges.shared` | `lib/data/repo_changes.dart` | Post-commit library change stream, told by `db.write` (`lib/data/repo_write.dart`) |
| `ContentStore.shared` | `lib/data/content_store.dart` | Content-addressed blob directory |
| `startupMarks` | `lib/main.dart` | Startup phase timing telemetry |
| `appVersion` | `lib/core/app_version.dart` | Parsed `pubspec.yaml` name & build |
| `TabVisibility.hidden` | `lib/util/tab_visibility.dart` | Web background-tab pause flag |
| `ShortcutService.fallback` | `lib/shortcuts/shortcut_service.dart` | In-memory fallback shortcut store |
| `CustomBrushes.keeper` / `extensionKeeper` | `packages/notation_content/lib/models/brush_desc.dart` | Persistence callbacks for learned brushes |
| `ReconnectingSocket.tokenFor` | `lib/collab/notation_server_storage.dart` | Token lookup for Notation Server WS |
| `currentHandProfile` | `lib/ink/hand_synth.dart` | Active synthetic-handwriting profile |
| `chemistryChecking` | `lib/algebra/chemistry.dart` | Global toggle driven by `UseArea.sciences` |
| `FileGc.activePaths` | `lib/data/file_gc.dart` | Active editor paths protected from GC |
| `SettingsLinks.open` | `lib/widgets/settings_link.dart` | Navigation hook for in-app settings links |
| `contentTranslator` / `contentLog` | `packages/notation_content/lib/core/content_text.dart` | Pure-Dart package l10n & log bridges |

*(Inside `lib/collab/`, nothing is static and mutable: `Authorship` and `CollabTimings` are passed explicitly so tests run isolated concurrent sessions.)*

---

## 8. Enforced Architectural Boundaries

```mermaid
flowchart TD
    SC["screens/"] --> SV["services (ai, sync, devicesync, collab, cloudsync, nativeshare, automations, mcp, lock, review, transcript, graph, ...)"]
    SC --> EX["export/, widgets/, editor/, margin/"]
    SV --> DT["data/ (repositories, SQLite)"]
    EX --> DT
    DT --> CO["core/"]
    NC["packages/notation_content/ (pure Dart, zero Flutter/dart:ui)"]
    CO -.re-exports.-> NC
    DT -.re-exports.-> NC
    SV -.re-exports.-> NC
```

### `test/layer_imports_test.dart`
Scans every `.dart` file in the lower layers (fails if total scanned files `<= 100`):
- **`lib/core/`** MUST NOT import: `ai`, `automations`, `cloudsync`, `data`, `devicesync`, `export`, `lock`, `mcp`, `nativeshare`, `review`, `screens`, `transcript`, `widgets`.
- **`lib/data/`** MUST NOT import: `ai`, `automations`, `cloudsync`, `devicesync`, `export`, `lock`, `mcp`, `nativeshare`, `review`, `screens`, `transcript`, `widgets`.
- **`lib/export/`, `lib/widgets/`, `lib/editor/`, `lib/margin/`** MUST NOT import: `screens`.
- **Current exceptions (`_still`)**: **EMPTY (`<String>{}`)** — none of the imports listed above remain. The list says nothing about other directories.

The same file holds an **allow list** for every directory of `lib/`: `test/layer_edges.txt` records which directory imports which (imports, exports, parts, both sides of conditional imports) and the size of the largest import cycle. The list only gets shorter. A new edge fails the test, and so does an edge that is gone but still listed. `dart run tool/layer_edges.dart` takes out what is gone; it adds an edge only with `--allow-new-edges` (and lets the cycle grow only with `--allow-bigger-cycle`). The walk is in `tool/import_graph.dart`.

### `test/core_imports_test.dart`
Runs two transitive-closure checks:
1. **Note content closure test** (starting from **23 entry files**, following `import`/`export`/`part` and all conditional branches; sanity check `> 40` files):
   - Entry files: 21 in `lib/collab/` (`replica`, `text_crdt`, `host_desk`, `session`, `session_hub`, `session_peer`, `session_roster`, `roster`, `session_keys`, `session_types`, `transport`, `guest_link`, `note_holder`, `pdf_transfer`, `text_collector`, `wet_ink`, `wet_ink_lanes`, `secure_box`, `compression`, `warm_links`, `invite`) + 2 in `lib/data/` (`file_digest`, `note_file`).
   - Forbidden paths: `lib/markdown/live_markdown.dart`, `lib/spelling/`, `lib/l10n/`, `lib/screens/`, `lib/widgets/`, `lib/editor/`, `lib/block_editor/`.
   - Forbidden packages: `package:flutter/material.dart`, `package:flutter/widgets.dart`, `package:flutter/cupertino.dart`, `package:material_symbols_icons/`. (`dart:ui`, `foundation`, and `services` are permitted.)
2. **`packages/notation_content` purity test** (`> 60` files):
   - Forbids `package:flutter`, `package:flutter_*`, `package:notes/`, and `dart:ui` everywhere **except** `lib/src/ui_types_flutter.dart` and `lib/src/notifier_flutter.dart`.
   - Forbids relative paths escaping `packages/notation_content/` and forbids `'flutter'` inside `packages/notation_content/pubspec.yaml`.

---

## See Also
- [02 — Data Schema, Repositories & Storage Formats](02-data-schema-and-storage.md)
- [03 — Security, Locking & Isolation](03-security-and-locking.md)
- [11 — UI Shell & Platform Internals](11-ui-shell-and-platforms.md)
