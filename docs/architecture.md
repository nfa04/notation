# Architecture

Notation is one Flutter code base for Linux, Windows, macOS, Android, iOS and the web. Nothing in `lib/` may assume a platform:
code that needs one checks for it (`Platform.isLinux`, `kIsWeb`) and has a fallback, or is behind an interface that
tests replace with a fake.

## The layers

```
 screens/  ──▶  services (ai/, sync/, speech/, graph/, lock/, ...)  ──▶  data/ (repositories, SQLite)
    │                          │
    └── models/, painters/, markdown/, algebra/ ... (pure code the others share)
```

* **`core/`** is what every layer may use and uses none of them: the clock of versions (`hlc.dart`), the scheduling of cards.
* **`data/`** is where the app talks to SQLite. The exceptions are what has to read or write whole tables, or tables of its own: the
  sync between devices and to folders, the backup, the shares, the knowledge graph and a few services beside them. A screen never does.
  Repositories return plain Dart objects (`note_data.dart`) and never a `Map` of
  columns. `NoteRepository` is about notes themselves (their content, folders, the trash, what changed) and hands out the repositories
  of the concerns that grew around them: `settings` (`SettingsRepository`, which stamps every value for the sync between devices),
  `locks` (`LockRepository`: the locks, and which locked notes are open now; what may be read is decided there), `templates`,
  `text` (the words of notes for the search and the AI), `knowledge` (vectors, passages, facts, the graph, links and citations) and
  `ai` (what the AI made of a note). Each is one class with its own SQL, built from the same database, so a test can make a
  `NoteRepository(db)` and reach all of them. `TaskRepository`, `StyleRepository` and the other stores stand alone. The schema and its
  migrations live in `database_schema.dart`; a change to the tables is a new step there plus a bump of `schemaVersion`
  (new tables use `CREATE TABLE IF NOT EXISTS`, so an older database can be brought up in any order).
