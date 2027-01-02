# 03 — Security, Note Locking & Isolation Boundaries

Notation protects sensitive notes with per-note envelope encryption, keeps plaintext out of derived indexes and backups when sealed, and isolates untrusted inputs (ZIP archives, remote web pages, extensions, MCP clients, cloud folders) behind explicit defense-in-depth boundaries.

**Key source locations:** `lib/core/lock_crypto.dart`, `lib/lock/`, `lib/data/lock_repository.dart`, `lib/data/open_notes_copy.dart`, `lib/data/locked_study.dart`, `lib/data/hidden_text.dart`, `lib/data/locked_graphs.dart`, `lib/devicesync/sealed_lock.dart`, `lib/util/public_host.dart`, `packages/notation_content/lib/data/safe_zip.dart`, `safe_names.dart`.

---

## 1. Envelope Encryption & Key Derivation (`lib/core/lock_crypto.dart`, `lib/devicesync/sealed_lock.dart`)

Two modes exist (`LockMode`): `passcode (1)` and `encrypted (2)`. Locks are sealed with AES-256-GCM; a new format uses XChaCha20-Poly1305 ([decision 0013](../decisions/0013-aead.md), `test/aead_guard_test.dart`). Both encrypt identically using a random 256-bit `dataKey`; `passcode` permits shorter secrets (at least 6 characters, a passphrase at least 8; asked of new and changed secrets only, never on unlock: [decision 0011](../decisions/0011-passcode-strength.md)) and initially remains open in the DB until sealed.

```mermaid
flowchart TD
    S["User Passcode / Passphrase"] --> KDF["LockKdf\nNew: Argon2id (47104 KiB, 2 iter, 1 lane; browser 19456)\nLegacy: PBKDF2-HMAC-SHA256"]
    SALT["16-byte random salt"] --> KDF
    KDF --> KEK["256-bit KEK"]
    KEK --> WRAP["AES-256-GCM Wrap\nAAD: none (aadVersion 0, written now) or\nnotation-lock-v2:wrap:<aadNoteId> (aadVersion 1)"]
    DK["Random 256-bit dataKey"] --> WRAP
    WRAP --> WK["note_locks.wrapped_key\n(12B nonce + ciphertext + 16B tag)"]

    BIO["OS Keystore (KeystoreVault)\nBiometric / User-Presence Gate"] -.optional 'dk1:<b64>'.-> DK

    NF[".notation archive + study.json\n(note content + LockedStudy)"] --> PAY["AES-256-GCM Encrypt\nAAD: none (aadVersion 0, written now) or\nnotation-lock-v2:payload:<aadNoteId> (aadVersion 1)"]
    DK --> PAY
    PAY --> BLOB["note_locks.data / ContentStore (data_sha)\n(12B nonce + ciphertext + 16B tag)"]

    WK --> SL["SealedLock Wire Format\nUNILOCK + ver(1|2|3) + JSON"]
    BLOB --> SL
```

### KDF & Acceleration
- **New locks (`LockKdf.forNewLocks`):** Argon2id with `strongArgon2id` (`memoryKiB = 47104`, `iterations = 2`, `parallelism = 1`); a browser uses `standardArgon2id` (19456 KiB, the OWASP baseline and what 0.3.x made). A weaker lock is raised when its secret is entered (`_strengthen`: same data key, on that device; other devices raise their own copy). A browser raises nothing, and opens stronger locks. The parameters are stored with each lock, so no format changes.
- **Who computes it:** libsodium's `crypto_pwhash` (`lib/core/argon2_native_io.dart`, the build that `SecureBox` already ships), else the Dart code of `package:cryptography` (browser, library not loaded, more than one lane, a salt other than 16 bytes); `test/lock/argon2_vectors_test.dart` holds both to the same bytes. Either runs on a background isolate via `runApart`.
- **Legacy PBKDF2:** Still parsed and accepted; automatically upgraded to Argon2id on unlock (`_strengthen`). Linux supports native OpenSSL FFI (`libcrypto.so.3/1.1/.so`: `PKCS5_PBKDF2_HMAC` + `EVP_sha256` in `lib/core/pbkdf2_native_io.dart`).
- **Biometric / Device Unlock (`KeystoreVault`):** Stores `'dk1:<base64(dataKey)>'` (never the passphrase) in `biometricSecureStorage` (`note_lock_bio_<id>`), plus a presence flag in `appSecureStorage` (`note_lock_has_<id>`) so `has()` never triggers a biometric prompt. Android/iOS enforce per-operation user presence (`readPromptsUser`).
- **Brute-force throttling:** Stored locally in `settings` as `lock_guess:<id> = failures,untilMs` (excluded from backup and sync). After 3 failed guesses, exponential backoff doubles from `2s` up to `900s` (15 minutes).

