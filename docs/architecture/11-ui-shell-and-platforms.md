# 11 — UI Shell, Responsive Workspace & 6-Platform Internals

This volume documents `MainShellNavigation`, the responsive multi-pane workspace and tab lifecycle, the `Paper` widget system, and every native platform integration across Android, iOS/iPadOS, Linux, macOS, Windows, and Web.

**Key source locations:** `lib/screens/main_shell.dart`, `workspace_tabs.dart`, `window_close.dart`, `lib/widgets/`, `lib/home_widgets/`, `lib/web/`, `android/`, `ios/`, `linux/`, `macos/`, `windows/`, `web/`.

---

## 1. `MainShellNavigation` & Responsive Workspace (`lib/screens/main_shell.dart`)

```mermaid
flowchart TD
    APP["MainShellNavigation"] --> W{"Viewport Width"}
    W -- "< 600 px (Phone)" --> PH["Bottom NavigationBar + Left Drawer\nFloating phone-menu button\nPopScope intercepts note back"]
    W -- ">= 600 px (Tablet / Desktop)" --> DT["NotationSidebar\n>900px: 232px wide | 600..900px: 60px rail\nAnimated slide-over (_railSlide 220ms)"]
    DT --> WS["WorkspaceTabStrip + Split Panes\n_maxPanes = clamp(width / 450, 1, 6)\nPortrait tablet (>=600x>=900): stacked 2 panes"]
    WS --> NAV["Per-Tab Nested Navigator\n_alive (offstage non-notes)\n_kept (LRU <=4 inactive note editors, 10m TTL)"]
    APP --> ATT["NavigationRequests.attachShell()\neditorOf, heldNotes, activeNote, activeFilePaths, context"]
```

- **App-Level Singleton Reuse:** `MainShellNavigation` reads optional `AppServices` singletons (`graphs`, `masteryService`, `studentContext`, `knowledge`, `activity`) and creates fallback instances only when omitted (e.g. in widget tests). `dispose()` disposes only shell-owned fallback instances, never `AppServices`-owned ones.
- **Nav Destinations:** `0` Dashboard, `1` Folders, `6` Search, `9` Assistant (AI on), `8` Graph (AI on), `2` Calendar, `10` Learning hub, `4` Automations, `11` Extensions (non-web), `5` Settings (pinned foot). Sidebar order (`sidebar_order`), rail visibility (`rail_hidden`), and open tabs (`workspace_tabs`) persist in `settings`. Up to 5 starred notes fill sidebar empty space via `LiveQuery`.
- **Tab Keys:** `'page:<n>'`, `'graph'`/`'graph:<id>'`, or `<noteId>`. `WorkspaceTabStrip` supports drag reordering, middle-click close, and split beside/alone/move actions.
- **Keyboard Compensation:** Both `NotationSidebar` and inner panes add `viewInsets.bottom` back to height so opening a soft keyboard never collapses tablet split panes into phone layout.
- **Web Single-Tab Guard:** `WebTabGuard` uses `BroadcastChannel('notation-tabs')` (5s heartbeat, 15s timeout) and shows a banner with "Take over here" if another tab is active.
- **Window Close (`window_close.dart`):** `didRequestAppExit` saves all `_heldNotes`, stops jobs/makers, seals locks, calls `ErrorLog.instance.cleanExit()`, and optionally hides the Linux window via `MethodChannel('notation/window')` (`'hide'`).
- **Home-Widget Bridge (`lib/home_widgets/widget_data.dart`):** Debounces `RepoKind.task` changes (600 ms), sends up to 20 tasks due today/overdue/tomorrow as JSON over `MethodChannel('notation/widgets')` `'publish'` (Android & iOS).
- **Paper Widget System (`lib/widgets/paper.dart`, `delete_rule.dart`):** `PaperSection`, `PaperPanel`, `PaperRow`, `PageHeader`, `ruledCardShape`, `deleteWithUndo` (immediate delete + 8s Undo snackbar), `confirmDelete` (irreversible dialog via `PlatformAlertDialog`).

### Serialized Tab Transition Lifecycle (`_transition` / `_runTransition`)

