# Agent Instructions (Notation)

This file is the single source of truth for **all** automated agents working in this repository (Antigravity, Claude Code, Codex, Cursor, Windsurf, GitHub Copilot, and others).

---

## 1. Mandatory Rule: Keep Documentation Updated on Every Change

Whenever you change code, schema, protocols, APIs, UI architecture, platform integrations, tooling, or CI workflows, check the documentation that covers it (table below) and fix, **in the same change / PR**, whatever your change made wrong or incomplete.

- **Keep explanations current:** what a part is for, how its pieces work together, what must stay true, what was chosen and why. A diagram or sentence your change made false must be changed.
- **Leave inventories to the generator.** Do not add lists or counts of tables, triggers, MCP tools, extension permissions, automation events or actions, `lib/` directories, editor parts or workflows by hand: they are in the generated [docs/architecture/inventory.md](docs/architecture/inventory.md). After changing any of them run `dart tool/docs_inventory.dart` (CI fails when the page is out of date).
- Not every change needs new text. A new class, method or setting is worth a mention when a reader needs it to understand the design, not because it exists.
- A choice with real alternatives, or one that later work must not undo by accident, gets a [decision record](docs/decisions/README.md).
- A change to wire formats, file formats or a public API (extensions, MCP, automations) is documented with its exact names.
- User-visible behaviour belongs in [docs/features.md](docs/features.md).
- Never delete or rename existing files under `docs/` without updating all references (notably `docs/extensions.md`, which is bundled as a Flutter asset in `pubspec.yaml` and tested by `test/extensions/extension_ui_test.dart` & `test/extensions/magic_extension_test.dart`, and `docs/notation.d.ts`).
- Keep all Mermaid diagrams GitHub-compatible (`flowchart`, `sequenceDiagram`, `classDiagram`, `stateDiagram-v2`, `erDiagram`): quote labels containing parentheses, brackets, slashes, colons, `<`, `>`, or commas, and do **not** put HTML tags (`<br/>`, `<b>`, etc.) inside labels.

### Code Path -> Documentation Mapping

| If you modify... | Update... |
| --- | --- |
| `lib/main.dart`, `lib/bootstrap/`, `lib/app_services.dart`, `lib/app_version.dart`, `lib/navigation_requests.dart`, `lib/core/`, `lib/events/`, `lib/features/`, `lib/jobs/`, `lib/l10n/`, `lib/legal/`, `lib/net/`, `lib/profile/`, `lib/shortcuts/`, `lib/style/`, `lib/util/` | [docs/architecture/01-bootstrap-core-di.md](docs/architecture/01-bootstrap-core-di.md) (and [docs/architecture.md](docs/architecture.md) if bundles, layers, or globals change) |
| `lib/data/`, `lib/history/`, `lib/images/`, `lib/previews/`, `lib/properties/`, `lib/search/`, `lib/tags/`, `lib/templates/`, `lib/export/library_backup.dart`, `lib/export/backup_seal.dart`, `packages/notation_content/` | [docs/architecture/02-data-schema-and-storage.md](docs/architecture/02-data-schema-and-storage.md) (update ER diagrams & migration milestones on any `database_schema.dart` change) |
| `lib/core/lock_crypto.dart`, `lib/lock/`, `lib/data/lock_repository.dart`, `lib/data/open_notes_copy.dart`, `lib/data/locked_study.dart`, `lib/data/hidden_text.dart`, `lib/data/locked_graphs.dart`, `lib/devicesync/sealed_lock.dart` | [docs/architecture/03-security-and-locking.md](docs/architecture/03-security-and-locking.md) and [docs/privacy.md](docs/privacy.md) |
| `lib/models/`, `lib/painters/`, `lib/editor/`, `lib/block_editor/`, `lib/markdown/`, `lib/outline/`, `lib/margin/`, `lib/diagram/`, `lib/palette/`, `lib/replay/`, `lib/spelling/`, `lib/screens/fixed_page_note_editor.dart`, `lib/screens/editor_*.dart`, `lib/screens/editor/` | [docs/architecture/04-canvas-editors-and-markdown.md](docs/architecture/04-canvas-editors-and-markdown.md) (and [docs/strokedesc.md](docs/strokedesc.md) if brush format changes) |
| `lib/pdf/`, `pdf_overlay/`, `lib/export/`, `lib/import/`, `lib/citations/` | [docs/architecture/05-pdf-overlay-import-export.md](docs/architecture/05-pdf-overlay-import-export.md) |
| `lib/ai/`, `lib/llm/`, `lib/web_search/`, `packages/flutter_onnxruntime/`, `assets/onnx/`, `assets/diagnostics/` | [docs/architecture/06-ai-llm-rag-and-agents.md](docs/architecture/06-ai-llm-rag-and-agents.md), [docs/ai-state.md](docs/ai-state.md), and [docs/gpu-runtime-packs.md](docs/gpu-runtime-packs.md) / [docs/model-downloads.md](docs/model-downloads.md) as applicable |
| `lib/ink/`, `lib/algebra/`, `lib/scan/`, `lib/speech/`, `lib/audio/`, `lib/transcript/`, `pure_audio/` | [docs/architecture/07-ink-math-algebra-speech-audio.md](docs/architecture/07-ink-math-algebra-speech-audio.md) (and [docs/benchmarks.md](docs/benchmarks.md) if measurements change) |
| `lib/graph/`, `lib/review/`, `lib/coach/`, `lib/screens/learning_hub.dart`, `lib/screens/hub/`, `lib/screens/graph_*.dart` | [docs/architecture/08-knowledge-graph-study-mastery.md](docs/architecture/08-knowledge-graph-study-mastery.md), [docs/graph-architecture.md](docs/graph-architecture.md), and [docs/mastery.md](docs/mastery.md) |
| `lib/devicesync/`, `lib/collab/`, `packages/notation_content/lib/collab/`, `lib/cloudsync/`, `lib/nativeshare/`, `lib/sync/`, `lib/reminders/`, `tool/signaling/` | [docs/architecture/09-sync-collab-cloud-calendar.md](docs/architecture/09-sync-collab-cloud-calendar.md), [docs/profile-sync.md](docs/profile-sync.md), [docs/native-sharing.md](docs/native-sharing.md), and [docs/notation-server-sign-in.md](docs/notation-server-sign-in.md) |
| `lib/automations/`, `lib/extensions/`, `extensions/`, `packages/jsf/` | [docs/architecture/10-automations-extensions-mcp-capture.md](docs/architecture/10-automations-extensions-mcp-capture.md), [docs/extensions.md](docs/extensions.md), and [docs/notation.d.ts](docs/notation.d.ts) |
| `lib/mcp/`, `tool/uninotes_mcp.dart` | [docs/architecture/10-automations-extensions-mcp-capture.md](docs/architecture/10-automations-extensions-mcp-capture.md) and [docs/mcp.md](docs/mcp.md) |
| `lib/capture/` | [docs/architecture/10-automations-extensions-mcp-capture.md](docs/architecture/10-automations-extensions-mcp-capture.md) |
| `lib/screens/main_shell.dart`, `lib/widgets/`, `lib/home_widgets/`, `lib/web/`, `android/`, `ios/`, `linux/`, `macos/`, `windows/`, `web/` | [docs/architecture/11-ui-shell-and-platforms.md](docs/architecture/11-ui-shell-and-platforms.md) (and [docs/install.md](docs/install.md) / [docs/ios-widget.md](docs/ios-widget.md) if setup changes) |
| `tool/`, `test/`, `integration_test/`, `.github/workflows/`, `fastlane/`, `fdroid/`, `flathub/` | [docs/architecture/12-tooling-testing-and-ci.md](docs/architecture/12-tooling-testing-and-ci.md), [docs/development.md](docs/development.md), and [docs/releasing.md](docs/releasing.md) |
| Any user-visible feature or behavior | [docs/features.md](docs/features.md) (and [docs/privacy.md](docs/privacy.md) if anything leaves the device) |

