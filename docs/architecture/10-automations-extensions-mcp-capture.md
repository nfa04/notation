# 10 — Automations, Extensions Sandbox, MCP Server & Capture

This volume documents Notation's extensibility and integration layer: the `AutomationService` hub (with Dart `Zone`-tracked undo and 8 action groups), the QuickJS (`jsf`) isolated extensions runtime (manifest v2, 19 permissions, Ed25519 store v2, 10 bundled extensions), the desktop MCP server (HTTP + stdio bridge, 55 tools, rate limits, approval gates), and quick capture / `notation://` deep-link routing.

**Key source locations:** `lib/automations/`, `lib/extensions/`, `extensions/`, `lib/mcp/`, `lib/ai/command_catalog.dart`, `lib/capture/`, `tool/uninotes_mcp.dart`.

---

## 0. Unified `CommandCatalog` (`lib/ai/command_catalog.dart`)

`CommandCatalog` maps capabilities across AI Agent tools (`agentTools`), extension API calls (`ExtensionRuntime._dispatch` + `ExtensionPermission`), and MCP tools (`mcpToolKinds`) under one `CommandRisk` classification (`read`, `write`, `destructive`). `test/command_catalog_test.dart` enforces parity across all three surfaces and `MagicExtension._uses`. `notation.notes.read(id, { page })` accepts an optional 1-based `page` argument matching `ExtensionApi.readNote`.

---

---

## 1. Automations Engine (`lib/automations/`)

`AutomationService` (`automation_service.dart`) implements `AutomationHub` (`automation_hub.dart`), holding rules (one synced setting each, `automation:<id>`, without status, see below; per-device `automations_status`), `_fired` dedup keys (`automations_fired`), and `_seen` timestamps (`automations_seen`, max 4000).

**Where the rules are kept** (`AutomationRules`, `lib/data/automation_rules.dart`, used by the service, the device sync and a restore). Each rule is its own setting `automation:<id>`: the rule as canonical JSON, or empty once deleted. So rules made or changed on two devices at once are all kept, and of an edit and a deletion of one rule the later counts. Versions up to 0.3 know only the setting `automations` with the whole list, which is still written (`publish`) as a copy for them. What arrives there is read into the rules (`take`), never stored over them. Every rule of the copy has two entries in `params`, which an old version keeps in a rule it did not edit: `_was` (a digest of the rule) and `_mirror` (the digests of all rules of that list).

| In a list from a device | What happens here |
|---|---|
| a rule that looks as `_was` says | nothing (not touched there); if this device never had it, it is taken with the oldest version there is, so that a tombstone from a new device wins |
| a new rule, or one changed there later than here | taken over |
| a rule `_mirror` names that is missing | deleted, unless it was changed here since or has an action old versions do not know |
| a differing rule in a list without the two entries | the later one wins and what it replaces is kept as a switched-off copy `<id>~<digest>`; nothing is deleted |

The list is taken over at the start (`takeStored`), when it arrives from a sync, and from a backup that has no entries in it (`restore`: rules that are missing or were deleted come back). Limits: an old version that deletes every rule it has leaves nothing to compare, so the rules stay; through a cloud folder an old device that takes a newer list before it has uploaded a rule of its own loses that rule on its side, as before.

```mermaid
classDiagram
    class AutomationService {
        +AutomationHub interface
        +List~Automation~ _all
        +Set~string~ _fired
        +Map~string, int~ _seen
    }
    class RunLog {
        +Zone #automationUndo
        +Zone #automationDeferred
        +Zone #automationInline
        +undo(RunRecord) (9 undo kinds)
        +cap: 40/rule, 300 total
    }
    class BackgroundWork {
        +5 serialized queues:
        +ink / assistant / files / sorting / pdfs
    }
    class AutomationTriggers {
        +onEvent(AppEvent) (skips locked notes)
        +scanTodos() / scanForDates()
        +checkEventsStarting() (10m cache)
        +checkStale() / checkMirrors()
    }
    class RuleRunner {
        +run() / performRule()
        +chains [a, ...a.then]
        +_stops failure check
    }
    class RuleTools {
        +writeRules(request) (AI draft <=3)
        +preview(a) dry-run
    }
    class ActionGroups {
        +NoteActions (actions_notes)
        +OrganiseActions (actions_organise)
        +AiActions (actions_ai)
        +CalendarActions (actions_calendar)
        +InkActions (actions_ink)
        +ExportActions (actions_export)
        +FileActions (actions_files)
        +ExtensionActions (actions_extension)
    }

    AutomationService *-- RunLog
    AutomationService *-- BackgroundWork
    AutomationService *-- AutomationTriggers
    AutomationService *-- RuleRunner
    AutomationService *-- RuleTools
    AutomationService *-- ActionGroups
```