```mermaid
sequenceDiagram
    participant U as "User / NavigationRequest"
    participant S as "MainShellNavigation"
    participant L as "Leaving NoteEditorHandle"
    participant Lock as "NoteLockService"
    participant E as "Entering Note / Screen"

    U->>S: Open target tab (serialized; coalesces pending)
    opt Entering temporary-browser stub
        S->>S: _fetched(id) via DeviceSyncService.fetchNote (45s)
    end
    opt Entering locked note
        S->>Lock: _unlocked(id) (passcode / passphrase dialog)
    end
    opt Leaving open note
        S->>L: saveNow() -> cardOfferOnLeave()
        S->>S: Emit AutomationEvent.noteClosed (if unlocked)
        S->>Lock: _putAway(id) -> seal(id) if locked
    end
    S->>S: setState() update _recent, _lastNote, _kept (<=4, never locked)
    S->>S: Save workspace_tabs, update markers, history snapshot (left)
    S->>E: Emit AutomationEvent.noteOpened + _scanDates(id) after ready
```

### Major Non-Editor, Non-Hub Screens
- **Shell Views:** `DashboardView`, `FolderView`, `SearchView`, `CalendarView` (+ `week_view`, `timetable_screen`, `caldav_settings_screen`), `LearningHub`, `GraphView`, `AutomationsView`, `ExtensionsPage`, `TrashView`, `SettingsScreen` (7 tabs: General, Tools and writing, Keyboard, AI and models, Extensions, Sync and sharing, Data — plus 26 dedicated settings sub-screens).
- **Content/Study Flows:** `AssistantPanel`, `CoachPanel`, `CommandPalette`, `IntroScreen`, `FirstWinScreen`, `FlashcardView`, `CardBrowser`, `CardEditor`, `QuizEditor`/`QuizRunner`, `MockExamScreen`, `OralExamScreen`, `StudyPlanScreen`/`Detail`, `StudySessionScreen`, `RemindersScreen`, `ReviewView`, `ScanScreen`, `ReplayScreen`, `PresentationView`, `PrintPreview`, `OcclusionEditor`, `HistoryPanel`, `AudioPanel`, `JobDesk`, `McpApproval`.

---

## 2. Cross-Platform Native Channels & Web Storage Architecture

```mermaid
flowchart LR
    DART["Flutter / Dart Layer"]
    DART -->|"notation/fastink"| FI["Android FastInk.kt (OpenGL ES 2.0)\niOS FastInk.swift (Metal)"]
    DART -->|"notation/display"| DI["Android MainActivity.kt\n(highRefresh + battery cutoff)"]
    DART -->|"notation/device"| DV["Android/iOS budget + RAM"]
    DART -->|"notation/widgets"| WG["Android HomeWidgets.kt\niOS App Group UserDefaults"]
    DART -->|"notation/pencil"| PN["iOS PencilInteraction.swift\n(doubleTap / squeeze)"]
    DART -->|"notation/window"| WN["Linux my_application.cc (hide)"]
    DART -->|"Web IOOverrides"| WEB["MemoryFileSystem -> OPFS (OpfsFileStore)\nMigratingWebFileStore / IndexedDB fallback\nsqflite_common_ffi_web + sqlite3.wasm\npdfium_sync.js + ort-wasm-simd-threaded"]
```

### Android (`android/`)
- **Config (`build.gradle.kts`):** `io.github.nfa04.notation`, Java 17, `coreLibraryDesugaring`, `jniLibs.useLegacyPackaging = true` (required for QNN Hexagon DSP `.so` loading), ProGuard + resource shrinking, `android:allowBackup="false"`. Optional vendor libs: `libcdsprpc.so`, `libOpenCL.so`.
- **`MainActivity.kt` (`FlutterFragmentActivity`):** Forwards every `MotionEvent` non-destructively to `fastInk.watch(ev)`, converts `ACTION_SEND` into `notation://capture?...` (copies stream to `cacheDir/shared/`), hosts channels `notation/display`, `notation/fastink`, `notation/widgets`, `notation/device`.
- **`FastInk.kt`:** `GLFrontBufferedRenderer` + `MotionEventPredictor`, capsule-SDF shader, clears after 3 `Choreographer` frames on `end(line)`.
- **`HomeWidgets.kt`:** `ButtonsWidget`, `ActionsWidget` (`TasksService` `RemoteViewsFactory`), `NewNoteTile` (`TileService`), `SharedPreferences("notation_home_widgets")`.
- **F-Droid (`fdroid/io.github.nfa04.notation.yml`):** Uses `--dart-define=STORE_BUILD=true` (no Gradle product flavor) and `tool/use_sqlite_source.sh`. Offline PDFium packaging remains an unresolved blocker; draft recipe is still pinned at `0.0.2` / `versionCode: 2002` (repo is `0.3.2+10`).

