# 09 — Device Sync, Live Collaboration, Cloud Storage, Native Sharing, Calendars & Reminders

This volume documents Notation's distributed systems and scheduling stack: account-free P2P device sync (`DeviceSyncService` hub + 6 parts), 3-way note merging, cloud folder sync across 6 providers, live WebRTC collaboration (`CollabSession` hub + 12 P2P parts + `BlindLink`, `Replica`, RGA `TextCrdt`, `WetInk`), signaling & Notation Server, offline shared copies, native cloud sharing, CalDAV/device/ICS calendar sync, and reminders.

**Key source locations:** `lib/devicesync/`, `lib/collab/`, `packages/notation_content/lib/collab/`, `lib/cloudsync/`, `lib/nativeshare/`, `lib/sync/`, `lib/reminders/`, `tool/signaling/`.

---

## 1. Device Sync (`lib/devicesync/`)

`DeviceSyncService` (`device_sync_service.dart`) implements `SyncHub` (`sync_hub.dart`) as a thin hub coordinating 6 single-responsibility parts plus `device_sync_live.dart` (a `part` file handling D2D live session handoff).

```mermaid
classDiagram
    class DeviceSyncService {
        +SyncHub interface
        +SyncLibrary library
        +DeviceBook devices
        +SyncKeyStore keys
        +CloudSyncService cloudSync
        +BulkDeleteGuard guard
    }
    class IdentityKeeper {
        +load/create sync_device_identity
        +diagSelf() outOfStep check
        +forget()
    }
    class SecretRotation {
        +rotate(removed)
        +take(bytes, from)
        +keepFor = 30d grace visits
    }
    class TemporaryBrowser {
        +lazyNotes / fetchNote(45s)
        +expireTemporaryDevices(1h)
        +warnBeforeLeaving()
    }
    class Pairing {
        +offerLink() / joinWith()
        +SyncLink / ConnectLink
        +maxRequests = 3
    }
    class SyncRooms {
        +SyncRoom + PeerLinker
        +here / gone / left / poke
        +daily UTC room rotation
    }
    class SyncRun {
        +syncNow() / meet(peer)
        +backoff 5s..300s, maxRetries=4
        +bulkDeleteLimit = 50
    }
    class SubSyncEngines {
        +SyncPeers (incremental, 180d GC)
        +BlobExchange (256KB pieces)
        +AudioSync / AudioIntake
        +CardSync (FSRS replay)
        +LearningSync (HLC LWW)
        +MasterySync / PageMoveSync
        +HistorySync (<=300 vers, 200MiB)
        +NoteMerge (3-way slim bases)
    }

    DeviceSyncService *-- IdentityKeeper
    DeviceSyncService *-- SecretRotation
    DeviceSyncService *-- TemporaryBrowser
    DeviceSyncService *-- Pairing
    DeviceSyncService *-- SyncRooms
    DeviceSyncService *-- SyncRun
    DeviceSyncService o-- SubSyncEngines
```

### Cryptographic Key Hierarchy (`sync_keys.dart`)
- **Profile secret (`SyncSecret`):** 32 random bytes in `KeystoreSyncKeys` (`sync_profile_secret`, `sync_profile_secret_previous`). HKDF-SHA256 derivations:
  - `'sync-messages'` -> XChaCha20-Poly1305 `SecureBox` sealing (room messages padded to 4096 B multiples).
  - `'sync-cloud-files'` -> cloud folder encryption & HMAC path derivation.
  - `'sync-pairing'` -> HMAC-SHA256 for 6-digit SAS pairing codes bound to nonces, pubkeys, and `PeerChannel.binding()`.
  - `'sync-room-seed-<utcDay>'` -> Ed25519 room keypair; room id = first 16 B hex of `SHA-256(pubKey)`.
- **Device identity (`DeviceIdentity`):** Per-device 16-hex id + 32 B Ed25519 seed (`sync_device_identity`). Meeting auth signs `uninotes-device-v1|<room>|<sorted id:nonce>|<binding>|signed by <signerId>`.
- **Trust & compromised-approver hold (`sync_devices.dart`, `device_trust.dart`):** Device approvals sign `notation-device-approval-v1|<id>|<b64(key)>|<addedAt>`. `vouchFor(removed, me)` re-signs survivors; `_holdDoubtful()` freezes devices whose approval chain leads through a removed device not yet listed by the peer.
- **Pairing links (`sync_link.dart`):** `notation://sync?s=<ws>&n=<name>#<secret>` (secret stays in `#` fragment, never sent to server) and ephemeral browser `notation://connect?s=<ws>#<ephemeralSecret>`.

