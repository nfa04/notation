# Releasing Notation

What is automated, what is not, and what each store needs. Nothing here publishes by itself except pushing a tag, which
creates a GitHub Release.

## Cutting a version

1. Change `version:` in `pubspec.yaml` (`1.0.1+2`: the part after `+` is the Android `versionCode`; it must grow with every release). It is the only place the version is written: the builds, the workflows, the installer, the AltStore source and the app itself (`lib/core/app_version.dart`, shown in Settings > About and told to MCP clients) read it there.
2. Add `fastlane/metadata/android/en-US/changelogs/2.txt` (and `de-DE`): the file is named after the build number. F-Droid and the GitHub Release show it.
3. Add a `<release>` to `linux/io.github.nfa04.notation.metainfo.xml`.
4. If `schemaVersion` (`lib/data/database_schema.dart`) grew since the last release, add its `createStatements` as `test/support/schemas/schema_<version>.json`: `test/upgrade_from_releases_test.dart` then checks for good that an install of this release upgrades by itself.
5. Commit, then `git tag v1.0.1 && git push --tags`. `.github/workflows/release.yml` builds Android, iOS (unsigned), macOS, Windows and the Flatpak (both for x64 and arm64), and attaches them to a GitHub Release together with `altstore.json` and `SHA256SUMS.txt`. The file names have no version in them, so `releases/latest/download/<name>` links on the website keep working.

## Secrets (repository settings → Secrets and variables → Actions)

Every signing step of `.github/workflows/builds.yml` (which `release.yml` calls with `secrets: inherit`) runs only when its secrets
exist; without them that platform is built unsigned, as before. Pinned actions: every `uses:` is a full commit SHA with the tag in a comment.

| Secret | What it is, how to make it |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | The upload keystore, `base64 -w0 ~/notation-upload.jks` (make it once, see below). The workflow writes `android/key.properties` and the keystore from these four. |
| `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_PASSWORD` | The passwords typed for the keystore and the key. |
| `ANDROID_KEY_ALIAS` | `upload`. |
| `MACOS_CERTIFICATE_BASE64`, `MACOS_CERTIFICATE_PASSWORD` | A **Developer ID Application** certificate exported as `.p12` (`base64 -i cert.p12`) and its password. |
| `APPLE_ID`, `APPLE_TEAM_ID`, `APPLE_APP_SPECIFIC_PASSWORD` | The Apple ID, the 10-character team ID (membership page), an app-specific password from appleid.apple.com. They notarize the macOS app and disk image. |
| `WINDOWS_CERT_PFX`, `WINDOWS_CERT_PASSWORD` | A code-signing certificate as `.pfx` (`base64 -w0 cert.pfx`) and its password. `signtool` signs `notation.exe` and the installer (SHA-256, timestamped). |
| `IOS_DIST_CERT_P12`, `IOS_DIST_CERT_PASSWORD` | An **Apple Distribution** certificate (developer.apple.com → Certificates) exported as `.p12`, base64, and its password. |
| `IOS_PROVISIONING_PROFILE` | An **App Store** provisioning profile for `io.github.nfa04.notation`, base64 (`base64 -i Notation.mobileprovision`). |
| `IOS_TEAM_ID` | The team ID. With the three above, `flutter build ipa --dart-define=STORE_BUILD=true` makes a signed `notation-ios-appstore` artifact (not part of the GitHub Release). |
| `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` | Optional: an App Store Connect API key (App Store Connect → Users and Access → Keys): its ID, the issuer ID, and the `.p8` file as base64. With them the signed build is uploaded to TestFlight. |
| `GOOGLE_DRIVE_DESKTOP_CLIENT_ID`, `GOOGLE_DRIVE_DESKTOP_CLIENT_SECRET`, `GOOGLE_DRIVE_ANDROID_CLIENT_ID`, `GOOGLE_DRIVE_IOS_CLIENT_ID` | Optional Google Drive OAuth registrations consumed by `builds.yml` (see [google-drive-setup.md](google-drive-setup.md)). |

Note: `builds.yml` also produces a `web-build` artifact (not attached to GitHub Releases by `release.yml`).

The App Store path and the Windows signing have not been run yet (no accounts): expect to fix details on the first run.

Android key: make it **once** and keep two copies of it somewhere safe; if it is lost, an app that is on Google Play or F-Droid-signed-by-you
can never be updated:

