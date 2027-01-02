# Architecture Overview

Notation is a single Flutter codebase targeting **Linux, Windows, macOS, Android, iOS/iPadOS, and Web**, backed by pure-Dart core packages and native acceleration/low-latency bridges. Nothing in `lib/` assumes a platform without checking (`Platform.*`, `kIsWeb`) or sitting behind an injectable interface.

For deep subsystem internals, exact wire formats, SQLite schema, class hierarchies, sequence diagrams, and state machines, see the **12-volume reference under [`docs/architecture/`](architecture/01-bootstrap-core-di.md)** (indexed in [docs/README.md](README.md)). Lists and counts that the code gives by itself (tables, triggers, MCP tools, extension permissions, automation events and actions, `lib/` directories, workflows) are in the generated [inventory](architecture/inventory.md).

---

## 1. Layer Architecture & Enforced Boundaries

```mermaid
flowchart TD
    SC["screens/ (UI & MainShellNavigation)"] --> SV["Services (ai/, sync/, devicesync/, collab/, cloudsync/, nativeshare/, automations/, mcp/, lock/, review/, transcript/, graph/, ...)"]
    SC --> UI["export/, widgets/, editor/, margin/, block_editor/"]
    SV --> DT["data/ (Repositories, SQLite)"]
    UI --> DT
    DT --> CO["core/ (HLC, FSRS-6, LockKdf, PageMoves)"]
    NC["packages/notation_content/ (Pure Dart, zero Flutter/dart:ui)"]
    CO -.re-exports.-> NC
    DT -.re-exports.-> NC
    SV -.re-exports.-> NC
```

