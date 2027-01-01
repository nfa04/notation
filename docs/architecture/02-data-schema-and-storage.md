# 02 — Data Schema, Repositories, Archive Formats & `notation_content`

This volume documents Notation's complete persistence layer: the SQLite schema (its version, tables and triggers are listed in the [inventory](inventory.md#database)), repository hierarchy, optimistic concurrency, reactive `RepoChanges` / `LiveQuery` data flow, `.notation` ZIP format, `ContentStore`, `FileGc`, full library backups, Git-like note history, properties/views, tags, FTS5 search, templates, images, previews, and the pure-Dart `packages/notation_content/` package.

**Key source locations:** `lib/data/`, `lib/history/`, `lib/properties/`, `lib/tags/`, `lib/search/`, `lib/templates/`, `lib/images/`, `lib/previews/`, `lib/export/library_backup.dart`, `lib/export/backup_seal.dart`, `packages/notation_content/`.

---

## 1. SQLite Configuration & Migrations (`lib/data/app_database.dart`, `database_schema.dart`, `migration_runner.dart`)

- **Current `schemaVersion`:** `94`
- **Database file:** `notes.db` in `getApplicationSupportDirectory()` (named `notes.db` on web via `database_factory_web.dart`).
- **Connection pragmas (`onConfigure`):**
  - `PRAGMA busy_timeout = 5000`
  - `PRAGMA foreign_keys = ON`
  - `PRAGMA secure_delete = ON` (`AppDatabase.secureDelete`, also on the copies of the database that are written to): deleted and replaced content is zeroed, also in freed pages (`FAST` would leave those). Deleting large rows then costs a write of their size: about 0.1 to 0.15 s more for 20 MB of strokes on a desktop SSD.
  - `PRAGMA journal_mode = WAL`
  - `PRAGMA synchronous = NORMAL`
- **Downgrade protection:** Opening a database whose `user_version > schemaVersion` throws `StateError` without modifying the file.
- **Pre-upgrade scrubbed backup (`AppDatabase.backUpBeforeUpgrade`):** Copies `notes.db` + `-wal` to `.before-upgrade` before migrating, runs `scrubLockedCopy()` (`LockRepository.purgeContent`, sets `open = 0`, `VACUUM`, `PRAGMA wal_checkpoint(TRUNCATE)` so plaintext open locked notes never sit in the backup), deletes the copy on any error. `dropOldUpgradeCopy()` removes `.before-upgrade*` after `upgradeCopyKept = 7 days` (tracked by setting `upgrade_copy_first_run`).
- **One-time clean-up (`DatabaseCleanup`, `lib/data/database_cleanup.dart`):** Due when a note is locked, or from the first lock on (`LockRepository` calls `markDue`). Where there is room (twice the file plus 64 MiB, `hasRoomBeside` in `lib/util/free_space.dart`; the storage estimate in a browser) it rebuilds `note_fts`, runs `VACUUM` and `PRAGMA wal_checkpoint(TRUNCATE)`, does the same to the `.before-upgrade` copy (whose file time it keeps), and only then writes the setting `db_cleanup` = `done` (neither synced nor in backups). No room, a busy log, an error or a stopped app leave it due for a later start. `VACUUM` may renumber the rowids of tables without an `INTEGER PRIMARY KEY` (their order stays): do not keep such a rowid beyond one query.
- **Cutting off the log (`ScrubCheckpoint`, `lib/data/scrub_checkpoint.dart`):** `PRAGMA wal_checkpoint(TRUNCATE)` does not throw while another connection reads, it answers with `busy = 1` and changes nothing. Every place that takes content out (`purgeContent`, `HiddenText.startup`, `DatabaseCleanup`, the pre-upgrade copy) goes through this class, which reads that row. On busy the setting `db_checkpoint_pending` stays (neither synced nor in backups), it is tried again every 10 s, and `NoteLockService.startup` does what is still owed.
- **Integrity check (IO):** `PRAGMA quick_check(1)` reads the whole database, so `AppDatabase.open` runs it before it returns (throws `StateError` if `!= 'ok'`) only when `uncleanExit` is set (from `ErrorLog.lastRunClosedProperly`; also when that cannot be told; on Android and iOS a run that was stopped while out of sight counts as ended properly), an upgrade ran, or the last check failed. Otherwise a check that is due (`checkEvery = 7 days`) runs `checkDelay` after opening through `compute` on a connection of its own (`checkApart`), and a failure goes to `onDamaged`. It reads table by table (`checkTables`), so that it lets go of the database between them; it does not start while a locked note is open or being put away, and stops when `ScrubCheckpoint` asks through `notes.db.give-way`. The time of the last passed check, or `failed`, is in `notes.db.checked` beside the database.
- **Idempotent migration runner (`migration_runner.dart`):** `runMigrationStatement` checks `PRAGMA table_info(<table>)` to skip duplicate `ALTER TABLE ... ADD COLUMN` statements. `_shouldRunIndexMigration` skips `CREATE INDEX IF NOT EXISTS` on partial test DBs lacking the target table/column.
- **Frozen steps:** the steps up to `migrations[66]` are older than what releases since need to change; `test/migrations_frozen_test.dart` holds a digest of the source of each (with the constants only old steps use). Upgrades are tested from the schema of every release (`test/upgrade_from_releases_test.dart`, `test/support/schemas/`), and each new release adds its `schema_<version>.json`.
- **`AppDatabase.fileVersion(path)`:** Reads SQLite header offset 60 (big-endian uint32), or opens read-only to query `PRAGMA user_version` if `-wal` exists.

---

## 2. Entity-Relationship Diagrams

### Part A — Core Notes, Canvas, Media, Locks, History & Properties

