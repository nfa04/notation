# 12 — Developer Tooling, Test Suite Architecture & CI/CD Pipelines

This volume catalogs Notation's developer tools (`tool/`), automated test suite and architectural guards (`test/`, `integration_test/`), the GitHub Actions workflows ([listed](inventory.md#ci-workflows) by the generator), Fastlane metadata, and packaging pipelines (F-Droid, Flathub, AltStore, Inno Setup).

**Key source locations:** `tool/`, `test/`, `integration_test/`, `.github/workflows/`, `.github/actions/android-room/`, `fastlane/`, `fdroid/`, `flathub/`.

---

## 1. Developer Tooling Catalog (`tool/`)

### Subdirectories
| Directory | Purpose |
| --- | --- |
| `tool/assistant_bench/` | Evaluates `AssistantChat` + `OpenAiProvider` across 44 questions and edits. |
| `tool/agent_e2e/` | 132 uses of the assistant (ten messages in a row, a library of 300 notes, edits beside a PDF, unclear and misspelt requests and a note with planted instructions among them) from start to end in the real editor with a live model, checked by what the note, tasks, calendar, cards and reminders are afterwards. |
| `tool/chat_focus/` | Interactive live-model follow-through harness (Groq/OpenRouter/OpenAI/Ollama/Gemini/custom). |
| `tool/concept_bench/` | Scores `ConceptExtractor`, `mergeConcepts`, and quote verification. |
| `tool/coreml_probe/` | Python probes validating CoreML `vision-gpu.onnx` execution, FP32 islands, and fixed widths (`32/64/128`). |
| `tool/cross_version/` | Orchestrates two-process sync compatibility (`test/cross_version/two_versions_sync_test.dart`) between checkouts; the copy of the test in an older one gets the addresses its files had then. |
| `tool/gpu_runtime/` | `make_pack.sh` builds Linux x86-64 GPU ORT packs (`cuda12`, `cuda13`, `migraphx`, `openvino`) with `patchelf`; `make_pack_windows.ps1` builds Windows x64 DirectML packs; both emit SHA-256 `manifest.json`. |
| `tool/handwriting_bench/` | Full OCR benchmark & GLM-OCR conversion/quantization/LoRA scripts (`glm_onnx/`, `code/`, `score.py`, `error_breakdown.py`). |
| `tool/ink_fixtures/` | Generates synthetic mixed ink pages (text, formulas, matrices, doodles) with ground truth. |
| `tool/retrieval_bench/` | Evaluates `AssistantChat` / `NoteKnowledge` retrieval over ~1,000 synthetic (incl. multi-hop) questions. |
| `tool/signaling/` | Standalone Node.js WebRTC signaling server container (`node/server.mjs`, `Dockerfile`, spec `README.md`). |
| `tool/web_probe/` | Browser diagnostics POSTing to `/result` (cloud, DB, identity, PDF edit, preview, room, seed, sync probes). |
| `tool/web_search_check/` | Manual live web-search check (never run in CI). |