- **19 Built-in `AutomationEvent`s:** `appStarted`, `noteCreated`, `noteOpened`, `noteClosed`, `notePaused`, `pageAdded`, `highlightAdded`, `noteLinked`, `pdfImported`, `audioRecorded`, `taskCompleted`, `calendarEventStarting`, `calendarEventEnded`, `captureReceived`, `triggerPressed`, `dateFound`, `todoFound`, `noteStale`, `shareReceived` (plus dynamic `ext:<extId>/<eventId>`).
- **26 `AutomationAction`s across 8 groups:**
  - `actions_notes.dart`: `appendToNote`, `createNoteFromTemplate`, `titleNote`, `addCitation` (plus `writeBox` with `willUndo('box', ...)`).
  - `actions_organise.dart`: `addTag`, `starNote`, `moveToFolder`, `sortIntoFolder` (embedding `NoteSorter`, `SortStrictness` careful/normal/eager), dashboard `askAbout`.
  - `actions_ai.dart`: `summarizeToBox`, `outlineToBox`, `translateToBox`, `askAboutNote`, `makeFlashcards` (indexes unread ink first).
  - `actions_calendar.dart`: `addTask`, `reviewCardsTask`, `setReminder`, `meetingNote` (carries over <= 12 open todo lines).
  - `actions_ink.dart`: `convertHandwriting`, `indexInk`, `prepareInk`.
  - `actions_export.dart`: `exportPdf`, `exportImages` (local or cloud via `CloudProvider`).
  - `actions_files.dart`: `saveNoteFile`, `backupLibrary` (`passphrase` in keystore, once/day), `mirrorMarkdown` (coalesced, supports `verify`).
  - `actions_extension.dart`: `extensionAction` (`<extId>/<actionId>`) and `react(AppEvent)` (rate-limited 30/min, ignores `ext:` events to block loops).
- **9 `RunLog` Undo Kinds (replayed in reverse):** `task`, `tag`, `star`, `move`, `note`, `reminder`, `cards`, `title`, `box`.
- **Chaining (`RuleRunner`):** Runs `[a, ...a.then]` synchronously inside `log.runInline` on `work.assistant`, passing `{result}` between steps and stopping on `_stops` failure phrases. Excludes `exportPdf`, `exportImages`, `prepareInk`, `indexInk`, `convertHandwriting`, `extensionAction`, `reviewCardsTask`, `backupLibrary`, `mirrorMarkdown`.

---

## 2. Extensions Runtime (`lib/extensions/`, `extensions/`)

Extensions run ECMAScript inside QuickJS (`package:jsf` 1.2.1 pinned exact) spawned in a dedicated Dart `Isolate` per run. There is no filesystem, network, `require`, DOM, or external timer access inside QuickJS. Code execution is **disabled on web** (`ExtensionService.canRun == false`); code-free declarative `brushes` still work.

```mermaid
sequenceDiagram
    participant H as "Host (ExtensionService / Runtime)"
    participant I as "Dedicated Dart Isolate"
    participant Q as "QuickJS (jsf) + _prelude"
    participant API as "ExtensionApi (Dart)"

    H->>I: Spawn runInIsolate (limits: 32MB/512KB/1.5s/15s; heavy 128MB/20s/5m)
    I->>Q: Evaluate prelude + modules + main.js
    Note over Q: globalThis.notation (non-enum alias globalThis.uninotes)
    Q->>I: Call __host(name, payloadJson)
    I->>H: SendPort ['host', id, name, payload]
    H->>H: _dispatch(): enforce _need(ExtensionPermission)
    alt Permission granted
        H->>API: Execute host method (e.g. DNS-pinned fetch, note edit, ai.complete <=5 calls)
        API-->>H: JSON reply
    else Denied / invalid
        H-->>I: Error payload
    end
    H-->>I: Reply [id, replyJson]
    I-->>Q: Resolve JS promise
    Note over H,I: On timeout (overall + 2s): isolate.kill(immediate)
```