```
keytool -genkey -v -keystore ~/notation-upload.jks -keyalg RSA -keysize 4096 -validity 10000 -alias upload
base64 -w0 ~/notation-upload.jks      # -> ANDROID_KEYSTORE_BASE64
```

For a local signed build put `storeFile`, `storePassword`, `keyAlias`, `keyPassword` in `android/key.properties` (git-ignored). Without the
secrets the APK is signed with the debug key and cannot be updated over a store version.

## Store screenshots

`integration_test/screenshots_test.dart` starts the app with a made-up demo library (no one's real notes) and writes PNGs of the
dashboard, a note with ink, the calendar, flashcards, the graph and settings:

```
flutter test integration_test/screenshots_test.dart -d linux          # xvfb-run -a flutter test ... on a machine without a display
```

They land in `fastlane/metadata/android/en-US/images/phoneScreenshots/` (phone-sized) and `fastlane/metadata/desktop-screenshots/`.

The easier way is the workflow *Store screenshots* (`.github/workflows/screenshots.yml`): run it by hand, download its artifact `store-screenshots`,
look at every picture, and copy its `fastlane` folder over the one here. The artifact also has a `website` folder: all screens in light and dark.

## Website downloads

`site/` links to `…/releases/latest/download/Notation-<platform>.<ext>`. `docs/install.md` and `docs/privacy.md` are the sources of
`install.html` and `privacy.html`.

## iOS and iPadOS: AltStore

The release contains `Notation-ios-unsigned.ipa` and `altstore.json` (made by `tool/make_altstore_source.py`). Users add
`https://github.com/nfa04/notation/releases/latest/download/altstore.json` as a source in AltStore; the steps are in `docs/install.md`.
The repository has to be public for these links to work.

## macOS and Windows outside the stores

Both are unsigned, so users see a warning (steps in `docs/install.md`). To remove it:

* **macOS** (needs the Apple Developer Program, US$99/yr): the workflow already signs and notarizes when five secrets exist, and stays unsigned without them (that is the state now). To switch it on:
  1. In developer.apple.com → Certificates, create a **Developer ID Application** certificate (a certificate signing request from Keychain Access), install it, then export it from Keychain Access as a `.p12` with a password.
  2. At appleid.apple.com create an **app-specific password**.
  3. Add the secrets `MACOS_CERTIFICATE_BASE64` (`base64 -i cert.p12`), `MACOS_CERTIFICATE_PASSWORD`, `APPLE_ID`, `APPLE_TEAM_ID` (the 10 characters in the membership page) and `APPLE_APP_SPECIFIC_PASSWORD`.
  4. Tag a release. The log of the step "Sign and notarize the macOS app" ends with `accepted` and `spctl ... accepted source=Notarized Developer ID`. Then remove the Gatekeeper steps from the macOS section of `docs/install.md`.
  This step has not been run yet (no account): expect to fix details on its first run, for instance a library that the signing loop misses or an entitlement the hardened runtime needs.
* **Windows**: the Inno Setup installer (`windows/installer/notation.iss`) is built in CI already. [SignPath Foundation](https://signpath.org/) signs open-source projects for free (an application is needed), or a paid certificate / Azure Trusted Signing. Signing the installer removes the SmartScreen warning.

## Store builds and the update check

The app has an opt-in "Check for new versions" setting (Settings → About): once a day it asks `api.github.com/repos/nfa04/notation/releases/latest`
and says when the tag there is newer than the app. A store brings updates itself, so **every build that goes to a store must be made with
`--dart-define=STORE_BUILD=true`**: such a build has no update check at all (no setting, no request). Without the flag the check is there
(still off until the person turns it on), and it is never there in the web build.

* Flathub: `flathub/flatpak-flutter.yml` (`flutter build linux --release --no-pub --dart-define=STORE_BUILD=true`).
* F-Droid: `fdroid/io.github.nfa04.notation.yml` (`flutter build apk ... --dart-define=STORE_BUILD=true`).
* Google Play: `flutter build appbundle --release --dart-define=STORE_BUILD=true`.
* App Store: `flutter build ipa --release --dart-define=STORE_BUILD=true`.
* The workflows (`builds.yml`, `release.yml`) make the files of the GitHub release page (APKs, the `.flatpak`, the Windows installer, the AltStore
  iOS build, the macOS zip); those are sideloaded and keep the check, so they do not pass the flag. If a workflow ever builds for a store, add the flag there.

Release tags are `v` plus the pubspec name (`v0.1.0`); the check strips the `v` and compares the numbers (a build number after `+` does not count).

## Flathub

Flathub builds from source, so it cannot use `linux/flatpak/io.github.nfa04.notation.yml` (that one packs the CI's prebuilt
bundle, for the `.flatpak` on the release page). See `flathub/README.md` for what the source manifest needs.

> **Known template note:** `flathub/flatpak-flutter.yml` pins `tag: v0.0.1`, ONNX Runtime `1.28.0`, and the `sqlite-amalgamation-3540000.zip` (SQLite 3.54.0) source build; `flathub/README.md` matches those versions. Update `tag:` / `commit:` when cutting a Flathub submission.

## F-Droid

`fdroid/io.github.nfa04.notation.yml` is a draft recipe for `fdroiddata` (currently still pinned at `versionName: 0.0.2` / `versionCode: 2002`, behind `pubspec.yaml` `0.3.2+10`). It invokes `tool/use_sqlite_source.sh` to compile SQLite from the pinned amalgamation source. Reviewers will look at these:

* **Proprietary or prebuilt code.** Done: ML Kit (`mobile_scanner`) was replaced by `qr_code_scanner_plus` (ZXing); the release dependency tree has no Google Play services, ML Kit or Firebase. Still to check with `fdroid scanner`: the native libraries inside the `onnxruntime-android` and WebRTC (`io.github.webrtc-sdk`) AARs (Maven Central, usually accepted), `com.github.davidliu:audioswitch` (JitPack), and **pdfrx**, which downloads PDFium binaries while building.
* **Anti-features.** Reviewers may ask about `NonFreeNet`: the app can sync to Dropbox / OneDrive and use an OpenAI-compatible service, but only if the person adds one, and it downloads models from Hugging Face / GitHub on request. Describe that in the merge request and let them decide the tags.
* **Build.** Try it with `fdroidserver` (`fdroid build -v -l io.github.nfa04.notation` in a checkout of fdroiddata) before opening the merge request.
* The listing text and the changelogs come from `fastlane/metadata/android/`. Screenshots go in `fastlane/metadata/android/en-US/images/phoneScreenshots/` (1.png, 2.png, …).

### F-Droid: PDFium

The draft recipe does not handle PDFium yet. pdfrx (and `pdfium_dart`) fetch prebuilt PDFium from bblanchon/pdfium-binaries while the app is built, which `fdroid scanner` and a build without network access will refuse. The plan, to be tried with `fdroid build` rather than guessed at:

1. In `prebuild`, download the Android archive of one pinned pdfium-binaries release (`pdfium-android-arm64.tgz` of a fixed `chromium/NNNN` tag) with `curl -fsSL`, check it with `sha256sum -c`, and unpack it under `third_party/pdfium/`.
2. Point pdfrx at that copy instead of letting it download: pdfrx reads the PDFium location from its build settings (see the pdfrx README, "Using custom PDFium builds"; the exact name of the setting differs between pdfrx 2.x and 3.x, so check the version in `pubspec.lock`).
3. If the F-Droid maintainers insist on PDFium built from source, the fallback is a srclib for `pdfium` itself (the Chromium checkout is very large) or listing PDFium under `scanignore` with a note that it is the unmodified BSD-licensed upstream binary. Ask in the fdroiddata merge request which they accept.

Until one of these is done, the F-Droid recipe will not build offline.

## Google Play and the App Store (later)

Reuse the same metadata. Play needs an app bundle signed with the upload key (`flutter build appbundle`), the Data safety form
(answers follow `docs/privacy.md`: no data collected by the developer; data you send to a service you chose goes to that service) and the
privacy policy URL. The App Store additionally needs an Apple Developer account and App Store Connect records. `ios/Runner/PrivacyInfo.xcprivacy` is there: no
tracking, no collected data, and one "required reason" API of the app's own code (file timestamps, C617.1 and 3B52.1). The plugins' pods ship their
own manifests; re-check the app's own use (`stat`, `lastModified`, any disk-space, boot-time or UserDefaults use) when code in `lib/` or `ios/Runner` changes.