```mermaid
erDiagram
    folders ||--o{ folders : "parent_id"
    folders ||--o{ notes : "folder_id"
    notes ||--o{ strokes : "note_id"
    notes ||--o{ text_boxes : "note_id"
    notes ||--o{ highlights : "note_id"
    notes ||--o{ images : "note_id"
    notes ||--o{ note_tags : "note_id"
    notes ||--o{ note_properties : "note_id"
    notes ||--o{ page_bookmarks : "note_id"
    notes ||--o{ note_audio : "note_id"
    notes ||--o{ audio_marks : "note_id"
    notes ||--o| note_locks : "note_id"
    notes ||--o{ note_versions : "note_id"
    notes ||--o{ note_branches : "note_id"
    notes ||--o{ note_refs : "note_id"
    notes ||--o{ page_moves : "note_id"

    folders {
        string id PK
        string parent_id FK
        string name
        string color
        int sort_order
        string theme_image
        int hlc
    }
    notes {
        string id PK
        string folder_id FK
        string title
        string background
        string paper
        string page_format
        int lock_mode
        string document_text
        string pdf_path
        string pdf_files
        int document_page
        int updated_at
        int hlc
        int deleted_at
    }
    strokes {
        int id PK
        string note_id FK
        string uid
        int page_index
        int color
        float width
        blob points
        blob pressure
        string brush
        string layer
        int synthetic
    }
    text_boxes {
        string note_id PK
        string id PK
        int page_index
        float x
        float y
        string text
        string chain_id
    }
    highlights {
        int id PK
        string note_id FK
        string uid
        int page_index
        int color
        string comment_box
    }
    images {
        string note_id PK
        string id PK
        int page_index
        string path
        float x
        float y
    }
    note_tags {
        string note_id PK
        string tag PK
    }
    note_properties {
        string note_id PK
        string key PK
        string type
        string value
        int hlc
        int removed
    }
    page_bookmarks {
        string note_id PK
        int page_index PK
        string label
    }
    note_audio {
        string note_id PK
        string id PK
        string kind
        string file
        int duration_ms
        int hlc
        int marks_hlc
    }
    audio_marks {
        string note_id PK
        string audio_id PK
        string element_id PK
        int page_index
        int offset_ms
    }
    note_locks {
        string note_id PK
        int mode
        blob salt
        blob wrapped_key
        string data_sha
        string kdf
        int aad_version
        int open
    }
    note_versions {
        string id PK
        string note_id FK
        string branch
        string file
        string commit_hash
        string tree
        string parents
        int hlc
    }
    note_branches {
        string note_id PK
        string name PK
        string head
        int active
        int hlc
        int deleted
    }
    note_refs {
        string note_id PK
        string kind PK
        string name PK
        string target
        int hlc
        int deleted
    }
    page_moves {
        string id PK
        string note_id
        int at
        string data
    }
    templates {
        string id PK
        string name
        blob data
        string data_sha
    }
    settings {
        string key PK
        string value
        int changed_at
        int hlc
    }
    styles {
        string scope PK
        string key PK
        string color
        string border
        string emoji
    }
```

### Part B — Text/Search, AI, Embeddings, Facts, Concepts, Graphs & Learning Tables

```mermaid
erDiagram
    notes ||--o{ pdf_text : "note_id"
    notes ||--o{ ink_text : "note_id"
    notes ||--o{ ink_reads : "note_id"
    notes ||--o{ note_links : "source_id"
    notes ||--o| note_embeddings : "note_id"
    notes ||--o{ note_chunks : "note_id"
    notes ||--o| note_chunk_state : "note_id"
    notes ||--o{ note_ai : "note_id"
    notes ||--o{ facts : "note_id"
    notes ||--o| fact_state : "note_id"
    notes ||--o{ concept_mentions : "note_id"
    notes ||--o{ concept_relations : "note_id"
    notes ||--o| concept_state : "note_id"
    saved_graphs ||--o{ graph_versions : "graph_uid"
    review_cards ||--o{ review_log : "card_id"
    review_cards ||--o| card_meta : "card_id"

    pdf_text {
        string note_id PK
        int page_index PK
        string text
    }
    ink_text {
        string note_id PK
        string key PK
        int page_index
        string text
        int corrected
        string reader
    }
    ink_reads {
        string note_id PK
        string key PK
        string text
        string latex
        string reader
    }
    note_fts {
        string note_id
        string place
        int page
        string text
    }
    note_search_rows {
        string note_id PK
        string place PK
        string ids
    }
    note_links {
        string source_id FK
        string target_id
        string target_title
        int page
        string kind
    }
    note_embeddings {
        string note_id PK
        string model
        string text_hash
        blob vector
    }
    note_chunks {
        string note_id PK
        int idx PK
        int page
        string text
        blob vector
        blob terms
        string audio_id
        int at_ms
    }
    note_chunk_state {
        string note_id PK
        string model
        string text_hash
        int dirty
    }
    note_ai {
        string note_id PK
        string kind PK
        string key PK
        string content
        string source_hash
        string model
    }
    facts {
        int id PK
        string note_id FK
        int page
        string title
        string tag
        string sentence
        blob vector
    }
    fact_state {
        string note_id PK
        string text_hash
        string model
        string extractor
    }
    concept_mentions {
        int id PK
        string note_id FK
        int page
        string name
        string norm
        string kind
        blob vector
    }
    concept_relations {
        int id PK
        string note_id FK
        string from_name
        string kind
        string to_name
        string quote
    }
    concept_state {
        string note_id PK
        string text_hash
        string model
        string extractor
    }
    concept_same {
        string name_a PK
        string scope_a PK
        string name_b PK
        string scope_b PK
        int same
    }
    concept_wrong {
        string from_name PK
        string from_scope PK
        string kind PK
        string to_name PK
        string to_scope PK
    }
    saved_graphs {
        int id PK
        string uid
        string name
        string mode
        string payload
        int hlc
    }
    graph_versions {
        int id PK
        string graph_uid
        string mode
        int built_at
        int nodes
        string payload
    }
    review_cards {
        string id PK
        string source
        string kind
        string front
        string back
        int due
        float stability
        float difficulty
    }
    review_log {
        string card_id PK
        int at PK
        int recall
    }
    card_pictures {
        string id PK
        blob png
        string png_sha
        int width
        int height
    }
    card_meta {
        string card_id PK
        string deck_id
        int suspended
        int hlc
    }
    learning_items {
        string id PK
        string grp
        string kind
        string data
        int hlc
        int removed
    }
    mastery_log {
        string id PK
        string note_id
        int page
        int at
        float score
        string kind
        string ref
    }
    locked_study {
        string note_id PK
        string kind PK
        string id PK
        string hash
    }
    cited_places {
        string made_kind PK
        string made_id PK
        string note_id PK
        int page PK
        string anchor PK
    }
```

