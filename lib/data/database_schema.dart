/// SQLite schema of the notes store. Bump [schemaVersion] and add a step to
/// [migrations] for every change; never edit a released step.
///
/// Conventions
///  - ids are client-generated TEXT (UUID-like), so rows can be created
///    offline and merged later; child rows that are never referenced from
///    elsewhere (strokes, highlights) use plain INTEGER keys.
///  - times are INTEGER milliseconds since the epoch (UTC).
///  - colours are INTEGER ARGB (Color.toARGB32()).
///  - positions are in the page space the editor draws in: `pages are
///    notes.page_width wide`, origin top-left, y down. Storing the width lets
///    a note be rescaled if the editor's page size ever changes.
///  - the order rows were drawn in is their rowid / `seq`.
const int schemaVersion = 95;

const List<String> createStatements = [
  _createFolders,
  'CREATE INDEX idx_folders_parent ON folders(parent_id)',

  // One row per note. A note is either a blank notebook (no pdf_* columns,
  // optionally with a written document) or an annotated imported PDF.
  '''
  CREATE TABLE notes (
    id              TEXT PRIMARY KEY,
    folder_id       TEXT REFERENCES folders(id) ON DELETE SET NULL,
    title           TEXT NOT NULL DEFAULT '',

    -- blank notebook
    background      TEXT NOT NULL DEFAULT 'blank'
                    CHECK (background IN ('blank', 'grid', 'lines')),  -- (only these: the other papers are in `paper`, see PageBackground.legacyName)
    layers          TEXT,                          -- the layers beyond the plain one, as JSON (NULL: only the base layer, see LayerStack)
    paper           TEXT,                          -- the paper when it is not one of those three (a dot grid, music paper...); NULL: `background`
    page_format     TEXT NOT NULL DEFAULT 'a4',   -- see PageFormat
    landscape       INTEGER NOT NULL DEFAULT 0,
    theme_image     TEXT,                          -- banner image, a copy in app storage
    last_opened_at  INTEGER,                       -- NULL = not since this was recorded
    favorite        INTEGER NOT NULL DEFAULT 0,    -- 1: starred, shown first and in its own list
    lock_mode       INTEGER NOT NULL DEFAULT 0,    -- 0 none, 1 passcode (kept out of sight), 2 encrypted (see note_locks)
    margin_left     REAL NOT NULL DEFAULT 56,      -- document text area
    margin_right    REAL NOT NULL DEFAULT 56,
    margin_top      REAL NOT NULL DEFAULT 56,
    margin_bottom   REAL NOT NULL DEFAULT 56,
    document_text   TEXT NOT NULL DEFAULT '',
    document_spans  TEXT NOT NULL DEFAULT '[]',  -- JSON [{start,end,type}]

    -- imported PDF: a copy kept in the app's storage, never modified
    pdf_name        TEXT,
    pdf_path        TEXT,
    pdf_sha256      TEXT,
    pdf_page_count  INTEGER,                      -- the pages of the note when it has several PDFs (see pdf_files); else of the one file
    pdf_files       TEXT,                         -- a note with several PDFs: JSON {files: [{name, path, sha256, pages}], layout: [[file, page], ...]} (NULL: the one file above); pdf_name/pdf_path/pdf_sha256 are its first file
    native_pages    TEXT NOT NULL DEFAULT '[]',   -- JSON [page, ...]: pages of the PDF that are notebook pages (added ones: the paper shows, not the file)
    document_page   INTEGER,                      -- a note from a PDF: the notebook page its written document starts on (NULL: the first added after the PDF)
    form_values     TEXT,                         -- JSON {field key: [value, ...]}: what was filled into the form fields of the PDFs (NULL: nothing)
    ink_looks       TEXT,                         -- JSON [look, ...]: the handwriting shown as text (see InkLook; NULL: none)

    page_width      REAL NOT NULL DEFAULT 800,
    created_at      INTEGER NOT NULL,
    updated_at      INTEGER NOT NULL,             -- when it was last edited, by the clock of the device that did (for showing)
    hlc             INTEGER,                      -- the sync's version of the note: a hybrid logical clock (see Hlc); NULL: updated_at as an Hlc
    deleted_at      INTEGER,                      -- set = in the trash

    CHECK ((pdf_path IS NULL) = (pdf_name IS NULL))
  )
  ''',
  'CREATE INDEX idx_notes_folder ON notes(folder_id) WHERE deleted_at IS NULL',
  'CREATE INDEX idx_notes_updated ON notes(updated_at DESC) WHERE deleted_at IS NULL',

  // Pen strokes. `points` is a packed little-endian float32 x,y sequence
  // (see point_codec.dart): one row per stroke instead of one per point.
  '''
  CREATE TABLE strokes (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    uid         TEXT,                              -- names the stroke across devices (NULL = not given yet)
    note_id     TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    page_index  INTEGER NOT NULL,
    color       INTEGER NOT NULL,
    width       REAL NOT NULL,
    points      BLOB NOT NULL,
    author      TEXT,                              -- who drew it (NULL = not known)
    fill        INTEGER,                           -- colour inside a closed line (NULL = none)
    dash        INTEGER NOT NULL DEFAULT 0,        -- 0 solid, 1 dashed, 2 dotted
    pressure    BLOB,                              -- a byte for each point (NULL = no pressure)
    brush       TEXT,                              -- the brush that drew it (NULL = the pen)
    layer       TEXT,                              -- the layer it is on (NULL = the base layer)
    link        TEXT,                              -- a connector: the items its ends are fixed to, as JSON (NULL = a plain line)
    grp         TEXT,                              -- the group it is in (NULL = none)
    curve       TEXT,                              -- a line of the pen for curves: its points and handles, as JSON (NULL = not made with it)
    gradient    TEXT,                              -- the fill runs to another colour: the colour, angle and kind, as JSON (NULL = one colour)
    label       TEXT,                              -- text along the line or inside the shape: the text and how it is set, as JSON (NULL = none)
    ink_link    TEXT,                              -- a link on lassoed ink: the note, web address or page a tap goes to, as JSON (NULL = none)
    synthetic   INTEGER NOT NULL DEFAULT 0         -- 1: the app made this line (the person's hand written out from text), they did not write it
  )
  ''',
  'CREATE INDEX idx_strokes_page ON strokes(note_id, page_index)',

  '''
  CREATE TABLE text_boxes (
    id          TEXT NOT NULL,                     -- unique per note only
    note_id     TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    page_index  INTEGER NOT NULL,
    x           REAL NOT NULL,
    y           REAL NOT NULL,
    width       REAL NOT NULL,
    height      REAL NOT NULL,
    font_size   REAL NOT NULL DEFAULT 16,
    text        TEXT NOT NULL DEFAULT '',          -- Markdown source
    spans       TEXT NOT NULL DEFAULT '[]',        -- JSON, like document_spans
    style       TEXT,                              -- JSON look (fill, border, text colour); NULL = default
    seq         INTEGER NOT NULL DEFAULT 0,        -- stacking order
    author      TEXT,                              -- who made it (NULL = not known)
    layer       TEXT,                              -- the layer it is on (NULL = the base layer)
    grp         TEXT,                              -- the group it is in (NULL = none)
    chain_id    TEXT,                              -- the chain of boxes it is a frame of (NULL = alone)
    chain_order INTEGER NOT NULL DEFAULT 0,        -- its place in the chain (0: first, which holds the whole text)
    PRIMARY KEY (note_id, id)
  )
  ''',
  'CREATE INDEX idx_text_boxes_page ON text_boxes(note_id, page_index)',

  '''
  CREATE TABLE highlights (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    uid         TEXT,                              -- names the mark across devices (NULL = not given yet)
    note_id     TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    page_index  INTEGER NOT NULL,
    left        REAL NOT NULL,
    top         REAL NOT NULL,
    right       REAL NOT NULL,
    bottom      REAL NOT NULL,
    color       INTEGER NOT NULL,                  -- alpha included
    comment_box TEXT,                              -- the text box that holds the comment this marks, if it is one
    author      TEXT                               -- who made it (NULL = not known)
  )
  ''',
  'CREATE INDEX idx_highlights_page ON highlights(note_id, page_index)',

  _createImages,
  _createTasks,
  _createSettingsNow,
  _createStyles,
  _createIcsCalendars,
  _createNoteEmbeddings,
  _createNoteVersions,
  _indexNoteVersions,
  _createNoteBranches,
  _createNoteRefs,
  _createPdfText,
  _createInkText,
  _createInkReads,
  _createTemplates,
  _createNoteLocks,
  _createNoteChunks,
  _createNoteChunkState,
  _createNoteAi,
  _createFacts,
  _indexFacts,
  _createFactState,
  ..._conceptTables,
  _createSavedGraphs,
  _createGraphVersions,
  _createGraphVersionsIndex,
  _createEventCache,
  _createTaskEvents,
  _createLocalCalendars,
  _createLocalEvents,
  _createLocalEventsIndex,
  _createSyncTombstones,
  _createSyncMarks,
  _createSyncBases,
  _createSyncBaseIndexes,
  ..._createHlcTriggers,
  _createSyncLineage,
  _createSyncPeers,
  _createSyncTold,
  _createSyncDigest,
  _createSyncDigestBaseIndex,
  _createSyncStubs,
  _createNativeShares,
  _createNativeShareItems,
  _createReviewCards,
  _indexReviewCards,
  ..._reviewCardsFsrs,
  _reviewCardsBase,
  _createNoteTags,
  _indexNoteTags,
  _createPageBookmarks,
  _createReminders,
  _indexReminders,
  _createNoteAudio,
  _createAudioMarks,
  _indexNoteAudio,
  _createNoteProperties,
  _indexNoteProperties,
  _createMasteryLog,
  _indexMasteryLog,
  _createPageMoves,
  _indexPageMoves,
  _createLearningItems,
  _indexLearningItems,
  _createLockedStudy,
  _createCardMeta,
  ..._v79Indexes,
  _createNoteFts,
  _createNoteSearchRows,
  _createNoteLinks,
  ..._noteLinkIndexes,
  _createCitedPlaces,
  ..._citedPlaceExtras,
  ..._v90Indexes,
  ..._passageTriggers,
];

/// Flashcards kept for spaced repetition: the card and where it is in its schedule (see `CardSchedule`). [source] is the note
/// the card came from, or 'graph' for one made from the facts of all notes; [id] is made from both and the question, so
/// making the same card twice keeps one.
const String _createReviewCards = '''
  CREATE TABLE IF NOT EXISTS review_cards (
    id         TEXT PRIMARY KEY,
    source     TEXT NOT NULL,
    front      TEXT NOT NULL,
    back       TEXT NOT NULL,
    page       INTEGER,
    due        INTEGER NOT NULL,                  -- when it is next asked
    interval   REAL NOT NULL DEFAULT 0,           -- days
    ease       REAL NOT NULL DEFAULT 2.5,
    reps       INTEGER NOT NULL DEFAULT 0,
    lapses     INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL
  )
  ''';
