# 08 — Knowledge Graph, Spaced Repetition, Mastery, Study Plans & Coach

This volume documents Notation's learning stack: the knowledge graph pipeline (facts, concepts, Leiden clustering, Fruchterman-Reingold layout, non-destructive HLC edit overlay), FSRS-6 flashcards and image occlusion, Anki `.apkg` export, the mastery evidence engine, courses/grades/quizzes/mock & oral exams/problem sheets, study plan generation & calendar scheduling, weekly review via `ReadingAgent`, Coach mode, focus timer, routines, and the 5-tab Learning Hub UI.

**Key source locations:** `lib/graph/`, `lib/review/`, `lib/coach/`, `lib/core/fsrs.dart`, `lib/data/card_repository.dart`, `lib/data/learning_repository.dart`, `lib/export/anki_export.dart`, `lib/screens/learning_hub.dart`, `lib/screens/hub/`, `lib/screens/graph_view.dart`.

---

## 1. Knowledge Graph Pipeline (`lib/graph/`)

```mermaid
flowchart TD
    N["Unlocked Notes\n(notes / facts / concepts modes)"] --> EX{"Extraction Mode"}
    EX -- facts --> FE["FactExtractor (llm2)\nTitle | Tag | Sentence | keywords\n7 tags incl. definition"]
    EX -- concepts --> CE["ConceptExtractor (c1) + QuoteFinder\nC/R lines, 0.75 quote verification"]
    CE --> CM["mergeConcepts() (isolate)\naccents/plurals/acronyms/homonyms (<0.35)\nLSH >600, ConceptAnswer / ConceptWrong"]
    FE --> EMB["384-dim Embeddings\n(or 256-dim LexicalEmbedder fallback)"]
    CM --> EMB
    EMB --> CT["findContradictions() (isolate)\ndiffering numbers, overlap >=0.6 or cos >=0.85"]
    CT --> BG["buildGraph()\ntiled Float32x4 kNN + links + cites + relations\nLeiden modularity (res=1.0, themes=0.3)"]
    BG --> TN["4-Tier Topic Naming\n1. Parent prefix (facts >=50%)\n2. Central member title\n3. TF-IDF telling words\n4. #n (+ optional LLM refinement)"]
    TN --> LY["layoutGraph() (isolate)\nFruchterman-Reingold + topic circles\nrebuild keeps positions if >=50% match, pins fixed"]
    LY --> RAW["saved_graphs + graph_versions\n(raw immutable made graph)"]
    RAW --> ED["applyGraphEdits() (HLC overlay)\nfrom learning_items grp g:<uid>\ngnode / gpatch / gedge / gtopic"]
    ED --> UI["GraphPainter / GraphOverview (>60 nodes)\nskeletonOf / prerequisitesOf / Mastery lens"]
```

### Graph, Concept & Edit Overlay Models

```mermaid
classDiagram
    class KnowledgeGraph {
        +GraphMode mode
        +int builtAt
        +List~GraphNode~ nodes
        +List~GraphEdge~ edges
        +List~GraphCluster~ clusters
        +string embedder
        +bool edited
        +encode() / decode()
    }
    class GraphNode {
        +string id
        +GraphNodeKind kind
        +string label
        +string detail
        +string noteId
        +int page
        +List~GraphPlace~ places
        +int cluster
        +float x
        +float y
        +bool pinned
    }
    class GraphEdge {
        +int a
        +int b
        +float weight
        +GraphEdgeKind kind
        +List~GraphRelation~ relations
    }
    class GraphEditStore {
        +learning_items grp g:<uid>
        +gnode / gpatch / gedge / gtopic
        +mirrors merges -> ConceptSame
        +mirrors unlinks -> ConceptWrong
    }
    class ConceptIndex {
        +3-min idle cache (isolate)
        +excludes locked/trashed
        +ConceptData (trigram + BFS <=6)
        +ConceptRankGraph (PageRank)
    }

    KnowledgeGraph *-- GraphNode
    KnowledgeGraph *-- GraphEdge
    GraphEditStore ..> KnowledgeGraph : non-destructive overlay
    ConceptIndex ..> KnowledgeGraph : assistant / MCP lookup
```