### Top-Level Scripts
- **`docs_inventory.dart`:** Writes [`inventory.md`](inventory.md) from the code; `--check` fails when the page is out of date (run by CI in `analyze`).
- **`layer_edges.dart` (with `import_graph.dart`):** Rewrites the allow list `test/layer_edges.txt` of imports between the directories of `lib/`.
- **`editor_reach.dart`:** Rewrites `test/editor_reach.txt`, the private state the note editor shares with its part files and `*Host` adapters (and the fields its state class declares). `test/editor_reach_test.dart` fails when the lists grow.
- **`profile_app.dart`:** AOT profile benchmark (`PROFILE_ONLY=data,code,frames,sweep,doconly,save,export,pdfscroll,startup`; uses isolated `PROFILE_DIR`).
- **`slide_probe.dart`:** Frame-by-frame scroll/bar-slide logger.
- **`build_extensions.dart`, `ext_runner.dart`, `ext_test.dart`:** Builds checksummed `extensions/dist/` zips + `index.json` and runs extension `tests.json` suites.
- **`ci_fetch_models.py`, `ci_ios_smoke.py`, `ci_make_speech.py`:** CI helpers for pinned model downloads, iOS simulator smoke runs, and synthetic `espeak-ng` speech audio.
- **`fallback_fonts.py`:** Populates `web/fallback_fonts/` for offline Flutter Web fallback.
- **`google_drive_build.sh`:** Generates `--dart-define-from-file` JSON from `GOOGLE_DRIVE_*` env vars.
- **`install_linux_link_handler.sh`:** Registers `notation://` desktop entry on non-Flatpak Linux.
- **`make_altstore_source.py`:** Generates `altstore.json` from unsigned `.ipa` + plist metadata.
- **`make_pick_token.py`, `split_glm_vision.py`, `texteller_fix_ln_fp16.py`, `texteller_models.py`:** ONNX model conversion, quantization, and splitting utilities.
- **`gpu_runtime/make_pack.sh`, `gpu_runtime/make_pack_windows.ps1`:** Build Linux (CUDA/MIGraphX/OpenVINO) and Windows (DirectML) ONNX Runtime packs with SHA-256 `manifest.json`.
- **`pin_models.py`:** Generates `lib/llm/model_pins_data.dart` (18 Hugging Face repos with commit SHAs & SHA-256s).
- **`security_tests.sh`:** Runs `test/security/` attack tests.
- **`signaling_server.dart`, `uninotes_mcp.dart`, `translation_todo.dart`, `l10n_gen.dart`, `use_sqlite_source.sh`:** Dart signaling server, MCP stdio bridge CLI, translation gap reporter (reads ARB files), ARB/ICU code generator (`--export-arb`, generate, `--check`, configured by `tool/l10n.yaml`), and SQLite amalgamation patcher (for F-Droid/Flathub; `flathub/README.md` matches `flathub/flatpak-flutter.yml` at SQLite 3.54.0 source build and ONNX Runtime 1.28.0).

---

## 2. Test Suite Architecture & Invariant Guards

```mermaid
flowchart TD
    T["test/ (~800 files, >6,000 tests)"] --> G["Architectural & Policy Guards"]
    T --> U["Unit & Widget Tests\n(in-memory SQLite + fakes)"]
    T --> S["Security & Hostile Input\n(test/security/, hostile_input_test.dart)"]
    T --> P["Subpackage Pure-Dart Tests\n(notation_content, pdf_overlay, pure_audio)"]
    IT["integration_test/"] --> RM["Real-Model & Platform Smoke\n(LLM, Whisper, CoreML, MIGraphX, Android/iOS)"]

    G --> G1["layer_imports_test.dart (deny list and shrinking allow list)"]
    G --> G2["core_imports_test.dart (23 entries + pure pkg)"]
    G --> G3["paper_look_rules_test.dart (no Icons.*)"]
    G --> G4["german_coverage_test.dart + l10n_languages_test.dart\n(ARB schema, ICU syntax, generated sync) + l10n_icu_test.dart"]
    G --> G5["model_downloads_test.dart (SHA-256 pins)"]
    G --> G6["magic_extension_test.dart + extension_ui_test.dart\n(docs/extensions.md & docs/notation.d.ts contracts)"]
    G --> G7["wiring_ratchet_test.dart (start waves, dispose, late assignments)"]
```