const String _indexReviewCards = 'CREATE INDEX IF NOT EXISTS idx_review_cards_due ON review_cards(due)';

/// What the cards gained with FSRS and cards that are more than two texts (version 62): the FSRS memory state (`stability`,
/// `difficulty`, `last_review`, see `CardSchedule`), the [kind] of card ('basic', 'cloze', 'region') and what a card that is more
/// than text needs ([media], JSON, see `Flashcard.media`); and the log of every answer (`review_log`), which two devices' reviews are
/// merged by.
/// Where a card's history starts (version 63): its schedule before the first answer in `review_log`, as JSON. The cards of two devices
/// are merged by giving all the answers of both again from there (see `CardSync`).
const String _reviewCardsBase = 'ALTER TABLE review_cards ADD COLUMN base TEXT';

const List<String> _reviewCardsFsrs = [
  'ALTER TABLE review_cards ADD COLUMN stability REAL',
  'ALTER TABLE review_cards ADD COLUMN difficulty REAL',
  'ALTER TABLE review_cards ADD COLUMN last_review INTEGER',
  "ALTER TABLE review_cards ADD COLUMN kind TEXT NOT NULL DEFAULT 'basic'",
  'ALTER TABLE review_cards ADD COLUMN media TEXT',
  '''
  CREATE TABLE IF NOT EXISTS review_log (
    card_id TEXT NOT NULL,
    at      INTEGER NOT NULL,                  -- when it was answered
    recall  INTEGER NOT NULL,                  -- 1 again, 2 hard, 3 good, 4 easy
    PRIMARY KEY (card_id, at)
  )
  ''',
  // the pictures of cards made from a part of a page (PNG), by the SHA-1 of their bytes
  _createCardPictures,
];

/// (version 69: [png_sha] names the file in the content store that holds the picture, and [png] is then empty; see ContentStore)
const String _createCardPictures =
    'CREATE TABLE IF NOT EXISTS card_pictures (id TEXT PRIMARY KEY, png BLOB NOT NULL, width INTEGER NOT NULL, height INTEGER NOT NULL, png_sha TEXT)';

/// The tags of notes (see `TagRepository`): one row per note and tag, the tag as `normalizeTag` makes it.
const String _createNoteTags = '''
  CREATE TABLE IF NOT EXISTS note_tags (
    note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    tag     TEXT NOT NULL,
    PRIMARY KEY (note_id, tag)
  )
  ''';
const String _indexNoteTags = 'CREATE INDEX IF NOT EXISTS idx_note_tags_tag ON note_tags(tag)';

/// The typed properties of notes (see `PropertyRepository`): one row per note and key. [value] is TEXT whatever the type (a number is kept as
/// text, so that no size of integer matters in a browser); [hlc] is the sync's version of the one property, so that two devices merge key by
/// key; [removed] is 1 for a property that was taken away (kept so that the removal travels).
const String _createNoteProperties = '''
  CREATE TABLE IF NOT EXISTS note_properties (
    note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    key     TEXT NOT NULL,
    type    TEXT NOT NULL,
    value   TEXT NOT NULL DEFAULT '',
    hlc     INTEGER NOT NULL,
    removed INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (note_id, key)
  )
  ''';
const String _indexNoteProperties = 'CREATE INDEX IF NOT EXISTS idx_note_properties_key ON note_properties(key)';

/// What the person showed they know, apart from the answers to cards (see `MasteryRepository`): one row for each graded quiz answer or
/// marked exam question, at a place ([note_id] and [page], zero-based; NULL: the whole note) with a [score] from 0 to 1. [kind] is 'quiz' or
/// 'mock'; [ref] says where it came from (a mock exam's id, say). Rows are never changed, only added, and go with their note. The id is
/// random, so that two devices that add rows never make the same one, and the sync is the union of both sides' rows. No foreign key to the
/// notes: a row may come from another device before its note does.
const String _createMasteryLog = '''
  CREATE TABLE IF NOT EXISTS mastery_log (
    id      TEXT PRIMARY KEY,
    note_id TEXT NOT NULL,
    page    INTEGER,
    at      INTEGER NOT NULL,
    score   REAL NOT NULL,
    kind    TEXT NOT NULL,
    ref     TEXT
  )
  ''';
const String _indexMasteryLog = 'CREATE INDEX IF NOT EXISTS idx_mastery_log_note ON mastery_log(note_id)';

/// The changes of the pages of notes (see `PageMove`), so that what is kept by page number (cards, evidence, cited places, quiz questions,
/// study plans) is found where its page is now. [data] is the move as JSON. Rows are never changed, only added, and go with their note; the
/// sync is the union of both sides' rows. No foreign key to the notes: a row may come from another device before its note does.
const String _createPageMoves = '''
  CREATE TABLE IF NOT EXISTS page_moves (
    id      TEXT PRIMARY KEY,
    note_id TEXT NOT NULL,
    at      INTEGER NOT NULL,
    data    TEXT NOT NULL
  )
  ''';
const String _indexPageMoves = 'CREATE INDEX IF NOT EXISTS idx_page_moves_note ON page_moves(note_id)';

/// Study content the person makes and changes by hand (see `LearningRepository`): decks, quizzes with their questions and attempts, and
/// edits of graphs, a row each in a group ([grp]: `decks`, `q:<quizId>`, `g:<graphUid>`) with the content as JSON in [data]. Each row has
/// its own version ([hlc], see Hlc) and is merged on its own between devices (see `LearningSync`); a removed one stays as a row.
const String _createLearningItems = '''
  CREATE TABLE IF NOT EXISTS learning_items (
    id         TEXT PRIMARY KEY,
    grp        TEXT NOT NULL,
    kind       TEXT NOT NULL,
    data       TEXT NOT NULL DEFAULT '{}',
    hlc        INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    removed    INTEGER NOT NULL DEFAULT 0
  )
  ''';
const String _indexLearningItems = 'CREATE INDEX IF NOT EXISTS idx_learning_items_grp ON learning_items(grp)';

/// What is set on a flashcard besides the card (see `CardMeta`): the deck it was moved to and whether it is suspended. Apart from
/// `review_cards`, so that devices of older versions see the same decks. No foreign key: it may come from another device before its card.
const String _createCardMeta = '''
  CREATE TABLE IF NOT EXISTS card_meta (
    card_id    TEXT PRIMARY KEY,
    deck_id    TEXT,
    suspended  INTEGER NOT NULL DEFAULT 0,
    hlc        INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
  )
  ''';

/// What the encrypted block of a locked note holds of its study content (see `LockedStudy`): ids and digests only, no content.
const String _createLockedStudy = '''
  CREATE TABLE IF NOT EXISTS locked_study (
    note_id TEXT NOT NULL,
    kind    TEXT NOT NULL,
    id      TEXT NOT NULL,
    hash    TEXT NOT NULL,
    PRIMARY KEY (note_id, kind, id)
  )
  ''';

/// Pages of a note the person marked (see `BookmarkRepository`). [page_index] is zero-based; [label] is empty when the page has no name.
const String _createPageBookmarks = '''
  CREATE TABLE IF NOT EXISTS page_bookmarks (
    note_id    TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    page_index INTEGER NOT NULL,
    label      TEXT NOT NULL DEFAULT '',
    created_at INTEGER NOT NULL,
    PRIMARY KEY (note_id, page_index)
  )
  ''';

/// Times at which the person is told something (see `ReminderRepository`). [ref_id] is the note or task it is about; it is not a
/// foreign key (a task is not always a row of this database, and the title is kept for when the thing is gone).
const String _createReminders = '''
  CREATE TABLE IF NOT EXISTS reminders (
    id         TEXT PRIMARY KEY,
    kind       TEXT NOT NULL,                     -- 'custom', 'note' or 'task'
    ref_id     TEXT,
    title      TEXT NOT NULL,
    at         INTEGER NOT NULL,                  -- the first time it goes off
    repeat     TEXT NOT NULL DEFAULT 'none',
    auto       INTEGER NOT NULL DEFAULT 0,        -- 1: made by the app for a task's due date
    fired_to   INTEGER,                           -- the occurrence last announced
    created_at INTEGER NOT NULL,
    trashed_at INTEGER                            -- removed by an agent (or the assistant); brought back or purged after 30 days
  )
  ''';
const String _indexReminders = 'CREATE INDEX IF NOT EXISTS idx_reminders_ref ON reminders(kind, ref_id)';

/// Sound kept with a note (see `NoteAudioRepository`): what was recorded while writing it down, or the note read aloud into a file.
/// The sound itself is a file in the app's storage, [file] is its name there.
const String _createNoteAudio = '''
  CREATE TABLE IF NOT EXISTS note_audio (
    id          TEXT NOT NULL,                    -- unique per note only (a note file brings its sounds along with their ids)
    note_id     TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    kind        TEXT NOT NULL,                    -- 'recording' or 'speech'
    title       TEXT NOT NULL DEFAULT '',
    file        TEXT NOT NULL,
    duration_ms INTEGER NOT NULL DEFAULT 0,
    bytes       INTEGER NOT NULL DEFAULT 0,
    created_at  INTEGER NOT NULL,
    hlc         INTEGER,                          -- the sync's version of the title and of the recording being there (see Hlc); NULL: created_at as an Hlc
    marks_hlc   INTEGER,                          -- the sync's version of the whole set of its marks (audio_marks); NULL: none was ever saved
    PRIMARY KEY (note_id, id)
  )
  ''';
/// The moment of a recording at which each stroke or text box of the note was written (see `SoundMark`), for playing the sound from there.
const String _createAudioMarks = '''
  CREATE TABLE IF NOT EXISTS audio_marks (
    note_id    TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    audio_id   TEXT NOT NULL,
    element_id TEXT NOT NULL,
    page_index INTEGER NOT NULL,
    offset_ms  INTEGER NOT NULL,
    PRIMARY KEY (note_id, audio_id, element_id)
  )
  ''';
const String _indexNoteAudio = 'CREATE INDEX IF NOT EXISTS idx_note_audio_note ON note_audio(note_id)';