### 5-Step P2P `SyncSession` Wire Protocol (`sync_session.dart`, `protocol = 2`)

```mermaid
sequenceDiagram
    participant A as "Device A (Initiator)"
    participant B as "Device B (Responder)"

    Note over A,B: Sealed in SecureBox(messageKey), optional zlib z:1
    A->>B: 1. hi (v, id, name, commit, offering, z:1)
    B->>A: hi
    A->>B: reveal (nonce, pubKey) + auth (Ed25519 sig over DTLS binding)
    B->>A: reveal + auth (verified against commit)
    Note over A,B: Optional branch: live handoff or pairing (pair msg)

    A->>B: 2. devices (list, inc, got, blob, inkPics:1, locks:3, hist:1)
    B->>A: devices (aborts if removedSelf)

    A->>B: 3. manifest (SyncManifest or rotate/rotated)
    B->>A: manifest
    A->>B: want (folders, graphs, cards, mastery, moves, learn, audio, notes, settings)
    opt Both advertise blob:1
        A->>B: offer [[hash, len]] <-> need [hash] -> blob (256KB pieces)
    end
    A->>B: folder, note, graph, setting, cards, moves, mastery, learn, audio, audiofile -> end
    Note over A,B: cutFolderCircles(), audio.sweep(), markAgreed()

    A->>B: 4. accounts (omitted for visitors) + ack (watermark w, skip)
    opt Both advertise hist:1
        A->>B: 5. hlist -> hstate -> hwant -> hcommit/hpiece/hgone -> hbye
    end
    Note over A,B: Deferred bulk-delete confirmation if deletes > 50
```