- **`GraphNodeKind` (persisted by index):** `note`, `fact`, `topic`, `concept`.
- **`GraphEdgeKind` (persisted by index):** `similar`, `link`, `member`, `source`, `cites`, `contradicts`, `user` (in-memory only), `relation`.
- **`GraphMode`:** `notes` (no pages/studied/hubs), `facts` (pages, studied, topic+note hubs), `concepts` (pages, studied, topic hubs, no note hubs).
- **Fact tags (`fact_extractor.dart`):** `fact`, `explanation`, `data`, `method`, `result`, `claim`, `definition`. Re-embedding updates `facts.vector` in place so row IDs (`f<id>`) stay stable.
- **Concept merging (`concept_merge.dart`):** Splits homonyms when cosine `< 0.35`, merges plurals/acronyms, joins confirmed `ConceptAnswer` pairs, filters `ConceptWrong` relations, drops isolated concepts without definition or relations. Concept anchors record `note` when a label belongs to a single note so locking it pulls the edit into the encrypted lock block.
- **Manual edits (`graph_edits.dart`):** Raw generated graph is never mutated. `applyGraphEdits(raw, rows)` matches anchors (`graphAnchorLikeness = 0.6`, `graphSameNameLikeness = 0.4`) in HLC order. Supports pinning (`pin: true`) so `layoutGraph` keeps coordinates exact.
- **Snapshots & diffs (`graph_changes.dart`, `graph_diff.dart`, `graph_export.dart`):** `graph_versions` stores prior builds; `diffGraphs` computes added/changed/removed nodes/edges/topics; `GraphSources` (local setting `graphSourcesPrefix + uid`) drives `changesOf()`. Exports `notation-graph` JSON v1 and SVG.
- **Background reading (`graph_reader.dart`):** `GraphReading` extracts **concept graphs only** while idle (`quiet = 1 min`, `leftAlone = 10 min`, charging, daily cap default 50, destination consent `graph_background_destination`, metered via `meteringRequests`, backoff 1 min -> 6 h).
- **Build progress (`graph_service.dart`):** `GraphService.progress` exposes a `ValueListenable<GraphBuildProgress>` (`active`, `stage`, `done`) alongside the existing `making` counter and callback parameter on `generate()`.
- **Visualization & algorithms:** `GraphPainter` (viewport culling, 800 cached `TextPainter`s, spatial grid hit-test, diff rings, mastery lens, learning-order overlay), `GraphOverview` (topic bubbles above `60` nodes & `>= 3` topics), `skeletonOf` (max spanning forest + 2 strongest similar edges/node), `prerequisitesOf` (topological sort of `requires` using Pearce-Kelly cycle breaking). Also `EchoIndex`/`EchoPrefs` (`echoes.dart`), `JoinReasons`, `connecting_question.dart`.

---

## 2. Spaced Repetition, Flashcards & `LearningRepository`

- **FSRS-6 (`lib/core/fsrs.dart`, `spaced_repetition.dart`):** 21 `defaultWeights`, configurable `retention` (`0.7..0.97`, default `0.9`), learning steps `10m` / `15m`. `CardSchedule` auto-upgrades legacy SM-2 rows (`s == null`) on next review. `weak` = `lapses >= 2 || difficulty >= 7 || (difficulty == null && ease <= 1.9)`.
- **3 Card Kinds (`lib/models/flashcard.dart`):**
  1. `basic` — Markdown + `$...$` Q/A.
  2. `cloze` — `{{c1::answer::hint}}`, expanded per index (`media['n']`).
  3. `region` — Image/page occlusion (`RegionCard`: `masks`, `ask`, `hideAll`, `reverse`, `rev`). Deleted mask slots become empty `[0,0,0,0]` so surviving masks keep their IDs and review history.