/// The secrets of locked notes. A note locked with a passcode (mode 1) keeps its content where it is and has a [verifier] (a
/// hash of the passcode) to be opened with. An encrypted note (mode 2) has its whole content in [data] (a note file, encrypted
/// with AES-GCM under a key made from the passphrase and [salt]) and nothing of it in the other tables, except while it is
/// [open] (being read or written, in plain, until it is put away again).
/// The text of a note cut into passages with a vector each, to find the passages that answer a question (see `NoteKnowledge`).
const String _createNoteChunks = '''
  CREATE TABLE IF NOT EXISTS note_chunks (
    note_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    idx     INTEGER NOT NULL,
    page    INTEGER,                              -- zero-based; null: belongs to no page
    label   TEXT NOT NULL,                        -- 'Page 3', 'Title'
    text    TEXT NOT NULL,
    vector  BLOB,                                 -- packed little-endian float32; null: no model was there to read it
    terms   BLOB,                                 -- the hashes of its words with their counts (see PassageTerms); null: not worked out
    audio_id TEXT NOT NULL DEFAULT '',            -- of something that was said: the recording
    at_ms   INTEGER,                              -- and the moment it begins at
    PRIMARY KEY (note_id, idx)
  )
''';

/// What the passages of a note were made from: they are made again when the text or the model changed.
const String _createNoteChunkState = '''
  CREATE TABLE IF NOT EXISTS note_chunk_state (
    note_id   TEXT PRIMARY KEY REFERENCES notes(id) ON DELETE CASCADE,
    model     TEXT NOT NULL,
    text_hash INTEGER NOT NULL,
    dirty     INTEGER NOT NULL DEFAULT 1          -- 0: the passages are those of the note as it is; 1: it changed; 2: being made
  )
''';

/// Marks the passages of a note as behind its text when something they are made of changes (see `NoteKnowledge`). Nothing that keeps
/// passages writes to these tables, and after the first change a statement only finds that the note is marked already. A removed stroke
/// counts where text was typed over handwriting: such a text is left out when a stroke under it is gone.
const List<String> _passageTriggers = [
  "CREATE TRIGGER IF NOT EXISTS passages_notes AFTER UPDATE OF title, pdf_name, pdf_path, document_text, ink_looks, pdf_page_count, native_pages, document_page ON notes WHEN OLD.title IS NOT NEW.title OR OLD.pdf_name IS NOT NEW.pdf_name OR OLD.pdf_path IS NOT NEW.pdf_path OR OLD.document_text IS NOT NEW.document_text OR OLD.ink_looks IS NOT NEW.ink_looks OR OLD.pdf_page_count IS NOT NEW.pdf_page_count OR OLD.native_pages IS NOT NEW.native_pages OR OLD.document_page IS NOT NEW.document_page BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = NEW.id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_box_added AFTER INSERT ON text_boxes WHEN NEW.text != '' BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = NEW.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_box_changed AFTER UPDATE OF text, page_index, seq ON text_boxes WHEN OLD.text IS NOT NEW.text OR OLD.page_index IS NOT NEW.page_index OR OLD.seq IS NOT NEW.seq BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = NEW.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_box_removed AFTER DELETE ON text_boxes WHEN OLD.text != '' BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = OLD.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_pdf_added AFTER INSERT ON pdf_text BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = NEW.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_pdf_changed AFTER UPDATE ON pdf_text WHEN OLD.text IS NOT NEW.text OR OLD.page_index IS NOT NEW.page_index BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = NEW.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_pdf_removed AFTER DELETE ON pdf_text BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = OLD.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_ink_added AFTER INSERT ON ink_text BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = NEW.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_ink_changed AFTER UPDATE ON ink_text WHEN OLD.text IS NOT NEW.text OR OLD.page_index IS NOT NEW.page_index OR OLD.top IS NOT NEW.top OR OLD.left IS NOT NEW.left BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = NEW.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_ink_removed AFTER DELETE ON ink_text BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = OLD.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_formula_added AFTER INSERT ON ink_reads WHEN NEW.latex IS NOT NULL BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = NEW.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_formula_changed AFTER UPDATE ON ink_reads WHEN OLD.latex IS NOT NEW.latex OR OLD.page_index IS NOT NEW.page_index OR OLD.top IS NOT NEW.top OR OLD.left IS NOT NEW.left BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = NEW.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_formula_removed AFTER DELETE ON ink_reads WHEN OLD.latex IS NOT NULL BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = OLD.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_stroke_removed AFTER DELETE ON strokes WHEN EXISTS (SELECT 1 FROM notes WHERE id = OLD.note_id AND ink_looks IS NOT NULL) BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = OLD.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_sound_added AFTER INSERT ON note_audio BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = NEW.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_sound_changed AFTER UPDATE OF kind, title ON note_audio WHEN OLD.kind IS NOT NEW.kind OR OLD.title IS NOT NEW.title BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = NEW.note_id AND dirty != 1; END",
  "CREATE TRIGGER IF NOT EXISTS passages_sound_removed AFTER DELETE ON note_audio BEGIN UPDATE note_chunk_state SET dirty = 1 WHERE note_id = OLD.note_id AND dirty != 1; END",
];

/// What the AI made of a note (a summary, a presentation, flashcards...), kept with the note so that it is not made again
/// (unless the person asks). `source_hash` is of the text it was made from, to tell that the note has changed since.
const String _createNoteAi = '''
  CREATE TABLE IF NOT EXISTS note_ai (
    note_id     TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    kind        TEXT NOT NULL,
    key         TEXT NOT NULL DEFAULT '',
    content     TEXT NOT NULL,
    source_hash INTEGER NOT NULL DEFAULT 0,
    model       TEXT NOT NULL DEFAULT '',
    created_at  INTEGER NOT NULL,
    PRIMARY KEY (note_id, kind, key)
  )
''';

/// The facts the graph view takes from the notes (see `FactExtractor`): one statement each, with where it is from and a vector.
const String _createFacts = '''
  CREATE TABLE IF NOT EXISTS facts (
    id        INTEGER PRIMARY KEY AUTOINCREMENT,
    note_id   TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    page      INTEGER,                              -- zero-based; null: no page
    title     TEXT NOT NULL,
    tag       TEXT NOT NULL DEFAULT 'Fact',
    sentence  TEXT NOT NULL,
    keywords  TEXT NOT NULL DEFAULT '',             -- comma-separated
    vector    BLOB                                  -- packed little-endian float32
  )
''';

/// Facts are read, replaced and (with their note) deleted by `note_id`; without this each of those reads every fact.
const String _indexFacts = 'CREATE INDEX IF NOT EXISTS idx_facts_note ON facts(note_id)';

/// What the facts of a note were made from: they are made again when the text changes.
const String _createFactState = '''
  CREATE TABLE IF NOT EXISTS fact_state (
    note_id   TEXT PRIMARY KEY REFERENCES notes(id) ON DELETE CASCADE,
    text_hash INTEGER NOT NULL,
    model     TEXT NOT NULL,                        -- the sentence model (or 'lexical')
    extractor TEXT NOT NULL                         -- 'llm' or 'text'
  )
''';

/// What `ConceptExtractor` found in the notes (version 92): the places a concept is mentioned (`norm` is the name as it is compared),
/// the relations a note states, what a note was read from, the kept yes or no to whether two names are one concept (`scope_*` tells
/// homonyms apart) and the relations the person took out (`concept_wrong`; no foreign key in the last two, so that locking takes out the names no unlocked note uses any more, see `ConceptRepository`).
const List<String> _conceptTables = [
  '''
  CREATE TABLE IF NOT EXISTS concept_mentions (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    note_id    TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    page       INTEGER,                              -- zero-based; null: no page
    name       TEXT NOT NULL,
    norm       TEXT NOT NULL,
    kind       TEXT NOT NULL DEFAULT 'concept',
    definition TEXT NOT NULL DEFAULT '',
    quote      TEXT NOT NULL DEFAULT '',
    vector     BLOB                                  -- packed little-endian float32
  )
  ''',
  'CREATE INDEX IF NOT EXISTS idx_concept_mentions_note ON concept_mentions(note_id)',
  'CREATE INDEX IF NOT EXISTS idx_concept_mentions_norm ON concept_mentions(norm)',
  '''
  CREATE TABLE IF NOT EXISTS concept_relations (
    id        INTEGER PRIMARY KEY AUTOINCREMENT,
    note_id   TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    page      INTEGER,
    from_name TEXT NOT NULL,
    kind      TEXT NOT NULL,
    to_name   TEXT NOT NULL,
    quote     TEXT NOT NULL DEFAULT ''
  )
  ''',
  'CREATE INDEX IF NOT EXISTS idx_concept_relations_note ON concept_relations(note_id)',
  '''
  CREATE TABLE IF NOT EXISTS concept_state (
    note_id   TEXT PRIMARY KEY REFERENCES notes(id) ON DELETE CASCADE,
    text_hash INTEGER NOT NULL,
    model     TEXT NOT NULL,                        -- the sentence model (or 'lexical')
    extractor TEXT NOT NULL
  )
  ''',
  '''
  CREATE TABLE IF NOT EXISTS concept_same (
    name_a  TEXT NOT NULL,
    scope_a TEXT NOT NULL DEFAULT '',
    name_b  TEXT NOT NULL,
    scope_b TEXT NOT NULL DEFAULT '',
    same    INTEGER NOT NULL,
    PRIMARY KEY (name_a, scope_a, name_b, scope_b)
  )
  ''',
  '''
  CREATE TABLE IF NOT EXISTS concept_wrong (
    from_name  TEXT NOT NULL,                        -- as concept_same has names
    from_scope TEXT NOT NULL DEFAULT '',
    kind       TEXT NOT NULL,
    to_name    TEXT NOT NULL,
    to_scope   TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (from_name, from_scope, kind, to_name, to_scope)
  )
  ''',
];

/// The graphs the person made and kept (see `GraphService`), with their layout, to show at once; one row each, shown as tabs.
/// `folder_id` is the folder the graph was made of (NULL: all notes), to make it again the same way. `uid` is the same on every device
/// of the profile (the sync names a graph by it; `id` is only this device's), `updated_at` when it was made, renamed or made again (what
/// the sync compares).
const String _createSavedGraphs = '''
  CREATE TABLE IF NOT EXISTS saved_graphs (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    uid        TEXT NOT NULL UNIQUE,
    name       TEXT NOT NULL,
    mode       TEXT NOT NULL,                       -- 'notes' or 'facts'
    folder_id  TEXT,
    built_at   INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    payload    TEXT NOT NULL,
    hlc        INTEGER                              -- the sync's version of the graph (see Hlc); NULL: updated_at as an Hlc
  )
''';

/// The earlier pictures of a kept graph: when a graph is made again (or another device's newer picture takes its place) the old one is put
/// here, a few of them, so that the two can be compared and the old one brought back. `graph_uid` is the graph's `uid`. Kept on this
/// device only: they do not go through the sync.
const String _createGraphVersions = '''
  CREATE TABLE IF NOT EXISTS graph_versions (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    graph_uid  TEXT NOT NULL,
    mode       TEXT NOT NULL,
    built_at   INTEGER NOT NULL,
    nodes      INTEGER NOT NULL,
    payload    TEXT NOT NULL
  )
''';

const String _createGraphVersionsIndex = 'CREATE INDEX IF NOT EXISTS idx_graph_versions_uid ON graph_versions(graph_uid)';