### Strict Note-Bound AAD (`aadVersion == 1`, `SealedLock` v3)
- **Read, but not written yet:** new locks are made with `LockRow.writtenAad` (`0`, `SealedLock` v2), because 0.3.0 to 0.3.2 leave a v3 lock out of the sync without a word. Set it to `1` once the versions still in use read v3 (see "Locked notes" in [profile-sync.md](../profile-sync.md)).
- `wrapped_key` AAD: `'notation-lock-v2:wrap:<aadNoteId>'`.
- Payload AAD: `'notation-lock-v2:payload:<aadNoteId>'`.
- When `aadVersion >= 1`, empty AAD fallback is **strictly forbidden** (prevents ciphertext transplant attacks across notes). `aadVersion == 0` tries note-bound AAD first, then empty AAD. On unlock `_strengthen` brings a lock to the higher of its own `aadVersion` and `writtenAad`, so a bound lock is never weakened and an unbound one stays as it is for now; bound conflict copies are re-bound to their own `noteId` (via `aad_note_id`).

### `SealedLock` Sync Wire Format
Bytes: ASCII `UNILOCK` + 1-byte version (`1` PBKDF2, `2` Argon2id, `3` strict AAD) + UTF-8 JSON `{mode, salt, it, nonce, data, key, kdf?, aad?, origin?, originVer?}` (binary fields base64-encoded). Only `sendable` locks (carrying `wrappedKey`, `data`, and `nonce`) leave a device. A device advertises the newest version it reads (`locks: 3`); `SyncLibrary.peerLocks` counts a peer as able to read the locks made here when it advertises at least `SealedLock.writtenVersion` (2 now; 0.3.0 is known by `inkPics` or its transcripts). A lock is sent either way: this only decides the warnings.

---

## 2. Lock / Unlock / Auto-Lock State Machine (`lib/lock/note_lock_service.dart`)

```mermaid
stateDiagram-v2
    [*] --> Sealed : Note locked & closed
    Sealed --> Unlocking : User enters secret / biometric
    Unlocking --> Throttled : Wrong secret (>=3 fails)
    Throttled --> Unlocking : Backoff expired (2s..900s)
    Unlocking --> Open : Decrypt -> unpack -> load study.json\n_keys[id] cached, open=1
    Open --> Refreshing : afterSave (20s debounce)
    Refreshing --> Open : Re-encrypt -> putLock(open=1)
    Open --> Sealing : Note closed / flushAll /\n30s lockGrace out of foreground
    Sealing --> Sealed : pack + encrypt + purgeContent\nwipePurged + zero _keys[id], open=0
    Open --> CrashRecovery : Process killed while open=1
    CrashRecovery --> Sealed : startup() -> purgeLeftOpen()\nwipePurged + sweep temp copies
```

- **Key memory handling:** `_keys[noteId]` holds the raw 32-byte `dataKey` and is overwritten with zeros (`fillRange(0, len, 0)`) on seal, drop, replace, or `dispose()` (`clearKeys()`).
- **Per-note serialization:** All lock operations for a given note serialize through `_serial(noteId, ...)`.
- **Refresh & background locking:** `afterSave` debounces re-encryption by `refreshEvery = 20s` while foregrounded. When `AppLifecycleState != resumed`, `flushAll(outOfSight: true)` flushes immediately and disables throttling until resumed. `MainShellNavigation` starts a `lockGrace = 30s` timer when leaving foreground before sealing all open locked notes (`_lockAway()` -> `locks.sealAll()`).
- **Crash recovery (`startup()`):** Sweeps leftover `backup_tmp/open-notes-*` and `restore-*.zip`, runs `purgeLeftOpen()` (only for locks with valid `wrapped_key` + encrypted data), calls `wipePurged()`, starts `HiddenText`, and reloads `lock_guess:*`.