### iOS / iPadOS (`ios/`)
- **Target:** `IPHONEOS_DEPLOYMENT_TARGET = 16.0`. Entitlement: `com.apple.developer.kernel.increased-memory-limit = true` (App Group intentionally not yet added).
- **`AppDelegate.swift` & `NotationWindow`:** Overrides `sendEvent(_:)` for non-destructive `fastInk.watch()`, hosts `notation/fastink`, `notation/pencil`, `notation/widgets`, `notation/device`.
- **`FastInk.swift`:** Metal (`MTLRenderPipelineState`), triple-buffered vertices, coalesced + predicted Apple Pencil touches, `CADisplayLink` waits 3 refreshes before clearing.
- **`PencilInteraction.swift`:** `UIPencilInteractionDelegate` for `doubleTap` (iOS 16+) and `squeeze` (Pencil Pro, iOS 17.5+) with 50 ms dedupe.
- **`ios/NotationWidgets/`:** SwiftUI WidgetKit extension (5 locales, small/medium) exists on disk but is **not yet added to `Runner.xcodeproj`**. No Share Extension exists on iOS.
- **AltStore:** Release workflow emits unsigned `.ipa` + `altstore.json`.

### Linux (`linux/`), macOS (`macos/`) & Windows (`windows/`)
- **Linux:** `CMakeLists.txt` (`$ORIGIN/lib` RPATH, `-Wall -Werror`, dereferences symlinked native libs like `libonnxruntime.so.1.28.3`); `my_application.cc` (`GtkApplication` single-instance, `GtkHeaderBar` on Wayland/GNOME, `notation/window` hide). Flatpak on `org.gnome.Platform//50` builds `zenity 4.2.2`. Flathub offline template uses `flatpak-flutter` (note: template pins `tag: v0.0.1` / ORT `1.28.0` while `flathub/README.md` cites ORT `1.28.3`).
- **macOS:** `MACOSX_DEPLOYMENT_TARGET = 14.0`, thin `FlutterAppDelegate` / `NSWindow`, App Sandbox (`audio-input`, `network.client/server`, `files.user-selected.read-write`). No custom native channels or FastInk.
- **Windows:** C++17 `/W4 /WX`, Win32 runner, Inno Setup 6 installer (`windows/installer/notation.iss`, per-user default, `/DArch=x64` or `arm64`, optional `vc_redist.<arch>.exe`, registers `notation://`). Loads bundled Mozilla CA roots (`assets/certs/ca-bundle.pem`) at runtime via `lib/net/extra_roots.dart`. Dynamic DirectML GPU packs (x64 only) load via `LoadLibraryExW` + `ORT_API_MANUAL_INIT` from `%LOCALAPPDATA%\flutter_onnxruntime\library` (or `FLUTTER_ONNXRUNTIME_LIBRARY`), dynamically resolving `OrtSessionOptionsAppendExecutionProvider_DML` in `packages/flutter_onnxruntime/windows/src/ort_runtime.{h,cc}`.

### Web (`lib/web/`, `web/`)

```mermaid
flowchart TD
    IO["IOOverrides.global + PathProviderPlatform"] --> MFS["LazyFileSystem over MemoryFileSystem (lazy_file_system.dart)"]
    MFS --> DT["WebFileDirtyTracker (2s, visibilitychange, pagehide)"]
    MFS --> LAZY["Content loaded when wanted: user files with OPFS, model weights always"]
    DT --> MIG["MigratingWebFileStore (web_storage_backend.dart)"]
    LAZY --> MIG
    MIG -->|"primary (if createWritable probe succeeds)"| OPFS["OpfsFileStore (opfs_store_web.dart)\nOPFS notation-files/ (atomic createWritable)"]
    MIG -->|"legacy / fallback"| IDB["IndexedDbFileBackend\n(AtomicChunkStore, IndexedDB notation-files)"]
    TMP["wipeEndedTemporarySession (temporary_session_web.dart)"] --> WIPE["OpfsFileStore.wipeAll() + IndexedDB + local/sessionStorage"]
```