/// The graphs as version 25 kept them (one per mode), for databases that are still on it; [_moveGraphSnapshots] takes them over.
const String _createGraphSnapshots = '''
  CREATE TABLE IF NOT EXISTS graph_snapshots (
    mode     TEXT PRIMARY KEY,
    built_at INTEGER NOT NULL,
    payload  TEXT NOT NULL
  )
''';

/// `saved_graphs` as the first build of version 51 made it (no `uid`, no `updated_at`) becomes what it is now. A table that is the new
/// one already (a database that came from version 50 or is new) has the columns, and a step that adds them again is skipped (see
/// `AppDatabase`). The ids are made at random: only the graphs of the build that had no ids are given them.
const List<String> _graphsGetIds = [
  'ALTER TABLE saved_graphs ADD COLUMN uid TEXT',
  'ALTER TABLE saved_graphs ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0',
  'UPDATE saved_graphs SET uid = lower(hex(randomblob(8))) WHERE uid IS NULL',
  'UPDATE saved_graphs SET updated_at = built_at WHERE updated_at = 0',
  'CREATE UNIQUE INDEX IF NOT EXISTS idx_saved_graphs_uid ON saved_graphs(uid)',
];

/// What the version before kept as "the graph of facts" and "the graph of notes" becomes a saved graph each. Their ids are the same on
/// every device, so that two devices that both made the first one come to one graph when they sync, not two.
const List<String> _moveGraphSnapshots = [
  _createSavedGraphs,
  _createGraphSnapshots, // (a database that was made before version 25 has none to take from)
  "INSERT INTO saved_graphs (uid, name, mode, folder_id, built_at, updated_at, payload) SELECT 'first-' || mode, 'Facts', mode, NULL, built_at, built_at, payload FROM graph_snapshots WHERE mode = 'facts'",
  "INSERT INTO saved_graphs (uid, name, mode, folder_id, built_at, updated_at, payload) SELECT 'first-' || mode, 'Notes', mode, NULL, built_at, built_at, payload FROM graph_snapshots WHERE mode = 'notes'",
  'DROP TABLE IF EXISTS graph_snapshots',
];

/// The events a calendar of the server answered with, kept to show at once the next time (and offline); the server is asked
/// again after that and the answer replaces them. `source` is the calendar service, `range_key` the stretch of days.
const String _createEventCache = '''
  CREATE TABLE IF NOT EXISTS event_cache (
    source     TEXT NOT NULL,
    range_key  TEXT NOT NULL,
    fetched_at INTEGER NOT NULL,
    payload    TEXT NOT NULL,                     -- JSON list of events
    PRIMARY KEY (source, range_key)
  )
''';

/// The app's own calendars (events that live in the app, not on a CalDAV server or the phone).
const String _createLocalCalendars = '''
  CREATE TABLE IF NOT EXISTS local_calendars (
    id         TEXT PRIMARY KEY,
    name       TEXT NOT NULL,
    color      INTEGER,
    hidden     INTEGER NOT NULL DEFAULT 0,
    sort_order INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL,
    deleted_at INTEGER                                -- a tombstone, so that other devices delete it too
  )
''';

/// Events of the app's own calendars. `start_at`/`end_at` are UTC milliseconds; for an all-day event they are the
/// start of the first day and of the day after the last one (in `tz`, wall time), so that DST never moves them.
const String _createLocalEvents = '''
  CREATE TABLE IF NOT EXISTS local_events (
    id          TEXT PRIMARY KEY,                     -- also the iCalendar UID
    calendar_id TEXT NOT NULL,
    title       TEXT NOT NULL,
    start_at    INTEGER NOT NULL,
    end_at      INTEGER NOT NULL,
    all_day     INTEGER NOT NULL DEFAULT 0,
    tz          TEXT,                                 -- zone name the wall time belongs to (null = the device's)
    location    TEXT,
    url         TEXT,
    notes       TEXT,
    rrule       TEXT,                                 -- RRULE value without the prefix
    exdates     TEXT,                                 -- JSON list of UTC ms (skipped occurrences)
    overrides   TEXT,                                 -- JSON: edited single occurrences, keyed by original start (UTC ms)
    alarms      TEXT,                                 -- JSON list of minutes before the start
    attendees   TEXT,                                 -- JSON list of email addresses
    updated_at  INTEGER NOT NULL,
    deleted_at  INTEGER
  )
''';

/// The table as migration 59 made it (before the attendees column of migration 60).
const String _createLocalEventsV1 = '''
  CREATE TABLE IF NOT EXISTS local_events (
    id          TEXT PRIMARY KEY,
    calendar_id TEXT NOT NULL,
    title       TEXT NOT NULL,
    start_at    INTEGER NOT NULL,
    end_at      INTEGER NOT NULL,
    all_day     INTEGER NOT NULL DEFAULT 0,
    tz          TEXT,
    location    TEXT,
    url         TEXT,
    notes       TEXT,
    rrule       TEXT,
    exdates     TEXT,
    overrides   TEXT,
    alarms      TEXT,
    updated_at  INTEGER NOT NULL,
    deleted_at  INTEGER
  )
''';

const String _createLocalEventsIndex = 'CREATE INDEX IF NOT EXISTS idx_local_events_time ON local_events(start_at, end_at)';

/// Notes and folders that were deleted for good, so that the other devices of the profile delete them too (see `DeviceSyncService`).
const String _createSyncTombstones = '''
  CREATE TABLE IF NOT EXISTS sync_tombstones (
    kind       TEXT NOT NULL,                     -- 'note', 'folder', 'graph' or 'card'
    id         TEXT NOT NULL,
    deleted_at INTEGER NOT NULL,
    PRIMARY KEY (kind, id)
  )
''';

/// What another device and this one agreed on at the last sync of each note and folder, to tell which of them changed since:
/// `version` is the note's `updated_at` then, `meta` a fingerprint of where it was (folder, star, trash).
const String _createSyncMarks = '''
  CREATE TABLE IF NOT EXISTS sync_marks (
    peer    TEXT NOT NULL,
    kind    TEXT NOT NULL,
    id      TEXT NOT NULL,
    version INTEGER NOT NULL,
    meta    TEXT NOT NULL DEFAULT '',
    base    TEXT,                                 -- the `sha` of the base of a three-way merge in sync_bases (notes only; see SyncBase)
    PRIMARY KEY (peer, kind, id)
  )
''';

/// What the version of each note that the sync last saw grew from: `cur` is that version (the note's `updated_at`), `anc` a JSON
/// list of the versions before it, newest first - its own earlier ones and those of the devices it was taken from. A device that
/// finds its version among another's ancestors knows the other's note grew from its own: no conflict, nothing to keep twice.
const String _createSyncLineage = '''
  CREATE TABLE IF NOT EXISTS sync_lineage (
    id  TEXT PRIMARY KEY,
    cur INTEGER NOT NULL,
    anc TEXT NOT NULL DEFAULT '[]'
  )
''';

/// The devices (and cloud folder readers) this device syncs with, for pruning what the sync keeps (tombstones, lineage) and for sending only
/// what changed: `seen_at` is when this device last met it (ms), `full_at` when it was last sent a full manifest that it acknowledged,
/// `acked_hlc` the watermark (a hybrid logical clock) of the last manifest of this device it acknowledged, `got_hlc` the watermark of the
/// last manifest of its own that this device took in (it says so at the next meeting, so a restored or emptied database is noticed).
const String _createSyncPeers = '''
  CREATE TABLE IF NOT EXISTS sync_peers (
    peer      TEXT PRIMARY KEY,
    seen_at   INTEGER NOT NULL DEFAULT 0,
    full_at   INTEGER NOT NULL DEFAULT 0,
    acked_hlc INTEGER NOT NULL DEFAULT 0,
    got_hlc   INTEGER NOT NULL DEFAULT 0
  )
''';

/// What each peer was told of, and acknowledged: a line of the manifest by its key (`n:<note>`, `t:<kind>:<id>`...) and a short digest of
/// it. An incremental manifest holds the lines whose digest here differs; a tombstone every peer has a row for is no longer needed.
const String _createSyncTold = '''
  CREATE TABLE IF NOT EXISTS sync_told (
    peer TEXT NOT NULL,
    key  TEXT NOT NULL,
    sig  TEXT NOT NULL,
    PRIMARY KEY (peer, key)
  )
''';

/// What the content of each version of a note was when it passed through a sync (sent or taken in; the last few), as a digest that leaves out the times: a
/// note that was saved again without a change (opened, a page count or a text layer found) is then not taken for changed on this
/// device, and no copy of it is kept when the other device changes the note.
const String _createSyncDigest = '''
  CREATE TABLE IF NOT EXISTS sync_digest (
    id      TEXT NOT NULL,
    version INTEGER NOT NULL,
    digest  TEXT NOT NULL,
    base    TEXT,                                 -- the `sha` in sync_bases of the note as it was at this version (only the newest of a note keeps one)
    PRIMARY KEY (id, version)
  )
''';

/// Notes a temporary browser knows of but has not fetched (see `SyncLibrary.lazy`): the row in `notes` holds the title, place and times, and no
/// content. A note leaves this table when its content arrives.
const String _createSyncStubs = '''
  CREATE TABLE IF NOT EXISTS sync_stubs (
    id TEXT PRIMARY KEY
  )
''';

/// Notes and folders shared with other people through a cloud service (see `NativeShareService`): the ones given and the ones
/// received. `root_id` is the note or folder here that the share is about; `data` is the rest of it as JSON (who it is shared with, where
/// it is at the service, where the person put what they received).
const String _createNativeShares = '''
  CREATE TABLE IF NOT EXISTS native_shares (
    id         TEXT PRIMARY KEY,
    provider   TEXT NOT NULL,
    direction  TEXT NOT NULL,                     -- 'out' (given) or 'in' (received)
    kind       TEXT NOT NULL,                     -- 'note', 'folder' or 'graph'
    root_id    TEXT NOT NULL,
    state      TEXT NOT NULL,
    data       TEXT NOT NULL DEFAULT '{}',
    created_at INTEGER NOT NULL
  )
''';

/// Which notes and folders belong to a share: what its participants may change here, and what a deletion told by one of them may reach.
const String _createNativeShareItems = '''
  CREATE TABLE IF NOT EXISTS native_share_items (
    share_id TEXT NOT NULL,
    kind     TEXT NOT NULL,                       -- 'note' or 'folder'
    id       TEXT NOT NULL,
    PRIMARY KEY (share_id, kind, id)
  )
''';

/// Tasks that were put on a calendar as events (see `TaskCalendarMirror`): where, and what they looked like then.
const String _createTaskEvents = '''
  CREATE TABLE IF NOT EXISTS task_events (
    task_id     TEXT PRIMARY KEY,
    target      TEXT NOT NULL,                    -- 'caldav:<calendar href>' or 'phone:<calendar id>'
    remote_id   TEXT NOT NULL,                    -- the event's uid (server) or id (phone)
    fingerprint TEXT NOT NULL
  )
''';