- **Manifest v2 (`extension_manifest.dart`, `extensionApiVersion = 2`; runtime `notation.version = 1`):** Declares `id`, `name`, `version`, `modules` (<=10), `permissions`, `hosts` (<=10 exact hostnames, no wildcards), `tools`, `actions`, `events`, `brushes`, `drawTools`, `transcriptSources`, `importers`, `exporters`, `commands`, `settings`, `blocks`, `agentTools` (**forbidden** when `network` is requested), `capture`, `templates`, `on` (<=12 reactions).
- **19 `ExtensionPermission`s:** `note.read`, `note.write`, `notes.readAll`, `notes.manage`, `notes.delete`, `draw.page`, `pages.edit`, `calendar.manage`, `reminders.manage`, `cards.add`, `tasks.add`, `tasks.manage`, `clipboard.write`, `network`, `events.emit`, `draw.add`, `notes.import`, `assistant.tool` (internal only), `ai.use`.
- **10 Registration Doors:** `tool`, `action`, `drawTool`, `transcriptSource`, `importer`, `exporter`, `command`, `block` (cached 200 drawings by `id@version|lang|roundedWidth|text`, no HTML), `agentTool`, `capture`.
- **Store & Signing (`extension_store.dart`, `store_defaults.dart`):** Built-in store `https://store.notation.noelaeby.me` with **Ed25519 domain-separated v2 signatures** (`entryDomain`, `headDomain`, `nextKeyDomain`), monotonic `sequence` anti-rollback, revocation list (<=500), key rotation (`maxExtraKeys = 4`), and `matchesReview` validating zip SHA-256, strict ZIP decode, `manifestSha256`, `mainSha256`, and exact `filesSha256`. **Fail-closed:** corrupt `extensions_state` / `extensions_revoked` leaves extensions disabled.
- **Network safety (`pinned_connection.dart`):** HTTPS only, exact host allowlist, no redirects, no proxy, DNS-pinned blocking loopback/private/link-local/CGNAT/ULA/IPv4-mapped IPv6; 1 MB text / 4 MB binary (20 MB importers).
- **`MagicExtension` (`magic_extension.dart`):** AI generator retrying up to 3 times with schema + script checks.
- **10 Bundled Extensions (`extensions/`, v1.0.0):** `bear-import` (TextBundle), `chess-block` (FEN board, zero permissions), `daily-note` (command), `evernote-import` (ENEX), `front-matter-export` (YAML/TOML MD), `joplin-import` (JEX), `keep-import` (Takeout), `simplenote-import`, `standard-notes-import`, `youtube-transcripts` (`network`: `www.youtube.com`).

---

## 3. MCP Server (`lib/mcp/`, `tool/uninotes_mcp.dart`)

Desktop-only (`!kIsWeb && (Linux || macOS || Windows)`). Exposes Streamable HTTP on `127.0.0.1:7332` (`POST /mcp`, `GET`/`DELETE` -> 405), plus a stdio bridge (`runMcpBridge` in `tool/uninotes_mcp.dart`).

```mermaid
sequenceDiagram
    participant AG as "External MCP Client / Stdio Bridge"
    participant HTTP as "McpHttpServer (127.0.0.1:7332)"
    participant PR as "McpProtocol (serial _serially)"
    participant RL as "McpRateLimiter"
    participant AP as "WindowMcpApprover"
    participant ED as "AgentEditable (open) / StoredNoteApi (closed)"

    AG->>HTTP: POST /mcp (Authorization: Bearer <32B token>)
    HTTP->>HTTP: Check loopback Host & Origin + constant-time token
    HTTP->>HTTP: Enforce 8 MB / 32 in-flight (503) / 30s (408) / no-store
    HTTP->>PR: Legacy session (<=64, 2025-*) or stateless (2026-07-28)
    PR->>RL: Check token bucket (write 30/min, destructive 5/min; max 256 buckets)
    PR->>PR: _rejectIfLocked() guard (runs BEFORE approval card)
    alt Destructive & !allowDeletions
        PR->>AP: ask(McpApprovalRequest, 2 min timeout -> deny)
        AP-->>PR: once / forClient / deny
    end
    PR->>ED: Call tool (open: save before/after + history + live undo; closed: expectedUpdatedAt)
    ED-->>AG: JSON-RPC result
```