- **Sub-sync rules:**
  - `SettingPolicy` (`lib/core/setting_policy.dart`) answers from the declarations in `lib/core/setting_registry.dart` which `settings` keys travel between devices (`syncedSetting` delegates to `SettingPolicy.isSynced`) and which stay out of backups (`isSecretSetting` delegates to `SettingPolicy.excludedFromBackup`). An undeclared key does neither travel nor go into a backup.
  - A setting is replaced by the later version, except a document whose kind merges field by field: `SyncLibrary.plan` asks for it also when it is older but differs, and `applySetting` puts the two together (`mergeDocuments`, see [volume 02](02-data-schema-and-storage.md)).
  - The `automations` list of an older version is not put in place like other settings: `SyncLibrary.plan` wants it when `AutomationRules.brings` says it changes something here (also when it is older), and `applySetting` reads it into the per-rule settings (`AutomationRules.take`, volume 10).
  - `SyncPeers` (`sync_peers.dart`): incremental manifests (`sync_peers`, `sync_told`), full manifest at least every `1 day`; prunes tombstones/lineage once all peers ack or after `180 days`.
  - `BlobExchange` (`blob_exchange.dart`): splits notes `>= 256 KB` on worker isolate; 256 KB pieces verified by SHA-256; matches existing files in `images/`/`pdfs/` via LRU 1024.
  - `AudioSync` (`audio_sync.dart`): recordings travel separately from note files for audio-capable peers; LWW `title` (`hlc`) and whole-set `marks` (`marks_hlc`); tombstone kind `audio`.
  - `CardSync` (`lib/data/card_sync.dart`): per-source digests, `rev` tiebreak, unions `review_log`, replays FSRS via `replaySchedule()`.
  - `LearningSync` (`lib/data/learning_sync.dart`): HLC LWW per row in `learning_items` & `cm:<hex>` `card_meta`; blocks rows targeting closed locked or deleted notes.
  - `MasterySync` & `PageMoveSync`: append-only unions (no `ref` for rows of locked notes, see below).
  - `NoteMerge` (`note_merge.dart`): keeps slimmed base (attachments stripped to `sync-rest.txt` `name:size:crc32`) in `sync_bases`. The elements are put together by `threeWay` (`packages/notation_content/lib/history/three_way.dart`), the merge of the history, with what both changed in different ways going to the newer side and a conflict copy of the other: `box` parts one by one (`mergeBoxData`), the written document line by line (`mergeDocumentData`, `document_merge.dart`), the page settings and layers one by one. A look of handwriting missing on a side is kept. Properties merge per key. Where the two devices have no base of their own (they never agreed about the note between themselves), the base that is still kept of the latest version both say they grew from (`ancestors`; usually the agreement with a third device) is used; without one the other's note is taken and this one kept as a copy.
    - In a notebook whose pages were put in, taken out or moved on a side, the three notes are first renumbered to the pages of the merged note (`alignPages`, `merge_pages.dart`, with `PageMap`), the same numbers whichever side is local: strokes, boxes, pictures, highlights, links to a page of the note, ink readings, what the AI cites, and the marks of sounds in the file. A page is followed by what lies where it lay on it. A page taken out goes with what neither side touched on it; what was erased on one side and changed on the other keeps a copy. Not renumbered: notes from a PDF (their pages are the files'), and what is not in the note file (bookmarks, marks of recordings synced apart; study rows follow `page_moves`).

### Study content of locked notes

Study content of a locked note travels only in its sealed lock, open or put away. `SyncSession` and `FolderSync` take everything from `SyncLibrary`, which applies `LockedOutgoing` (`lib/data/locked_outgoing.dart`):

| What | For a note with `lock_mode != 0` |
| --- | --- |
| Card decks (`deckFor`) | Its own deck is left out; places in it are left out of what other cards cite |
| Card pictures (`picturesToSend`, manifest `cardPictures`) | While any note is locked, only pictures that something sent names |
| Learning groups (`learnRowsFor`) | Live rows that `LockedStudy.itemsOf` or `locked_study` give to it, attempts that answer them, what the coach kept of it |
| Evidence (`evidenceFor`) | Rows without `ref` |
| Graphs (`graphFor`) | Without its points (`graphWithout`) |
| Settings | No `quote_headings:` or `quote_text:` of it and no `deckshare:` bundle of its deck; `mock_exam:` without its questions and the answers, typed or written, to them and to its cards; `study_plan:` without its summary points and headings |
| Published decks (`DeckShare.bundleOf`) | Its cards are not put into a bundle |
| Recordings, transcripts, histories, note files | As before: not for locked notes, which travel as their lock |

- `SyncLibrary.manifest()` first writes the encrypted copy of an open note again (`LockedStudy.stale`, `LockRepository.sealNow`) when cards, answers or other study content changed without a save; that counts as an edit, so the other devices take the new lock.
- What is left out is never a deletion: decks and groups are unions and deletions are told on their own. A value of `mock_exam:` or `study_plan:` that comes from another device keeps what the local one holds of locked notes (`LockedOutgoing.keepLocal`), and `plan()` compares both sides as they would be sent.
- A cloud folder: the next run removes or writes again the files that held more. Evidence and graph files carry a stamp for this (`evidenceStamp`, `graphStamp`). What a storage provider keeps of earlier file versions or in its trash is outside the app's reach, and a device on an earlier version writes its own files as it did until it is updated.
- The study planner renames the parts of every locked note (also in to-dos and calendar events), not only of one that is put away.

### `SecretRotation` State Machine

```mermaid
stateDiagram-v2
    [*] --> Stable
    Stable --> Rotating : removeDevice() -> generate new 32B SyncSecret
    Rotating --> GraceVisit : Every 10m for 2m (30d keepFor)\nvisit old room with previousSecret
    GraceVisit --> Rotating : Deliver rotate/rotated to owed\nor devices list to removed
    Rotating --> Stable : All active devices acked or 30d expired
```

---

## 2. Cloud Folder Sync (`lib/cloudsync/`, `lib/collab/*_storage.dart`)

Six `CloudFolder` backends exist (no local-folder backend): **Nextcloud/WebDAV** (`ConditionalFolder` ETag `If-Match`), **S3-compatible**, **Dropbox**, **OneDrive**, **Google Drive**, and **Notation Server** (`ConditionalFolder` `/api/store`). All wrap through `RetryingFolder` (retries `{408,429,500,502,503,504}` with `[1s, 4s, 10s]` jitter, blocks `.`/`..`) and optional `CachingFolder`.

Each backend declares what it can do (`static const capabilities`, a `CloudCapabilities`), and the sync asks that, never which service it is. `CloudProvider.capabilities` and `NativeShareProvider.capabilities` carry it.

| Backend | `conditionalWrites` | `changeStamps` | `liveRooms` | Tier |
| --- | --- | --- | --- | --- |
| Notation Server | yes | yes | yes | supported |
| Nextcloud/WebDAV | yes | yes | no | supported |
| S3-compatible | no | no | no | community |
| Dropbox | no | no | no | community |
| OneDrive (also a shared folder of another account) | no | no | no | community |
| Google Drive | no | no | no | community |

The tier says how a backend is looked after; nothing in the app depends on it. *Supported* backends come first when something breaks. *Community* backends are held to the conformance test against a fake transport, with no promise beyond that.

`test/cloudsync/backend_conformance_test.dart` runs one set of cases against every backend and every sharing provider: put, get, list, delete, missing files, paged listings, special characters in names, moves, the declared capabilities, an account that is turned away or missing, and a cut-off upload.

```mermaid
flowchart TD
    ROOT["Cloud Sync Root (.notation-sync/)"]
    ROOT --> DEV["Per-device dir\nd-<id> (plain) or x<hmac20> (encrypted)\nmanifest.json / m, b/ (blobs), q/ (card pics)"]
    ROOT --> SH["Shared overwritten files (FolderLayout.shared v3)\nn/ g/ k/ m/ l/ a/ f/ (verified by manifest hashes SHA-256)"]
    ROOT --> REC["Single shared audio dir\nr-shared or x<hmac20('recdir')>\n<hmac24>.0..N (4 MB sealed pieces) + <hmac24>.i marker written last"]
    ROOT --> HIST["_history/ (sealed, AAD notation-cloud-history-v1|path)"]
    ROOT --> PROF["_profile/b (CloudSignIn recovery-key bundle)\nj-<hmac20> (device endorsements)"]
    ROOT --> READ["Plain mode readable notes\ne.g. Biology/Cell.notation (ReadablePaths)\nOutsideIntake confirms edits across 2 scans"]
```

- **Encryption:** `SecureBox(secret.cloudKey)` in worker isolate (`sealApart`/`openApart`) with path-bound AAD `notation-cloud-file-v1|<path>`.
- **Audio orphan GC:** Interrupted uploads tracked in `cloud_audio_orphans`; piece groups lacking a `.i` marker deleted after `orphanGrace = 24 hours`.
- **Rollback guard (`ManifestWatermarks`):** Rejects any sealed manifest whose newest HLC is `> 1 hour` behind the highest seen watermark (`sync_manifest_marks`).
- **Locked notes (`SealedLock`):** Placed exclusively in manifest key `locked` (v1 PBKDF2, v2 Argon2id, v3 strict note-bound AAD: read, not written yet, see `LockRow.writtenAad`). Never split into blobs or shared.
- **No sign-in:** a folder whose account is not usable on this device (no password in the keystore, no OAuth token) throws `CloudAccountMissing`, which ends a run at the first request.
- **Discovery:** `ServerDeviceDirectory` writes sealed device records under `.notation-devices/d-<hmac24>`.

---

## 3. Live Collaboration (`packages/notation_content/lib/collab/`, `lib/collab/`)

`CollabSession` (`protocolVersion = 2`) implements `SessionHub` and orchestrates 12 P2P parts plus `BlindLink` for Notation Server blind-mode rooms.

```mermaid
classDiagram
    class CollabSession {
        +int protocolVersion = 2
        +host() / join() / joinBlind()
        +Replica replica
        +localChanged()
    }
    class Parts {
        +Heartbeat (ping/pong, LinkBand)
        +RosterKeeper (signed Roster, pinned host key)
        +SuccessionKeeper (obs + veto election)
        +WarmLinks (<=2 backup successors)
        +PdfTransfer (SharedPdf <=48MiB, layout msgs)
        +WetInkLanes (WetBook + per-link WetLane)
        +PagePresence (at + monotonic seq)
        +ReadingsShare (inkread / inkfix / check)
        +TextCollector (digest-gated GC)
        +NoteHolder (live / headless / buffered)
        +HostDesk (join, SAS pending, resume)
        +GuestLink (reconnect 10m, host restart)
        +BlindLink (Notation Server relay leader)
    }
    class Replica {
        +Version (Lamport clock, site)
        +ElementKind (stroke/box/image/mark/note/field/look)
        +holdBack (wet ink)
        +startOver()
    }
    class TextCrdt {
        +RGA CharId (ts, site; maxClock 2^44)
        +TextMark formatting (tag wins per type)
        +collect(digests) tombstone GC
        +_rebase() on host restart
        +v1 whole-text <-> v2 CRDT bridge
    }

    CollabSession *-- Parts
    CollabSession *-- Replica
    Replica *-- TextCrdt
```

**Pictures that cannot be read yet.** In a browser a picture's file may not be loaded. `Replica.localChanges` and `Replica.state` then send nothing of it (never an image without its bytes, never a deletion) and set `picturesHeld`; `CollabSession.retryHeldPictures` flushes again after 1 s, then 2, 4 and so on up to 60 s, from 1 s again when a picture has gone out or another one is held. A file the store does not have at all (`ContentNotLoadedError.gone`) is missing, not late: its picture goes out without bytes, is not looked for again, and `state` sets `picturesMissing`. A picture that was already announced when `state` could not read it (a guest joining) is marked and sent again by the next `localChanges` with the same version, so who has it ignores it. A blind relay snapshot takes the place of the operation log, which may still have the bytes, so `BlindLink.uploadSnapshot` first sends what was just changed (`flushAny`, so that a picture only just put on the note counts too) and uploads none while a picture is held or missing on it (others that have the file can; the log of that session grows meanwhile).

### Live Session Join, `TextCrdt`, `WetInk` & Host Succession

```mermaid
sequenceDiagram
    participant G as "Guest (GuestLink)"
    participant S as "Signaling Server (/live/<room>)"
    participant H as "Host (HostDesk)"
    participant W as "Successor (WarmLink)"

    G->>S: Sealed hello (every 3s)
    S-->>H: Relay WebRTC SDP / ICE
    G->>H: join (z:1, pv:2, nonce, key, kp, resume?, proof?)
    H-->>G: pending (6-digit SAS) -> user approves (or resume token)
    H-->>G: welcome (site, pv, token, roster, ops, peers, pdf?)
    Note over G,W: Guest maintains pre-verified warm link to top 2 successors
    loop Editing
        G->>H: ops (Replica + TextCrdt deltas)
        G->>H: wet (WetLane backpressure: fair=120ms, poor=350ms, x:1 kept / x:2 dropped)
        H-->>G: Relay ops + wet + bands
    end
    Note over G,H: Periodic TextCollector: guests send seen(digests) -> host calls collectTexts()
    opt Host lost (20s timeout)
        G->>W: Promote highest-ranked successor from signed Roster
    end
```

### `CollabSession` State Machine

```mermaid
stateDiagram-v2
    [*] --> Connecting : host() / join() / joinBlind()
    Connecting --> PendingApproval : host sends pending (6-digit SAS)
    PendingApproval --> Active : welcome received
    Connecting --> Active : resume token / copy proof accepted
    Active --> Reconnecting : link drop (Backoff 1s..10s, up to 10m)
    Reconnecting --> Active : resume OK (or startOver on host restart)
    Reconnecting --> Succession : host lost >20s & WarmLink available
    Succession --> Active : promoted successor takes over
    Active --> Closed : bye / fatal error
    Reconnecting --> Closed : timeout expired
```

- **Signaling server (`tool/signaling/node/server.mjs`, `tool/signaling_server.dart`):**
  - `/live/<32hex>` (v1): stateless text relay, max 8 peers/room, 65,536 B max frame, 60 frames/s.
  - `/sync/<32hex>` (v2): Ed25519 challenge-auth (`uninotes-sync-v1|<room>|<nonce>`), 8 proven peers, 16 unauthenticated, 70s silence sweep, broadcasts `{"s":"left"}`.
  - Relay (v3): `{"s":"ice"}` returns unicast TURN credentials + TTL.
- **Notation Server (`notation_server_account.dart`, `server_room.dart`, `notation_server_admin.dart`):** Argon2id (64 MiB/3/1) -> HKDF `'notation-server auth v1'` (sent) and `'notation-server keybag v1'` (local only, wraps `ServerKeybag`). Blind room WebSockets connect to `/api/room/<path>` using `HKDF('notation-server blind-room v1\n<path>')`.
- **Offline shared copies (`cloud_share.dart`, `opened_copies.dart`, `live_marker.dart`, `inbox.dart`):** `notation://copy?u=<url>&m=<marker>&i=<inbox>&n=<from>#<32B key>` seals a note copy in `SecureBox`, optionally exposes a `LiveMarker`, and returns `NoteDelta.changesSince` updates via an encrypted inbox.

---

## 4. Native Sharing (`lib/nativeshare/`)

- `NativeShareService` tracks shares in `native_shares` & `native_share_items` and syncs the list via `native_shares` setting (secrets stripped in cloud folders by `stripNativeShareSecrets`).
- `ScopedSyncLibrary` subclasses `SyncLibrary.sharing(base)` to confine manifests strictly to share members (`carriesLocks = false`, `sendsIncremental = false`).
- `SharedFolderSync` writes `share.json` (`ShareDescriptor`) and per-writer `p/<device>` records using `FolderLayout.perDevice`; supports ETag quick runs (`PROPFIND Depth:1`). `ShareLive` authenticates writers solely from `p/<device>`.
- **Capabilities:** `serverShareForNote` and `hasWritableServerShare` go by `capabilities.liveRooms`, not by the provider's id.
- **4 Providers:** **Nextcloud OCS** (`/ocs/v2.php/apps/files_sharing/api/v1`), **OneDrive Graph** (`Files.ReadWrite.All` opt-in, `acceptsLinks = true`, `notation://share?p=onedrive&s=<id>`), **Dropbox** (Full Dropbox access), and **Notation Server** (blind mode uses ephemeral **X25519** + HKDF `'notation-server wrap-share-key v1'` + XChaCha20-Poly1305 in `lib/collab/share_crypto.dart`). Google Drive (`drive.file`) and S3 are intentionally not offered.

---

## 5. Calendar Sync (`lib/sync/`) & Reminders (`lib/reminders/`)

- **CalDAV (`caldav_service.dart`, `caldav_remote.dart`, `nextcloud_login_flow.dart`):** Auto-probes `<root>/remote.php/dav`, supports Login Flow v2, stores creds in `KeystoreSecretStore`, caches ranges, supports conditional ETag updates, and runs bidirectional VTODO `TaskSync`.
- **Device calendars (`device_calendar_service.dart`):** Wraps `device_calendar_plus` behind injectable `PhoneCalendar`/`PhoneEvent` interfaces.
- **ICS & local events (`ics.dart`, `ics_service.dart`, `local_events.dart`):** `expandLocalEvent()` renders app-owned `LocalEvent`s to floating-time ICS and feeds them through `expandIcs()` so one RRULE engine serves both.
- **`TaskCalendarMirror` (`task_calendar_mirror.dart`):** Mirrors open tasks with `dueDate` as all-day events onto `caldav:<href>` or `phone:<id>` (excluding study-plan tasks via `keepOff = planner.ownsTask`). Diffs via `_fingerprint(title|Y-M-D)` and stores mappings in `task_events`.
- **Recurrence & Reminders (`repeat_rule.dart`, `reminder.dart`, `reminder_service.dart`):** `ReminderKind` (`custom`, `note`, `task`, `review`, `study`, `event`), `Repeat` (`none`, `daily`, `weekly`, `monthly`, `yearly`). On Android/iOS/macOS schedules up to `56` OS notifications (`8`/reminder, `30d` horizon, respecting iOS's 64 cap) via `flutter_local_notifications`; on Linux/Windows fires in-app via `Timer` (<= 1h arm). Taps publish `ReminderTappedRequest` onto `NavigationRequests`.

---

## See Also
- [02 — Data Schema, Repositories & Storage Formats](02-data-schema-and-storage.md)
- [03 — Security, Locking & Isolation](03-security-and-locking.md)
- [docs/profile-sync.md](../profile-sync.md) & [docs/native-sharing.md](../native-sharing.md)