const String _createNoteLocks = '''
  CREATE TABLE IF NOT EXISTS note_locks (
    note_id        TEXT PRIMARY KEY REFERENCES notes(id) ON DELETE CASCADE,
    mode           INTEGER NOT NULL,
    salt           BLOB NOT NULL,
    iterations     INTEGER NOT NULL,
    verifier       BLOB,
    nonce          BLOB,
    data           BLOB,                             -- the encrypted copy of the note; NULL when it is in the content store (data_sha)
    open           INTEGER NOT NULL DEFAULT 0,
    wrapped_key    BLOB,                             -- the note's random data key, encrypted under the key the secret makes (nonce first)
    data_sha       TEXT,                             -- the SHA-256 naming the file of the encrypted copy in the content store (version 69)
    kdf            TEXT,                             -- key derivation parameters ('pbkdf2' or 'argon2id:<m>:<t>:<p>', version 81)
    aad_version    INTEGER NOT NULL DEFAULT 0,       -- 0: legacy optional/empty AAD; 1: strict note-bound AES-GCM AAD (version 93)
    aad_note_id    TEXT,                             -- original note id whose AAD binds a locked conflict copy (NULL: this note_id)
    aad_origin_ver INTEGER                           -- original note version that produced the conflict copy id (NULL: not a conflict copy)
  )
  ''';

/// Notes the person kept to start others from: a note file ([data]) with a name.
/// Where the first version kept the library of sources, which now lives in the settings (so that it syncs, see `CitationRepository`).
/// Only a database that got to this step has the table; `CitationRepository.adoptLegacy` moves what is in it and drops it. A new
/// database does not have it.
const String _createCitationSources = '''
  CREATE TABLE IF NOT EXISTS citation_sources (
    id          TEXT PRIMARY KEY,
    data        TEXT NOT NULL,
    created_at  INTEGER NOT NULL,
    updated_at  INTEGER NOT NULL
  )
  ''';

const String _createTemplates = '''
  CREATE TABLE IF NOT EXISTS templates (
    id          TEXT PRIMARY KEY,
    name        TEXT NOT NULL,
    created_at  INTEGER NOT NULL,
    data        BLOB NOT NULL,                    -- empty when the file is in the content store (data_sha)
    data_sha    TEXT                              -- the SHA-256 naming that file (version 69)
  )
  ''';

/// The text of the pages of an imported PDF, read once so that a search does not have to open every PDF. A page without text has a
/// row too (an empty one): a note whose rows are as many as its pages is read completely.
const String _createPdfText = '''
  CREATE TABLE IF NOT EXISTS pdf_text (
    note_id     TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    page_index  INTEGER NOT NULL,
    text        TEXT NOT NULL,
    PRIMARY KEY (note_id, page_index)
  )
  ''';

/// What the handwriting reader made of the pen strokes of a note, block by block, so that a search can look in it. [key] names the
/// block of strokes as they were ([InkCluster.key]), [text] is what was read (empty: read, nothing found), the rest is where the
/// block lies on its page.
const String _createInkText = '''
  CREATE TABLE IF NOT EXISTS ink_text (
    note_id     TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    key         TEXT NOT NULL,
    page_index  INTEGER NOT NULL,
    text        TEXT NOT NULL,
    left        REAL NOT NULL,
    top         REAL NOT NULL,
    right       REAL NOT NULL,
    bottom      REAL NOT NULL,
    unsure      TEXT,                  -- the words of [text] the reader was unsure of, separated by spaces
    corrected   INTEGER NOT NULL DEFAULT 0, -- 1: the person corrected the reading ([text] is what they say it says; a machine reading does not replace it)
    corrected_at INTEGER,              -- when it was corrected (ms); of two corrections of the same strokes the later one wins; NULL: not known (before this column)
    ids         TEXT,                  -- the ids of the strokes of the block, comma-separated, kept with a correction (to train the reader on it)
    reader      TEXT,                  -- which reader made it (base model + the person's adapter, see InkRecognizer.readerTag); null: before the tag, the plain reader
    PRIMARY KEY (note_id, key)
  )
  ''';

/// What was read of the handwriting that is not for the search (which has `ink_text`): the formulas (LaTeX) of blocks and of the
/// rows the maths check reads, and what a conversion of a selection that is not a whole block read ([text] or [latex]). [key] names
/// the strokes exactly (`InkCluster.keyOf`); [ids] are the ids of the strokes of a selection (comma-separated, empty for a block),
/// so that the reading can be dropped with them. Nothing here is kept for a locked note.
const String _createInkReads = '''
  CREATE TABLE IF NOT EXISTS ink_reads (
    note_id     TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    key         TEXT NOT NULL,
    ids         TEXT NOT NULL DEFAULT '',
    text        TEXT,
    latex       TEXT,
    page_index  INTEGER,                           -- where it lies (null: not known), see InkPlace
    top         REAL,
    left        REAL,
    reader      TEXT,                              -- which reader made [text] (see ink_text.reader)
    PRIMARY KEY (note_id, key)
  )
  ''';

const String _indexNoteVersions = 'CREATE INDEX idx_note_versions_note ON note_versions(note_id, created_at)';

/// Earlier states of notes (see `NoteHistory`). The note itself is in a file of the app's storage ([file]); the
/// PDF and the pictures it refers to are kept once, by their checksum ([blobs], comma-separated).
const String _createNoteVersions = '''
  CREATE TABLE IF NOT EXISTS note_versions (
    id          TEXT PRIMARY KEY,
    note_id     TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    created_at  INTEGER NOT NULL,
    manual      INTEGER NOT NULL DEFAULT 0,       -- 1: saved by the person (kept until they delete it)
    label       TEXT,                             -- the name the person gave it
    reason      TEXT NOT NULL DEFAULT 'edit',     -- why it was made (edit, left, merge, restore, joined, manual, branch)
    branch      TEXT NOT NULL DEFAULT 'main',     -- the line of versions it belongs to (see note_branches)
    who         TEXT,                             -- whose changes came in right after it (for merge)
    fingerprint TEXT NOT NULL,                    -- of the content, to skip a version that is the same as the one before
    file        TEXT NOT NULL,
    blobs       TEXT NOT NULL DEFAULT '',
    size        INTEGER NOT NULL DEFAULT 0,
    parent      TEXT,                             -- the version it was made from (the nearest one still kept; NULL: the first)
    merge_parent TEXT,                            -- for a merge: the version of the other line that was taken in
    parents     TEXT,                             -- the commit hashes it was made from, comma-separated; never changes (see commitHash)
    commit_hash TEXT,                             -- its name on every device; NULL until it was worked out (see NoteHistory)
    tree        TEXT,                             -- the SHA-256 of [file]
    author      TEXT,                             -- the name of the person who made it
    hlc         INTEGER                           -- the version of what can change (label, manual), for the sync
  )
  ''';

/// Lines of versions of a note, besides the main one (which has no row until it is needed): where each began ([base], a version
/// of the line it was made from, which is what a merge compares with), and which one the note is on now.
const String _createNoteBranches = '''
  CREATE TABLE IF NOT EXISTS note_branches (
    note_id     TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    name        TEXT NOT NULL,
    base        TEXT,                              -- the version it began from (NULL for main)
    created_at  INTEGER NOT NULL,
    active      INTEGER NOT NULL DEFAULT 0,        -- 1: the note is on this branch now
    head        TEXT,                              -- the version it is at (NULL: its newest)
    hlc         INTEGER,
    deleted     INTEGER NOT NULL DEFAULT 0,
    activated   INTEGER,                           -- when the person last put the note on it
    PRIMARY KEY (note_id, name)
  )
  ''';

/// Named places in the versions of a note that do not move as branches do: tags ([kind] 'tag') and what was put aside ('stash').
const String _createNoteRefs = '''
  CREATE TABLE IF NOT EXISTS note_refs (
    note_id     TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    kind        TEXT NOT NULL,
    name        TEXT NOT NULL,
    target      TEXT NOT NULL,                     -- the version it names
    created_at  INTEGER NOT NULL,
    hlc         INTEGER,
    deleted     INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (note_id, kind, name)
  )
  ''';

/// The versions made before they named what they were made from: the one before on the same branch, for the first of a branch the
/// version the branch began from, and where that is lost (merges used to overwrite it) the newest of the main line at that time.
const String _backfillVersionParents = '''
  UPDATE note_versions SET parent = COALESCE(
    (SELECT p.id FROM note_versions p WHERE p.note_id = note_versions.note_id AND p.branch = note_versions.branch
       AND (p.created_at < note_versions.created_at OR (p.created_at = note_versions.created_at AND p.rowid < note_versions.rowid))
       ORDER BY p.created_at DESC, p.rowid DESC LIMIT 1),
    (SELECT v.id FROM note_branches b JOIN note_versions v ON v.id = b.base
       WHERE b.note_id = note_versions.note_id AND b.name = note_versions.branch AND v.branch <> note_versions.branch AND v.created_at <= note_versions.created_at),
    (SELECT m.id FROM note_branches b JOIN note_versions m ON m.note_id = b.note_id AND m.branch = 'main' AND m.created_at <= b.created_at
       WHERE b.note_id = note_versions.note_id AND b.name = note_versions.branch AND note_versions.branch <> 'main'
       ORDER BY m.created_at DESC LIMIT 1))
  WHERE parent IS NULL
''';

/// To-do items of the calendar. `due_date` is a calendar day as 'YYYY-MM-DD'
/// (not a moment: a task due on the 5th is due on the 5th in every time
/// zone), NULL for tasks without a date. `done_at` is NULL while open.
///
/// CalDAV sync bookkeeping: `remote_href` / `remote_etag` identify the task on
/// the server as of the last sync (NULL = never uploaded), `dirty` marks local
/// changes not yet uploaded, and `deleted_at` is a tombstone for a task that
/// was deleted here but still has to be deleted on the server.
const String _createTasks = '''
  CREATE TABLE IF NOT EXISTS tasks (
    id           TEXT PRIMARY KEY,
    title        TEXT NOT NULL,
    due_date     TEXT,
    done_at      INTEGER,
    created_at   INTEGER NOT NULL,
    remote_href  TEXT,
    remote_etag  TEXT,
    dirty        INTEGER NOT NULL DEFAULT 1,
    deleted_at   INTEGER,
    auto         INTEGER NOT NULL DEFAULT 0,    -- 1: made by an automation or found in a note, not typed in
    trashed_at   INTEGER,                       -- put in the trash by an agent (or the assistant); brought back or purged after 30 days
    synced_copy  TEXT                           -- JSON of title / due date / done as they were at the last sync with the server (what a both-sides change is merged against)
  )
  ''';

