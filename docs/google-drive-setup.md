# Google Drive: registering the app

Notation can sync the library through a folder of your Google Drive and keep sealed copies of shared notes there. Like Dropbox and
OneDrive it needs an **app registration** of its own, here a Google Cloud project with OAuth clients. The client ids and the desktop
secret are **not in the repository**: a build is given them with `--dart-define-from-file` (see "Giving a build the registration"
below). A build without them lists Google Drive in the settings as "not set up in this build" (a person can still enter a client of
their own there).

## What the app asks for, and why only that

One permission: `https://www.googleapis.com/auth/drive.file`.

With it the app sees **only the files it made itself** (in a folder `Notation` of the person's Drive) or that the person opened with
it. It cannot read the rest of the Drive. Google classifies `drive.file` as a *non-sensitive* scope, so the app needs **no verification
review** by Google (the review with a security assessment is required for the sensitive and restricted scopes such as `drive`,
`drive.readonly`). Only the "unverified app" screen is shown while the consent screen is in *Testing* (see step 3); publishing the
consent screen for a non-sensitive scope is immediate.

What follows from the narrow scope:

* Sync through a folder works (the app created the folders and files).
* A sealed copy of a note (a link anyone with it can open) works: the app made the file and may set "anyone with the link" on it.
* **Sharing a folder with a person who has Google Drive** (as for Nextcloud, OneDrive and Dropbox in `docs/native-sharing.md`) is **not
  offered**. A folder that somebody else shared with the person is not visible to an app that has only `drive.file` (it would have to be
  opened one by one with Google's file picker), and the scope that would allow it (`drive`) is restricted: it needs the verification
  and a yearly security assessment. If that is ever wanted, it is a separate decision.

## Steps in the Google Cloud Console

Everything is at <https://console.cloud.google.com/>. Use a Google account that belongs to the project owner.

### 1. Project

1. Project picker (top bar) → **New project** → name `Notation` → **Create**. Select it.

### 2. Enable the Drive API

1. **APIs & Services → Library** → search **Google Drive API** → **Enable**.

### 3. OAuth consent screen (Google Auth platform → Branding / Audience / Data access)

1. **Audience (user type): External** (an Internal type only exists inside a Google Workspace organisation).
2. **Branding**: app name `Notation`, user support e-mail, developer contact e-mail; logo optional (`branding/` has the icon); app home
   page and privacy policy link (the policy is `docs/privacy.md`, published on the site) are needed before publishing.
3. **Data access → Add or remove scopes**: add `.../auth/drive.file` (listed as "See, edit, create and delete only the specific Google
   Drive files you use with this app"). Add nothing else.
4. **Audience → Test users**: while the publishing status is **Testing**, only the accounts listed here (up to 100) can sign in, and
   a refresh token expires after **7 days**. Add the accounts that should try the app. Refresh tokens that expire after 7 days are the
   reason to **publish**: **Audience → Publish app** (status "In production"). For a non-sensitive scope that needs no review; people then
   see the standard "Google hasn't verified this app" notice only if the branding was not verified, which is a separate, optional step
   (domain ownership, a home page on the app's domain).

### 4. OAuth clients (APIs & Services → Credentials → Create credentials → OAuth client ID)

One client per kind of device, because Google ties the return address to the client type:

| Where the app runs | Client type | What to enter | Repository secret / key in `google_drive.json` |
| --- | --- | --- | --- |
| Linux, Windows, macOS | **Desktop app** | name only | `GOOGLE_DRIVE_DESKTOP_CLIENT_ID` and `GOOGLE_DRIVE_DESKTOP_CLIENT_SECRET` |
| Android | **Android** | package name `io.github.nfa04.notation` and the **SHA-1** of the signing key (see below) | `GOOGLE_DRIVE_ANDROID_CLIENT_ID` |
| iOS | **iOS** | bundle id `io.github.nfa04.notation` | `GOOGLE_DRIVE_IOS_CLIENT_ID` |
| Web (browser build) | not offered | - | - |

* **Desktop app.** The app listens for one request on `http://127.0.0.1:<random port>` while the person signs in
  (`lib/collab/loopback_redirect.dart`, closed after the answer or five minutes), which is the return address Google allows for
  desktop clients; nothing has to be registered for it. Google shows the client a **client secret** and its token address asks for it
  even with PKCE. It does not protect anything for an app that is distributed (Google says so for installed apps), so it is fine in
  the source. It is sent with the code and the renewals only.
* **Android.** Get the SHA-1 of every key the app is signed with: `keytool -list -v -keystore <keystore> -alias <alias>` for the
  release key (the one in `android/key.properties`) and for debug builds `keytool -list -v -keystore ~/.android/debug.keystore
  -alias androiddebugkey -storepass android`. One Android client holds one SHA-1: make one client per key if the debug key should work
  too (and use that id in a local build). If the app is published on Google Play with *Play App Signing*, use the SHA-1 of the **app
  signing key** shown in the Play Console (Setup → App signing), not of the upload key. The client is used with a custom return scheme,
  which Google calls the *custom URI scheme* and which can be switched off per client: in the Android client's **Advanced settings**
  tick **Enable custom URI scheme**.
* **iOS.** Bundle id as in `ios/Runner.xcodeproj` (`io.github.nfa04.notation`); App Store ID and Team ID are optional.

If the client ids differ between debug and release or per store, give each build its own `google_drive.json`.

### Giving a build the registration

* **Release builds (GitHub Actions).** Add the four values as repository secrets (Settings → Secrets and variables → Actions):
  `GOOGLE_DRIVE_DESKTOP_CLIENT_ID`, `GOOGLE_DRIVE_DESKTOP_CLIENT_SECRET`, `GOOGLE_DRIVE_ANDROID_CLIENT_ID`, `GOOGLE_DRIVE_IOS_CLIENT_ID`.
  `.github/workflows/builds.yml` runs `tool/google_drive_build.sh`, which writes them to a defines file on the runner for every desktop
  and phone build and sets the phones' return schemes (step 5) there too. Nothing is written into the repository; the job log says only
  which of them are set.
* **Local builds.** Put the same keys in a `google_drive.json` at the top of the repository (it is git-ignored):
  `{"GOOGLE_DRIVE_DESKTOP_CLIENT_ID": "...", "GOOGLE_DRIVE_DESKTOP_CLIENT_SECRET": "...", "GOOGLE_DRIVE_ANDROID_CLIENT_ID": "...", "GOOGLE_DRIVE_IOS_CLIENT_ID": "..."}`
  and build or run with `--dart-define-from-file=google_drive.json`. For a phone also set the return scheme as in step 5 (the script
  does both: `GOOGLE_DRIVE_ANDROID_CLIENT_ID=... bash tool/google_drive_build.sh google_drive.json`, but then do not commit the
  changes it makes to `android/gradle.properties` and `ios/Flutter/Release.xcconfig`).
* The file from the Cloud Console (`client_secret_....json`) is not used as it is: copy `client_id` and `client_secret` out of it.

The desktop secret is in every desktop build all the same (Google says the secret of an installed app is not confidential); keeping it
out of the source only keeps it off the public repository.

### 5. The return scheme on Android and iOS

On a phone Google returns to `com.googleusercontent.apps.<NUMBER>-<HASH>:/oauth2redirect`, the client id **without**
`.apps.googleusercontent.com`, in front of which comes `com.googleusercontent.apps.`. For client id
`123456-abcdef.apps.googleusercontent.com` that is `com.googleusercontent.apps.123456-abcdef`. The app must be told that scheme at build
time (the client id is not known when the code is written):

* **Android**: pass the Gradle property `googleDriveRedirectScheme`, e.g.
  `flutter build apk -PgoogleDriveRedirectScheme=com.googleusercontent.apps.123456-abcdef`
  (or `googleDriveRedirectScheme=...` in `android/gradle.properties`). `android/app/build.gradle.kts` hands it to the manifest
  placeholder `googleDriveRedirectScheme` of the intent filter in `AndroidManifest.xml`. Without it the scheme is
  `notation.googledrive.unset`, which matches nothing.
* **iOS**: set `GOOGLE_DRIVE_REDIRECT_SCHEME=com.googleusercontent.apps.123456-abcdef` in `ios/Flutter/Release.xcconfig` (and
  `Debug.xcconfig`); `ios/Runner/Info.plist` has it as a URL scheme (`$(GOOGLE_DRIVE_REDIRECT_SCHEME)`).
* The app picks the right return address by itself from the client id (`GoogleDriveStorage.reverseScheme`).

Desktop builds need no scheme.

## What each person sees

*Settings → Sync and sharing → Google Drive → Sign in*: the browser opens Google's consent page (`access_type=offline` and
`prompt=consent` make sure Google hands out a refresh token every time, also when the person had agreed before), then the app has
the access. **Sign out** deletes the tokens on the device and **revokes** the refresh token at Google
(`https://oauth2.googleapis.com/revoke`), so every device that was given it through the device sync stops too; the app also shows
up in <https://myaccount.google.com/permissions>, where a person can take its access away. The refresh token goes to the person's other
devices through the device sync like Dropbox's and OneDrive's (sealed, never through the signalling server or into the cloud folder).

## Where things are in the code

* `lib/collab/google_drive_storage.dart`: sign-in (PKCE through `PkceOAuth`), the sync folder, sealed copies.
* `lib/collab/loopback_redirect.dart`: the loopback return for computers.
* `lib/collab/defaults.dart`: the client ids, read with `String.fromEnvironment` (nothing in the repository).
* `tool/google_drive_build.sh`: turns the secrets into the defines file and the phones' return schemes on a build machine.
* `lib/devicesync/app_accounts.dart`: account handover (`googledrive`).
* Tests: `test/collab/google_drive_storage_test.dart` against `test/collab/fake_google_drive.dart` (a stand-in of the API; the real
  service has not been tried, which is the first thing to do once the clients exist: sign in, sync two devices, share a copy).

## Limits to know

* Drive allows several files and folders with one name. The app finds a folder by name once and keeps its id; when it makes one it
  looks again and, if another device made one at the same moment, the oldest wins and the younger is deleted.
* Files over 5 MiB go up in a resumable session in parts of 8 MiB (a lost answer is recovered by asking the session how far it got);
  smaller ones in one multipart request. A download holds the file in memory like the other services.
* Drive gives no stamp for a folder that follows what is below it, so the sync looks at the files, as it does for Dropbox and OneDrive.
* Drive's per-user request limits answer 403 `rateLimitExceeded` or 429; the app waits for `Retry-After` (up to a minute), three tries,
  and the sync's own retrying after that.
* Files the library sync deletes go to the Drive's bin, where they can be brought back for 30 days (as Dropbox and OneDrive keep deleted files). Only the app's own leftovers (a duplicate folder another device made at the same moment, a shared copy older than 30 days) are deleted for good.
* A person's own Drive quota is used; a full Drive is reported as "Your Google Drive is full".