* **What comes from outside is not trusted** (a note file, a message of a collaborator, a peer's folder): names that end up in a
  path go through `safe_names.dart`, zip files are read with the limits of `safe_zip.dart`, and `decodeNoteFile` leaves out what is
  not in the form it expects instead of failing (`test/hostile_input_test.dart`).
* **Services** hold the logic and the state that lives longer than a screen. They are `ChangeNotifier`s or plain
  classes, are made once in `main()` and collected in `AppServices` (`lib/app_services.dart`), which holds six bundles: `CoreServices` (notes and
  what is kept with them), `AiServices`, `SyncServices` (devices, live sessions and shares, the agent door), `StudyServices`,
  `CalendarServices` (calendars, events, reminders) and `PlatformServices` (theme, accessibility, pen, shortcuts, spelling, extensions).
  `NotationApp` puts them in an `AppScope` (an `InheritedWidget`: no `provider`/Riverpod), and the shell and the big screens read them
  with `AppScope.of(context)` (`MainShellNavigation()` takes no arguments; `SettingsScreen.fromServices` builds the settings from the
  scope). Leaf widgets still take what they need as constructor arguments, and tests build `AppServices` with fakes (the flat
  `AppServices(repository: ..., tasks: ...)` constructor makes the bundles; the flat getters read through them) and put it in an
  `AppScope`, or give it to `MainShellNavigation(services: ...)`. A null service is a feature that is not offered. There is no service locator. The global state there is, all deliberate: `AppLanguage.instance` and `FirstWeekday.instance` (how texts and dates are shown), `ErrorLog.instance` (the error hooks), `UpdateCheck.instance` (a once-a-day check), `RepoChanges.shared` (what changed in the library) and `ContentStore.shared` (the files big blobs are kept in). In the live-session code (`lib/collab/`) nothing is static and mutable: who is using the device (`Authorship`) and the waits of a session (`CollabTimings`, which also carries the link and wet-ink times) are objects that `main()` and the services hand down, and tests pass their own.
* **`screens/`** only shows state and calls services. `fixed_page_note_editor.dart` is a `State` too large for one file;
  it is split into `part` files (`editor_*.dart`) that are extensions on that state, one per feature.
* **Pure code** (parsers, graph building, layout, the algebra checker, chunking, the Whisper mel spectrogram) takes data
  and returns data. It has no `BuildContext`, no I/O, and is what most unit tests cover. Heavy ones run in an isolate
  (`Isolate.run`) so the UI stays smooth.

What a layer may import is checked by `test/layer_imports_test.dart`: `core/` nothing above it, `data/` no service, `export/`, `widgets/`,
`editor/` and `margin/` no screen. The imports that go against it still are listed there; the list may only get shorter. A file that moved
down left a one-line `export` at its old place.

## Rules between subsystems

The parts below are each sound alone; the bugs were where two of them meet. Who changes one of them checks what it owes the others.

* **A version and a content belong together** (`notes.hlc`, see `lib/core/hlc.dart`). Two devices that hold a note at the same version take
  it for the same note and exchange nothing. So who writes content under a version it did not make itself (the sync, a restore) writes the
  two together, and who reads them to carry them away (a backup) makes sure they are of the same moment. Writing `updated_at` moves `hlc`
  on by a trigger unless `hlc` changes in the same statement; writing `hlc` alone makes a version that is later without looking edited.
* **A deletion** leaves a row in `sync_tombstones`, and wins over every version up to its time. Emptying the trash counts from when the
  note was thrown away, not from when the trash was emptied. Bringing a note back gives it a version later than that.
* **A restore of a backup** gives a thing the version it had, or, where a deletion of it is known here, a later one, and takes the
  deletion away. A card has no version: when another device has taken in its deletion, a restored card is deleted again. A quiz that went with a
  note is marked removed, and as the removal is the newer row it stays removed.
* **A backup** says what it could not carry, in its summary and its file name, and one bad row, file or note never costs the others.
* **A locked note** that is open has its content, and what was made from it, in the database in plain. What writes tables out reads them
  from a copy in which it is put away (`OpenNotesCopy`), so that the rules of what belongs to a note are in one place
  (`LockRepository.purgeContent`, `LockedStudy`, `HiddenText`). A new table that holds something of a note is added there.
* **A note that is open in an editor** is not written by anything else: a sync leaves it alone (`SyncLibrary.busy`), an agent goes through
  the editor. The one exception is a look for a newer copy that the editor asked for, and it is asked again just before the write
  (`applyNote(allow:)`). Never keep such a permission in shared state: another sync may be running.
* **Who loads a note, changes it and saves it** without an editor passes `expectedUpdatedAt` to `saveNote` and starts again on a
  conflict. The editor also passes `expectedUpdatedAt` (from `_dbStamp`), refreshes `_dbStamp` after its own auxiliary writes
  (`setNoteThemeImage`, `keepAi`, `saveInkText`, lock changes), and on a conflict preserves concurrent external edits as a conflict copy
  before retrying once (or warns without resurrecting if the note was deleted elsewhere).
* **A folder's parent** comes from other devices and may lead in a circle. What walks up the parents stops at one it has seen, and
  `NoteRepository.cutFolderCircles` runs after a sync that took folders in.
* **A file named in a table** is safe from the clean-up only if `FileGc` looks in that column.

## Services and the window

Services never hold a callback into the shell's state. What they want shown, they publish to `NavigationRequests`
(`lib/navigation_requests.dart`, owned by `AppServices.navigation`): `OpenNoteRequest`, `ReminderTappedRequest` (a tap on a reminder's
notification; the shell decides whether that opens a note, the calendar, a study session or the weekly review). The shell listens to
`NavigationRequests.requests`; while nobody listens (the app is starting, or the window is closed and the app runs on) requests wait in a
queue of at most 32 and arrive, in order, to the next listener. What services *ask* of the window while it is up (the editor that has a
note open, the notes an editor holds, a place in the window to draw or to ask on) is answered through the same object: the shell
`attachShell`s its answers in `initState` and `detachShell`s them in `dispose`, and `AppServices` connects `automations.openEditor`,
`sync.library.busy`, `exporter.host` and `reminders.onOpen` to it once, when it is made. Without a shell the answers are none (no editor,
nothing held, no window). The study plan's topic splitter and material maker are made there too (they need only the services); only
`planner.facts` is still set by the shell, since it reads the shell's knowledge graph.

### Start-up

`_start()` in `lib/main.dart` runs in waves and fills `startupMarks` (milliseconds since `main`):

1. `database`: open and upgrade (the web also restores kept files).
2. First wave (`settings`): the language, the first weekday, the model runtime's settings and the locked-note clean-up
   (`NoteLockService.startup`) side by side. Services are made after it (what they say while loading is in the language).
3. Second wave (`services`): every service the first screen is made of loads side by side (calendar accounts, theme, accessibility, the
   profile and the tools, the models' settings, the AI service after its two models, automations, the agent door, reminders' settings,
   the purge of the old trash, the update check). Then the first frame (`first-frame`).
4. After the first frame (`late`): citations, courses, the study plans and then what needs them (the calendar mirror, whose first run
   must know which to-dos belong to study sessions, and the reminders' system hand-over), and the live sessions, folder sync, device
   sync and shares in that order. Each of them calls `notifyListeners` when it is ready; until then it is empty or off. A part that
   fails to start is logged (`ErrorLog`) and leaves the others alone.

`PROFILE_ONLY=startup` of `tool/profile_app.dart` prints the marks (`PERF start: <step>`), and the `startup-time` job of the CI
workflow runs it and warns (never fails) when the first frame is later than 4 s.

## Where things are

| Folder | What it does |
|---|---|
| `data/` | SQLite stores, the `.notation` file format (`note_file.dart`), note import/export, PDF notes |
| `models/`, `painters/` | Strokes, text boxes, highlights, shapes, and how a page is drawn |
| `screens/` | Every screen and dialog; `editor_*.dart` are parts of the note editor |
| `ai/` | Providers (on device Qwen, OpenAI-compatible), prompts, the document assistant, the all-notes retrieval (`note_knowledge.dart`), things the AI makes of a note (`note_ai.dart`) |
| `llm/` | Running Qwen and the sentence-embedding models with ONNX Runtime, model downloads |
| `graph/` | The knowledge graph: fact extraction, building, layout, snapshots (see `graph-architecture.md`) |
| `speech/` | Whisper speech to text, microphone, read aloud |
| `ink/`, `scan/` | Handwriting, maths from ink, OCR of photos |
| `algebra/` | LaTeX parsing, solving, derivatives and integrals, checking steps |
| `markdown/` | Parser shared by the on-screen view and the PDF export, syntax highlighting |
| `collab/` | Live sessions (WebRTC, end-to-end sealed), shared copies on cloud storage, merging |
| `nativeshare/` | Sharing a note or folder with people at the same cloud service (Nextcloud), kept in step by the folder sync (see `native-sharing.md`) |
| `sync/` | CalDAV, phone calendars, ICS feeds, tasks on calendars |
| `devicesync/` | Profile sync between a person's devices: keys and pairing, rooms on the signalling server, WebRTC links, the sync itself (see `profile-sync.md`) |
| `lock/` | Locking notes with a passcode or encryption |
| `history/` | Versions of a note and the difference between two |
| `automations/` | Rules that run when a note is made, changed or closed |
| `export/markdown_mirror.dart` | The one-way Markdown copy of the notes in a folder (action `mirrorMarkdown` in `automations/actions_files.dart`, manifest `.notation-mirror.json`) |
| `extensions/` | User scripts that run sandboxed in an isolate (see `extensions.md`) |
| `reminders/` | Reminders: the recurrence model, the service (timer, tasks' due dates, hand-over to the system), the notification sink |
| `capture/` | Quick notes, clipped web pages (article extraction), what other apps share, the `notation://capture` and `clip` links |
| `review/` | The weekly review: gathering the week, the digest, the assistant's summary (a read-only agent run over the digest, `ai/reading_agent.dart`) |
| `audio/` | Sound kept with notes: mu-law WAV codec, playback |
| `diagram/` | Mind maps and flowcharts from text: parsing and layout |
| `outline/`, `tags/` | The table of contents of a note; tag names and the tag tree |
| `spelling/`, `search/`, `templates/`, `style/`, `profile/`, `features/`, `l10n/` | Smaller features |

## Changes in the library, and screens that follow them

Lecture recordings (`note_audio` kind `recording`) and their marks (`audio_marks`) sync like cards and the evidence log, in `lib/devicesync/audio_sync.dart`: a nullable manifest field `audio` (note id -> digest of its recordings, titles, versions and marks; absent from an older device, which is then sent no `audio`/`audiofile` message and gets the sound inside the note file), a `want.audio` map that also lists the recordings the asker holds, and the files sent in 256 KB pieces and checked by SHA-256 and length (`AudioIntake`; a part file is never a name that counts). Merge rules: a recording's title has a version (`note_audio.hlc`, an Hlc; the later wins, equal versions the larger title) and its marks are one set with one version (`marks_hlc`; the later set replaces the other whole, equal versions the larger set), so a rename and a removed mark converge; a recording's marks never mix with another recording's. A removed recording leaves a tombstone of kind `audio` (`<note>/<recording>`, when); a tombstone beats a recording whose `hlc` is not later than it, and a recording put in on purpose (`importBytes`, `restoreDeliberately`) gets a later `hlc` and clears the tombstone, so it comes back everywhere, while `AudioSync.sweep` still removes one a sync note file brought back (its `hlc` is the time it was made). The recordings are not in the sync note files: `SyncLibrary.noteBytes(withRecordings: false)` (`NoteFileService.exportBytes(recordings: false)`) is what an audio-syncing peer is sent, `noteContentDigest`/`sameNoteContent` ignore sounds, and applying a note file never removes a local recording. A note file with recordings also carries each recording's marks (`media/audio/<id>.marks.json`, named in the manifest's `audio` entry as `marks`, read with caps by `_readMarks`; element ids are kept on import so no remapping, marks of missing elements are dropped): a file put in on purpose replaces the recording's set with a new `marks_hlc`, a sync note file (`deliberate: false`) only fills in a recording that has no marks here, with the version of the recording's time, so a set from another device wins. In a cloud folder a note's description is `a/...` (in the device's directory) and each recording is ONE copy for the whole folder, in the shared directory `x<mac>` (plain: `r-shared`) at the top: pieces `<name>.<n>` of 4 MB (`FolderSync.audioPieceBytes`), each sealed on its own and streamed to and from the `.part` file, then a marker `<name>.i` (sha, length, piece count) written last; `<name>` is an HMAC under the profile key of note id, recording id and SHA-256, so every device finds the same copy (`_putRecording` writes nothing when a marker that matches is there, readers trust only a recording whose marker matches its description and check the SHA-256 and length at the end, a reader works the name out itself and trusts nothing in the manifest but the ids). A copy is deleted (marker first) only when `AudioSync.gone` says the recording was removed (tombstone, or its note deleted for good); the ones a device could not delete stay in the published map as `x:` and are retried. Pieces without a marker (a cut upload) are noted in `cloud_audio_orphans` and deleted after `orphanGrace` (24 h), looked for only in runs that write and only where recordings exist or an upload was cut. An older device (manifest without `audio`) gets the sound inside the note file; to make a recording added, renamed or removed in an unchanged note reach it, `SyncLibrary._soundForOlderDevices` (called by `manifest()`) compares `AudioSync.soundDigests` with the last seen and, while `otherDevices()` has a device not recorded (`sync_audio_peers`, from meetings and cloud runs) as syncing recordings, makes the note's `hlc` later (not its edit time); with every other device known to sync them nothing is bumped. the note files drop the recordings only when every other device of the folder is recorded (`cloud_audio_devices`, from their manifests) as syncing them, else keep them (a note file published without them is written again when such a device shows up, `s` false). Listed for clean-up only where recordings exist or were published (in chunks of four). Locked notes are left out.

Every write to the library is announced after it is committed, on one hub: `RepoChanges.shared` (`lib/data/repo_changes.dart`) gives a `Stream<RepoChange>`, a `RepoKind` (note, folder, task, event, card, tag, reminder, bookmark, audio, graph, setting) and the ids that changed (empty: not known). The repositories call `announce` from their write methods (note and folder writes with ids), and the writers that go around them do the same in one line after their commit: the device sync (`SyncLibrary.applyNote`, `applyFolder`, `applyGraph`) and a restore of a backup. Never announce inside a transaction.

Study content made by hand is in two tables (schema 76) apart from what it is about. `learning_items` (`id`, `grp`, `kind`, JSON `data`,
`hlc`, `removed`; `lib/data/learning_repository.dart`) holds named decks (`decks`), saved quizzes with their questions and attempts
(`q:<id>`, `lib/review/quiz.dart`) and the edits of graphs (`g:<uid>`, `lib/graph/graph_edits.dart`); `card_meta` holds the deck a card was
moved to and whether it is suspended, so that `review_cards` and its deck digests look the same to older versions. A changed card text raises
`media['rev']`, which is what makes `card_sync` keep it. Rows merge one by one (`lib/devicesync/learning_sync.dart`) and are in the library
backup. The Learning hub is `lib/screens/learning_hub.dart` with a file for each tab in `lib/screens/hub/`.

Image occlusion cards are `review_cards` rows of kind `region` whose media holds `masks` (left, top, width, height as parts of the picture; an empty `[0,0,0,0]` is a place left by a removed box so the others keep their numbers, ids and history), `ask`, `hideAll` and `rev` (the higher `rev` wins in `CardSync.applyDeck`); `CardRepository.saveOcclusion` is the one writer, `lib/screens/occlusion_editor.dart` the editor, and `ankiCardOf` turns them into pictures with the covers drawn on (or, with `occlusionNotes: true`, into Anki Image Occlusion notes, not tried in a real Anki yet).

A screen that shows a list does not listen to the repositories or wait for a signal from the shell. It holds a `LiveQuery` (`lib/data/live_query.dart`): `start()` runs the query, and a change that its `relevant` filter accepts runs it again after a debounce (150 ms by default), so a sync that writes 500 notes gives one run. It never runs two queries at once (a change during a run gives one more run after it), and after `dispose()` it neither runs nor delivers. The dashboard, the folder view, the trash, the sidebar favourites and the calendar's task list work this way. Tests: `test/data/live_query_test.dart`, `test/data/repo_changes_test.dart`.

## Properties and views of notes

`note_properties` (schema step 70, `lib/data/property_repository.dart`, reached as `NoteRepository.properties`) keeps typed `key: value` pairs per note;
the value is TEXT whatever the type (numbers as typed, dates as `YYYY-MM-DD`, a multi-select as a JSON list, a link as a note id), `hlc` is the version of
that one property and `removed` marks a property taken away (kept so the removal syncs). A change also moves the note's `updated_at`, so the sync sees the
note as newer. The properties are part of the note file (`manifest.json` > `properties`, `NoteFileParts.properties`): `NoteFileService` writes them and,
on restore, takes them in per key, newest version wins (`PropertyRepository.mergeInTxn`), and `NoteMerge.merge` merges them per key in a three-way merge
(so a property changed on one device is never lost to an edit of the text on another). The backup carries them inside each note's file. Saved views are
settings `view:<id>` (`ViewRepository`, listed in `syncedSetting`). The filter and sort of a view are pure (`runView` in `lib/properties/note_view.dart`).
The strip above a note is added by `main_shell.dart` around the editor (not inside the editors), so written notes and page notes have it alike.

## Conventions

* **Words.** Text shown to people is written in English in the code. `l10n/text.dart` exports a `Text` that looks a
  literal up in the language in use; strings built at run time go through `tr('...{n}...', {'n': 3})` or `trCount`.
  The German table is `l10n/german.dart` (add a key there; a missing one just shows English, but `test/german_coverage_test.dart`
  reads the source and fails with the file and the text of every one that is missing; a text that is no word goes in `_asTheyAre` there).
* **Optional services.** A feature that may be off or missing (`ai`, `speech`, `locks`, ...) is a nullable parameter; the
  UI hides its buttons when it is null. This is also how tests build a screen with only what it needs.
* **Models that are downloaded** (`DownloadableModel`) show their state (`notInstalled`, `downloading`, `installed`),
  are fetched on request, and are unloaded again after a while so they do not hold memory.
* **Long work is cancellable** (`AiCancel`) and reports progress; work that must survive leaving a screen belongs to
  a service, not to the screen's `State` (the graph run and the lock timer are examples).
* **Nothing is generated on its own that costs much** (the graph, the facts, summaries): a button starts it, and what was
  made is kept (database and `.notation` file) so it is not made twice.
* **Privacy by default.** Models run on the device; the cloud provider is opt-in and its key is in the system's secure
  storage. Locked notes are not read by the AI, the search, the graph or the previews.

## Tests

`flutter test` runs everything under `test/` (more than 6,000 tests in some 800 files); the plugins with native code need the debug bundle's
libraries on Linux: `LD_LIBRARY_PATH=build/linux/x64/debug/bundle/lib flutter test`.

* Widget tests use `tester.runAsync` with real short delays wherever a database or an isolate is involved (the fake
  clock does not move those) and an in-memory database (`AppDatabase.open(path: inMemoryDatabasePath)`).
* Services take their outside world (network, microphone, models, calendars) as an interface or a function, so a test
  passes a fake: `PhoneCalendarApi`, `CausalLm`, `WhisperEngine`, `MicRecorder`, `TextEmbedder`, ...
* `integration_test/` runs the real models (Whisper, Qwen, handwriting, maths) on a desktop:
  `flutter test integration_test/<file> -d linux --dart-define=MODEL_DIR=...` (each file says what it needs).
* The signalling conformance tests (`test/collab/signaling_test.dart`) start the Dart server themselves; set
  `SIGNALING_URL` to run them against another implementation instead.

## Reading handwritten formulas

`MathService` (`lib/ink/math_service.dart`) is the one object the editor, the maths check and the settings talk to; behind it are two
models, chosen with `FormulaModel` and remembered in the setting `math_model`:

* **TexTeller 3.0** (Apache-2.0, `onnx_texteller_model.dart`): trained on handwriting; about 3 in 4 test formulas read exactly right.
  Two 8-bit ONNX files (encoder 88 MB, decoder 229 MB with a key/value cache, made by `tool/texteller_models.py`), a 448 x 448 gray
  picture with the proportions kept and a **thin pen** (`renderInkForTexTeller`: 0.02 of a letter height; a pen as thick as on the page
  drops it from about 3 in 4 to 1 in 4; only this picture is drawn so, the page is not changed). The decoder keeps its sessions open for
  a while after a formula (30 s on a computer, 6 s on a phone) because formulas are asked for one after the other. The model gives LaTeX
  as it is meant to be read, so `MathVocab.decodeRaw` is used, not `tidyLatex` (which would turn `\partial u` into `\partialu`).
* **Pix2Text-MFR** (MIT, `onnx_math_model.dart`): made for printed formulas, lighter (120 MB) and quicker, poor at handwriting. It is the
  choice for a device that is short of speed or memory.

TexTeller is the default everywhere (it runs on a 2020 mid-range tablet with 4 GB in a few seconds a formula); Pix2Text is the choice for
a device that is too slow or short of memory. A person who only has the Pix2Text files keeps reading with them until they download the
other. The TexTeller files are downloaded from the release of
https://github.com/nfa04/texteller-onnx-8bit, or, in the web build (GitHub's downloads carry no CORS headers), from
https://huggingface.co/nfa04/texteller-onnx-8bit (`MathService.defaultTellerRepo`; `--dart-define=TEXTELLER_REPO=<folder url>` points a
build elsewhere) and checked against their SHA-256 (`MathService.tellerChecksums`) before they are used: a file that differs is
removed. `tool/texteller_models.py` (the maintained copy is in that repository) makes the files again from the published ones.
`InkPrefetcher` forgets the formulas it read with the model before when the model is switched.

## Profiling

`tool/profile_app.dart` measures what a big library costs a release-like (AOT) build: the database, the code that runs at each key and
save, real frames of the editor, and the start of the app. It only works in a folder of its own, never on the notes of the person:

```
flutter build linux --profile -t tool/profile_app.dart
PROFILE_DIR=~/.cache/notation-profile PROFILE_FRESH=1 build/linux/x64/profile/bundle/notation
```

The top of the file says how to pick a part, how to see which functions the time goes to, and how to run it beside an app that is
open. `test/perf/large_pdf_profile_test.dart` does the same for big PDFs. Debug builds and `flutter test` say little about time.

The reference for typing is a document of 100 pages (140 KB of mixed text) on a tablet of about 2016: a key should show in under 50 ms.
`PROFILE_TABLET=1` measures it. One `TextField` cannot do that at this length: a key lays out and paints all of the text.

`PROFILE_ONLY=save` follows a save while a document of 5, 40 and 140 KB is written (a save does not grow with the document: the screen stands
still 6 to 9 ms at the median on a desktop at any of them), and `PROFILE_ONLY=export` makes a PDF, pictures, a `.notation` file, a Word file and
a web page and says for each how long it took and how long the main isolate was busy at a stretch (the screen stood still).
`PROFILE_ONLY=pdfscroll` scrolls through imported PDFs (see "The pages of an imported PDF").

What it taught, for code that runs often:

* **A widget's key says what it is, not where it is.** A key made from an offset in the text changes with each key pressed before it,
  and the widget and everything in it is made anew.
* **`shrinkWrap` builds everything.** A list that can be long goes into a `CustomScrollView` as a sliver.
* **One paragraph has a price.** A `RichText` with widgets in it works out the accessibility of all its text again for each of them.
* **Impeller keeps no pixels.** A `RepaintBoundary` saves painting, but what is in it is still drawn for every frame.
* **What is native is let go of by hand.** `Picture`, `ui.Image` and `TextPainter` live outside the memory of Dart, which does not
  feel them fill up: `dispose` them instead of waiting for a collection.

## The platform look

The app is Material all through. `style/platform_look.dart` dresses it as an iPhone app when that is wanted (Settings > General > Appearance > Platform look: Automatic is iOS on an iPhone or iPad only, or force Material or iOS to try it on any device). `iosLook(ThemeData)` sets `ThemeData.platform` to iOS, which brings the iOS font, the swipe-back transition, the bouncing scroll and the iOS text selection, and restyles the app bar, cards, dialogs, sheets, menus and the navigation bar. `NotationApp` applies it before the accessibility theme, so the accessibility settings win.

Switches, sliders, check boxes and spinners are made with their `.adaptive` constructors (use those in new code; a Radio is not yet). A dialog is *not* made with `AlertDialog.adaptive`: the iOS alert has no `Material` above it, so a text field or list tile inside it would fail. Dialogs are only restyled by the theme.

## Adding a feature: a checklist

1. Put the logic in a service or a pure function, with its outside world behind an interface.
2. If it keeps data: a table (or column) and a migration in `database_schema.dart`, access in a repository.
3. If it should travel with a note: a field in the `.notation` manifest (`note_file.dart`), read and written by
   `note_file_service.dart`. Old files without the field must still open.
4. Wire the service in `main()`, add it to the fitting bundle in `app_services.dart` (nullable, with a flat getter) and read it from `AppScope`; a leaf widget may take it as a nullable parameter.
5. Words in English in the code, a line in `german.dart`.
6. A unit test for the logic, a widget test for the screen, and a short section in [features.md](features.md) for what the person sees.

## The note content core

The note content (the model, the `.notation` file, the live-session host) is kept free of the editor so that it can run in a program with no Flutter widgets (a server that hosts live sessions). `test/core_imports_test.dart` follows the imports from `collab/replica.dart`, `text_crdt.dart`, `host_desk.dart`, `note_holder.dart`, `pdf_transfer.dart` and `data/note_file.dart` and fails when one reaches `screens/`, `widgets/`, `editor/`, `block_editor/`, `spelling/`, `l10n/`, `markdown/live_markdown.dart`, or Flutter's widget, material or cupertino libraries. (`dart:ui`, `foundation` and `services` are still allowed.) What had to move for that:

* **Text boxes hold data.** `TextBoxWidgetModel` keeps plain data; the controller, focus node and undo history are made by the `TextBoxEditing` extension (`lib/editor/text_box_editing.dart`) and kept in `editorSide`, let go of by `dispose`. The rich text model (`models/rich_text.dart`, spans and attributes) is data too; the `TextEditingController` over it is `RichInlineTextController` in `lib/editor/rich_text_controller.dart`.
* **Words for the person** that content code says ("Untitled", "The strokes of the file are cut off") go through `contentTr` (`lib/core/content_text.dart`), which only fills in `{name}`; the app sets `contentTranslator = tr` at start. The German-coverage test reads the literals given to `contentTr` like those given to `tr`.
* **Brushes** are split: `brush_ids.dart` (ids), `brush_desc.dart` (the designed numbers, the id and the file) and `brush_build.dart` (the `BrushDescBuild` extension that makes the brush classes and icons from them). A PDF's page arrangement is `pdf/page_arrangement.dart`, a reading of handwriting is the record in `data/ink_read.dart`, and the box round a stroke is `models/stroke_bounds.dart`.

New code in the core must not import from the editor or a screen; put the part that needs one behind an interface or an extension in the editor, as above.

## Exporting a note without the editor

`NoteExportService` (`lib/export/note_export_service.dart`) exports a note from what is stored: a PDF, pictures, SVG, OpenRaster, Markdown. The drawing code (`note_pdf_export.dart`, `note_pictures.dart`) reads an `ExportScene` (`export_scene.dart`): what is on the pages, the layers, the page sizes, and the few things only a screen can say (a text box's laid-out height, a PDF page as a picture, a place to draw text out of sight). The open editor makes a scene from what it holds in memory (`_exportScene`), the service makes one from `loadNote`, so a closed note, a whole folder (`exportMany`, the selection's Export button), an automation and the MCP tool `export_note` all use the same code. Text, formulas and written documents are drawn by widgets: the service gets a place for that from the shell (`host`); without one a PDF writes formulas as they are and a picture of text fails with a message. Locked notes are refused.

## Handwriting as text in an exported PDF

A PDF viewer selects, copies and searches text it finds in the file, and finds none in a line drawn with a pen. `lib/export/pdf_ink_text.dart` puts
the text of the handwriting under the ink, in PDF text mode 3 (neither filled nor stroked: nothing is drawn, the viewer still has the letters).

* What the writing says is not read for the PDF alone. The search keeps it (`ink_text`, by the key of the block of strokes, see `InkIndexer`), an open
  note has more in `NoteInkReader.prefetcher`; `PdfInkText` takes both, and reads the blocks that have none with the handwriting reader, for at most a
  minute (the rest is counted in `unread` and told to the person). A block that was read and came out empty is not read again.
* Where the text goes: `inkTextLines` cuts the strokes of the block into lines with `groupIntoLines`, the same cut the reader made, so line *n* of the
  text is the *n*th line of writing. When the numbers differ the block is cut into equal rows. The reader gives no box for a word, so a line is one
  string, stretched (`Tz`) to the width of its ink: a viewer marks a word about where it is written, by the width of its letters.
* Only the strokes the page shows are used: nothing from a hidden layer is read or written into the file.
* The font is the built in Helvetica, which costs the file nothing; letters it cannot write (Greek, say) are left out. A font to embed would carry them,
  and the file would grow by its size.
* It is in `buildOverlayPage` (`lib/export/note_pdf_export.dart`), so it holds for all three exports (a note, an imported PDF with the overlay merged on, the rasterised fallback). The
  setting `pdf_handwriting_text` (on unless `0`) switches it off. Formulas (LaTeX) are not put in.

## Brush lines in an exported PDF

A brush (`lib/models/brush.dart`) makes an `Outline` (`lib/models/outline.dart`), not a bare `Path`: the polygons, circles and ribbons it is made of,
with the `Path` for the screen made from them the first time it is asked for. `drawBrushOnPdf` (`lib/export/pdf_brush.dart`) writes those pieces
as they are: a polygon as its corners, a circle as four curves, a layer made only of ribbons of one thickness (the airbrush's rings, the marker) as their
lines stroked that thick with round ends and joints, which is the same shape. Each layer is one fill, so where its pieces overlap it is no darker,
as on the screen. Points are rounded to hundredths.

* Before this the outline was followed in steps of 1.5 (a `PathMetrics` call and a `lineTo` for each), and a ribbon is a quad and a full circle every
  3 units: one airbrush line came to 1.5 MiB. A page of six lines of every brush now draws in about a tenth of the time (11.5 s to 0.9 s in a debug
  test run) and is 2.7 MiB instead of 17.6.
* What the screen blurs (`BrushShape.soft`) the PDF cannot: it draws the plain layers, as before.
* Charcoal is still big (about 180 KiB for a line 215 long, uncompressed, as before): its streaks are ribbons of many thicknesses in one layer, so they
  are quads and circles. Drawing each layer opaque in a transparency group painted at the layer's opacity would let them be strokes, at the cost of a
  group per layer for the viewer to render; not done.
* **The pen's pressure** (`drawPressureLineOnPdf`): a line the screen draws with pressure (`drawsWithPressure`, with the stylus sensitivity the
  pages use) is, if opaque, its points stroked in runs of one width; a new run begins where the width has changed by `pressureWidthStep` (0.1, about
  0.04 pt either way, below a 1200 dpi dot), and a segment whose ends differ by more is cut into pieces of a step. That costs about twice a line of one
  width, where the exact outline (a quad and a circle a point) costs over ten times. A see-through line is its exact outline filled once, as runs
  would overlap darker at their joints. Before, every pen line was written one width all along.
* `test/pdf_brush_test.dart` draws a line of every brush, and pen lines with smooth and jumping pressure, through PDFium and compares them with the same
  shapes drawn by Flutter, pixel by pixel.

## The pages of an imported PDF

PDFium does one thing at a time, on pdfrx's isolate. What the editor asks of it goes through `PageJobs` (`lib/pdf/page_jobs.dart`):

* **Ranked when it starts, not when it was asked for.** Each time something can start, `_jobRanker` ranks what waits: the pictures of the pages on
  screen, what is on screen of them made sharp for the zoom, their words, then the pages ahead of the reading (`_pagesAhead`) and their words, then
  those behind. A page that is built (`_BuiltPage`) is never dropped; anything else out of reach is dropped, and called off if it runs (pdfrx 2.11
  renders in slices of about 8 ms and looks at its cancel token between them). One job runs; one wanted much more may start beside it.
* **Nothing starts during a fling** of more than two pages a second (`_flingingPast`): what it passes would be drawn after it is gone, in front of
  the page it stops on. Before, a fling or a drag of the scrollbar asked for every page it passed, and the page it stopped on came last (1.8 s for
  scans, 2.5 s for drawings after 15 jumps).
* **A picture is as wide as the screen shows the page** (`pagePixelWidth`: in steps of 256, never more than the dpi of the settings): about 1280
  pixels on a tablet instead of 1654 to 2067. The dpi setting is the most, and what exported pictures of pages use.
* **Zoomed in, only what is on screen is rendered sharp** (`_SharpPatch`, `renderPageRegion`), with a quarter more around it, once the zoom and the
  scrolling have settled. It used to be the whole page at up to 4800 pixels across (64 MB) for each page near the screen.
* **The words come apart from the picture** (`PdfPageWords`): the picture shows when it is drawn, and the text layer of the page gets its words
  when they are read. pdfrx's reading order and line breaks and `linesOf` run on another isolate (`pdfWordsOf`); on the main isolate they held the
  screen still for each page that came in. `_RawTextPage` gives pdfrx's text layout the raw text there, so it is pdfrx's own code that runs.
* **The scrollbar's preview** shows the page's picture if it is kept, else a small one of the page under the finger only.

`PROFILE_ONLY=pdfscroll` reads, flings and jumps through PDFs of dense text, scans and drawings. The text layer was once a `Text` per word inside
a `SelectionArea` (jumps stalled the main isolate up to 450 ms: sorting the selectables, laying out the paragraphs, semantics). It is one render
object per page now (`PdfTextLayer`, `lib/pdf/pdf_text_layer.dart`): it takes part in the selection as one `Selectable`, hit-tests from the word boxes,
lays out no text and draws only the selection. A dense page's model takes well under a millisecond to make; 15 jumps through a 60-page text PDF
leave the main isolate still for up to 26 ms (AOT, desktop; test/pdf_text_layer_cost_test.dart guards the cost of the model and of mounting layers).

### A note with several PDFs

A note can hold more than one PDF, each kept as its own file (never merged). `NotePdfs` (`lib/data/note_pdfs.dart`) is the files plus a page table: page `n` of the note is `layout[n]`, a reference to page `p` of file `f` (or a blank notebook page). Moving, deleting or inserting pages in such a note only changes the table (`_reshapeTable`), so pages can be put in any order across files and nothing is rewritten; the file of a deleted page keeps it, hidden. A note with one PDF has no table and works as it always did; adding a second PDF turns it into one (and undo turns it back). `NotePdfDocument` composes the pages of the open files for the editor, so rendering, words, zoom and export read `pages[n]` as before. Stored in `notes.pdf_files` (the first file is also in `pdf_name`/`pdf_path`/`pdf_sha256`) and in `.notation` as `source.pdf` plus `pdfs/<n>.pdf`. Only PDF export gets one PDF made by `combinePdfFiles`.

* **Editing inside a PDF** (document mode, translate with PDF): `NotePdfEditor` (`lib/pdf/note_pdf_editor.dart`) works by page number of the note and sends each call to the file the table says, opening a file's `PdfContentEditor` when one of its pages is first edited. An edit writes a new version of that file only (`_showTableFile`); the other files and the table stay. Undo of an edit is `(old path, old sha, new path)`. `_fileHeads` maps the path a file had to the file it is now, so a step taken back or redone later (an add/remove/reorder, which hold the table as it was) still finds the edited file (`_applyTable` resolves through it).
* **Live sessions**: `SharedPdf` carries the other files (`more`) and the table (`layout`). The whole set goes on welcome, on adding/removing/replacing files and on undo of those; a new order of pages alone is the small `PdfLayoutChange` (`layout` message: the order plus the page count of each file, applied only to a note with the same files). A guest of any kind (open editor, headless note, a note made from the welcome) ends with the same files and table; a table can turn into one PDF and back. An edit of a PDF's own text (or its undo, or a translation) is announced 0.7 s after the last change as the whole set (`_announcePdfContent`, one file or several), so a run of edits sends the files once.
* **Sync and copies** go through the `.notation` file. A restore into a note keeps the PDF files it has when the same checksum comes again (so a changed order of pages writes nothing); eight 4 MB files export in about 0.2 s and restore in 0.4 s.


## Live sessions: texts that are merged, and lines that are seen while they are drawn

* **Everything but text** is merged element by element: a stroke, box, picture or mark is replaced by the later change (`Replica`,
  a Lamport `Version` per change; a deletion wins within a generation).
* **The text of a box and of the written document** is merged character by character (`collab/text_crdt.dart`, an RGA sequence):
  every character has an id `(counter, device)`, is put in after the character it was typed behind, and a deletion keeps its place as a
  tombstone. Any order of delivery, twice or late, gives the same text everywhere; a change whose parent has not come yet waits for it.
  Formatting is a set of pieces (`TextMark`: tag, first character, end character, kind, value) on characters, not offsets; taking one
  away keeps its tag so a late copy cannot bring it back. Per kind the highest tag wins where pieces overlap, so two people making
  different words bold both keep it, and un-bolding does not remove bold another added unseen. The place/look of a box is a register
  per part (`at`, `size`, `fs`, `style`, `ly`, `gr`, versions in `gv`): a move and a restyle made at once are both kept.
  A change carries `tc` (characters, deletions, marks typed since the last one; whole on first sight, in a welcome and in `_sendAll`).
* **Collecting deleted characters**: a guest with enough tombstones (`TextCrdt.collectAfter`) and nothing unsent sends `seen` with a
  fingerprint of its text (`digest`) every `CollabSession.collectEvery`; when every guest of protocol 2 has the host's fingerprint, the
  host collects (`collect`): dead characters and taken-away tags are removed, marks on them move to the next survivor, ids go to a
  `gone` list, `epoch` rises, and the whole text goes out. Guests that were at that point collect the same; others (away, stale) rebuild
  from it (`_rebase`): what they typed that the host lacks is typed again as copies (`copyOf`, deduplicated deterministically so several
  devices doing the same give one copy). A host app restarted from the saved note has texts under new ids: guests take them by comparing
  texts (`adoptUnrelated`, `Replica.startOver`).
* **Protocol version** (`CollabSession.protocolVersion`, `pv` in join/welcome): with an older guest the host gives whole texts
  (`withWholeTexts`, with a fresh version so the old app's last-writer-wins accepts them), takes its whole texts as edits against the
  text it was last given (`applyWhole`, bases kept per device) and sends it no wet ink; with an older host a newer guest behaves as an
  old app. Collection waits only for protocol 2 guests.
* **Edits are taken in as they are made**: `CollabSession.localChanged` (called at every change of a text controller) runs
  `Replica.capture`, so each edit is one diff of one place (`collab/text_diff.dart`: common start and end, then the place where a word
  begins among the places that give the same text). Several edits found at once can only be guessed (word by word, Myers); in a text full
  of `[`, `:` and spaces a guess can put one person's word into another's - the reason for capturing.
* **Wet ink** (`collab/wet_ink.dart`): while the pen is down, the stroke is held back from the replica (`Replica.holdBack`) and sent as
  `wet` messages with only the new points; a lane per link (`WetLane`) sends the next message only when the link took the last (and at
  most every 120/350 ms on a fair/poor link), so a slow link gets fewer, bigger messages. A shape being drawn is a new `revision` (sent
  whole). A gap (a lost message) waits for the whole line, which a link that was made again gets. The host relays from its own copy.
  The wet line goes when the finished stroke arrives as an ordinary change, when the drawer says it was not kept (`x: 2`), or when nothing
  more comes (`WetBook.staleAfter`); a stroke the screen never ended is given up on as kept after `WetBook.abandonedAfter`.
* Tests: `text_crdt_test`, `replica_text_test` (shuffled, doubled, lost changes, then states), `text_live_test` and `wet_live_test`
  (sessions over links that drop, die silently and are slow; seeded chaos runs), `editor_wet_ink_test` (the pen in the editor).
* Symmetry copies of a stroke are wet too (a mirror line grows live); `WetLane.batch` sends several lines in one message.
* Tests also: `text_collect_test` (formatting conflicts, collection with lost/doubled/reordered messages, devices away and back, split hosts).
* Not done / unverified: real WebRTC and a real tablet were never tried (tests use in-memory links). A device that comes back after a
  collection with offline edits rebuilds by retyping; words typed after a character others deleted and collected, from a device that
  never saw the collection outside the resume flow, are dropped (logged as `lost`). An older app's simultaneous edits to one text are
  merged only against the text it was last given, so a very old base can mis-place them.

## `CollabSession` and `DeviceSyncService` are hubs of small parts

Both classes were over 1 700 lines of state that everything touched. Each is now a hub that keeps what several parts share and hands
the rest to parts that own one thing each and talk to the hub through one abstract interface (no `part` files; a part has its own
state, its own file and its own tests through the hub's public behaviour). The public API of both classes is unchanged: what moved is
reached through one-line delegates. The test suites (`test/collab`, `test/devicesync`, with the crowd and race tests) are the net.

* **`collab/session.dart`** (`SessionHub` in `session_hub.dart` is what the parts may ask): `Heartbeat` (the sealed question every few
  seconds, the `LinkStats` of every link, the bands the host tells the guests), `RosterKeeper` (the signed roster, the members, who
  signs, the key of the host a guest trusts), `SuccessionKeeper` (the host's choice of successors and the vetoes) and `WarmLinks` (a
  guest's links to the successors), `PdfTransfer` (the PDF in the welcome, replaced, rearranged, re-ordered; `SharedPdf` and
  `PdfLayoutChange` live here), `WetInkLanes` (the lines being drawn and their lanes), `PagePresence` (who has which page in view),
  `ReadingsShare` (who reads handwriting and checks maths), `TextCollector` (collecting deleted text), `NoteHolder` (the screen's note or the
  headless copy, and what comes in meanwhile), `HostDesk` (the host's door: join requests, admission, resume tokens) and `GuestLink` (a
  guest's join, welcome and way back). `SessionPeer` (`session_peer.dart`) is one link; the enums and plain types are in
  `session_types.dart` (re-exported by `session.dart`). The session itself keeps the state all share (state, participants, links,
  replica), the ops that go out and come in, and the end.
* **`devicesync/device_sync_service.dart`** (`SyncHub` in `sync_hub.dart`): `IdentityKeeper` (who this device is, the self-check),
  `SecretRotation` (the new secret after a device was taken out, the visits to the old room), `TemporaryBrowser` (a browser that is here
  for a while: leave guard, lazy notes, the temporary devices), `Pairing` (the offered link, the requests, the join, the browser's code;
  `JoinRequest` lives here), `SyncRooms` (the room: opening and closing as the wishes say, "here"/"gone", who is online) and `SyncRun`
  (when to sync: changes, heartbeat, "sync now", the looks; and one meeting from connection to outcome). The service keeps the
  settings, the profile secret and server, the list of other devices, the live sessions (`device_sync_live.dart`, an older `part`) and the
  end. Device trust (`device_trust.dart`), the incremental manifests (`sync_peers.dart`) and the blobs (`blob_exchange.dart`) are as they were.
* **`automations/automation_service.dart`** (`AutomationHub` in `automation_hub.dart`): the service (1 790 lines before) keeps the rules, what was
  acted on (`fired`, `seen`), what it was given and the public API. `RunLog` (`run_log.dart`: the run log, the zone that notes the steps for
  Take back, and the undo; `RunRecord` and `UndoStep` live here), `BackgroundWork` (the queues of ink, assistant, files, sorting and PDFs),
  `AutomationTriggers` (`automation_triggers.dart`: an event on the bus, the minute and the day, the scans for dates and to-do lines;
  `ScanReport`), `RuleRunner` (`rule_runner.dart`: which rules are for a note, chains, and the one table that hands an action to its group;
  the labels and fields of the actions stay in `automation.dart`, which the screens and the assistant read) and `RuleTools` (writing rules,
  the preview). One file for each group of actions: `actions_notes.dart` (text boxes, daily note, template, title, citation),
  `actions_organise.dart` (tag, star, folder, sorting, the questions on the dashboard), `actions_ai.dart` (summary, outline, translation,
  flashcards), `actions_calendar.dart` (tasks, reminders, meeting notes), `actions_ink.dart` (reading handwriting), `actions_export.dart`
  (PDF and pictures, cloud accounts), `actions_files.dart` (note file, library backup) and `actions_extension.dart` (an extension's action
  and its reactions). The public API of `AutomationService` is unchanged.
* Adding a state: put it in the part that owns the thing; if another part needs it, give the hub (or the owning part) a named member -
  do not reach into a private field. Parts never import each other's privates; they go through `hub.<part>`.

## The block editor

A long document cannot be written in one `TextField`: it lays out all of its text at each key (44 ms at 120 KB on a fast desktop with no
app code at all). `lib/block_editor/` writes it line by line, and is the only editor of the written document.

* The `LiveMarkdownController` is still the only truth: text, selection, attributes. Everything else that changes the document (the toolbar, the
  assistant, undo, collaboration) changes it as before, and the editor follows its notifications.
* `DocumentLines` holds one `DocumentLine` per `MdBlock` (a blank line is a block too). A line keeps its id and height while the text around it
  changes. `parsedText` says which lines changed.
* Only the lines around the screen exist (half a screen either way), each a `RichText` of its own under a `RepaintBoundary`, placed by
  `RenderBlockColumn` in a box as tall as the whole document. Each line has a `_Look` in its own coordinates, which is why a key
  rebuilds one line: the lines after it only move. A callback in a line (a tick box, a link) asks where the line starts when it is called.
* A line is drawn by `_LiveBuilder` from a `LiveSource` that holds only that line, with its places counted from its start. What lines know of each
  other is in `LiveFacts`, looked at again after the frame, and only when a change touches something that can matter.
* The keyboard is told of a small stretch of the text around the caret (`_imeRoom`), through the delta model.
* The lines are on sheets of paper, as in the read view: `DocumentLines` places each one, going over to the next sheet between two wrapped rows (`DocumentLine.breaks`), never inside a table or the like, and after a page break. A line does not know of its gap: its render object draws its rows either side of it, and `shift` and `natural` turn a place in the line into where it is drawn and back. A key that changes no height places nothing.
* Heights are estimates until a line was laid out; in idle time a few lines to a frame are. A line above the screen that turns out another height
  does not go into the layout: it is applied between frames, together with the scroll correction (`correctBy` during layout comes too late for
  the viewport, and the page jumps).
* What sits over the page must not repaint with it: `RenderBlockColumn` has its own boundary (a layout repaints the object itself), the sheets are
  drawn only near the screen, the side ruler has its own boundary, and `FollowingToolbar` rebuilds the toolbar only when something it shows changes.
* `MdBlock.shifted` is O(1): runs and markup catch up when read.

### Opening a long document

A note opens in the read view, which has to lay out all of the text to know where the sheets end. In one frame that stood still for as long as the
document is long, and a spinner would stand still with it. `LivePieces` holds the pieces of the text as far as they were made, one list for the view
that is measured and for the sheets: a `LiveMarkdownView` with `inTurn` makes as many to a frame as take a few milliseconds, so that the first sheets are
there at once. `documentSheetBreaks` keeps what it found of each piece (`known`), and the sheets are worked out again at most every 250 ms while
pieces come in. A note opened to go to a page or a find takes all of them in the first frame (`LivePieces.atOnce`), which has to know where the end is.
All of the text is laid out once, unseen; only sheets near the screen show theirs (`_sheetsNear`), and that follows `ScrollMetricsNotification` too:
a place the layout puts right tells no scroll listener.

### Zooming far down a note

`PageList` is told the height of every page (`_pageExtent`) and the total, so where each page is and where the list ends are known whatever is built.
A `SliverList` keeps the pages it has built where they were when their size changes, which is another page than the one worked out, more so the further
down, and it only guesses its length. A height that changes must go through `setState`, and each page sits in an `OverflowBox` for the frame until then.
`_setZoom` changes the size and the scrolling for the same frame: `moveWithZoom` sets the position silently, since a jump would be sent back when the new
position is past the old end. Listeners are told after that layout, the editor first (`pageResized`): it adds the distance scrolled to the last layout,
which does not hold across a change of size.

Numbers and how to get them: `tool/profile_app.dart`.

On a touch screen: a long press goes by whole words from the word pressed, a finger only selects in text being written (else it scrolls), and the
menu is part of the text's tap region, stands over the selection, follows it (`_followMenu`) and goes when it has left the screen. The caret moves the
page only when it moved (`_caretWas`): a notification of the spell check is no reason to scroll back to it. The formatting bar at the side keeps the shape
it has without a keyboard and scrolls (`SteadyBar`): in the height a keyboard leaves it would go to more columns, each taken from the width of the page.

What the system adds to a keyboard is in `block_editor/block_input.dart`, written like the framework's own text field does it (and none of it tried on
a device yet):

* The floating cursor of iOS (`updateFloatingCursor`): a cursor is drawn where the finger is, the caret at the place it would go to (`_Floating`, painted by
  `_RenderBlockMarks`), and the selection goes there at the end, unless the keyboard made a selection meanwhile (two fingers). The framework drops the place
  the start message carries and counts every update from nothing: the origin here is the start's offset, which is zero.
* Scribble on iPadOS: the editor is a `ScribbleClient` (`TextInput.registerScribbleElement`), and `_sendRects` tells the system where the letters of the
  keyboard's window are (`SelectionRect`, positions are those of the window, not of the document), debounced and after a frame, for what is on the screen.
* Stylus handwriting on Android 13 and up: a pen down on the text puts the caret there, makes sure of the connection and calls `Scribe`; what it reads
  arrives as deltas like keys.
* Pictures from the keyboard: `BlockEditor.onContent` makes the config declare `blockContentTypes`; `_insertKeyboardPicture` keeps the picture with the note
  (`DocumentImages.forKeeping`: PNG, JPEG and GIF as they come, anything else as PNG, because the exports know only those) and writes `![Picture](image:...)`.

* Pen gestures inside the editor (`pen_gesture.dart`, `_BlockPen`), for where nothing else takes the pen: a `Listener` follows a stylus stroke, and when
  the pen lifts `recognizePenGesture` looks at it, by the height of a line (a gesture is the size of a word): a zigzag over words deletes them (whole
  words, and a space with them), a loop selects them, a short stroke down between two letters makes a space, down on a space takes it away. Anything else
  is the drag that selects, as before. The gesture must lie over the text it names, and a finger or a mouse never makes one. Where the system takes the
  pen (Scribble, the handwriting of an Android keyboard) the stroke is cancelled before it ends and nothing happens here. Thresholds are guesses from
  synthetic strokes; a real hand on a real tablet may need them moved (the numbers are in `recognizePenGesture`).

Known gaps: Scribble's text placeholder (`insertTextPlaceholder`: the system asks for room where the pen writes; none is made, the text is put in when the
writing is read); the system's own handwriting gestures on Android (cross out, join) are not handled, since Flutter's Android embedder has no `performHandwritingGesture`; the spell check still reads all of the
text a moment after typing stops (`recheckSpelling`), which is a pause on a slow device with a long document.

## Spell checking of handwriting

The words of the handwriting are checked with the same dictionaries as text boxes (`SpellService`, tool "Spell checking"). The
background reader (`NoteInkReader`, which also keeps the readings for the search and the PDF text) reads the note when a dictionary is on;
`misspelledInk` (`lib/ink/ink_spelling.dart`) takes the readings, cuts them into lines with `inkTextLines`, and places each unknown word by
its share of the line (the reader keeps no box per word, so the underline is near the word, not exact). Words of up to two letters are left
alone. The editor (`editor_ink_spelling.dart`) draws a wavy red line under the word and a tap offers suggestions (copied to the clipboard,
the ink cannot be changed), "Add to dictionary" and "Ignore". A changed block has a new key, so its old underlines go until it is read again.

## What is read of the handwriting is read once

`NoteInkReader` keeps what the background reader read, so that a note opened again reads nothing it read before:

* The text of each block of writing goes to `ink_text` (the search, the PDF text and the spell check use it), always by block, also while
  the maths check reads by rows: the rows' text is joined, a line to a row, and given back to the rows when the note is opened again
  (when the lines are as many as the rows). Formulas (of blocks and rows) and conversions of a selection that is not a whole block go to
  `ink_reads`, which the search does not look at; a conversion is kept with the ids of its strokes and dropped when they change.
* Everything is named by `InkCluster.keyOf`, made of the ids, widths and points of the strokes rounded to tenths through 32-bit numbers:
  points are stored as 32-bit numbers, and a stroke just drawn (64-bit) must have the same key as when it is loaded again.
* While the kept readings are loaded the prefetcher holds (`holding`), so a reading that starts early does not read them twice.
* Nothing is kept for a locked note; the lock clears `ink_reads` with `ink_text`.

A language that is on for the spell check but whose dictionary files are missing (a failed download, settings brought from another
folder of the app) is downloaded again at the start (`SpellService.load`): it does not quietly check nothing.

## Embeds and block links

`lib/markdown/note_embeds.dart` holds the pure parts (`![[Note#Heading]]` / `^id` parsing, section and block extraction, the loop and depth rule) and the resolver (`EmbedResolver`, one per app in `AppServices.embeds`, found through `AppScope` or an `EmbedScope`); `note_embed_view.dart` is the live view (a `LiveQuery` on the repository changes), drawn by `LiveMarkdownController` for a paragraph that is only an embed. `[[...]]` links parse to runs with the target `wiki:Note#fragment`; `note:<id>#^id` is the stored form of a link to a block.
Opening a note at a place goes through `NavigationRequests`: `OpenNoteRequest(noteId, fragment: '^id' | 'Heading')`, then `showFragment` once the shell has focused the note; the block editor of the active note scrolls there (an editor that is open at once, one that is loading when it has the text).