/// Small key/value store for non-secret app settings (the CalDAV account
/// name and chosen calendars, ...). Secrets live in the platform keystore.
const String _createSettings = '''
  CREATE TABLE settings (
    key    TEXT PRIMARY KEY,
    value  TEXT NOT NULL
  )
  ''';

/// [_createSettings] as it is from version 28 on, for a new database (the step that made the table stays as it was).
const String _createSettingsNow = '''
  CREATE TABLE IF NOT EXISTS settings (
    key        TEXT PRIMARY KEY,
    value      TEXT NOT NULL,
    changed_at INTEGER NOT NULL DEFAULT 0,      -- when the value was set (for syncing settings between devices); 0: not known
    hlc        INTEGER                          -- the sync's version of the value (see Hlc); NULL: changed_at as an Hlc
  )
  ''';

/// Local-only looks for calendar items (never synced anywhere). `scope` is
/// what is styled - 'calendar', 'event', 'task' or 'day' - and `key` which one:
/// a calendar's identity, `<calendar>|<uid>` of an event, a task id, or a
/// 'YYYY-MM-DD' day. Every column except the key may be NULL = not customised.
const String _createStyles = '''
  CREATE TABLE styles (
    scope   TEXT NOT NULL,
    key     TEXT NOT NULL,
    color   INTEGER,
    border  TEXT,
    emoji   TEXT,
    PRIMARY KEY (scope, key)
  )
  ''';

/// Calendars imported from `.ics` files or followed by link (local only). The
/// text of the file is kept as it is and read when events are needed.
/// What a language model made of the text of a note (see NoteSorter): kept so that only
/// notes whose text changed are read again. `vector` is packed little-endian float32.
const String _createNoteEmbeddings = '''
  CREATE TABLE note_embeddings (
    note_id   TEXT PRIMARY KEY REFERENCES notes(id) ON DELETE CASCADE,
    model     TEXT NOT NULL,
    text_hash INTEGER NOT NULL,                    -- of the text that was read
    vector    BLOB NOT NULL
  )
''';

const String _createIcsCalendars = '''
  CREATE TABLE ics_calendars (
    id           TEXT PRIMARY KEY,
    name         TEXT NOT NULL,
    color        TEXT,                    -- '#RRGGBB' from the file, or chosen
    url          TEXT,                    -- set for a calendar followed by link
    content      TEXT NOT NULL,
    event_count  INTEGER NOT NULL DEFAULT 0,
    imported_at  INTEGER NOT NULL
  )
  ''';

/// The tasks table as it was in version 3, for databases still on it.
const String _createTasksV3 = '''
  CREATE TABLE tasks (
    id          TEXT PRIMARY KEY,
    title       TEXT NOT NULL,
    due_date    TEXT,
    done_at     INTEGER,
    created_at  INTEGER NOT NULL
  )
  ''';

const String _createImages = '''
  CREATE TABLE images (
    id          TEXT NOT NULL,                     -- unique per note only
    note_id     TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    page_index  INTEGER NOT NULL,
    path        TEXT NOT NULL,                     -- a copy in the app's storage (PNG or JPEG)
    x           REAL NOT NULL,
    y           REAL NOT NULL,
    width       REAL NOT NULL,
    height      REAL NOT NULL,
    seq         INTEGER NOT NULL DEFAULT 0,        -- stacking order
    author      TEXT,                              -- who placed it (NULL = not known)
    layer       TEXT,                              -- the layer it is on (NULL = the base layer)
    grp         TEXT,                              -- the group it is in (NULL = none)
    PRIMARY KEY (note_id, id)
  )
  ''';

/// The images table as it was when it was added (version 6); later columns come by the steps after it.
const String _createImagesV6 = '''
  CREATE TABLE images (
    id          TEXT NOT NULL,                     -- unique per note only
    note_id     TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    page_index  INTEGER NOT NULL,
    path        TEXT NOT NULL,                     -- a copy in the app's storage (PNG or JPEG)
    x           REAL NOT NULL,
    y           REAL NOT NULL,
    width       REAL NOT NULL,
    height      REAL NOT NULL,
    seq         INTEGER NOT NULL DEFAULT 0,        -- stacking order
    PRIMARY KEY (note_id, id)
  )
  ''';

/// What a note was when two devices last agreed on it, kept to merge three ways when both change it (see `SyncBase`): its elements by
/// digest, and the boxes and settings of the note whole (they are small: their texts are merged). Named by the SHA-256 of `body`, so that
/// several marks (one per device) share one row; a row no mark points to is deleted (`SyncLibrary.collectBases`).
const String _createSyncBases = '''
  CREATE TABLE IF NOT EXISTS sync_bases (
    sha  TEXT PRIMARY KEY,
    body BLOB NOT NULL
  )
''';

const String _createSyncBaseIndexes = 'CREATE INDEX IF NOT EXISTS idx_sync_marks_base ON sync_marks(base) WHERE base IS NOT NULL';
const String _createSyncDigestBaseIndex = 'CREATE INDEX IF NOT EXISTS idx_sync_digest_base ON sync_digest(base) WHERE base IS NOT NULL';

/// The sync's version of a row (`hlc`, see Hlc) moves on whenever the app writes `updated_at` of it: the next version is the later of
/// "the one it had, plus one" and "the clock of this device" (the same as `Hlc.tick`). A writer that sets `hlc` itself (the sync, taking
/// a version over) is left alone. A new row gets the time as a version.
const String _createHlcNewNotes = '''
  CREATE TRIGGER IF NOT EXISTS notes_hlc_new AFTER INSERT ON notes WHEN NEW.hlc IS NULL
  BEGIN
    UPDATE notes SET hlc = NEW.updated_at * 2048 WHERE rowid = NEW.rowid;
  END
''';
/// (The random part, `Hlc.apart`: two devices that change a note in the same millisecond must not give it the same version, or the sync takes
/// the two for the same note and each keeps its own. Folders and graphs of the same version are told apart by what they hold.)
const String _createHlcTickNotes = '''
  CREATE TRIGGER IF NOT EXISTS notes_hlc_tick AFTER UPDATE OF updated_at ON notes WHEN NEW.hlc IS OLD.hlc
  BEGIN
    UPDATE notes SET hlc = max(min(COALESCE(OLD.hlc, 0), (NEW.updated_at + 86400000) * 2048 + 2047) + 1, NEW.updated_at * 2048) + (random() & 1023) WHERE rowid = NEW.rowid;
  END
''';
const String _createHlcNewFolders = '''
  CREATE TRIGGER IF NOT EXISTS folders_hlc_new AFTER INSERT ON folders WHEN NEW.hlc IS NULL
  BEGIN
    UPDATE folders SET hlc = NEW.updated_at * 2048 WHERE rowid = NEW.rowid;
  END
''';
const String _createHlcTickFolders = '''
  CREATE TRIGGER IF NOT EXISTS folders_hlc_tick AFTER UPDATE OF updated_at ON folders WHEN NEW.hlc IS OLD.hlc
  BEGIN
    UPDATE folders SET hlc = max(min(COALESCE(OLD.hlc, 0), (NEW.updated_at + 86400000) * 2048 + 2047) + 1, NEW.updated_at * 2048) WHERE rowid = NEW.rowid;
  END
''';
const String _createHlcNewSavedGraphs = '''
  CREATE TRIGGER IF NOT EXISTS saved_graphs_hlc_new AFTER INSERT ON saved_graphs WHEN NEW.hlc IS NULL
  BEGIN
    UPDATE saved_graphs SET hlc = NEW.updated_at * 2048 WHERE rowid = NEW.rowid;
  END
''';
const String _createHlcTickSavedGraphs = '''
  CREATE TRIGGER IF NOT EXISTS saved_graphs_hlc_tick AFTER UPDATE OF updated_at ON saved_graphs WHEN NEW.hlc IS OLD.hlc
  BEGIN
    UPDATE saved_graphs SET hlc = max(min(COALESCE(OLD.hlc, 0), (NEW.updated_at + 86400000) * 2048 + 2047) + 1, NEW.updated_at * 2048) WHERE rowid = NEW.rowid;
  END
''';

const List<String> _createHlcTriggers = [
  _createHlcNewNotes,
  _createHlcTickNotes,
  _createHlcNewFolders,
  _createHlcTickFolders,
  _createHlcNewSavedGraphs,
  _createHlcTickSavedGraphs,
];

const String _createFolders = '''
  CREATE TABLE IF NOT EXISTS folders (
    id          TEXT PRIMARY KEY,
    parent_id   TEXT REFERENCES folders(id) ON DELETE CASCADE,
    name        TEXT NOT NULL,
    color       INTEGER,
    sort_order  INTEGER NOT NULL DEFAULT 0,
    theme_image TEXT,                    -- banner image, a copy in app storage
    created_at  INTEGER NOT NULL,
    updated_at  INTEGER NOT NULL,
    hlc         INTEGER                  -- the sync's version of the folder (see Hlc); NULL: updated_at as an Hlc
  )
''';

const List<String> _v79Indexes = [
  'CREATE INDEX IF NOT EXISTS idx_strokes_ink_link ON strokes(ink_link) WHERE ink_link IS NOT NULL',
  'CREATE INDEX IF NOT EXISTS idx_review_cards_source ON review_cards(source)',
  'CREATE INDEX IF NOT EXISTS idx_local_events_calendar ON local_events(calendar_id)',
  'CREATE INDEX IF NOT EXISTS idx_images_path ON images(path)',
  'CREATE INDEX IF NOT EXISTS idx_notes_deleted ON notes(deleted_at) WHERE deleted_at IS NOT NULL',
  'CREATE INDEX IF NOT EXISTS idx_notes_title_lower ON notes(LOWER(title))',
  'CREATE INDEX IF NOT EXISTS idx_note_versions_manual ON note_versions(manual, created_at)',
  'CREATE INDEX IF NOT EXISTS idx_learning_items_kind ON learning_items(kind, removed)',
];

const String _createNoteFts = '''
  CREATE VIRTUAL TABLE IF NOT EXISTS note_fts USING fts5(
    note_id UNINDEXED,
    place UNINDEXED,
    page UNINDEXED,
    text,
    tokenize='unicode61 remove_diacritics 2'
  )
''';

// Which rows of note_fts hold a note's text of a place ([ids] is a comma-separated list of rowids, empty: it has none). FTS5 can only
// find rows by note_id by reading all of them; an ordinary save deletes by rowid from here (`NoteTextRepository`). No entry, or one that
// does not fit the index, means: read them all. So the table may be incomplete or empty at any time.
const String _createNoteSearchRows = '''
  CREATE TABLE IF NOT EXISTS note_search_rows (
    note_id TEXT NOT NULL,
    place TEXT NOT NULL,
    ids TEXT NOT NULL,
    PRIMARY KEY (note_id, place)
  ) WITHOUT ROWID
''';