- **`CardRepository` (`lib/data/card_repository.dart`):** Stores `review_cards`, `review_log` (with initial `base` schedule for replay-based sync), `card_pictures` (SHA-1 `ContentStore` blobs). Daily new-card cap `card_new_per_day` (default 20, 5..200). Applies `PageMoveStore` dynamically on read. `saveOcclusion` bumps `rev` and prunes unused pictures. `DeckShare` (`deck_share.dart`) shares cards only (schedules remain private).
- **`LearningRepository` (`lib/data/learning_repository.dart`):** Unified HLC-versioned key-value store (`learning_items`, max 64 KB JSON, tombstone `removed = 1`) for **8 groups**: `decks`, `routines`, `q:<quizId>`, `g:<graphUid>`, `coach:<noteId>`, `ps:<noteId>`, `xs:<sheetId>`, `mc:<folderId>`/`mn:<noteId>`. `card_meta` holds deck assignment and `suspended` flag (synced in sharded `cm:<hex>` groups) so `review_cards` digests stay backward-compatible.
- **Anki `.apkg` Export (`lib/export/anki_export.dart`):** Builds SQLite `collection.anki2` (Anki 2.1.x schema v11, 04:00 day rollover) + numbered media files. Three note types: Basic, Cloze, and **Anki 23.10+ Image Occlusion** (5-field cloze canvas format, preserving `regionMedia` for round-trip import).

---

## 3. Mastery Engine, Courses, Study Plans & Weekly Review (`lib/review/`)

```mermaid
sequenceDiagram
    participant CR as "CardRepository & MasteryRepository"
    participant MS as "MasteryService (400ms debounce)"
    participant MI as "MasteryIndex"
    participant SP as "StudyPlanner"
    participant CAL as "AppStudyCalendar (CalDAV / Phone / ICS)"

    CR-->>MS: Change events (review_cards / mastery_log)
    MS->>MI: Build index (exclude suspended & non-note cards)
    MI->>MI: Apply PageMoves dynamically & resolve ps.* problem places
    MI->>MI: Cards -> FSRS retrievability at (when + 1 day), weight 1..10
    MI->>MI: mastery_log -> replay chronologically via FSRS (>=0.8 Good, >=0.5 Hard)
    Note over MI: Unknown = null (never 0); weakRecall = 0.6, failedRecall = 0.5
    MI-->>SP: Rollups (forUnit, forTopic, forNote, weakestAt, gapUnits, isFading)
    SP->>SP: scale slots by masteryFactor (<0.6 -> 1.5x, >0.9 -> 0.7x) & speedOf
    SP->>CAL: scheduleStudy() inside StudyTime minus Busy events
    CAL-->>SP: Reconcile deleted/moved events (_followCalendar)
```

- **Courses & Grades (`course.dart`, `grades.dart`):** Stored in `settings` (`course:<folderId>`, `planpart:<planId>`, `handin:<folderId>:<partId>`). 5 `GradeScale`s (`percent`, `gpa`, `swiss`, `german`, `uk`), weighted averages, `neededFor(target)`, credit-weighted GPA.
- **Assessments:**
  - `QuizRepository` (`quiz.dart`): `learning_items` `q:<id>`, types `choice`, `trueFalse`, `cloze`, `free`, origins `hand`/`note`/`generated`/`import`/`plan`/`graph`, optional handwriting picture answer, `wrongToCards`.
  - `MockExamRepository` (`mock_exam.dart`): `mock_exam:<id>`, marks `wrong(0)`/`partly(0.5)`/`right(1)` (`MockExamScreen` shows the next question before the mark is saved, so a quick second tap never marks the same one again), weights weak (+2) / due (+1) / lapsed (+0.5).
  - `OralExam` (`oral_exam.dart`): up to 2 follow-ups, logs `quiz` mastery entries.
  - `ProblemSheet` (`problem_sheet.dart`): `ps:<noteId>`, states `open`/`working`/`stuck`/`done`.
