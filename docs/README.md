# Notation Documentation

This is the master index for Notation's engineering, architecture, protocol, AI, and user documentation.

---

## Architecture & Internals Reference (with UML Diagrams)

Start with the [System Architecture Overview](architecture.md), then dive into any of the subsystem volumes. The [inventory](architecture/inventory.md) (generated, checked by CI) lists the tables, triggers, MCP tools, extension permissions, automation events and actions, directories and workflows.

| Volume | Covers |
| --- | --- |
| [01 — Bootstrap, Core, DI & Navigation](architecture/01-bootstrap-core-di.md) | 6-phase startup, `AppServices` (6 bundles), `AppScope`, `NavigationRequests`, `core/`, `events/`, `jobs/`, `features/`, theme pipeline, `l10n/`, `shortcuts/`, layer rules |
| [02 — Data Schema, Repositories & Storage](architecture/02-data-schema-and-storage.md) | SQLite schema (ER diagrams), repositories, optimistic concurrency, `RepoChanges`/`LiveQuery`, `.notation` format, `ContentStore`, `FileGc`, backups, `NoteHistory`, `packages/notation_content/` |
| [03 — Security, Locking & Isolation](architecture/03-security-and-locking.md) | Argon2id/PBKDF2 + AES-256-GCM envelope encryption, `SealedLock` formats, `NoteLockService`, `purgeContent`, `OpenNotesCopy`, `LockedStudy`, `HiddenText`, cross-cutting threat matrix |
| [04 — Canvas, Editors & Markdown](architecture/04-canvas-editors-and-markdown.md) | Pure-Dart models, brushes & `.strokedesc`, painting & native `FastInk`, `FixedPageNoteEditor`, `BlockEditor`, Markdown AST, embeds, diagrams, spelling |
| [05 — PDF Engine, `pdf_overlay`, Import & Export](architecture/05-pdf-overlay-import-export.md) | Multi-PDF `NotePdfs`, `PageJobs`, `PdfTextLayer`, PDFium direct editing & `_fileHeads`, `pdf_overlay/` incremental merger, vector/raster exports, `MarkdownMirror`, importers, citations |
| [06 — On-Device AI, ONNX Runtime, RAG & Agents](architecture/06-ai-llm-rag-and-agents.md) | Vendored `flutter_onnxruntime`, QNN/MIGraphX/CoreML/WebGPU, `WarmSession`, `TokenPicker`, `OnnxQwen`, `EmbeddingService`, `ModelMemoryCoordinator`, hybrid RAG, Agent Mode (web-taint rule), `ReadingAgent`, `web_search/` |
| [07 — Ink, Math OCR, Algebra, Scan, Speech & Audio](architecture/07-ink-math-algebra-speech-audio.md) | GLM-OCR + dictionary re-pick + on-device LoRA training, clustering & caching, TexTeller 3.0 / Pix2Text-MFR, `Expr` AST & step checker, lab fits, camera scan, Whisper, `LectureRecorder`, `pure_audio/` |
| [08 — Knowledge Graph, Study Plans & Coach](architecture/08-knowledge-graph-study-mastery.md) | Facts/concepts/Leiden/layout/edit overlay, FSRS-6 flashcards & image occlusion, Anki `.apkg`, mastery index, courses/exams/plans, weekly review, Coach mode, 4 routines, Learning Hub |
| [09 — Device Sync, Collab, Cloud & Calendar](architecture/09-sync-collab-cloud-calendar.md) | `DeviceSyncService` (6 parts, 5-step `SyncSession`, `NoteMerge`), 6 cloud backends & shared audio layout, `CollabSession` (12 parts + `BlindLink`, `Replica`, RGA `TextCrdt`, `WetInk`), signaling, Notation Server, native sharing, calendars & reminders |
| [10 — Automations, Extensions, MCP & Capture](architecture/10-automations-extensions-mcp-capture.md) | `AutomationService` (Zone undo, 5 queues, 8 action groups), QuickJS isolated extensions (manifest v2, Ed25519 store v2, bundled ones), MCP HTTP/stdio server, quick capture & `notation://` routing |
| [11 — UI Shell & 6-Platform Internals](architecture/11-ui-shell-and-platforms.md) | `MainShellNavigation`, responsive tabs & split panes, `Paper` widgets, Android (`FastInk.kt`, `HomeWidgets.kt`), iOS (`FastInk.swift`, `PencilInteraction.swift`, `NotationWidgets`), Linux, macOS, Windows, Web (IndexedDB, `pdfium_sync.js`, ORT WASM) |
| [12 — Tooling, Testing & CI/CD](architecture/12-tooling-testing-and-ci.md) | Complete `tool/` catalog, `profile_app.dart`, >6,000 tests & invariant guards, the GitHub Actions workflows, Fastlane, F-Droid & Flathub status |