const String _createNoteLinks = '''
  CREATE TABLE IF NOT EXISTS note_links (
    source_id    TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    target_id    TEXT,
    target_title TEXT,
    page         INTEGER,
    kind         TEXT NOT NULL,
    snippet      TEXT NOT NULL DEFAULT ''
  )
''';

const List<String> _noteLinkIndexes = [
  'CREATE INDEX IF NOT EXISTS idx_note_links_target_id ON note_links(target_id) WHERE target_id IS NOT NULL',
  'CREATE INDEX IF NOT EXISTS idx_note_links_target_title ON note_links(target_title) WHERE target_title IS NOT NULL',
  'CREATE INDEX IF NOT EXISTS idx_note_links_source ON note_links(source_id)',
];

/// What was cited: a place (note, page from 0 or -1 for the whole note, stroke ids or a block id) that a made item rests on. [made_kind] is
/// 'ai' (a `note_ai` row, [made_id] is `<note>/<kind>/<key>`), 'card' (a `review_cards` id), 'quiz' or 'course' (a `learning_items` id). No
/// foreign keys: the cited note or the item may arrive from another device after the row. The triggers take a row away with its item.
const String _createCitedPlaces = '''
  CREATE TABLE IF NOT EXISTS cited_places (
    made_kind TEXT NOT NULL,
    made_id   TEXT NOT NULL,
    note_id   TEXT NOT NULL,
    page      INTEGER NOT NULL DEFAULT -1,
    anchor    TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (made_kind, made_id, note_id, page, anchor)
  )
''';
const List<String> _citedPlaceExtras = [
  'CREATE INDEX IF NOT EXISTS idx_cited_places_note ON cited_places(note_id)',
  // (a row written over another, INSERT OR REPLACE, is not a delete: the writer replaces the places itself)
  "CREATE TRIGGER IF NOT EXISTS cited_places_ai_gone AFTER DELETE ON note_ai BEGIN DELETE FROM cited_places WHERE made_kind = 'ai' AND made_id = OLD.note_id || '/' || OLD.kind || '/' || OLD.key; END",
  "CREATE TRIGGER IF NOT EXISTS cited_places_card_gone AFTER DELETE ON review_cards BEGIN DELETE FROM cited_places WHERE made_kind = 'card' AND made_id = OLD.id; END",
  "CREATE TRIGGER IF NOT EXISTS cited_places_item_gone AFTER DELETE ON learning_items BEGIN DELETE FROM cited_places WHERE made_kind IN ('quiz', 'course') AND made_id = OLD.id; END",
  "CREATE TRIGGER IF NOT EXISTS cited_places_item_removed AFTER UPDATE OF removed ON learning_items WHEN NEW.removed != 0 BEGIN DELETE FROM cited_places WHERE made_kind IN ('quiz', 'course') AND made_id = OLD.id; END",
];

const List<String> _v90Indexes = [
  'CREATE INDEX IF NOT EXISTS idx_strokes_note_uid ON strokes(note_id, uid) WHERE uid IS NOT NULL',
  'CREATE INDEX IF NOT EXISTS idx_sync_marks_kind_id ON sync_marks(kind, id)',
  'CREATE INDEX IF NOT EXISTS idx_tasks_active_due ON tasks(due_date) WHERE deleted_at IS NULL AND trashed_at IS NULL',
  'CREATE INDEX IF NOT EXISTS idx_reminders_at ON reminders(at) WHERE trashed_at IS NULL',
  'CREATE INDEX IF NOT EXISTS idx_native_share_items_item ON native_share_items(kind, id)',
  'CREATE INDEX IF NOT EXISTS idx_notes_pdf_path ON notes(pdf_path) WHERE pdf_path IS NOT NULL',
  'CREATE INDEX IF NOT EXISTS idx_notes_theme_image ON notes(theme_image) WHERE theme_image IS NOT NULL',
  'CREATE INDEX IF NOT EXISTS idx_notes_fav_updated ON notes(favorite DESC, updated_at DESC) WHERE deleted_at IS NULL',
  'CREATE INDEX IF NOT EXISTS idx_notes_folder_fav_updated ON notes(folder_id, favorite DESC, updated_at DESC) WHERE deleted_at IS NULL',
];