- **Study Plans (`study_plan.dart`, `study_topics.dart`, `study_generate.dart`, `study_schedule.dart`, `study_progress.dart`, `study_planner.dart`):**
  - `planStudy` backward-schedules new cards (first 70% of study days, `<= 60%` daily cap), reviews, weak focus (last 3 days), and exam-day look.
  - `StudyTopicSplitter` splits 40-page/6000-char windows via LLM, preserving `UnitProgress`.
  - `StudyMaterialMaker` scales summaries & flashcards by word count, time, and `MaterialDetail` (`brief`, `standard`, `thorough`).
  - `bestGraphFor` ranks covering graphs: `facts (2) > concepts (1) > notes (0)`, then preferred, then newest.
  - `StudyPlanner` tracks `calendarDevice` (only owning device edits phone calendars) and hides locked notes (`_hideLocked`).
- **Weekly Review (`weekly_review_service.dart`, `review_agent_api.dart`):** Gathers week's unlocked notes, facts, related older notes, tasks, events, and due cards; runs `ReadingAgent` (`AiTask.weeklyReviewAgent`) via `ReviewAgentApi` (notes, tasks, PDFs; no calendar/reminders). Falls back to single-shot prompt, then Markdown-only.

---

## 4. Coach Mode, Focus Timer, Routines & Learning Hub

```mermaid
stateDiagram-v2
    state "CoachController (lib/coach/)" as CC {
        [*] --> Loading
        Loading --> AtSlide : load(at) + group sparse slides (<=4 pages, <=150 words)
        AtSlide --> Prefetching : mark visited, fetch current + next group sequentially
        Prefetching --> AtSlide : Lesson parsed (EXPLAIN/REMEMBER/QUOTE/Q/A-D)
        AtSlide --> Answered : answerCheck() -> fires onCheckAnswered once
        Answered --> AtSlide : next() / back() / goTo() / retell(simpler|example)
        AtSlide --> Recap : reachedEnd / finished
    }
    state "FocusTimer (lib/review/focus.dart)" as FT {
        [*] --> Idle
        Idle --> Focus
        Focus --> ShortBreak
        Focus --> LongBreak
        ShortBreak --> Focus
        LongBreak --> Focus
    }
```

- **Coach Mode (`lib/coach/`):** `CoachStore` persists state in `learning_items` `coach:<noteId>` (in-memory only for locked notes). `SlideClassifier` classifies slides (`core`, `thin`, `title`, `outline`, `divider`, `closing`) in 5 languages and detects slide decks (median `<= 90` words across `>= 5` pages). `coach_quotes.dart` verifies verbatim quotes and yields PDF `Rect` highlights. Uses vision images only when page text `< 400` chars.
- **Focus Timer (`focus.dart`):** Pomodoro logs feed **only `StudyPlanner.speedOf`**, never `MasteryIndex`.
- **4 Built-in Routines (`routine.dart`):** `guided` (`slides, overview, cards, quiz`), `quick` (`cards, mistakes, quiz(5)`), `drill` (`quiz(15), mistakes, cards`), and **`coached`** (`Coach & recall`: `coach, cards, quiz`). 9 `StepKind`s (`overview`, `warmup`, `slides`, `coach`, `cards`, `quiz`, `mistakes`, `own`, `oral`), optional `byPart` interleaving, driven by pure `sessionFlow()`.
- **Learning Hub (`lib/screens/learning_hub.dart`, `lib/screens/hub/`):** 5 dynamic tabs: `Today` (`LectureNowCard`, `StudySessionCard`, `FocusTodayCard`, due cards, weakest topic/unit with Quiz for both `facts` and `concepts` graphs, weekly review, routines, timetable), `Cards`, `Quizzes` (incl. Oral exam), `Exams` (study plans + practice exams), `Maps`. Global course filter chip (`HubScope`) and `Mistakes` chip.

---

## See Also
- [06 — On-Device AI, ONNX Runtime, Hybrid RAG & Agents](06-ai-llm-rag-and-agents.md)
- [docs/graph-architecture.md](../graph-architecture.md) & [docs/mastery.md](../mastery.md)
