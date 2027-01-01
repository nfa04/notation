# Building, testing and CI

How to build Notation from source and what the automated checks do. For setting up a development machine and sending a change, see [CONTRIBUTING.md](../CONTRIBUTING.md).


```
flutter pub get
flutter run -d linux                 # or windows, macos, an Android/iOS device
flutter analyze
LD_LIBRARY_PATH=build/linux/x64/debug/bundle/lib flutter test     # (Linux; build the app once first: flutter build linux --debug)
flutter test                         # (macOS, Windows: the tests that need the Linux bundle are skipped, and say so)
flutter build appbundle --release    # Android, for the Play Store (one APK for all three CPU kinds is 260 MB: --split-per-abi for APKs)
```

A release build is signed with the key in `android/key.properties` (never committed; `storeFile`, `storePassword`, `keyAlias`,
`keyPassword`). Without it the build falls back to the debug key and says so: such an APK cannot be published. Create a key with
`keytool -genkeypair -v -keystore ~/upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload` and keep it (and its passwords)
somewhere safe: a lost key means no more updates under the same app id.

The workflows in `.github/workflows/` (every action is pinned to a commit SHA, except `coreml-probe.yml` which uses tags; see [docs/architecture/12-tooling-testing-and-ci.md](architecture/12-tooling-testing-and-ci.md) for the full diagram and `tool/` catalog):

- `ci.yml` (every push and pull request; skips same-repo PR duplicates): **blocking** jobs `analyze` (`flutter analyze`, `dart tool/docs_inventory.dart --check`, `pdf_overlay`, `pure_audio`), `content` (`packages/notation_content` pure Dart VM analyze + test), `test` (Linux debug build + full suite), `test-desktop` (macOS & Windows, `--concurrency=2 --timeout=3x`), `web-tests` (Chrome `--concurrency=1` over `test/web_tests.txt`), and `android` (arm64 debug APK); **non-blocking** `startup-time` (Linux profile `tool/profile_app.dart` `PROFILE_ONLY=startup`, warns if first frame > 4 s).
- `android-smoke.yml` (push to `main`, PRs): Android emulator (API 34, KVM) running `integration_test/android_smoke_test.dart`.
- `ios_smoke.yml` (push to `main`, dispatch): macOS simulator smoke check (iPad blocking, iPhone advisory).
- `builds.yml` (push to `main`, code/platform PRs, dispatch, `workflow_call`): release builds for Apple (unsigned iOS `.ipa`, optional signed App Store `.ipa` + TestFlight, macOS `.zip` + `.dmg`), Web (verifies `sqlite3.wasm`, `sqflite_sw.js`, `pdfium_sync.js`, `ort/`, `.htaccess`), Windows x64 and arm64 (optional `signtool` + Inno Setup installer; on arm64 the JavaScript engine is compiled from `packages/jsf`), Android (split + universal APKs), and Linux x64 and arm64 tarball -> Flatpak. Each desktop CPU has a runner of its own kind; `.github/actions/flutter` sets Flutter up there.
- `release.yml` (tag `v*`): calls `builds.yml`, verifies tag matches `pubspec.yaml`, emits `altstore.json` + `SHA256SUMS.txt`, and publishes GitHub Release (excludes `web-build` and `notation-ios-appstore`).
- `codeql.yml` (push/PR `main`, weekly cron): security analysis across 6 languages.
- `cross-version-sync.yml` (sync/lock/content changes, dispatch): two-process sync compatibility matrix (`0.2.2`, `0.3.0`, current) via `tool/cross_version/run.sh`.
- `nightly.yml` (02:00 UTC, dispatch): real-model integration tests (Qwen3-0.6B, Whisper base, Qwen3.5-0.8B) and release smoke test using pinned models (`tool/ci_fetch_models.py`).
- `native-priority.yml` (changes to `packages/flutter_onnxruntime/`): thread priority integration test on Linux, macOS, and Windows.
- `screenshots.yml` (dispatch / test changes): generates 9 phone + 9 desktop store screenshots under `xvfb-run`.
- `coreml-check.yml`, `coreml-probe.yml`: Apple Neural Engine / GPU verification for GLM-OCR and TexTeller.

Key tools in `tool/` include `profile_app.dart` (AOT profiling), `assistant_bench/`, `concept_bench/`, `retrieval_bench/`, `handwriting_bench/`, `chat_focus/`, `agent_e2e/`, `web_probe/`, `cross_version/`, `gpu_runtime/`, `security_tests.sh`, `pin_models.py`, `build_extensions.dart`, `uninotes_mcp.dart`, and `use_sqlite_source.sh`.

After an upgrade of Flutter, run `python3 tool/fallback_fonts.py` and commit what it changes in `web/fallback_fonts/`: the web version serves
the fonts for other scripts and emoji itself, and each Flutter names the files it wants (the web job of `builds.yml` fails if one is missing).

The downloads of `builds.yml` are under *Artifacts* on the run page and are kept for three days.

The language models, the handwriting and speech models and the dictionaries are downloaded from inside the app when
a feature that needs one is first used (Settings → AI and models); none is bundled.


The reader benchmarks (what was measured, the numbers, how to repeat them) are written up in [benchmarks.md](benchmarks.md); the scripts are in `tool/handwriting_bench/`.

## Bringing a branch over the removal of the re-export files

The files of `lib/` that only exported another are taken out by `tool/no_reexports.dart`, as one commit on `main` (called R
here). A branch that was made before it is brought over so that both sides make the same changes and git has nothing to ask:

```sh
git merge R^                         # everything on main up to just before it
git checkout R -- tool/no_reexports.dart tool/no_reexports_table.txt
dart run tool/no_reexports.dart      # your own new imports among them
git commit -am "Name the real files instead of the re-export files"
git merge R
dart run tool/no_reexports.dart      # changes nothing, or what came with your side of the merge
flutter analyze
```

Write `R` as the commit's hash. A warning `LEFT: ... is not what the table says` means that one of the files has got code of its
own on your branch: it stays, and so do its imports; move that code to the real file first.

### Running it the first time

```sh
dart run tool/no_reexports.dart --write-table   # the table from the tree as it is
dart run tool/no_reexports.dart
git commit -am "Name the real files instead of the re-export files"
python3 tool/no_reexports_check.py HEAD           # lists every directive line that was added or dropped; nothing unexplained
git apply tool/no_reexports_words.patch         # what docs/ and a comment say about these files in words
dart run tool/layer_edges.dart --allow-new-edges   # imports the re-exports hid become visible
dart tool/docs_inventory.dart
flutter analyze
```