/// `migrations[v]` upgrades a database from version `v` to `v + 1`.
const Map<int, List<String>> migrations = {
  // AAD-versioned note lock binding and locked conflict-copy origin tracking (SealedLock v3)
  92: [
    _createNoteLocks,
    'ALTER TABLE note_locks ADD COLUMN aad_version INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE note_locks ADD COLUMN aad_note_id TEXT',
    'ALTER TABLE note_locks ADD COLUMN aad_origin_ver INTEGER',
  ],
  // the concepts of the notes, their relations and the kept answers to which names are one
  91: _conceptTables,
  // indexes for sync, tasks, reminders, sharing, file GC, and note sorting
  90: _v90Indexes,
  // what is kept by page number follows its page: every change of the pages is written down
  89: [_createPageMoves, _indexPageMoves],
  // the version of a note that is changed has a random part; and every other device is asked once for all it has (`got_hlc` 0: nothing of it was
  // taken in), as an earlier version of the app left out what it could not read (the locks made with Argon2id, for 0.2.2) and was not told again
  88: [
    _createSyncPeers,
    'UPDATE sync_peers SET got_hlc = 0',
    'DROP TRIGGER IF EXISTS notes_hlc_tick',
    _createHlcTickNotes,
  ],
  // the versions of a note are a graph: each names what it was made from, and there are tags and stashes
  87: [
    // (87 was the last version without it. What 85 makes is made here too, for a database that a build of this work left at 86)
    _createNoteAi, _createReviewCards, _createLearningItems, _createCitedPlaces, ..._citedPlaceExtras,
    // (the tables are made first if a database somehow lacks them: then they have the columns already and adding them is skipped)
    _createNoteVersions,
    _createNoteBranches,
    'ALTER TABLE note_versions ADD COLUMN parent TEXT',
    'ALTER TABLE note_versions ADD COLUMN merge_parent TEXT',
    'ALTER TABLE note_versions ADD COLUMN parents TEXT',
    'ALTER TABLE note_versions ADD COLUMN commit_hash TEXT',
    'ALTER TABLE note_versions ADD COLUMN tree TEXT',
    'ALTER TABLE note_versions ADD COLUMN author TEXT',
    'ALTER TABLE note_versions ADD COLUMN hlc INTEGER',
    'ALTER TABLE note_branches ADD COLUMN head TEXT',
    'ALTER TABLE note_branches ADD COLUMN hlc INTEGER',
    'ALTER TABLE note_branches ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE note_branches ADD COLUMN activated INTEGER',
    _createNoteRefs,
    _backfillVersionParents,
  ],
  // handwriting can be shown as text: which of it, and what it says, is kept with the note
  86: ['ALTER TABLE notes ADD COLUMN ink_looks TEXT'],
  // what the made items cite, for the mark "Used in" (the tables the triggers are on are made first if a database somehow lacks them)
  85: [_createNoteAi, _createReviewCards, _createLearningItems, _createCitedPlaces, ..._citedPlaceExtras],
  // a correction of a reading knows when it was made: of two corrections (two devices) the later one wins, and any correction beats a machine reading
  84: [_createInkText, 'ALTER TABLE ink_text ADD COLUMN corrected_at INTEGER'],
  // a reading knows which reader made it (base model + the person's adapter): after a new adapter the old readings are read again, corrections stay
  // (the tables are made first if a database somehow lacks them: then they have the column already and adding it is skipped)
  83: [_createInkText, _createInkReads, 'ALTER TABLE ink_text ADD COLUMN reader TEXT', 'ALTER TABLE ink_reads ADD COLUMN reader TEXT'],
  // a line the app made (written out in the person's hand) is told apart from their own writing by a column, not by a mark on the author
  82: ['ALTER TABLE strokes ADD COLUMN synthetic INTEGER NOT NULL DEFAULT 0'],
  // the person can correct what the reader made of their handwriting: the corrected reading is kept (and travels to the other devices) with the strokes it is about.
  // (the table is made first if a database somehow lacks it: then it has the columns already and adding them is skipped)
  81: [
    _createInkText,
    'ALTER TABLE ink_text ADD COLUMN corrected INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE ink_text ADD COLUMN ids TEXT',
  ],
  // key derivation parameters for note locks (Argon2id / PBKDF2)
  80: [_createNoteLocks, 'ALTER TABLE note_locks ADD COLUMN kdf TEXT'],
  // FTS5 search index and materialized note links
  79: [_createNoteFts, _createNoteLinks, ..._noteLinkIndexes],
  // indexes for hot query paths
  78: _v79Indexes,
  // lassoed ink can be a link (to a note, a web address or a page)
  77: ['ALTER TABLE strokes ADD COLUMN ink_link TEXT'],
  // what a locked note's block holds of its flashcards and quizzes
  76: [_createLockedStudy],
  // study content made by hand (decks, quizzes, graph edits) and what is set on single cards
  75: [_createLearningItems, _indexLearningItems, _createCardMeta],
  // a note from a PDF keeps the page its written document is on
  74: ['ALTER TABLE notes ADD COLUMN document_page INTEGER'],
  // a recording has a version of its title and one of its set of marks, so that a rename and a removed mark reach the other devices
  // (made first if a database somehow lacks the table; then it has the columns already, and a database that has them skips them)
  73: [_createNoteAudio, 'ALTER TABLE note_audio ADD COLUMN hlc INTEGER', 'ALTER TABLE note_audio ADD COLUMN marks_hlc INTEGER'],
  // the evidence log of what is known (quiz answers, mock exam marks)
  72: [_createMasteryLog, _indexMasteryLog],
  // typed properties of notes (the saved views are settings: `view:<id>`). (made if absent: a database that somehow lacks the notes table still gets it)
  71: ['ALTER TABLE text_boxes ADD COLUMN chain_id TEXT', 'ALTER TABLE text_boxes ADD COLUMN chain_order INTEGER NOT NULL DEFAULT 0'],
  70: ['ALTER TABLE notes ADD COLUMN form_values TEXT'],
  69: [_createNoteProperties, _indexNoteProperties],
  // big blobs move to files named by their SHA-256 (see ContentStore); the rows move later, one by one, when the app has started (BlobKeeper),
  // not in this upgrade. (each table is made first if a database somehow lacks it: then it has the column already)
  68: [
    _createNoteLocks,
    _createTemplates,
    _createCardPictures,
    'ALTER TABLE note_locks ADD COLUMN data_sha TEXT',
    'ALTER TABLE templates ADD COLUMN data_sha TEXT',
    'ALTER TABLE card_pictures ADD COLUMN png_sha TEXT',
  ],
  // what the sync knows of the devices it meets: when, and what each acknowledged (incremental manifests, pruning of tombstones and lineage).
  // The peers it has marks with are known already (their meeting time is unknown: now), so nothing is pruned for want of a row.
  67: [
    _createSyncMarks,
    _createSyncPeers,
    _createSyncTold,
    "INSERT OR IGNORE INTO sync_peers (peer, seen_at) SELECT DISTINCT peer, CAST(strftime('%s', 'now') AS INTEGER) * 1000 FROM sync_marks",
  ],
  // The sync's version of a note, folder, graph and setting is a hybrid logical clock (`hlc`, see Hlc), made from the old time: the time
  // times 2048. A mark keeps the base of the last agreement (sync_bases) for merging three ways.
  66: [
    // (each table is made first if a database somehow lacks it: then it has the new columns already and adding them is skipped)
    _createFolders,
    _createSettingsNow,
    _createSavedGraphs,
    _createSyncMarks,
    _createSyncDigest,
    _createSyncLineage,
    'ALTER TABLE notes ADD COLUMN hlc INTEGER',
    'ALTER TABLE folders ADD COLUMN hlc INTEGER',
    'ALTER TABLE saved_graphs ADD COLUMN hlc INTEGER',
    'ALTER TABLE settings ADD COLUMN hlc INTEGER',
    'ALTER TABLE sync_marks ADD COLUMN base TEXT',
    'ALTER TABLE sync_digest ADD COLUMN base TEXT',
    _createSyncBases,
    _createSyncBaseIndexes,
    _createSyncDigestBaseIndex,
    // (the rows keep hlc NULL, which every reader takes as their time as a version: Hlc.fromMs(updated_at))
    // what the sync kept as times are versions now (a list of ancestors is read as versions whatever it holds, see Hlc.norm)
    'UPDATE sync_marks SET version = version * 2048 WHERE version < 4398046511104',
    'UPDATE sync_digest SET version = version * 2048 WHERE version < 4398046511104',
    'UPDATE sync_lineage SET cur = cur * 2048 WHERE cur < 4398046511104',
    ..._createHlcTriggers,
  ],
  // the task as it was at the last sync with the server, so a task changed on both sides can be merged field by field
  65: [_createTasks, 'ALTER TABLE tasks ADD COLUMN synced_copy TEXT'],
  // tasks and reminders an agent removed wait in a trash for 30 days (`tasks.deleted_at` is already what the calendar sync deletes)
  // (each table is made first if a database somehow lacks it: then it has the new columns already)
  64: [_createTasks, _createReminders, 'ALTER TABLE tasks ADD COLUMN trashed_at INTEGER', 'ALTER TABLE reminders ADD COLUMN trashed_at INTEGER'],
  // a locked note has its own random data key; the secret only wraps it (see NoteLockService). A lock without one is made again at its next opening
  63: [_createNoteLocks, 'ALTER TABLE note_locks ADD COLUMN wrapped_key BLOB'], // (made first if a database somehow lacks it: then it has the column already)
  62: [_reviewCardsBase],
  61: [_createReviewCards, ..._reviewCardsFsrs],
  // the people invited to an event of the app's own calendars
  60: ['ALTER TABLE local_events ADD COLUMN attendees TEXT'],
  // the app's own calendars and events
  59: [_createLocalCalendars, _createLocalEventsV1, _createLocalEventsIndex],
  // a note can hold several PDFs, each kept as its own file, and shows their pages in any order
  58: ['ALTER TABLE notes ADD COLUMN pdf_files TEXT'],
  // a formula read in the handwriting keeps its page and place, so that the assistant can be given it where it was written
  57: [
    'ALTER TABLE ink_reads ADD COLUMN page_index INTEGER',
    'ALTER TABLE ink_reads ADD COLUMN top REAL',
    'ALTER TABLE ink_reads ADD COLUMN left REAL',
  ],
  // earlier pictures of a kept graph, for comparing and going back
  56: [_createGraphVersions, _createGraphVersionsIndex],
  // the handwriting reader says which words it was unsure of (they are underlined in yellow)
  55: ['ALTER TABLE ink_text ADD COLUMN unsure TEXT'],
  // the handwriting is cut into lines another way (a block of several lines with a bracket or a long tail was read as one squeezed
  // line): what was read is read again (the formulas too: they are kept in the same rows as the conversions of selections)
  54: [
    'DROP TABLE IF EXISTS ink_text', // (dropped and made again, not emptied: a DELETE needs the notes table to be there for its key)
    'DROP TABLE IF EXISTS ink_reads',
    _createInkText,
    _createInkReads,
  ],
  53: [_createInkReads],
  52: [_createSyncStubs],
  51: _graphsGetIds,
  50: _moveGraphSnapshots,
  49: [_createSyncDigest],
  48: [_createAudioMarks],
  47: ['ALTER TABLE strokes ADD COLUMN label TEXT'],
  46: ['ALTER TABLE strokes ADD COLUMN gradient TEXT'],
  45: [
    'ALTER TABLE strokes ADD COLUMN grp TEXT',
    'ALTER TABLE strokes ADD COLUMN curve TEXT',
    'ALTER TABLE text_boxes ADD COLUMN grp TEXT',
    'ALTER TABLE images ADD COLUMN grp TEXT',
  ],
  // (the check on `background` cannot be widened without making the table again, which would take the rows that point to a note
  // with it: so the papers that came after it have a column of their own, and `background` says "blank" for them to older versions)
  44: ['ALTER TABLE text_boxes ADD COLUMN layer TEXT', 'ALTER TABLE images ADD COLUMN layer TEXT'],
  43: ['ALTER TABLE strokes ADD COLUMN layer TEXT', 'ALTER TABLE notes ADD COLUMN layers TEXT'],
  42: ['ALTER TABLE notes ADD COLUMN paper TEXT'],
  41: ['ALTER TABLE strokes ADD COLUMN link TEXT'],
  40: ["ALTER TABLE notes ADD COLUMN native_pages TEXT NOT NULL DEFAULT '[]'"],
  39: [_createNoteAudio, _indexNoteAudio],
  38: [_createReminders, _indexReminders],
  37: [_createPageBookmarks],
  36: [_createNoteTags, _indexNoteTags],
  35: [_createReviewCards, _indexReviewCards],
  1: ['ALTER TABLE folders ADD COLUMN theme_image TEXT'],
  2: [_createTasksV3],
  3: [
    'ALTER TABLE tasks ADD COLUMN remote_href TEXT',
    'ALTER TABLE tasks ADD COLUMN remote_etag TEXT',
    'ALTER TABLE tasks ADD COLUMN dirty INTEGER NOT NULL DEFAULT 1',
    'ALTER TABLE tasks ADD COLUMN deleted_at INTEGER',
    _createSettings,
  ],
  4: [_createStyles],
  5: [
    "ALTER TABLE notes ADD COLUMN page_format TEXT NOT NULL DEFAULT 'a4'",
    'ALTER TABLE notes ADD COLUMN landscape INTEGER NOT NULL DEFAULT 0',
  ],
  6: [_createImagesV6],
  8: ['ALTER TABLE notes ADD COLUMN theme_image TEXT'],
  9: ['ALTER TABLE text_boxes ADD COLUMN style TEXT'],
  10: ['ALTER TABLE notes ADD COLUMN last_opened_at INTEGER'],
  11: [_createIcsCalendars],
  12: ['ALTER TABLE highlights ADD COLUMN comment_box TEXT'],
  13: [_createNoteEmbeddings],
  14: [
    'ALTER TABLE strokes ADD COLUMN uid TEXT',
    'ALTER TABLE highlights ADD COLUMN uid TEXT',
  ],
  15: [_createNoteVersions, _indexNoteVersions],
  16: [
    'ALTER TABLE strokes ADD COLUMN author TEXT',
    'ALTER TABLE text_boxes ADD COLUMN author TEXT',
    'ALTER TABLE highlights ADD COLUMN author TEXT',
    'ALTER TABLE images ADD COLUMN author TEXT',
  ],
  17: [_createPdfText],
  18: ['ALTER TABLE notes ADD COLUMN favorite INTEGER NOT NULL DEFAULT 0'],
  19: [_createTemplates],
  // (the number is the version the database is upgraded from; a column that is there already is skipped, see `AppDatabase`)
  34: [_createCitationSources],
  33: [_createInkText],
  32: ['ALTER TABLE strokes ADD COLUMN brush TEXT'],
  31: [_createNativeShares, _createNativeShareItems],
  30: [_createSyncLineage],
  29: [
    'ALTER TABLE notes ADD COLUMN margin_top REAL NOT NULL DEFAULT 56',
    'ALTER TABLE notes ADD COLUMN margin_bottom REAL NOT NULL DEFAULT 56',
    "ALTER TABLE note_versions ADD COLUMN branch TEXT NOT NULL DEFAULT 'main'",
    _createNoteBranches,
  ],
  28: [
    'ALTER TABLE notes ADD COLUMN margin_top REAL NOT NULL DEFAULT 56',
    'ALTER TABLE notes ADD COLUMN margin_bottom REAL NOT NULL DEFAULT 56',
  ],
  27: ['ALTER TABLE settings ADD COLUMN changed_at INTEGER NOT NULL DEFAULT 0', _createSyncTombstones, _createSyncMarks],
  26: [_indexFacts],
  25: [_createFacts, _createFactState, _createGraphSnapshots],
  24: [_createEventCache, _createTaskEvents, 'ALTER TABLE tasks ADD COLUMN auto INTEGER NOT NULL DEFAULT 0'],
  23: [_createNoteChunks, _createNoteChunkState, _createNoteAi],
  22: ['ALTER TABLE notes ADD COLUMN lock_mode INTEGER NOT NULL DEFAULT 0', _createNoteLocks],
  21: ['ALTER TABLE strokes ADD COLUMN pressure BLOB'],
  20: [
    'ALTER TABLE strokes ADD COLUMN fill INTEGER',
    'ALTER TABLE strokes ADD COLUMN dash INTEGER NOT NULL DEFAULT 0',
  ],
  7: [
    'ALTER TABLE notes ADD COLUMN margin_left REAL NOT NULL DEFAULT 56',
    'ALTER TABLE notes ADD COLUMN margin_right REAL NOT NULL DEFAULT 56',
  ],
  93: [
    'ALTER TABLE note_chunks ADD COLUMN terms BLOB',
    "ALTER TABLE note_chunks ADD COLUMN audio_id TEXT NOT NULL DEFAULT ''",
    'ALTER TABLE note_chunks ADD COLUMN at_ms INTEGER',
    'ALTER TABLE note_chunk_state ADD COLUMN dirty INTEGER NOT NULL DEFAULT 1',
    ..._passageTriggers,
  ],
  // (the table starts empty: each entry is made the first time its note is indexed, so the upgrade itself reads nothing)
  94: [_createNoteSearchRows],
};