---

## 3. Sealing, Content Purge & Disk Wiping (`lib/data/lock_repository.dart`)

```mermaid
sequenceDiagram
    participant S as "NoteLockService"
    participant LS as "LockedStudy"
    participant LR as "LockRepository"
    participant DB as "SQLite (secure_delete=ON on every connection)"
    participant FS as "Filesystem"

    S->>LS: Collect study rows into study.json
    S->>S: Pack .notation + study.json -> AES-256-GCM encrypt
    S->>LR: putLock(open: true, new encrypted data)
    S->>LS: record() (store ids + digests only in locked_study)
    S->>LR: purgeContent(noteId)
    LR->>DB: Collect disk paths (pdf_path, pdf_files, theme_image, images, md image:...)
    LR->>DB: Delete rows from 20+ child tables & clear notes plaintext columns
    LR->>DB: purgeNoteFts (delete rows, rebuild only if words may remain)
    LR->>DB: scrubGraphs(db, {id}), study.purge(id), hidden.sweepChats()
    LR->>DB: ScrubCheckpoint.run: wal_checkpoint(TRUNCATE), repeated until not busy
    S->>LR: markClosed(open: false)
    S->>FS: wipePurged() -> overwrite zeros + delete unshared files
    S->>S: Zero _keys[id] bytes & remove from unlocked set
```

When a note that was put away is opened, `record()` writes down what its block holds before the content goes back into the database. So a block that came from another device counts as known, and a note that is opened and put away unchanged keeps its version. The digests of exam questions and plan parts do not depend on the order of their fields (`canonicalJson`), which a merge with another device may change; digests written when the order counted are still recognised.

Setting, opening for a change and putting away a lock run one after the other for each note. `NoteLockService.underWay(id)` is what is running: the shell waits for it before it asks which of the notes being left are open, and `sealAll()` waits for it too, so a note left while its lock is being set is put away.

Tables purged for `note_id`: `strokes`, `text_boxes`, `highlights`, `images`, `pdf_text`, `ink_text`, `ink_reads`, `note_embeddings`, `note_chunks`, `note_chunk_state`, `note_ai`, `facts`, `fact_state`, `concept_mentions`, `concept_relations`, `concept_state`, `note_properties`, `audio_marks`, `note_branches`, `note_refs`, `note_links`, `cited_places`, `note_fts` and `note_search_rows` (see below), `assistant_chat:<id>`, and coach learning items. `notes` plaintext columns (`title`, `document_text`, `document_spans`, `theme_image`, `pdf_*`, `native_pages`, `document_page`, `form_values`, `ink_looks`, `layers`) are blanked, `mastery_log.ref` is nulled for quiz rows, `sync_marks.base`/`sync_digest.base` are cleared and orphaned `sync_bases` pruned, and `ConceptRepository.forgetUnusedNames` cleans orphaned concept labels.

**The search index (`NoteTextRepository.purgeNoteFts`):** Deleting rows of an FTS5 table leaves their words in its shadow tables, so the purge is followed by a full `rebuild` unless the database shows that nothing of the note can be there: it had no rows, and before this change it was already locked (`lock_mode` set and a `note_locks` row, `lockedBefore`), both read in the same transaction. When that cannot be told, it rebuilds. A note that is already locked is never indexed, so putting it away again rebuilds nothing. A failed rebuild rolls the whole change back. FTS5's `secure-delete` option is not used: it leaves words in `note_fts_idx`. The purge finds the rows by `note_id` over the whole index, not through `note_search_rows` (the shortcut of [volume 02](02-data-schema-and-storage.md#finding-a-notes-rows-in-the-full-text-index)), and drops the note's entries there.

`test/security/lock_purge_guard_test.dart` reads the tables from the schema and fails unless each is in its list of purged tables (seeded and checked to be empty after sealing) or of exempt ones with a reason: a new table has to be put in one of them.

---