- **Storage Backends (`lib/web/web_storage_backend.dart`, `opfs_store_web.dart`, `web_files_web.dart`):**
  - `WebFileBackend` defines `backendName`, `read`, `write`, `delete`, `listKeys`, and `clearAll`; `normalizeWebStoragePath` canonicalizes paths and rejects `..` traversal.
  - `OpfsFileStore.tryOpen()` opens `navigator.storage.getDirectory()` -> `notation-files/` and verifies `createWritable()` using a `.probe` file so browsers without writable OPFS (e.g., older Safari or restricted private mode) degrade cleanly to IndexedDB. A store that has files in it is opened without that write, so a full disk does not hide them. Files are written directly with atomic `createWritable()` commits and aborted on error (zero 32 MB chunking). Exposes `listKeys()`, `size()`, `delete()`, `clearAll()`, and static `OpfsFileStore.wipeAll()`.
  - `MigratingWebFileStore` runs an idempotent, crash-safe first-open migration from legacy IndexedDB (`notation-files` / `AtomicChunkStore`) into OPFS: each legacy file is written to OPFS, checked by its size, and deleted from IndexedDB only after that. Existing OPFS entries are preserved on resume, except empty ones: OPFS makes a file before its bytes are committed, so an empty one may be a copy that was cut off. What was not moved is still read from IndexedDB, and model weights stay there until they are downloaded anew (moving them would read hundreds of MB at the start).
  - **`LazyFileSystem` (`lazy_file_system.dart`)** wraps the `MemoryFileSystem` that `IOOverrides.global` hands to all `dart:io` code. With OPFS, the restore before the first frame asks only for names and sizes (`_restore`, 16 at a time); a file's content is fetched when it is first wanted. With the IndexedDB fallback user files are read at the start as before (IndexedDB cannot tell a size without reading); model weights (`/support/models/.*\.(onnx|onnx_data(_\d+)?|ort|bin)$`) are lazy with either.
  - *Not loaded is never empty or gone.* `length`, `stat` and listings answer from the size. Asynchronous reads, `copy`, `rename`, append and `open` load first. A synchronous content read of a file that is not loaded throws `ContentNotLoadedError` (an `Error`, not a `FileSystemException`, so no `on FileSystemException` takes it for a missing file), records it and starts the load. What the store returns must have the announced size, else the same error.
  - *Synchronous reads* are listed with their reason in `test/web_sync_reads_test.dart`. An open note holds its pictures loaded (`holdWebFiles`).
  - *Memory:* `trim` keeps loaded files within 150 MB, dropping the ones used longest ago, and only those whose current content the store has (`WebFileDirtyTracker` signature), never one being read, held, or ever opened with a handle.
  - `WebFileDirtyTracker` flushes dirty and deleted paths every 2 s and on `visibilitychange` and `pagehide`. Tabs tell each other over `BroadcastChannel('notation-files')`: a file replaced elsewhere gets its new size here and stays unloaded; until that message arrives, loading it fails (other size, or not in the store). A temporary session is wiped as before; nothing new is stored.
  - Still in memory as a whole in a browser: a backup zip being written or read, and what an export builds. `webStorageBackendName` is `'opfs'` or `'indexeddb'` on web, `'disk'` in `web_files_io.dart`.
- **SQLite (`database_factory_web.dart`):** `sqflite_common_ffi_web` fallback chain (`WebWorker` -> `BasicWebWorker` -> `NoWebWorker`) with `web/sqlite3.wasm` + `web/sqflite_sw.js`.
- **PDFium (`web/pdfium_sync.js`):** Evaluates pdfrx's worker script inside `new Function(...)` to run PDFium WASM synchronously on the main thread.
- **ONNX Runtime (`web/ort/`, `web/index.html`):** Self-hosted `ort-wasm-simd-threaded` (+ `.jsep` WebGPU). Uses `cores/2` threads when `crossOriginIsolated` (else 1). Zero-copy `window.__ortBytes` shelf (`handOverBytes` / `forgetBytes`).
- **Headers (`web/.htaccess`):** COOP `same-origin`, COEP `credentialless` (enables `SharedArrayBuffer` on Chromium/Firefox; Safari falls back to single-threaded), CSP (`'wasm-unsafe-eval'`), `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, self-hosted `web/fallback_fonts/`.
- **Ephemeral Sessions (`temporary_session_web.dart`):** `localStorage['notation_temporary_session']` + `sessionStorage['notation_temporary_alive']` ensure closed temporary tabs call `OpfsFileStore.wipeAll()`, delete all IndexedDB databases, and clear `localStorage`/`sessionStorage` on next load.

---

## See Also
- [01 — Bootstrap, Core, DI & Navigation](01-bootstrap-core-di.md)
- [04 — Canvas, Editors & Markdown](04-canvas-editors-and-markdown.md)
- [12 — Tooling, Testing & CI/CD](12-tooling-testing-and-ci.md)