## Why, and what must hold
- [decisions/](decisions/README.md) — Decision records: context, decision, alternatives, consequences
- [threat-model.md](threat-model.md) — Who might attack, what they reach, what answers it
- [budgets.md](budgets.md) — Start, pen latency, save time and memory: what is measured and what is to be decided

---

## User & Feature Guides
- [features.md](features.md) — Feature-by-feature user guide
- [install.md](install.md) — Installing on Windows, macOS, Linux, Android, iOS (AltStore), and self-hosting Web
- [glossary.md](glossary.md) — Wording glossary and the delete rule
- [privacy.md](privacy.md) — Privacy policy and what leaves your device
- [ios-widget.md](ios-widget.md) — Home-screen widget setup (iOS WidgetKit / Android)
- [google-drive-setup.md](google-drive-setup.md) — Registering your own Google Drive OAuth client
- [nextcloud-on-the-web.md](nextcloud-on-the-web.md) — Configuring Nextcloud CORS for the web app
- [web_landing_redirect.md](web_landing_redirect.md) — Redirecting signed-in visitors from the landing page

---

## Protocols, Formats & APIs
- [extensions.md](extensions.md) & [notation.d.ts](notation.d.ts) — Extension & automation API (bundled as an app asset)
- [mcp.md](mcp.md) — Model Context Protocol server guide
- [profile-sync.md](profile-sync.md) — Account-free profile sync design and security analysis
- [native-sharing.md](native-sharing.md) — Native cloud sharing (Nextcloud, OneDrive, Dropbox, Notation Server)
- [notation-server-sign-in.md](notation-server-sign-in.md) — Notation Server keys and wire format
- [strokedesc.md](strokedesc.md) — Designed brushes and the `.strokedesc` file format

---

## AI, ML & Benchmarks
- [ai-state.md](ai-state.md) — Current state of on-device AI and hardware acceleration
- [benchmarks.md](benchmarks.md) — Handwriting OCR, LoRA adapter, and formula reader benchmarks
- [gpu-runtime-packs.md](gpu-runtime-packs.md) — Linux GPU ONNX Runtime packs (CUDA, MIGraphX, OpenVINO)
- [model-downloads.md](model-downloads.md) — Model download locations, checksums, and pinning policy
- [graph-architecture.md](graph-architecture.md) — Knowledge graph design notes
- [mastery.md](mastery.md) — Mastery scoring, recall, plans, and guided sessions

---

## Development, Testing & Releasing
- [development.md](development.md) — Building, testing, profiling, and CI overview
- [releasing.md](releasing.md) — Cutting releases, secrets, store packaging, F-Droid & Flathub
- [translating.md](translating.md) — Translating Notation into new languages
- [walkthroughs/fast-ink-android.md](walkthroughs/fast-ink-android.md) · [fast-ink-ios.md](walkthroughs/fast-ink-ios.md) · [ipad-testflight.md](walkthroughs/ipad-testflight.md)