### While an open locked note is on screen
- `ScreenPrivacy` (`lib/lock/screen_privacy.dart`, channel `notation/privacy`), set by `MainShellNavigation`: on Android 13+ `Activity.setRecentsScreenshotEnabled(false)`, on iOS a cover over the window while the app is not in front. `FLAG_SECURE` is not used, as it would also stop the person's own screenshots.
- The fields of the note set `enableIMEPersonalizedLearning` to false (Android; iOS has no such setting): title, written document, text boxes, comments, find and replace, corrections of readings, PDF text editing.

---

### History versions of locked notes
An encrypted note has none. For an open passcode note (`NoteHistory.onlyWhenAsked`) none are made by themselves; what the person does in the history panel makes them as ever, with its safety versions. Putting the note away removes them all.

---

## 4. `OpenNotesCopy` — Backup Isolation (`lib/data/open_notes_copy.dart`)

When a locked note is open in the editor, its plaintext lives transiently in SQLite. The whole-library backup (`lib/export/library_backup.dart`, the one user of this class) writes its tables from inside `OpenNotesCopy.use(...)`.

Device sync and folder sync do **not** use it: they read the live database, take the content of notes with `lock_mode = 0` only, and send a locked note as its sealed lock (`SyncLibrary`).

```mermaid
sequenceDiagram
    participant B as "LibraryBackup"
    participant O as "OpenNotesCopy"
    participant Live as "Live notes.db"
    participant Copy as "backup_tmp/open-notes-<us>.db"

    B->>O: OpenNotesCopy.use(body)
    O->>Live: VACUUM INTO backup_tmp/open-notes-<us>.db
    O->>Copy: Query note_locks WHERE open = 1
    loop Each open locked note
        O->>Copy: Run LockRepository.purgeContent + LockedStudy.takeOut + HiddenText
        Note over Copy: Uses _KeptFiles no-op wrapper so shared ContentStore blobs stay intact
        O->>Copy: Decrement modified settings/graph HLCs so scrubbed copy never looks newer
    end
    O->>B: Pass isolated Copy Database to body()
    B-->>O: Done / exception
    O->>Copy: finally: wipe copy + WAL + SHM + journal
```

---

## 5. Companion Isolation Stores