### Part C — Sync, Native Sharing, Tasks, Reminders & Calendars

```mermaid
erDiagram
    sync_bases ||--o{ sync_marks : "base"
    sync_bases ||--o{ sync_digest : "base"
    native_shares ||--o{ native_share_items : "share_id"
    local_calendars ||--o{ local_events : "calendar_id"
    tasks ||--o| task_events : "task_id"

    sync_tombstones {
        string kind PK
        string id PK
        int deleted_at
    }
    sync_marks {
        string peer PK
        string kind PK
        string id PK
        int version
        string base
    }
    sync_bases {
        string sha PK
        blob body
    }
    sync_lineage {
        string id PK
        int cur
        string anc
    }
    sync_peers {
        string peer PK
        int seen_at
        int full_at
        int acked_hlc
        int got_hlc
    }
    sync_told {
        string peer PK
        string key PK
        string sig
    }
    sync_digest {
        string id PK
        int version PK
        string digest
        string base
    }
    sync_stubs {
        string id PK
    }
    native_shares {
        string id PK
        string provider
        string direction
        string kind
        string root_id
        string state
        string data
    }
    native_share_items {
        string share_id PK
        string kind PK
        string id PK
    }
    tasks {
        string id PK
        string title
        string due_date
        int done_at
        string remote_href
        int dirty
        int trashed_at
        string synced_copy
    }
    task_events {
        string task_id PK
        string target
        string remote_id
        string fingerprint
    }
    reminders {
        string id PK
        string kind
        string ref_id
        string title
        int at
        string repeat
        int trashed_at
    }
    ics_calendars {
        string id PK
        string name
        string url
        string content
        int event_count
    }
    event_cache {
        string source PK
        string range_key PK
        int fetched_at
        string payload
    }
    local_calendars {
        string id PK
        string name
        string color
        int hidden
        int deleted_at
    }
    local_events {
        string id PK
        string calendar_id
        string title
        int start_at
        int end_at
        string rrule
        int deleted_at
    }
```