Automated guards enforce these rules on every push:
- **`test/layer_imports_test.dart`:** `core/` and `data/` import no service/UI layer; `export/`, `widgets/`, `editor/`, and `margin/` import no `screens/`. Current exception list (`_still`): **empty**.
- **The allow list `test/layer_edges.txt`** (same test): every directory-to-directory import there is today. It only gets shorter, and the largest import cycle must not grow; see [volume 01](architecture/01-bootstrap-core-di.md#testlayer_imports_testdart).
- **`test/core_imports_test.dart`:** Verifies (1) the transitive closure of **23 headless note-content entry files** (`lib/collab/` + `packages/notation_content/lib/data/file_digest.dart`, `note_file.dart`) never reaches Flutter UI libraries, `screens/`, `widgets/`, `editor/`, `block_editor/`, `spelling/`, or `l10n/`, and (2) `packages/notation_content/lib` contains zero `package:flutter` or `dart:ui` imports (outside its 2 thin shim files).
- **`test/paper_look_rules_test.dart`:** Enforces the flat, hairline-ruled **Paper Look** (`DESIGN.md`: `Inter`, `Symbols.*` weight 300, no `Icons.*`, no splash).

---

## 2. Startup & Dependency Injection Summary

`AppServices` is a **service locator** ([record 0014](decisions/0014-app-services-is-a-service-locator.md)); there is no Riverpod/provider. Services are constructed in `lib/bootstrap/` (`platform_init.dart`, `storage_init.dart`, `service_wiring.dart`, `modules/`) invoked from `lib/main.dart`, grouped into **6 immutable bundles** inside `AppServices` (`lib/app/app_services.dart`), and provided via `AppScope` (an `InheritedWidget`). App-level singletons (`UserActivity`, `GraphService`, `MasteryService`, `StudentContextSource`, `NoteKnowledge`) are lifted onto `AppServices` as optional fields so `MainShellNavigation` reuses them across rebuilds (falling back to shell-owned instances only in widget tests that omit them). Cross-boundary window calls flow through `NavigationRequests` (`lib/navigation/navigation_requests.dart`), attached by `MainShellNavigation` (`attachShell` / `detachShell`).

```mermaid
sequenceDiagram
    participant M as "main() / _start()"
    participant DB as "SQLite + ContentStore"
    participant W1 as "Wave 1 (settings)"
    participant W2 as "Wave 2 (services)"
    participant UI as "First Frame"
    participant L as "startLate()"

    M->>DB: Platform init, ErrorLog, open DB, scrub backup
    M->>W1: Parallel language, weekday, ONNX flags, locks.startup
    M->>W2: Construct graph -> parallel loads (_withKeystore isolated)
    W2->>UI: Start EventBus sources + background workers -> runApp()
    UI->>L: Post-frame: citations, courses, focus, timetable, planner, mirror, reminders, collab/cloud/sync/nativeShares, NetworkWatch
```

See [01 — Bootstrap, Core, DI & Navigation](architecture/01-bootstrap-core-di.md) for the complete sequence, all `AppServices` fields, `NavigationRequests` side channels, 4-stage theme pipeline (`Material 3 -> paperLook -> iosLook -> accessibility`), and deliberate globals registry.

---

## 3. Complete Repository Map

### Internal Packages & Top-Level Directories
| Path | Role |
| --- | --- |
| `packages/notation_content/` | Pure-Dart shared core: note model, `.notation` codec (`UNST` v6), `Replica`, `TextCrdt`, `WetInk`, `CollabSession`, 3-way merge, `safe_zip`/`safe_names`, `SecureBox`. Powers headless live-session hosting. |
| `packages/jsf/` | Vendored jsf 1.2.1 (QuickJS for extensions); only its Windows build differs: arm64 is compiled from source with llvm-mingw. |
| `packages/flutter_onnxruntime/` | Vendored ORT 1.28.0 override adding Linux dynamic runtime packs (`dlopen`), Windows dynamic DirectML runtime packs (`LoadLibraryExW` + `ORT_API_MANUAL_INIT`), `ScopedCLocale`, `lowPriority`/`ownThread` workers, Android arm64 QNN, and extended `OrtSessionOptions`. |
| `pdf_overlay/` | Pure-Dart zero-rasterization PDF incremental-update merger, strict xref/ObjStm reader, AcroForm reader/appearance generator/flattener, comment/link annotations. |
| `pure_audio/` | Pure-Dart media demuxer (MP4/MKV/Ogg/WAV/FLAC) & decoder (AAC/MP3/Opus/Vorbis) with zero native code or ffmpeg. |
| `extensions/` | 10 bundled v1.0.0 extensions + prebuilt `dist/` zips + `index.json`. |
| `tool/` | Benchmarks, profiler (`profile_app.dart`), model converters/pinning, GPU pack builder, signaling server, MCP stdio bridge, cross-version sync runner, web probes. |
| `android/`, `ios/`, `linux/`, `macos/`, `windows/`, `web/` | Platform runners, native `FastInk` (OpenGL ES / Metal), widgets, installers, Flatpak/F-Droid/Flathub, Web virtual FS / OPFS (`OpfsFileStore`) + IndexedDB fallback / `pdfium_sync.js` / ORT WASM. |

### `lib/` Subdirectories by Volume
| Domain | Directories |
| --- | --- |
| **Core & App Infra** (Vol. 01) | `bootstrap/`, `core/`, `events/`, `features/`, `jobs/`, `l10n/`, `legal/`, `net/`, `profile/`, `shortcuts/`, `style/`, `util/` |
| **Data & Security** (Vol. 02–03) | `data/`, `history/`, `images/`, `lock/`, `previews/`, `properties/`, `search/`, `tags/`, `templates/` |
| **Canvas, Editors & Markdown** (Vol. 04) | `block_editor/`, `diagram/`, `editor/`, `margin/`, `markdown/`, `models/`, `outline/`, `painters/`, `palette/`, `replay/`, `spelling/` |
| **PDF, Import, Export & Citations** (Vol. 05) | `citations/`, `export/`, `import/`, `pdf/` |
| **AI, LLM & Web Search** (Vol. 06) | `ai/`, `llm/`, `web_search/` |
| **Ink, Math, Scan, Speech & Audio** (Vol. 07) | `algebra/`, `audio/`, `ink/`, `scan/`, `speech/`, `transcript/` |
| **Graph, Study & Coach** (Vol. 08) | `coach/`, `graph/`, `review/` |
| **Sync, Collab, Cloud & Calendar** (Vol. 09) | `cloudsync/`, `collab/`, `devicesync/`, `nativeshare/`, `reminders/`, `sync/` |
| **Extensibility & Capture** (Vol. 10) | `automations/`, `capture/`, `extensions/`, `mcp/` |
| **UI Shell & Web** (Vol. 11) | `home_widgets/`, `screens/`, `web/`, `widgets/` |

---

## 4. Cross-Subsystem Invariants

1. **Version & content move together (`notes.hlc`):** Writing `updated_at` advances `hlc` via trigger (with 10-bit random jitter on `notes`) unless `hlc` changes in the same statement. Sync and restore always write content and `hlc` together.
2. **Deletions win up to their tombstone time:** `sync_tombstones` wins over older versions; emptying trash keeps the throw-away timestamp; restoring advances `hlc` past it.
3. **Locked notes never leak plaintext:** Open locked notes stay in SQLite transiently; the whole-library backup reads through `OpenNotesCopy` (`VACUUM INTO` scrubbed copy), and sync sends a locked note as its sealed lock only. Every connection deletes with `PRAGMA secure_delete = ON`; sealing runs `LockRepository.purgeContent`, full FTS5 `rebuild`, file zero-wiping, and `WAL TRUNCATE`. Any new table containing note data must be added to `purgeContent` / `LockedStudy` / `HiddenText`.
4. **Open editors own their notes:** Sync skips `SyncLibrary.busy`; MCP edits go through `AgentEditable`. Offline/background writers pass `expectedUpdatedAt` to `saveNote` and handle conflicts without overwriting concurrent edits.
5. **Post-commit reactive hub:** A write says what it changed inside `db.write((txn, changes) ...)` / `db.writeRow(...)` (`lib/data/repo_write.dart`), which tells `RepoChanges.shared` **after** the commit and nothing after a rollback. The places that still tell by hand are listed in `test/announce_guard_test.dart`, a list that only gets shorter. Lists consume `LiveQuery` (150 ms debounced, serialized).
6. **Untrusted input boundaries:** External paths pass `safe_names.dart`; ZIPs pass `safe_zip.dart` (dual declared + streamed caps); network fetches use DNS-pinned SSRF guards (`public_host.dart`, `pinned_connection.dart`).
7. **Folder cycles & file GC:** `NoteRepository.cutFolderCircles()` runs after sync imports; every disk path stored in a new DB column must be registered in `FileGc`.
8. **Hub-and-parts pattern:** Large services (`CollabSession`, `DeviceSyncService`, `AutomationService`) are thin hubs delegating to single-responsibility parts via narrow interfaces (`SessionHub`, `SyncHub`, `AutomationHub`).
9. **Performance discipline:** Widget keys identify *what*, not *offset*; long lists use slivers (no `shrinkWrap`); native `Picture`, `ui.Image`, and `TextPainter` handles are disposed explicitly. Measure with `tool/profile_app.dart` in AOT profile mode.

---

## 5. Deep-Dive Reference Volumes

| Vol | Document | Key Diagrams Inside |
| --- | --- | --- |
| 01 | [Bootstrap, Core, DI & Navigation](architecture/01-bootstrap-core-di.md) | Startup sequence, `AppServices` class diagram, theme pipeline, layer boundaries |
| 02 | [Data Schema, Repositories & Storage](architecture/02-data-schema-and-storage.md) | 3 ER diagrams, repository class diagram, save conflict & `LiveQuery` sequences |
| 03 | [Security, Locking & Isolation](architecture/03-security-and-locking.md) | Envelope encryption flowchart, lock state machine, seal/purge & `OpenNotesCopy` sequences |
| 04 | [Canvas, Editors & Markdown](architecture/04-canvas-editors-and-markdown.md) | Model & editor class diagrams, paint/FastInk pipeline, tool state machine, `BlockEditor` & FastInk sequences |
| 05 | [PDF Engine, `pdf_overlay`, Import & Export](architecture/05-pdf-overlay-import-export.md) | Multi-PDF class diagram, `PageJobs` state machine, PDF edit/undo & export sequences, `pdf_overlay` flowchart |
| 06 | [On-Device AI, ONNX Runtime, RAG & Agents](architecture/06-ai-llm-rag-and-agents.md) | AI/ONNX class diagram, `WarmSession` state machine, hybrid RAG & Agent web-taint sequences |
| 07 | [Ink, Math OCR, Algebra, Scan, Speech & Audio](architecture/07-ink-math-algebra-speech-audio.md) | GLM-OCR/LoRA flowchart, `InkPrefetcher` sequence, `Expr` AST class diagram, `pure_audio`/Whisper sequence |
| 08 | [Knowledge Graph, Study Plans & Coach](architecture/08-knowledge-graph-study-mastery.md) | Graph pipeline flowchart, graph/edit class diagram, mastery/scheduling sequence, `Coach`/`FocusTimer` states |
| 09 | [Device Sync, Collab, Cloud & Calendar](architecture/09-sync-collab-cloud-calendar.md) | Sync & Collab class diagrams, 5-step sync & live collab sequences, rotation/session states, cloud layout |
| 10 | [Automations, Extensions, MCP & Capture](architecture/10-automations-extensions-mcp-capture.md) | Automations class diagram, QuickJS isolate RPC & MCP sequences, `notation://` routing flowchart |
| 11 | [UI Shell & 6-Platform Internals](architecture/11-ui-shell-and-platforms.md) | Responsive workspace flowchart, tab transition sequence, native MethodChannel & Web storage diagram |
| 12 | [Tooling, Testing & CI/CD](architecture/12-tooling-testing-and-ci.md) | CI/CD pipeline flowchart, test suite & invariant guard matrix |

---

## 6. Adding a Feature: Checklist

1. Put logic in a service or pure function with external dependencies behind an interface.
2. If persisting data: add a migration step and bump `schemaVersion` in `lib/data/database_schema.dart`; update `LockRepository.purgeContent` / `OpenNotesCopy` if it holds note content, and `FileGc` if it references disk files.
3. If traveling with a note: add a field to `manifest.json` (`note_file.dart` / `note_file_service.dart`), keeping old files readable.
4. Wire the service in `lib/main.dart`, place it in the fitting `AppServices` bundle (nullable with flat getter), and consume via `AppScope.of(context)`.
5. Add user-facing text in English using `tr(...)` / `lib/l10n/text.dart`, add entries in `lib/l10n/arb/app_{en,de,fr,es,it}.arb`, and run `dart run tool/l10n_gen.dart`.
6. Follow `DESIGN.md` (Paper Look, `Symbols.*` weight 300, `.adaptive` controls, `PlatformAlertDialog`).
7. Write unit/widget tests, keep `layer_imports_test.dart` and `core_imports_test.dart` green, and **fix what the change made wrong in `docs/` and its Mermaid diagrams**, and regenerate the [inventory](architecture/inventory.md) (see [AGENTS.md](../AGENTS.md)).