- **`LockedStudy` (`lib/data/locked_study.dart`):** Moves flashcards, quizzes, exam sheets, problem sheet state, graph edits, mock exam questions, study plan points, and quote texts into `study.json` inside the encrypted lock block, leaving only digests in `locked_study`. Unlocking/removing a lock with held shared items raises `HeldItemsException` unless an explicit `delete` set is passed.
- **`LockedOutgoing` (`lib/data/locked_outgoing.dart`):** Study content of a locked note travels only in its sealed lock, whether the note is open or put away. This class is the one place that says what live sync, folder sync and shares leave out for notes with `lock_mode != 0`, with the same predicates as `LockedStudy` (an item made from several notes, one of them locked, goes the way it does when the note is put away). Removals, ids and card tombstones are sent as ever. The merge clocks of what is left out of an exam are left out with it. See [09](09-sync-collab-cloud-calendar.md#study-content-of-locked-notes).
- **`HiddenText` (`lib/data/hidden_text.dart`):** Seals assistant chat messages and study references mentioning locked notes under `settings` keys `hidden_chat:*` / `hidden_study:*`, encrypted with a 32-byte keystore key (`hidden_text_key`).
- **Locked Graphs (`lib/data/locked_graphs.dart`):** `graphWithout`, `scrubGraphs`, and `forgetGraphSources` strip locked notes' nodes, concept places, relations, orphaned topics, and `graph_from:*` hashes from `saved_graphs` and `graph_versions`.
- **Search / List / AI Guards:** `note_fts` and `note_links` queries always filter `lock_mode = 0 AND deleted_at IS NULL`. `NoteRepository.noteSummarySelect` nulls `theme_image` when `lock_mode != 0`. `listNotesPage` sorts locked notes under localized `'Locked note'`.

---

## 6. Cross-Cutting Security Boundary Matrix

| Threat Surface | Mechanism & Enforcement | Location |
| --- | --- | --- |
| **Hostile ZIP archives** (zip bombs, path traversal, spoofed central dir) | Dual declared + actual streamed caps (`128 MiB` entry, `256 MiB` total, `10,000` entries); `strict: true` validates local vs central headers & CRC-32; synthetic `archive:` paths | `packages/notation_content/lib/data/safe_zip.dart`, `safe_names.dart` |
| **SSRF (capture, web search, extensions)** | `checkPublicHost` + DNS-pinned HTTP clients bypassing proxies; blocks loopback, RFC1918, link-local, CGNAT, ULA, IPv4-mapped IPv6 across every redirect hop (max 5 redirects) | `lib/util/public_host.dart`, `lib/extensions/pinned_connection.dart` |
| **Extension sandbox escape** | QuickJS (`jsf`) in dedicated `Isolate`; no FS/network/`require`/DOM; 32 MB RAM / 512 KB stack / 1.5s piece / 15s total caps; 19 explicit permissions enforced in `_dispatch`; disabled on web | `lib/extensions/script_engine.dart`, `isolate_engine.dart`, `extension_host.dart` |
| **Extension store tampering / rollback** | Ed25519 domain-separated v2 signatures (`entryDomain`, `headDomain`, `nextKeyDomain`), monotonic `sequence`, revocation list (<=500), key rotation (`maxExtraKeys = 4`), `filesSha256` exact match, fail-closed on corrupt state | `lib/extensions/extension_store.dart` |
| **Prompt injection -> exfiltration** | **Web-taint rule**: once web text enters AI chat, every non-read-only tool requires explicit approval (`_allowFor` disabled). **Foreign-text rule**: after imported, shared or saved web text, every change that reaches beyond the open note is asked about each time. Extensions with `network` permission are barred from registering `agentTools` | `lib/ai/assistant_rounds.dart`, `lib/ai/foreign_text.dart`, `lib/data/text_sources.dart`, `lib/extensions/extension_manifest.dart` |
| **MCP unauthorized local access / DNS rebinding** | Desktop-only, binds `127.0.0.1`, validates loopback `Host` & `Origin`, constant-time Bearer token (32B keystore), `8 MB` / `32` in-flight / `30s` caps, per-client token-bucket `McpRateLimiter` (max 256 buckets), 2-min `WindowMcpApprover`, locked-note guard runs before approval | `lib/mcp/mcp_server.dart`, `mcp_approvals.dart`, `mcp_notes.dart` |
| **Encrypted library backups** | `BackupSeal` (`NTNBKUP1`): Argon2id (64 MiB, 3 iter, 1 lane) + XChaCha20-Poly1305 per 1 MiB chunk with AAD binding header, counter, and final-chunk flag | `lib/export/backup_seal.dart` |
| **Sync rollback & compromised approver** | `ManifestWatermarks` rejects manifests > 1h behind highest seen HLC; `DeviceBook._holdDoubtful()` freezes devices whose approval chain passes through a removed approver | `lib/devicesync/device_trust.dart`, `sync_devices.dart` |
| **Crash / error log leakage** | `ErrorLog.redact()` strips Authorization/Bearer/Basic headers, `notation://` query/fragment secrets, sensitive query params, and OS home usernames | `lib/util/error_log.dart` |
| **Settings secret/sync classification** | Every `settings` key is declared in `settingKeys` with whether it syncs and whether a backup carries it; `SettingPolicy` answers `syncedSetting` and `isSecretSetting` from it (cloud target/verifier keys stay synced but backup-excluded). A key nothing declares never syncs and is not written into a backup (the backup warns, unless the name reads like a secret's); a restore still brings in an undeclared key of an older backup unless its name reads like a secret's | `lib/core/setting_registry.dart`, `lib/core/setting_policy.dart` |
| **Web ephemeral sessions** | Closed temporary browser tabs trigger `wipeEndedTemporarySession()`, calling `OpfsFileStore.wipeAll()`, deleting all IndexedDB databases, and clearing `localStorage`/`sessionStorage` on next load | `lib/web/temporary_session_web.dart`, `lib/web/opfs_store_web.dart` |

---

## See Also
- [Threat model](../threat-model.md)
- [02 — Data Schema, Repositories & Storage Formats](02-data-schema-and-storage.md)
- [09 — Device Sync, Collaboration, Cloud & Calendar](09-sync-collab-cloud-calendar.md)
- [10 — Automations, Extensions, MCP & Capture](10-automations-extensions-mcp-capture.md)