### Tables by Area & Notable Constraints
The full list, generated from the schema, is in the [inventory](inventory.md#database).

- **Core & canvas:** `folders`, `notes` (CHECK `background IN ('blank','grid','lines')`, CHECK `(pdf_path IS NULL) = (pdf_name IS NULL)`, 8 partial/covering indexes), `strokes` (packed LE float32 `points`, 1 byte/pt `pressure`, indexes on `(note_id,page_index)`, `ink_link`, `(note_id,uid)`), `text_boxes`, `highlights`, `images`, `note_tags`, `note_properties`, `page_bookmarks`, `note_audio`, `audio_marks`, `note_locks`, `templates`, `settings`, `styles`, `page_moves` (no FK — may arrive before note).
- **Tasks, reminders & calendars:** `tasks`, `reminders`, `ics_calendars`, `event_cache`, `task_events`, `local_calendars`, `local_events`.
- **Text extraction, search & links:** `pdf_text`, `ink_text`, `ink_reads`, `note_fts` (**FTS5 virtual table**: `note_id UNINDEXED, place UNINDEXED, page UNINDEXED, text, tokenize='unicode61 remove_diacritics 2'`), `note_search_rows` (see below), `note_links` (no PK; 3 partial indexes).
- **AI, embeddings, facts, concepts & graphs:** `note_embeddings`, `note_chunks`, `note_chunk_state`, `note_ai`, `facts`, `fact_state`, `concept_mentions`, `concept_relations`, `concept_state`, `concept_same`, `concept_wrong`, `saved_graphs` (UNIQUE `uid`), `graph_versions`.
- **History / VCS:** `note_versions`, `note_branches`, `note_refs`.
- **Learning, flashcards & citations:** `review_cards`, `review_log`, `card_pictures`, `card_meta`, `learning_items`, `mastery_log`, `locked_study`, `cited_places`.
- **Sync & sharing:** `sync_tombstones`, `sync_marks`, `sync_bases`, `sync_lineage`, `sync_peers`, `sync_told`, `sync_digest`, `sync_stubs`, `native_shares`, `native_share_items`.
- Legacy tables only created in old steps: `graph_snapshots` replaced by `saved_graphs` at v50; `citation_sources` at v34 migrated to settings by `CitationRepository.adoptLegacy`.

### Finding a note's rows in the full-text index
FTS5 finds rows by `note_id` only by reading all of them, which made every save of a written document grow with the library (about 30 ms at 1,000 notes and 90 ms at 5,000 in the measurements of [record 0015](../decisions/0015-one-database-file-stays.md), against under 1 ms by rowid). `note_search_rows` keeps, per note and place, the rowids of its rows (`ids`, comma-separated; empty: the place has none), written in the same transaction as the rows (`NoteTextRepository._reindexNoteFts`).

- It is a shortcut for ordinary saves only. A place is deleted by rowid when it has an entry and every row the entry names exists and has this `note_id` and `place`; otherwise the place is deleted by `note_id`. So a missing or wrong entry costs time and never leaves old text or removes another note's row.
- What removes text for good does not ask it: lock (`purgeNoteFts`), trash and deletion (`deleteNoteFts`), the copies made for a backup or before an upgrade (both purge), and a restore that replaces a note (`reindexNoteFts(scan: true)`) delete by `note_id` over the whole index.
- Every writer of `note_fts` must go through `NoteTextRepository`: an entry that says a place is empty is believed.

### Filling the index for notes from before
The notes that were there before the index are read once, before the first search (`NoteTextRepository.ensureFtsPopulated`, flag `fts_indexed`). A transaction takes notes for about 40 ms, then whatever waits for the database gets its turn, so a long library does not hold up saves.

- What a transaction wrote stays. The next run goes on with the notes that have no rows, or fewer than all their entries in `note_search_rows` (a save between two batches indexes only the places it changed).
- A note locked or trashed meanwhile is not indexed: each note is read again inside the transaction that writes it.
- The search does not wait (`searchFts(wait: false)`). While `indexing` is not null the search page says how far it is, takes titles from the list of notes, and reads the text itself when the index finds nothing.

### A damaged search index
When the check before opening fails, one case is repaired instead of refused (`AppDatabase.repairSearchIndex`): a check of the whole database finds nothing but damage of `note_fts` as FTS5 reports it (`malformed inverted index for FTS5 table main.note_fts`, or from newer versions of SQLite `fts5: corruption found reading blob … from table "note_fts"` and the like). Every table has then passed, and only the index, which is made again from the notes, is wrong.

1. The file is copied to `notes.db.damaged` (cleaned of open locked notes like the copy before an upgrade). It is removed after a week, or as soon as a note is locked for the first time (`LockRepository.dropDamagedCopy`).
2. In one transaction the index and `note_search_rows` are emptied, `fts_indexed` is reset, and the whole database is checked again. Unless that says `ok`, the transaction is rolled back.
3. The index is filled again at the first search.

Anything else, damaged pages of the index included, is refused as before. Damage is not neatly inside one table, so no table is dropped and recreated.

### Triggers
- **HLC Triggers (`_createHlcTriggers`):**
  1. `notes_hlc_new` (`AFTER INSERT ON notes WHEN NEW.hlc IS NULL`): `hlc = NEW.updated_at * 2048`.
  2. `notes_hlc_tick` (`AFTER UPDATE OF updated_at ON notes WHEN NEW.hlc IS OLD.hlc`): `hlc = max(min(COALESCE(OLD.hlc,0), (NEW.updated_at+86400000)*2048+2047)+1, NEW.updated_at*2048) + (random() & 1023)` — 10-bit random jitter avoids same-ms cross-device collisions.
  3. `folders_hlc_new` / 4. `folders_hlc_tick` — same formula without jitter.
  5. `saved_graphs_hlc_new` / 6. `saved_graphs_hlc_tick` — same formula without jitter.
- **Citation Cleanup Triggers (`_citedPlaceExtras`):**
  7. `cited_places_ai_gone` (`AFTER DELETE ON note_ai`)
  8. `cited_places_card_gone` (`AFTER DELETE ON review_cards`)
  9. `cited_places_item_gone` (`AFTER DELETE ON learning_items`)
  10. `cited_places_item_removed` (`AFTER UPDATE OF removed ON learning_items WHEN NEW.removed != 0`)
  *(`INSERT OR REPLACE` does not fire `DELETE` triggers: where a `note_ai` row or a `learning_items` row gets new content, the writer replaces its places; removing learning items updates the row, so trigger 10 clears them.)*

### Migration Milestones (schema 1 to 94)
The number in brackets is the step `migrations[v]`, which leads from schema `v` to `v + 1`.

- **Steps 1–19:** theme images (1, 8), `tasks`+`settings` (2–3), `styles` (4), `page_format`/`landscape` (5), `images` (6), margins (7, 28–29), `text_boxes.style` (9), `last_opened_at` (10), `ics_calendars` (11), `comment_box` (12), `note_embeddings` (13), stroke/highlight `uid` (14), `note_versions` (15), `author` cols (16), `pdf_text` (17), `favorite` (18), `templates` (19).
- **Steps 20–39:** stroke `fill`/`dash`/`pressure` (20–21), `lock_mode`+`note_locks` (22), `note_chunks`/`note_ai` (23), `event_cache`/`task_events` (24), `facts`/`graph_snapshots` (25–26), `sync_tombstones`/`sync_marks` (27), `note_branches` (29), `sync_lineage` (30), `native_shares` (31), `brush` (32), `ink_text` (33), `citation_sources` (34), `review_cards` (35), `note_tags` (36), `page_bookmarks` (37), `reminders` (38), `note_audio` (39).
- **Steps 40–59:** `native_pages` (40), connector `link` (41), `paper` (42), `layers`/`layer` (43–44), `grp`/`curve`/`gradient`/`label` (45–47), `audio_marks` (48), `sync_digest` (49), `graph_snapshots` -> `saved_graphs` + `uid`/`updated_at` (50–51), `sync_stubs` (52), `ink_reads` (53–54), `unsure` (55), `graph_versions` (56), `ink_reads` place cols (57), multi-PDF `pdf_files` (58), `local_calendars`/`local_events` (59).
- **Steps 60–79:** `attendees` (60), FSRS + `review_log` + `card_pictures` + `base` (61–62), `note_locks.wrapped_key` (63), `trashed_at` on tasks/reminders (64), `tasks.synced_copy` (65), **HLC migration** + `sync_bases` + HLC triggers (66), `sync_peers`/`sync_told` (67), **ContentStore** `data_sha`/`png_sha` (68), `note_properties` (69), `form_values` (70), text box chains (71), `mastery_log` (72), `note_audio` HLC cols (73), `document_page` (74), `learning_items`+`card_meta` (75), `locked_study` (76), `ink_link` (77), hot-path indexes (78), **`note_fts` (FTS5) + `note_links`** (79).
- **Steps 80–92:** `note_locks.kdf` Argon2id/PBKDF2 (80), `ink_text` corrections (81, 84), `strokes.synthetic` (82), `reader` model tag (83), `cited_places` (85), `ink_looks` (86), **commit graph** (`note_versions` DAG + `note_refs`) (87), `notes_hlc_tick` random jitter + `sync_peers.got_hlc = 0` (88), `page_moves` (89), v90 indexes (90), concept tables (91), `aad_version`/`aad_note_id`/`aad_origin_ver` for `SealedLock` v3 (92, the step to schema 93; read, not yet written for new locks).
- **Step 93** (to schema 94): `note_chunks.terms`, `audio_id`, `at_ms` and `note_chunk_state.dirty` for the search over all notes, and the `passages_*` triggers. It only adds columns and triggers; rows from before are marked as behind (`dirty = 1`) and filled by the background a few notes at a time.
- **Step 94** (to schema 95): the table `note_search_rows`, created empty. The upgrade reads no note: an entry is made the first time its note and place are indexed, and until then that save finds the old rows the slow way.

**Passages behind their note.** `note_chunk_state.dirty` is 0 while the kept passages are those of the note as it is, 1 after a change and 2 while they are being made. The `passages_*` triggers set 1 when something the passages are made of changes: the note's title, PDF, written document and typed-over handwriting, text boxes, PDF text, readings of handwriting and formulas, recordings, and a removed stroke where text was typed over handwriting. A pen stroke that is added sets nothing. Keeping passages writes to none of these tables. Transcripts are files, so `AudioRepository` marks the note itself.

---

## 3. Repository Hierarchy, Optimistic Concurrency & Reactive Flow

```mermaid
classDiagram
    class NoteRepository {
        +SettingsRepository settings
        +LockRepository locks
        +TemplateRepository templates
        +NoteTextRepository text
        +KnowledgeRepository knowledge
        +NoteAiRepository ai
        +CitedPlacesRepository cited
        +PropertyRepository properties
        -Expando _stored
        +saveNote(note, expectedUpdatedAt, onConflict)
        +deleteNote(id)
        +restoreNote(id)
        +cutFolderCircles()
    }
    class LockRepository {
        +LockedStudy study
        +HiddenText hidden
        +Set unlocked
        +purgeContent(id)
    }
    class AudioRepository
    class BookmarkRepository
    class CardRepository {
        +CardSync sync
    }
    class ConceptRepository
    class EventRepository
    class LearningRepository {
        +LearningSync sync
    }
    class LinkRepository
    class PageMoveStore
    class ReminderRepository
    class StyleRepository
    class TagRepository
    class TaskRepository
    class ViewRepository
    class RepoChanges {
        +RepoChanges shared
        +Stream stream
        +announce(RepoKind, ids)
        +announceAll()
    }
    class LiveQuery~T~ {
        +start()
        +dispose()
        +Duration debounce = 150ms
    }

    NoteRepository *-- SettingsRepository
    NoteRepository *-- LockRepository
    NoteRepository *-- TemplateRepository
    NoteRepository *-- NoteTextRepository
    NoteRepository *-- KnowledgeRepository
    NoteRepository *-- NoteAiRepository
    NoteRepository *-- CitedPlacesRepository
    NoteRepository *-- PropertyRepository
    NoteRepository ..> RepoChanges : announces post-commit
    AudioRepository ..> RepoChanges
    CardRepository ..> RepoChanges
    LearningRepository ..> RepoChanges
    TaskRepository ..> RepoChanges
    EventRepository ..> RepoChanges
    LiveQuery ..> RepoChanges : subscribes
```

- **Sub-repositories** owned by `NoteRepository(db)` share the same `Database` instance so tests can construct `NoteRepository(db)` and reach all 8 concerns.
- **Standalone repositories:** `AudioRepository`, `BookmarkRepository`, `CardRepository` (+ `CardSync`), `ConceptRepository`, `EventRepository`, `LearningRepository` (+ `LearningSync`), `LinkRepository`, `PageMoveStore`, `ReminderRepository`, `StyleRepository`, `TagRepository`, `TaskRepository`, `ViewRepository` (`view:<id>` in `settings`).
- **Helpers:** `BrushLibrary`, `NoteActivity`/`NoteHeld`, `folderCuts` (`folder_circles.dart`), `NoteSort`/`NoteKind`.
- **Incremental stroke writes:** `Expando<_StoredStroke> _stored` maps each live stroke object to its DB row so only inserted/updated/deleted strokes hit SQLite (unless ordering changes, which rewrites the note's stroke list). Caches `_lastSavedUpdatedAt` (max 200) and `_held` (`NoteHeld`, max 100).

### Optimistic Concurrency & Conflict-Copy Resolution

```mermaid
sequenceDiagram
    participant E as "FixedPageNoteEditor"
    participant DB as "NoteRepository (SQLite)"

    E->>E: _signature(), _snapshot()
    E->>DB: saveNote(note, expectedUpdatedAt: _dbStamp)
    DB->>DB: UPDATE notes ... WHERE id=? AND updated_at=?
    alt 1 row updated
        DB->>DB: Write the stroke, box, image and highlight rows that differ from the stored ones, then FTS
        DB-->>E: Success (updates _lastSavedUpdatedAt)
        E->>E: Refresh _dbStamp
    else 0 rows updated & note exists (conflict)
        DB-->>E: _WriteResult.conflict (onConflict)
        E->>DB: remoteTimes = noteTimes(id) (BEFORE loadNote)
        E->>DB: remote = loadNote(id)
        alt NoteDelta.digests(remote) != NoteDelta.digests(note)
            E->>DB: Create "<title> (conflict copy)" with remote state
        end
        E->>DB: Retry saveNote(note, expectedUpdatedAt: remoteTimes.edited)
        alt Second conflict
            E->>E: Refresh _dbStamp, mark NoteSaveState.failed
        end
    else 0 rows updated & note gone
        DB-->>E: _WriteResult.missing (never resurrects deleted note)
    end
```

### Reactive Flow (`RepoChanges` -> `LiveQuery`)

```mermaid
sequenceDiagram
    participant W as "Repository / SyncLibrary / Restore"
    participant RC as "RepoChanges.shared (sync broadcast)"
    participant LQ as "LiveQuery<T> (debounce 150ms)"
    participant S as "Screen (Dashboard / Folder / Trash / Sidebar)"

    W->>W: db.write: changes.add(RepoKind.note, [id]) in the transaction
    W->>W: Commit SQLite transaction
    W->>RC: announce(RepoKind.note, [id])
    RC->>LQ: Emit RepoChange
    Note over LQ: Filter via relevant(change) — coalesce burst (500 synced notes -> 1 query)
    LQ->>LQ: Wait 150ms timer
    LQ->>W: Run query (serialized; _again flag if change arrives mid-run)
    W-->>LQ: Plain Dart result T
    alt Not disposed
        LQ->>S: Deliver T
    end
```

`RepoKind` values: `note`, `folder`, `task`, `event`, `card`, `tag`, `reminder`, `bookmark`, `audio`, `graph`, `setting`, `property`.

**Telling what changed (`lib/data/repo_write.dart`).** Writers do not call `announce()` themselves:

- `db.write((txn, changes) ...)` runs one transaction. `changes.add(kind, ids)` (one `RepoChange` for each kind) and `changes.after(callback)` (the repositories' own streams and feeds) are told in the order they were first said, after the commit; nothing is told when it rolls back. A `write` or `writeRow` called inside it joins it.
- `db.writeRow((db, changes) ...)` is the same without a transaction of its own, for a single statement or for statements that are not one transaction: told when the callback returns.
- `db.tellWritten((changes) ...)` tells at once what was written otherwise (several steps, a write of another component). `test/announce_guard_test.dart` lists every such place and every bare `announce`.

---

### Documents in `settings` (`documentKinds`)

What a person made and is kept as JSON under a prefix of `settings` is a *document*. Each kind is declared once in `documentKinds` (`lib/core/setting_registry.dart`): prefix, `synced`, `DocumentRemoval`, `DocumentMerge`, the member naming its form, `namesPictures`, and what it `holds` of notes, which is required:

| `Holds` | Meaning | Who goes by it |
| --- | --- | --- |
| `HoldsNothing` | no words and no picture of a note | |
| `KeyedByNote(ofNotes)` | the whole value is words of one note | `LockedOutgoing.setting` leaves it out |
| `Embeds(exam or plan)` | parts of the value are of notes | `LockedOutgoing` strips and keeps them, `open_notes_copy`, `referencedPictures` |
| `SealedOnDevice` | stays here, encrypted by `HiddenText` when it drew on a locked note | `HiddenText` |

**Reading them.** `SettingsRepository.under(prefix)` and `withPrefix` ask for a range of keys (`afterPrefix`), so that only those rows are read; `versioned(key)` reads one. `allWhere(include)` reads the whole table and is for what goes through all of it. `readAhead` leaves out the kinds marked `large`: they are read when asked for.

**Merging field by field (`lib/core/field_merge.dart`).** For a kind with `DocumentMerge.fields` two versions of one document are put together, not replaced. Its `DocumentShape` names the collections whose items are fields of their own (`lists` of objects with an `id`, `sets`, `maps`) and the `writeOnce` numbers; a list whose items have no id is one field.

- The clocks travel inside the value as `_c`: `b` the version of every field not listed, `f` the fields that differ from it (a listed field that is not there was removed), `o` when each list item was added, `h` a hash of the content. `SettingsRepository.set` writes them by comparing with what was there.
- A version of the app without `_c` relays the string as it is. One that edits writes the value without it, or with a hash that no longer fits: then every field and every absence is as of the version of the value.
- `mergeDocuments` is a join: the later field wins, a field that is there beats an absence of the same time, and the order of arrival does not matter. Both devices come to the same text and version.
- A value that says the document was removed is not merged: the later one is taken as a whole. So a document brought back after a removal can lack a field edit that was made at the same time on a third device.
- At most `maxRemovals` (200) removed fields are noted in a value; an older removal can be undone by a copy that still has the thing.
- A new list item goes by when it was added, so lists are in that order after a merge.

Merged kinds: courses (parts, plans), timetables (slots, kept in the order of the week) and practice exams (`q`, `answers`, `pics`, `marks` by question; `flags`, `made`; `start` and `end` are set once and the earlier stays, so a hand-in is never undone; an answer given on a device that had not yet heard of the hand-in is kept).

- A writer that stays open while its document can be merged passes what it had (`save(..., since:)`): only its own edits are written. The exam screen saves through `MockExamSaves`, one save after the other, and `since` moves on only after a write, so what a failed save did not keep goes with the next.
- `SyncLibrary.applySetting` writes with `SettingsRepository.setFromSyncOver`, which writes only if value and version are still those it was merged with, and merges again otherwise. What is not merged is left alone when it was saved here with a later version meanwhile.
- A device that takes a value and keeps the text it had takes on the later of the two versions; only one that takes something in gets a new version. So what one side keeps back from the other (entries of locked notes) does not make the versions count up.
- A lock takes parts out and brings them back with `setWithoutStamp` / `rewriteDocument`, so this is noted neither as a removal nor as an edit. `LockedOutgoing` drops the clocks of what it strips, and `keepLocal` does not bring back what the incoming value says was removed. A shared place does not merge: what a shared course carries is taken as a whole, without clocks (`ScopedSyncLibrary.mergesDocuments`).

The reasons against a table of their own are in [decision 0010](../decisions/0010-documents-stay-in-settings.md).

## 4. `.notation` Archive Format, `ContentStore`, `FileGc` & Library Backup

### `.notation` Archive Format (`packages/notation_content/lib/data/note_file.dart`, `lib/data/note_file_service.dart`)
- Extensions: `.notation` (also accepts legacy `.uninote`), `noteFileVersion = 1`.
- **ZIP structure:**
  - `manifest.json` (first entry, max 16 MiB) — keeps `"format": "uninote"` for backward compatibility with older versions; contains `version`, `generator`, `exportedAt`, `note` (metadata, `layers`, `nativePages`, `documentPage`, `formValues`, `document`, `pdf` / `pdfs`), `strokes` (pointing to `strokes.bin` plus authors/links/groups/curves/gradients/labels/inkLinks/synthetic), `textBoxes`, `images`, `documentImages`, `audio`, `ai`, `inkLooks`, `properties` (sorted, including removed tombstones), `ink` (`texts` + `reads`), `highlights`.
  - `strokes.bin`: binary format with magic `UNST` (`0x54534E55` LE), uint32 version (writes **v6**, reads **v1–v6**: v1 no ids, v2+ ids, v3+ dash & fill, v4+ pressure bytes, v5+ brush id, v6+ layer id), uint32 count, packed float32 points.
  - `source.pdf` + `pdfs/<n>.pdf` (uncompressed).
  - `media/<n>.<ext>`, `media/document-<n>.<ext>`, `media/theme.<ext>` (uncompressed).
  - `media/audio/<safeId>.wav`, optional `.marks.json` (capped at `maxMarksPerRecording = 100000`), optional `.transcript.json`.
  - `brushes/<id>.strokedesc`, `brushes/ext-<hex>.strokedesc` (max `maxBrushesInNoteFile = 200`).
  - `study.json` (only inside encrypted lock blocks: `LockedStudy` data).
  - `history/<folder>/...` (only when `withHistory: true`; skipped by default `decodeNoteFile`).
- **Sync digests & blob splitting:** `noteContentDigest` / `sameNoteContent` ignore `exportedAt`, `createdAt`, `updatedAt`, `audio`/`media/audio/`, machine-only `ink` (keeps corrected `ink`), and AI outputs (keeps `origin`, among them the `foreign:<source>` marks of `lib/data/text_sources.dart`). `splitNoteFile` / `joinNoteFile` detach attachment entries `>= 64 KiB` by SHA-256.
- **Hostile input protections:**
  - `safe_zip.dart`: `decodeZipLimited` caps `maxEntries = 10000`, `defaultMaxZipEntryBytes = 128 MiB`, `defaultMaxZipTotalBytes = 256 MiB` on **both** declared headers and actual decompressed byte stream (`_CountingOutputStream`). `strict: true` validates central directory vs local header filenames, case-insensitive uniqueness, and CRC-32.
  - `safe_names.dart`: `isSafeId` (`^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$`), `safeFileId`, `safeExtension` (`^[a-z0-9]{1,5}$`), `extensionOfEntry`, `isInside`.
  - `decodeNoteFile` rejects `maxNotePage = 10000`, non-finite floats, and assigns synthetic `archive:<safeId>_<n>.<ext>` paths so raw ZIP names never reach the filesystem.
  - `NoteFileService` writes `.part` atomically, verifies PDF SHA-256, never overwrites existing document images with differing bytes, and rolls back staged files on DB failure.

### `ContentStore` (`lib/data/content_store.dart`)
- IO path: `<support>/blobs/<sha[0..1]>/<sha256>` (`ContentStore.shared`; `null` on web so blobs remain inline in SQLite).
- Atomic `.part` -> `flush()` -> `rename()`, serialized via `synchronized()`, SHA-256 verified on `get()`.
- `BlobColumn` registry: `lockData` (`note_locks.data`/`data_sha`), `template` (`templates.data`/`data_sha`), `cardPicture` (`card_pictures.png`/`png_sha`). `release()` deletes only when no registered column references the SHA.
- `BlobKeeper` runs 25s after startup: migrates inline blobs with read-back verification before clearing DB columns, then sweeps orphaned files and `.part` files older than `10 min`.

### `FileGc` (`lib/data/file_gc.dart`)
- Scans `<support>/{images, pdfs, note_images, folder_images}` (no symlinks, IO only, `minAge = 1 hour`, `maxPerRun = 2000`).
- Protects `FileGc.activePaths` and aborts completely if any DB query fails.
- Known columns: `images.path`, `notes.pdf_path`, `notes.pdf_files` JSON `"path"`, `notes.theme_image`, `folders.theme_image`, `notes.document_text` `(image:...)` refs.
- Fallback allowlist (`instr()` scan, 2s budget): `notes.document_text`, `text_boxes.text`, `note_versions.file`, `note_audio.file`, `settings.value`.
- Runs 2 min after startup, then daily.

### Full Library Backup & `BackupSeal` (`lib/export/library_backup.dart`, `backup_seal.dart`)
- Format: `notation-library-backup` v1, `.notationbackup`, prefix `notation-backup-` (suffix `-incomplete` when warnings exist).
- ZIP contents: `backup.json` (max 16 MiB), `notes/<encodedId>.notation`, `locks/<encodedId>.json` (sealed only), `history/...` (unlocked notes only), `tables/<name>/<00000>.jsonl` (~2 MiB chunks, blobs base64-encoded as `{"$b": ...}`, `ContentStore` inlined), `report.json`.
- Excluded: raw `note_locks`, derived tables (`note_chunks*`, `note_embeddings`, `pdf_text`, `facts*`, `concept_*`, `graph_versions`, `event_cache`), device-only sync/share tables (`sync_*`, `native_share*`, `task_events`), and the `settings` keys that `settingKeys` (`lib/core/setting_registry.dart`) declares as never kept (credentials, ids of this device, `sync_*`, ...) or does not declare at all. An undeclared key that does not read like a secret is named in the backup's warnings; restoring keeps one that an older backup holds (`SettingPolicy.excludedFromRestore`). A key under a synced prefix is always kept: what follows the prefix is a name or id, so `cite:passweg2019` is no password.
- Re-seals open locked notes (`sealNow`) and runs inside `OpenNotesCopy.use(...)`.
- **`BackupSeal`:** magic `NTNBKUP1` + 1B KDF (`1` PBKDF2 legacy, `2` Argon2id) + 4B cost (`standardKdf = Argon2id(64 MiB, 3 passes, 1 lane)`) + 16B salt + 4B chunk size (`1 MiB`). Chunks encrypted with XChaCha20-Poly1305 (`SecureBox`), uint32 length prefix (MSB `0x80000000` marks last chunk), AAD = `header || uint64(counter) || byte(last)`.
- **Restore (`RestoreMode.empty` / `merge`):** verifies every entry's decompressed size & CRC-32 (caps: `2 GiB`/entry, `8 GiB`/total) before touching DB. Conflict copies use deterministic id `r<sha256>`. Clears matching `sync_tombstones` and advances HLC so restored rows propagate safely.

---

## 5. History, Properties, Tags, Search, Templates, Images & Previews

- **History / VCS (`lib/history/`):** `NoteHistory` manages a Git-like DAG per note (`note_versions`, `note_branches`, `note_refs`), storing snapshot files + deduplicated checksum-addressed blobs. Supports `VersionReason`, branching, checkout, 3-way merge/cherry-pick/revert (`PreparedMerge`), `HistoryExchange` pack/unpack, `HistoryFiles` archive export, `VersionDiff` (`ElementChange`, `NoteAuthors`), and `current_only.dart`.
- **Automation rules (`lib/data/automation_rules.dart`):** one `settings` row each (`automation:<id>`, canonical JSON, empty = deleted), mirrored into the `automations` row for older versions; see [volume 10](10-automations-extensions-mcp-capture.md).
- **Properties & Saved Views (`lib/properties/`):** `note_properties` stores typed pairs as `TEXT` with per-key HLC and `removed` tombstones. `NoteViewDef` (`table|kanban`, `ViewOp` filters) is persisted via `SyncedCollection<NoteViewDef>` (`lib/data/synced_collection.dart`) over `SettingsRepository` (`watchPrefix` / `watchKeys`) as `view:<id>` (empty string tombstone on delete).
- **Tags (`lib/tags/tag_names.dart`):** Lowercase, strip `#`, spaces -> `-`, nested via `/`. `TagNode` counts each note once per ancestor level.
- **Search & Indexing (`lib/search/`):** `NoteTextRepository.searchFts` tokenizes via `[\p{L}\p{N}]+` into prefix-quoted FTS5 queries, pushing folder/favorite/pdf/date/place/tag filters into SQLite before `LIMIT`. `search_filter.dart` weights places with diminishing returns (fuzzy 0.5×). `PdfIndexer` fills `pdf_text`; `InkIndexer` fills `ink_text`; `BackgroundInkReading` runs when idle and powered (never on web).
- **Templates (`lib/templates/`):** Built-in `TemplateGroup`s (`paper`, `school`, `work`, `personal`, `creative`), Markdown document templates, `welcome_note.dart` / `first_win.dart`. User templates live in `templates` + `ContentStore`.
- **Images (`lib/images/`):** Pure-Dart `PictureEdit` pipeline on `RgbaPicture`; `SubjectService` runs an on-demand 4.6 MB U²-Net-small ONNX model for local subject segmentation.
- **Previews (`lib/previews/note_preview.dart`):** `NotePreviews` caches first-page thumbnails keyed by note id + edit timestamp.

---

## 6. `packages/notation_content/` — Pure-Dart Shared Core & Headless Hosting

`packages/notation_content/` has **no Flutter dependency** (`publish_to: none`, SDK `^3.10.0`; dependencies: `archive`, `characters`, `crypto`, `cryptography`, `meta`, `path`, `sodium`). It is the single source of truth for the note model, `.notation` codec, CRDT/collab protocol, 3-way merge algorithms, search utilities, and crypto primitives so a headless Dart server can parse, merge, and host live collaboration sessions without Flutter.

- **Conditional shims:** `notifier.dart` (`notifier_flutter`/`notifier_pure`), `ui_types.dart` (`ui_types_flutter`/`ui_types_pure`), `util/apart.dart` (`apart_io`/`apart_web`), `collab/inflate_{io,web}.dart`, `src/web_flag.dart`.
- **Modules:** `models/` (18 files), `data/` (9 files), `collab/` (35 files incl. `CollabSession`, `Replica`, `TextCrdt`, `WetInk`, `HostDesk`, `NoteHolder`, `SecureBox`, `BlindLink`), `history/` (7 files), `audio/sound_marks`, `pdf/page_arrangement`, `properties/note_property`, `search/` (`fuzzy`, `search_query`), `core/content_text`.
- **Files that are not loaded:** `util/not_loaded.dart` has `ContentNotLoadedError`, thrown by a file system that loads contents when wanted (the browser's); `Replica` holds such a picture back (see volume 09).
- **Relation to `lib/`:** 70+ files in `lib/` are 1-line re-exports or direct importers of `package:notation_content/...`.
- **Headless hosting:** Verified by `packages/notation_content/test/live_host_test.dart` on plain `dart test`. A server passes `NoteData` to `NoteHolder.headless` (+ `onHeadlessChanged`) and drives `CollabSession` over any `HostTransport` / `JoinTransport` / `PeerChannel` (including blind relay mode via `blind_link.dart`).

---

## See Also
- [03 — Security, Locking & Isolation](03-security-and-locking.md)
- [04 — Canvas, Editors & Markdown](04-canvas-editors-and-markdown.md)
- [09 — Device Sync, Collaboration, Cloud & Calendar](09-sync-collab-cloud-calendar.md)