- **55 Tools (`mcpToolKinds` in `lib/mcp/mcp_notes.dart`):**
  - **Read (19):** `list_notes`, `search_notes`, `read_note`, `get_concept` (when data exists), `read_handwriting`, `list_text_origins`, `list_cited_places`, `list_folders`, `list_tags`, `list_tasks`, `list_trash`, `inspect_note_formatting`, `read_pdf`, `search_pdf`, `list_pages`, `list_text_boxes`, `list_images`, `list_calendar_events`, `list_reminders`.
  - **Write (29):** `create_note`, `append_to_note`, `replace_in_note`, `format_note_text`, `set_note_title`, `resolve_tracked_changes`, `add_flashcards`, `add_page`, `move_page`, `set_up_pages`, `add_text_box`, `move_text_box`, `move_image`, `draw_shape`, `draw_strokes`, `move_note`, `set_note_tags`, `set_note_favorite`, `trash_note`, `restore_note`, `create_folder`, `rename_folder`, `move_folder`, `add_task`, `set_task_done`, `update_task`, `add_calendar_event`, `add_reminder`, `export_note` (**only `'pdf'` and `'markdown'`**).
  - **Destructive (7):** `set_note_text`, `delete_page`, `delete_text_box`, `delete_image`, `delete_folder`, `delete_task`, `remove_reminder` (unknown tools default to destructive).
- **Resources & Prompts:** Paginated `notation://note/<id>` resources (50/page, unlocked & non-trashed only); template `notation://note/{id}`; 3 prompts (`summarise_note`, `quiz_me_on_note`, `find_related_notes`).
- **Editor coordination:** Uses `navigation.editorOf(id)` (does not publish navigation requests). Open notes refuse `trash_note` and edit via `AgentEditable` (live undo + `VersionReason.assistantBefore/assistant`); closed notes use `StoredNoteApi` with `from: 'mcp'` origin tagging.

---

## 4. Quick Capture & `notation://` Deep-Link Routing (`lib/capture/`, `lib/screens/main_shell.dart`)

```mermaid
flowchart TD
    IN["Incoming URI / OS Share"] --> R{"MainShell._onLink()"}
    R --> O["notation://oauth/<svc>?code=... -> CloudShare.handleRedirect"]
    R --> W["notation://widget/{new,search,task} -> LaunchActionRequest"]
    R --> SH["notation://share?p=onedrive&s=... -> _addShareLink"]
    R --> CAP["notation://capture?text=&title=&file= -> showCaptureLink -> CaptureService"]
    R --> CL["notation://clip?u=&t=&x= -> showCaptureLink -> CaptureService.clipPage/Selection"]
    R --> CN["notation://connect?s=#secret -> ConnectLink (temp browser)"]
    R --> SY["notation://sync?s=&n=#secret -> SyncLink (pairing dialog)"]
    R --> IV["SessionInvite -> _joinSession (live collab)"]
    R --> CP["notation://copy?u=&n=#key -> CopyInvite (shared copy)"]
```

- **`CaptureService` (`capture_service.dart`):** Writes into top-level `Inbox` folder and emits `AutomationEvent.captureReceived`. `fetchPage()` caps at 3 MB, max 5 manual redirects with `checkPublicHost()` on every hop, DNS-pinned client.
- **Article extractor (`article.dart`):** Scores `<article>`/`<main>`/`div`/`section`/`td` by `text - 2 * linkText`, strips noise tags/classes, extracts Markdown up to `80,000` chars.
- **Android `ACTION_SEND` (`MainActivity.kt:205`):** Converts share intents into `notation://capture?...`, copying streams into `<cacheDir>/shared/`. Dart verifies `captureFileAllowed()` (mobile cache dir only; rejects `file=` on desktop) and always prompts via `showCaptureLink`.

---

## See Also
- [01 — Bootstrap, Core, DI & Navigation](01-bootstrap-core-di.md)
- [03 — Security, Locking & Isolation](03-security-and-locking.md)
- [docs/extensions.md](../extensions.md), [docs/notation.d.ts](../notation.d.ts) & [docs/mcp.md](../mcp.md)