- Running full suite on Linux: `LD_LIBRARY_PATH=build/linux/x64/debug/bundle/lib flutter test`.
- Signalling conformance tests (`test/collab/signaling_test.dart`) launch the Dart server automatically unless `SIGNALING_URL` is set.
- Cloud backend conformance (`test/cloudsync/backend_conformance_test.dart`): the same cases for every `CloudFolder` backend and every sharing provider's `folderAt`, against fake transports, with `FaultyAdapter` turning the account away or dropping an upload. A new backend is added to its `_backends` map.
- Migrations: `test/upgrade_from_releases_test.dart` upgrades the schema of every release; `test/migrations_frozen_test.dart` keeps the steps up to 66 unchanged.
- How the app is put together (`test/wiring_ratchet_test.dart`, read from the source of `lib/bootstrap/`): what is loaded before the first frame and in which wave after it, what is disposed, the assignments made after construction (each with its reason; none is added) and the length of `service_wiring.dart` (it only shrinks).
- Web storage is tested on VM via `test/web/opfs_storage_test.dart` (`MigratingWebFileStore`, `WebFileDirtyTracker`, path normalization) and in headless Chrome via `test/web/opfs_web_test.dart` (which also prints, without asserting, how long a restore by reading and by size takes). `test/web/pdfium_timing_web_test.dart` prints what opening, editing and saving a PDF take with PDFium on the page (the CI job copies PDFium from the pub cache to `test/web/pdfium/`, which is git-ignored, since the test server serves only what is under `test/`). The lazy loading is tested in `test/web/lazy_file_system_test.dart` (VM and Chrome); `test/web_sync_reads_test.dart` lists every synchronous file read.
- `test/web_tests.txt` enumerates browser tests run on Chrome (`--concurrency=1`). The job also prints what the Argon2id key of a lock takes: in `test/web/kdf_timing_web_test.dart` (unoptimised) and in a step that compiles `tool/web_kdf_timing.dart` with `dart compile js -O2` and runs it in Node (printed, never a failure).

---

## 3. CI/CD & Release Pipeline (`.github/workflows/`)

All workflows pin `FLUTTER_VERSION: 3.47.7` and commit-SHA-pinned actions (except `coreml-probe.yml`, which uses tags). `ci.yml` skips duplicate PR runs from same-repo branches.

```mermaid
flowchart LR
    PUSH["Push / PR"] --> CI["ci.yml\nBLOCKING: analyze, content, test (Linux),\ntest-desktop (macOS/Win), web-tests, android\nNON-BLOCKING: startup-time (>4s warn)"]
    PUSH --> ASM["android-smoke.yml (API 34 KVM)"]
    PUSH --> ISM["ios_smoke.yml (iPad blocking, iPhone advisory)"]
    PUSH --> CQL["codeql.yml (6 langs, + weekly cron)"]
    PUSH --> XVS["cross-version-sync.yml (0.2.2/0.3.0/new)"]
    PUSH --> NP["native-priority.yml (Linux/macOS/Win)"]
    PUSH --> GPU["gpu-runtime-packs.yml (Linux GPU packs: GH Release + HF)"]
    PUSH --> SS["screenshots.yml (9 phone + 9 desktop PNGs)"]
    PUSH --> BLD["builds.yml\nApple (iOS ipa, macOS zip+dmg),\nWeb, Windows x64+arm64 (Inno), Android (split+univ),\nLinux x64+arm64 tarball -> Flatpak"]
    TAG["Tag v*"] --> REL["release.yml\ncalls builds.yml, verifies tag==pubspec,\naltstore.json + SHA256SUMS.txt -> GitHub Release\n(excludes web-build & ios-appstore)"]
    CRON["Nightly / Branch"] --> NGT["nightly.yml (pinned LLM + Whisper + smoke)"]
    CRON --> CML["coreml-check.yml + coreml-probe.yml"]
```

- **Composite action (`.github/actions/android-room/action.yml`):** Frees runner disk, adds up to 8 GB swap, sets Gradle `-Xmx3g` / Kotlin `-Xmx1g`.
- **Fastlane (`fastlane/metadata/`):** `en-US` and `de-DE` store metadata, changelogs `1.txt`–`10.txt` (matching `0.3.2+10`), icon, 9 phone + 9 desktop screenshots.
- **Note on `nightly.yml` & `native-priority.yml`:** Parse stdout rather than exit codes on Linux due to a Flutter tool exit-79 cleanup bug under `xvfb-run`.

---

## See Also
- [docs/development.md](../development.md)
- [docs/releasing.md](../releasing.md)
- [docs/install.md](../install.md)