For the full documentation index, see [docs/README.md](docs/README.md).

---

## 2. Core Repository Conventions

- **No `dart format` on existing files:** Notation uses long lines (~150 chars). Match surrounding style instead of reformatting whole files.
- **Localization:** User-facing strings are written in English using `tr(...)` / `trCount(...)` / `trPlural(...)` / `lib/l10n/text.dart`. All 5 locales live in `lib/l10n/arb/app_{en,de,fr,es,it}.arb` (configured by `tool/l10n.yaml`); regenerate `lib/l10n/generated/app_localizations*.g.dart` with `dart run tool/l10n_gen.dart` and verify with `--check`. `test/german_coverage_test.dart`, `test/l10n_languages_test.dart`, and `test/l10n_icu_test.dart` enforce coverage, ARB/ICU validity, and generated-file sync.
- **UI Design (`DESIGN.md`):** Follow the flat, hairline-ruled **Paper Look** (`lib/style/paper_look.dart`, `lib/widgets/paper.dart`), use Material Symbols (`Symbols.*` weight 300, never `Icons.*`, guarded by `test/paper_look_rules_test.dart`), `.adaptive` controls, and `PlatformAlertDialog`.
- **Layer Purity:** Respect `test/layer_imports_test.dart` (zero exceptions allowed; a new import between two directories of `lib/` also needs `dart run tool/layer_edges.dart --allow-new-edges`, so prefer moving what is shared downwards) and `test/core_imports_test.dart` (headless entry files + pure `packages/notation_content/`).
- **Privacy & Licences:** Any feature that sends data off-device must be opt-in and documented in `docs/privacy.md`. New bundled third-party files need licence text in `assets/licenses/` and an entry in `lib/legal/bundled_licenses.dart`.
- **Verification before finishing:**
  - When touching `docs/extensions.md`, `docs/notation.d.ts`, or `lib/extensions/`: run `flutter test test/extensions/extension_ui_test.dart test/extensions/magic_extension_test.dart`.
  - When touching imports or `packages/notation_content/`: run `flutter test test/layer_imports_test.dart test/core_imports_test.dart`.
  - Keep all relative links in `docs/` valid and all Mermaid blocks syntactically clean.
