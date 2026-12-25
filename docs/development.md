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

The workflows in `.github/workflows/` (every action is pinned to a commit):

- `ci.yml` (every push and pull request): `flutter analyze` and the tests of `pdf_overlay` and `pure_audio`; the tests on a Linux debug build
  (the plugins with native code are found in its bundle); the same tests on macOS and Windows (`test-desktop`: what needs the Linux bundle is
  skipped with a reason, see `test/support/native_libs.dart`; not blocking yet); the web-safe tests in Chrome (`web-tests`, the files are
  listed in `test/web_tests.txt`; not blocking yet); an Android debug build.
- `android-smoke.yml` (push to `main`, pull requests): the app on an Android emulator (API 34, KVM), `integration_test/android_smoke_test.dart`:
  make a note, draw a stroke, leave and reopen it.
- `builds.yml` (push to `main`, pull requests that change `lib/`, `assets/`, the packages or the platform folders `ios/ macos/ windows/ android/
  linux/ web/`, `pubspec.*`; on request): the release builds of every platform. `release.yml` runs it for a version tag and publishes.
- `nightly.yml` (every night at 02:00 UTC, on request): the integration tests with real models (Qwen3-0.6B, Whisper base, Qwen3.5-0.8B) and the
  release smoke test, in the real app on a virtual screen. The models come from the commits pinned in `lib/llm/model_pins_data.dart`
  (`tool/ci_fetch_models.py`, SHA-256 checked, cached). GLM-OCR and TexTeller need data that is not in the repository and are not run there.
- `native-priority.yml` (changes to the ONNX Runtime plugin): thread priority of the model calls on Linux, macOS and Windows.
- `coreml-check.yml`, `coreml-probe.yml` (by hand): what the Apple GPU and Neural Engine do with the models.

After an upgrade of Flutter, run `python3 tool/fallback_fonts.py` and commit what it changes in `web/fallback_fonts/`: the web version serves
the fonts for other scripts and emoji itself, and each Flutter names the files it wants (the web job of `builds.yml` fails if one is missing).

The downloads of `builds.yml` are under *Artifacts* on the run page and are kept for three days.

The language models, the handwriting and speech models and the dictionaries are downloaded from inside the app when
a feature that needs one is first used (Settings → AI and models); none is bundled.


The reader benchmarks (what was measured, the numbers, how to repeat them) are written up in [benchmarks.md](benchmarks.md); the scripts are in `tool/handwriting_bench/`.
