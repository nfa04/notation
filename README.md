<p align="center"><img src="branding/logo-512.png" alt="Notation" width="128"></p>

# Notation

**Write by hand. Find it, check it, keep it.**

Notation is a note-taking and PDF app for the pen and the keyboard. It reads your handwriting, runs its AI on your own device,
and syncs your devices with each other without an account. It is free and open source, and runs on Linux, Windows, macOS,
Android, iOS and in the browser, all from one Flutter code base.

It is an early beta: it works and is used every day, but expect rough edges. Bug reports are welcome.

## What you can do with it

- **Write with a pen that feels like a pen.** Pressure, tilt, palm rejection, side-button actions. Rough lines snap straight and
  rough circles become clean shapes. Brushes, layers, a designer for your own brushes.
- **Turn handwriting into text.** Circle a block and get text, or a handwritten formula as LaTeX. The reading happens in the
  background, search finds your handwriting, and the camera scans paper pages.
- **Annotate PDFs.** Lecture slides and papers, with searchable text, several PDFs in one note, and PowerPoint import.
- **Write documents.** Headings, tables, code, formulas, footnotes and citations with ink in the same note. Export to PDF, Word,
  HTML, Markdown, plain text or LaTeX.
- **Check your maths.** Write a solution by hand and get a tick or a cross beside each line, with what it should have been.
- **Draw diagrams from text.** Mind maps, flowcharts, automata, trees and graphs from a typed list or a sketch.
- **Study what you wrote.** Flashcards with spaced repetition, quizzes, courses with grades, practice exams, and study plans
  that put sessions on a calendar. Export to Anki.
- **Ask your notes.** An assistant answers from your notes and names the pages it used. In agent mode it changes things only
  after you allow each kind of change.
- **Sync without an account.** Pair devices with a link or QR code; they connect directly and encrypted. Or sync through your
  own Nextcloud, S3, Dropbox or OneDrive folder. Share a note live with other people, or as a copy.
- **Keep it private.** No account, no ads, no analytics. Handwriting, maths, speech and the assistant run on the device. Notes
  can be locked with AES-256 and stay out of search and out of any agent's reach. See [docs/privacy.md](docs/privacy.md).
- **Extend it.** Automations, extensions with a documented API, and an MCP server so an AI agent on your computer can use your
  notes.

The language models, the handwriting and speech models and the dictionaries are not bundled. The app downloads one from inside
(Settings → AI and models) when you first use a feature that needs it.

Every feature in detail: [docs/features.md](docs/features.md).

## Install

Download it from the [releases page](https://github.com/nfa04/notation/releases/latest):

| System | File |
|---|---|
| Windows | `Notation-windows-x64-setup.exe` (or the portable `.zip`) |
| macOS | `Notation-macos.dmg` |
| Linux | `Notation-linux-x86_64.flatpak` |
| Android | `Notation-android-arm64.apk` (almost every current phone and tablet) |
| iPhone and iPad | through AltStore, see the guide |

Notation is not signed with a paid developer account yet, so Windows and macOS warn you on the first start.
[docs/install.md](docs/install.md) explains how to get past that, how to set up iOS, and how to check a download.

## Build it yourself

You need [Flutter](https://flutter.dev) (the version CI uses is in [CONTRIBUTING.md](CONTRIBUTING.md)).

```
flutter pub get
flutter run -d linux        # or windows, macos, or a connected Android/iOS device
flutter test
```

On Linux the native plugins need a few system packages; the full list, the way to run the tests and what CI does are in
[CONTRIBUTING.md](CONTRIBUTING.md) and [docs/development.md](docs/development.md).

## Documentation

Start at the **[documentation hub](docs/README.md)** for the full index.

| If you want to... | Read |
|---|---|
| Browse all docs & UML diagrams | [docs/README.md](docs/README.md) |
| Understand the architecture & 12 subsystem deep dives | [docs/architecture.md](docs/architecture.md) |
| Install the app (desktop, mobile, web) | [docs/install.md](docs/install.md) |
| See everything it can do | [docs/features.md](docs/features.md) |
| Build, test and know what CI checks | [docs/development.md](docs/development.md) |
| Write an extension or an automation | [docs/extensions.md](docs/extensions.md) |
| Let an AI agent use your notes (MCP) | [docs/mcp.md](docs/mcp.md) |
| Know how sync between devices works | [docs/profile-sync.md](docs/profile-sync.md) |
| Know what leaves your device | [docs/privacy.md](docs/privacy.md) |
| Understand the knowledge graph | [docs/graph-architecture.md](docs/graph-architecture.md) |
| Make a release | [docs/releasing.md](docs/releasing.md) |
| Translate the app | [docs/translating.md](docs/translating.md) |

The design rules for the look of the app are in [DESIGN.md](DESIGN.md).

## Contributing

Bug reports with steps to reproduce are as welcome as code. See [CONTRIBUTING.md](CONTRIBUTING.md). Security problems go
through [SECURITY.md](SECURITY.md), not a public issue.

## License

Notation is free software under the [GNU Affero General Public License v3.0 or later](LICENSE). You may use, study, change and
share it; if you distribute a modified version, or run one as a network service, you must offer its source under the same
license. Third-party components keep their own licenses (see `assets/licenses/`). An [additional permission](LICENSE-EXCEPTION)
lets the app be combined with, and shipped next to, the closed-source hardware acceleration libraries of GPU makers (CUDA,
OpenVINO, ROCm and the like).
