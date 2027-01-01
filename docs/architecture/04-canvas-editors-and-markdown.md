# 04 — Canvas, Document Models, Painting, Editors & Markdown

This volume covers Notation's visual and textual editing engines: pure-Dart document/stroke/brush models, the hardware-accelerated painting & native `FastInk` pipeline, `FixedPageNoteEditor` (with its `part` files and coordinators, listed in the [inventory](inventory.md#note-editor), and its controllers, backed by `EditorDocumentSession` in `lib/editor/`), the virtualized `BlockEditor`, the incremental Markdown engine and embeds, plus outline, margin notes, diagrams, palettes, stroke replay, and spelling.

**Key source locations:** `packages/notation_content/lib/models/`, `lib/models/`, `lib/painters/`, `lib/editor/`, `lib/block_editor/`, `lib/markdown/`, `lib/outline/`, `lib/margin/`, `lib/diagram/`, `lib/palette/`, `lib/replay/`, `lib/spelling/`, `lib/screens/fixed_page_note_editor.dart`, `lib/screens/editor_*.dart`, `lib/screens/editor/`.

---

## 1. Document, Stroke, Brush & TextBox Model Hierarchy

Core data models live in `packages/notation_content/lib/` and are re-exported 1-line from `lib/models/*.dart` so headless hosts share exact representations.

```mermaid
classDiagram
    class NoteData {
        +string id
        +string title
        +PageBackground background
        +PageFormat pageFormat
        +LayerStack layers
        +NotePdfs pdfs
        +string documentText
        +List~TextSpanAttribute~ documentSpans
        +Map~int, List~DrawingStroke~~ strokes
        +Map~int, List~TextBoxWidgetModel~~ textBoxes
        +Map~int, List~PdfHighlight~~ highlights
        +Map~int, List~ImageItem~~ images
        +Map~string, InkLook~ inkLooks
    }
    class LayerStack {
        +int maxLayers = 24
        +List~NoteLayer~ layers
        +effective(id) NoteLayer
        +ordered() List~NoteLayer~
    }
    class DrawingStroke {
        +string id
        +int color
        +float width
        +StrokeDash dash
        +StrokePoints points
        +List~int~ pressures
        +string brush
        +string layer
        +StrokeLink link
        +CurvedPath curve
        +FillGradient gradient
        +StrokeLabel label
        +InkLink inkLink
        +bool synthetic
        +int stamp
        +isNear(p, radius) bool
        +simplify(tolerance) DrawingStroke
    }
    class Brush {
        <<abstract>>
        +string id
        +float widthScale
        +bool usesPressure
        +bool writing
        +shape(DrawingStroke) BrushShape
    }
    class BrushDesc {
        +BrushKind kind
        +string id
        +toExtensionBytes() bytes
        +toCode() string
    }
    class Outline {
        +List~OutlinePiece~ pieces
        +Path path
    }
    class TextBoxWidgetModel {
        +string id
        +Offset position
        +Size size
        +float fontSize
        +TextBoxStyle style
        +string chainId
        +int chainOrder
        +TextBoxTextBinding binding
        +TextBoxEditorSide editorSide
    }

    NoteData *-- LayerStack
    NoteData o-- DrawingStroke
    NoteData o-- TextBoxWidgetModel
    DrawingStroke --> Brush : brush id
    Brush <|-- PenBrush
    Brush <|-- RollerBrush
    Brush <|-- ParamBrush
    Brush <|-- SoftBrush
    Brush <|-- CharcoalBrush
    Brush <|-- StampBrush
    Brush <|-- MixBrush
    BrushDesc ..> Brush : BrushDescBuild
    Brush ..> Outline : builds
```

### Key Model Mechanics
- **`StrokePoints extends ListBase<Offset>`:** Tracks `_revision` on every mutation and caches its bounding `Rect box` keyed by `_boxRevision`.
- **`DrawingStroke.stamp`:** Lightweight `Object.hash(identityHashCode(this), _version, points.revision, points.length, pressures ends, curve ends)` used as the cache-invalidation key across `Expando` caches (bounds, paths, brush shapes, pressure outlines, labels, pictures, raster images).
- **`LayerStack` & `PageStacking`:** Flat groups (no nesting), `maxLayers = 24`, always contains `baseLayerId = ''`. `LayerBlend`: `normal`, `multiply`, `screen`, `overlay`, `softLight`, `darken`, `lighten`, `colorDodge`, `colorBurn`, `difference`. `PageStacking` renders usual pages as pictures -> ink -> boxes, and interleaved layers strictly in layer order.
- **`Brush` & `.strokedesc`:** Built-ins in `Brushes` registry: `pen`, `roller`, `pencil`, `fountain`, `calligraphy`, `marker`, `charcoal`, `airbrush`, `watercolour`. `BrushDesc` (`brush_desc.dart`) generates content-addressed IDs (two-modulus rolling hash over kind + non-default sparse params + parts, excluding name) and encodes to `.strokedesc` (v1, max 16 KB) or `notation-brush:` share codes. `BrushLibrary` (`lib/data/brush_library.dart`) persists designed brushes and extension fallback copies under `brush:<id>` in `settings`.
- **`Outline` (`lib/models/outline.dart`):** Composed of `OutlinePolygon`, `OutlineOval`, and `OutlineRibbon` (emits per-segment quads + round joints to avoid non-zero-winding self-intersection holes); lazily constructs screen `Path`. Reused directly by vector PDF export (`pdf_brush.dart`).
- **`TextBoxWidgetModel` & `TextBoxEditing`:** The model holds pure data until the editor attaches `_TextBoxEditorState` (via `TextBoxEditing` extension in `lib/editor/text_box_editing.dart`), owning `LiveMarkdownController` (plus `slice` for chained frames), `UndoHistoryController`, and `FocusNode`.
- **Rich text (`rich_text.dart`):** `AttributeType`: `bold`, `italic`, `underline`, `font` (`LiberationSans`/`Serif`/`Mono`/`DejaVuSans`), `size`, `color`, `highlight`, `superscript`, `subscript`, `origin` (AI provenance).
- **Drawing aids & transforms:** `ShapeTool` (19 shapes incl. `connector`, `bezier`, `speechBubble`), `FreeTransform` (`Homography`, `WarpGrid`, distort/perspective/skew/rotate/warp), `Symmetry` (`leftRight`, `upDown`, `both`, `radial`, `kaleidoscope` 3–12 turns), `Guides` (`ruler`, `protractor`, `circles`, vanishing spokes), `AlignSnap`, `Arrange`, `RegionFill`, `NeatenInk`, `InkTable`, `StudyTapeStroke`.
- **`UndoStack` (`lib/models/undo_stack.dart`):** Closure-based `UndoStep` stack (`limit = 200`) with `mark` + `joinSince(mark)` coalescing.

---

## 2. Rendering, Painting & Native Fast-Ink Pipeline (`lib/painters/`, `lib/ink/fast_ink.dart`)

```mermaid
flowchart LR
    ST["Finished Strokes\n(by layer/chunk)"] --> ILP["InkLayerPainter\n128-stroke Picture chunks\n+ 64 MiB ui.Image async raster"]
    ACT["Active Stylus Stroke\n+ symmetry + predicted tail"] --> AIP["ActiveInkPainter\n(shouldRepaint = true)"]
    WET["Remote WetBook"] --> WIP["WetInkPainter"]
    SOFT["SoftLayers / Charcoal"] --> SR["SoftRaster LRU\n48 MiB / 400 entries\nscale tiers 0.25..4"]
    SOFT --> ILP

    ILP --> RB1["RepaintBoundary (Finished Ink)"]
    AIP --> RB2["RepaintBoundary (Active Ink)"]
    WIP --> RB3["RepaintBoundary (Wet Ink)"]
    FI["Native FastInk\nAndroid GLFrontBufferedRenderer\niOS Metal FastInkMetalView"] -.low-latency wet overlay.-> SCR["Screen Composition"]
    RB1 --> SCR
    RB2 --> SCR
    RB3 --> SCR
```

- **`paintStrokes()` (`canvas_painters.dart`):** Batches consecutive plain opaque strokes sharing `(fill/line, color, width)` into one `Path`. Dispatches `StudyTape`, `BrushShape` (`next`/`under`), `SoftLayers` (`paintSoft`), pressure outlines (`pressureOutline`), or stroked/dashed/gradient paths + labels.
- **`paintLayered()`:** Emits `saveLayer` only when `opacity < 1` or `blend != normal`; clips via `BlendMode.dstIn` for `clip: true` layers.
- **`InkLayerPainter`:** Splits `_ordered` strokes into chunks (`_chunkMask = 127`, `_chunkMost = 512`). When total points `>= 2000` (`pixelsFrom`), schedules async `ui.Image` baking after 150 ms settle (`pixelsBudget = 64 MiB`, max dim `4096`), evicting off-screen pages first. Edits patch dirty rects live (`under` + `top` strokes) until re-baked (skipping patch expansion above `_regrownMost = 10000` points).
- **`SoftRaster` (`soft_strokes.dart`):** Rasterizes blurred/crisp/grain brushes once seen `>= 3` frames, quantized to power-of-two scale tiers (`0.25..4`); caches procedural 128×128 `_paperTooth` grain shader.
- **`RepaintBoundary` isolation:** Per-page boundary wraps `_pageContent(index)`, while `editor_page_tile.dart` isolates `HighlightsPainter`, `InkLayerPainter`, `ActiveInkPainter`, and `WetInkPainter` into separate boundaries so stylus input never repaints PDFs, finished strokes, or chrome.
- **Hit-testing & culling:** `DrawingStroke.isNear` uses cached AABB early-out + swept segment tests; `PageList` builds visible pages + `max(3000, viewport * 3)` cache extent; `CanvasBackgroundPainter` culls to viewport and doubles grid spacing when `step * scale < 7`.

### Native `FastInk` Stylus Stroke & Dual Raster Barrier

```mermaid
sequenceDiagram
    participant T as "Raw OS Touch (Stylus)"
    participant N as "Native FastInk (OpenGL / Metal)"
    participant F as "Flutter Editor (editor_layers.dart)"
    participant R as "Flutter Raster Thread"

    F->>N: begin(line, color, width, scale, pixelRatio, sensitivity, curve, tilt)
    loop Every stylus move event
        T->>N: Non-destructive watch(MotionEvent / UITouch)
        N->>N: Predict + draw capsule-SDF wet stroke on front buffer
        T->>F: Flutter pointer event updates ActiveInkPainter
    end
    T->>F: Pointer up -> commit stroke to page + clear active
    F->>R: Post-frame callback -> barrier 1: picture.toImage(1, 1)
    R-->>F: Frame flushed
    F->>R: barrier 2: picture.toImage(1, 1) (500ms timeout)
    R-->>F: Guaranteed on screen
    F->>N: end(line) -> wait 3 Choreographer/CADisplayLink frames -> clear overlay
```

Native watches raw stylus events directly — no point coordinates cross `MethodChannel('notation/fastink')`.

---

## 3. `FixedPageNoteEditor` Architecture (`lib/screens/fixed_page_note_editor.dart`)

`_FixedPageNoteEditorState` (~5,343 lines) implements `NoteEditorHandle`, `StoreRefreshable`, `InkPreparer`, `TitleSetter`, `ImageExporter`, `PdfExportStarter`, `AgentEditable`, `CardOfferOnLeave`, and `ActiveFileReporter`.

```mermaid
classDiagram
    class FixedPageNoteEditorState {
        +editor_*.dart extension parts
        +Coordinator objects via *Host adapters
        +ChangeNotifier Controllers
        +NoteDoc (lib/editor)
        +NoteUndo (lib/editor)
        +NoteSaver (lib/editor)
        +NoteSession (lib/editor)
    }
    class Coordinators {
        +EditorExportCoordinator
        +EditorStudyTools
        +EditorMathCoordinator
        +EditorReferenceCoordinator
        +EditorPanelActions
        +EditorInkFeatures
        +EditorMediaCoordinator
        +EditorSemanticsCoordinator
        +EditorTextChainCoordinator
    }
    class Controllers {
        +ToolController
        +DrawingToolsController
        +SelectionController
        +LayerController
        +PageViewController
        +PdfEditController
        +TextBoxController
        +DocumentLayoutController
        +ZoomBoxController
        +PanelController
        +CollabEditorController
        +InkReaderController
        +EditorSaveController
        +AudioController
    }
    class Parts {
        +Canvas / Layout / Zoom / PageTile / Pages
        +Layers / PenTool / Connectors / FreeTransform
        +Selection / Actions / Card / TextBoxes / Chains
        +Images / Comments / Find / PdfEdit / PdfPages
        +Undo / Collab / Assistant / AgentChanges
        +Coach / Margin / Origin / Extensions / Semantics
    }

    FixedPageNoteEditorState *-- Coordinators
    FixedPageNoteEditorState *-- Controllers
    FixedPageNoteEditorState *-- Parts
```

`NoteDoc` (`lib/editor/note_doc.dart`) holds the content of the open note and makes what is written of it (`snapshot`, `live`, `signature`). The state reads and writes it through getters of the same names as before; layers stay in `LayerController` and margins in `DocumentLayoutController`, both now in `lib/editor/`.

### Interaction Modes & Drawing Tool State Machine

```mermaid
stateDiagram-v2
    [*] --> SelectText
    SelectText --> Draw : Draw tool selected
    SelectText --> Document : Document / PDF Edit mode
    Draw --> SelectText : Select mode
    Draw --> Document : Document mode
    Document --> Draw : Draw mode

    state Draw {
        [*] --> Brush
        Brush --> Eraser : Erase button / inverted stylus / barrel erase
        Brush --> Lasso : Lasso button / barrel lasso
        Brush --> Eyedropper : Pick color
        Brush --> Bucket : Region fill
        Brush --> GapTool : Insert space
        Brush --> TapeTool : Study tape
        Brush --> Shape : ShapeTool (line/rect/connector/bezier...)
        Brush --> ExtDrawTool : Extension draw tool
        Brush --> Highlighter : Highlighter selected
    }
    state Document {
        [*] --> BlockEditorMode : Blank / written page
        [*] --> PdfEditMode : Imported PDF page
    }
```

- **Palm/finger handling:** `_penDownNote` (`ValueNotifier<bool>`) disables scroll physics while the pen is down without rebuilding pages. `FingerMode` (`auto`/`scroll`/`draw`) + `PalmFilter` + `_dropTouchStroke()` cancels accidental finger marks when a second touch lands. Two-finger quick tap in draw mode triggers undo.
- **Undo/Redo (`lib/editor/note_undo.dart`):** `NoteUndo` owns the single `UndoStack` (`limit = 200`). Non-stroke content is noticed by comparing the note with `base` and kept as `NoteMeta` snapshots with structurally shared immutable `PageBoxesSnapshot`, `PageImagesSnapshot` and `PageHighlightsSnapshot` (unchanged pages reuse previous instances). `editor_undo.dart` holds the eraser and what the screen does after a step (selection, box layout, origin marks).
- **Zoom & `PageList` (`editor_zoom.dart`, `page_list.dart`):** `PageList extends SliverVariedExtentList` with exact precomputed page `extents` and exact `estimateMaxScrollOffset()`. `_ZoomScrollPosition.moveWithZoom(to)` applies `correctPixels(to)` silently before layout, then notifies `BlockEditorState.pageResized()` post-frame. Hi-res PDF patches are scheduled 300 ms after zoom settles.
- **Save & conflict copy (`lib/editor/note_saver.dart`):** `NoteSaver` owns the saves (one at a time, skipped when nothing is new) and tells the editor what to say. Debounced save with `[3, 10, 30]s` retry backoff and serialized `chain` (`EditorSaveController`). Conflict resolution reads `noteTimes` before `loadNote`, creates `<title> (conflict copy)` if `NoteDelta.digests` differ, and retries once (see [02-data-schema-and-storage.md](02-data-schema-and-storage.md)).
- **Changes (`lib/editor/note_session.dart`):** `NoteSession` joins `NoteDoc`, `NoteUndo` and `NoteSaver`: `touched` (the save half of every `setState`), `commitStroke`, `commitErase` and `commitRemoval` (the steps of drawing and erasing), `edit`, `begin` and `join` (the assistant's changes as one step) and `applyRemote` (a live session's changes, not a step to take back).

---

## 4. `BlockEditor` Architecture (`lib/block_editor/`, `lib/markdown/live_markdown.dart`)

A single `TextField` cannot sustain 50 ms keystroke latency at 140 KB (44 ms layout cost on a fast desktop with zero app code). `BlockEditor` virtualizes long written documents line-by-line while keeping `LiveMarkdownController` as the single source of truth.

```mermaid
sequenceDiagram
    participant K as "OS Keyboard / IME"
    participant BE as "BlockEditorState"
    participant C as "LiveMarkdownController"
    participant DL as "DocumentLines"
    participant BC as "RenderBlockColumn"

    K->>BE: TextEditingDelta (sliding window offsets)
    BE->>C: setWithin(v, same, sameEnd)
    C->>C: reparsed() (incremental block diff)
    C->>DL: update(ParsedText) -> preserve untouched DocumentLine.id
    DL->>DL: _place() sheet pagination breaks (visual rows only)
    DL->>BC: Rebuild only touched line + shift following lines
    BC->>BC: Layout visible children (+/- 0.5 screen)
    Note over BC: Heights above anchor() routed to onAbove() and applied between frames with scroll correction
    BC-->>K: Update sliding IME window (if caret nears edge)
```

- **`LiveMarkdownController`:** Extends `RichInlineTextController` (`lib/editor/rich_text_controller.dart`). Tracks `attributes`, `originMemory`, `revealing` (raw syntax around caret), `suggesting` (tracked changes), `readingView`, `focusMode`, spelling/find marks, and lazy `grammarIssuesAfter()`.
- **`LiveFacts` & `LivePieces`:** `LiveFacts` holds cross-block metadata (footnotes, named styles, captions, figure/table refs), re-based per block. `LivePieces` builds read-view sheets incrementally across frames (`inTurn`) so long notes appear immediately; `LivePieces.atOnce` builds all pieces synchronously when jumping to a search hit or page.
- **`DocumentLines` & `RenderBlockColumn`:** One `DocumentLine` per `MdBlock` with prefix-sum `_tops` (`Float64List`). Only lines within half a screen either side exist as `RichText` under `RepaintBoundary`. Sheet pagination breaks only between wrapped visual rows (`DocumentLine.breaks`), never inside tables/math/rules/toc/pageBreak/bibliography. `shift(y)` / `natural(y)` map between line-local and sheet coordinates.
- **Sliding IME Window (`block_editor.dart`):** Sends only `[_windowFrom, text.length - _windowTail]` around the caret (surrogate-pair safe, frozen during composing) so platform-channel updates remain O(1).
- **Platform Input (`block_input.dart`, `pen_gesture.dart`):**
  - iOS floating cursor (`updateFloatingCursor`, `_Floating`).
  - iPadOS Scribble (`_BlockScribble implements ScribbleClient`, debounced 250 ms post-frame `SelectionRect` updates).
  - Android 13+ Scribe (`Scribe.isFeatureAvailable()` / `startStylusHandwriting()`).
  - Pen gestures (`recognizePenGesture` scaled to `lineHeight`): `scratchOut` (zigzag >= 3 turns deletes words), `circle` (winding >= 4.2 rad selects words), `splitOrJoin` (vertical stroke inserts/removes space).
  - Keyboard inserted images (`image/png`, `image/jpeg`, `image/gif`, `image/webp`) kept via `DocumentImages.forKeeping`.

---

## 5. Markdown Engine, Embeds & Supporting Subsystems

### Markdown AST & Incremental Parsing (`lib/markdown/`)
- **16 `MdBlockType`s:** `paragraph`, `heading`, `bullet`, `numbered`, `task`, `quote`, `rule`, `math`, `table`, `code`, `bibliography`, `toc`, `pageBreak`, `footnote`, `setting`, `caption`.
- **`MdBlock`:** Lazily shifted `_runs`, `_rows`, `_markup` via `_behind` delta (`MdBlock.shifted` is O(1)).
- **`MdRun`:** Inline styles (`bold`, `italic`, `strike`, `code`, `highlight`, `superscript`, `subscript`), tracked changes (`{++...++}`, `{--...--}`), comments (`{==...==}`, `{>>...<<}`), LaTeX math, links (`note:`, `#quote=`), citations (`List<CiteRef>`), footnotes, cross-refs (`{@fig:cat}`), images (`image:`).
- **`reparsed()`:** Re-parses only touched blocks + adjacent table rows; falls back to full parse when code/math fences change.
- **Tables & extras:** `TableSheet` (`table_formulas.dart`) evaluates spreadsheet formulas inside Markdown tables. `code_highlight.dart` syntax highlighting, `grammar.dart`, `extension_block.dart` (fenced extension drawings), `data_plot_*.dart`, `tex_formula.dart`, `docx_import.dart` (OOXML ZIP + XML), `html_import.dart`, `document_export.dart` (PDF/DOCX/HTML/MD/plain), `latex_export.dart`, `markdown_pdf.dart`.

### Wiki-Links & Embeds (`lib/markdown/note_embeds.dart`, `note_embed_view.dart`)
- `EmbedRef` parses `[[Note]]`, `![[Note#Heading]]`, `![[Note#^id|alias]]`.
- `embedDepthLimit = 3` and `EmbedVerdict { ok, loop, deep }` guard against cyclic embeds.
- `EmbedResolver` (in `AppServices.embeds`) subscribes to `RepoChanges` (`RepoKind.note`) and clears `_found` on note mutations. `NoteEmbedView` renders live embeds inside `LiveMarkdownController`.

### Outline, Margin Notes, Diagrams, Palette, Replay & Spelling
- **Outline (`lib/outline/outline.dart`):** `buildOutline()` merges headings from `documentText` (skipping fenced code) and text boxes in page order; `tidyLevels()` normalizes depth jumps.
- **Margin Notes (`lib/margin/`):** `MarginRegistry` + `MarginModel` + `MarginOverlay` with 10 providers: `AiMarks`, `CardOfferMarks`, `ChangedLookMarks`, `EchoMarks`, `RecallMarks`, `QuestionMarks`, `ReadMarks`, `SaidMarks`, `UsedMarks`, `WorkMarks`.
- **Diagram Engine (`lib/diagram/`):** Modes `simple` (`mindMap` balanced two-sided radial tree, `flow` layered DAG), `automaton` (BFS columns, DFA/NFA facts, minimization/determinization, self-loops), `tree` (bracket/BST/AVL/heap/array + commands + top-down layout), `graph` (force-directed + BFS/DFS/shortest-path/MST highlights), and `ink_diagram.dart` (pure-geometry circles, double rings, arrows, labels). Persisted in `note_ai` (`kind: 'diagram'`, group `diagram1.<id>`).
- **Palette (`lib/palette/swatch_formats.dart`):** Adobe Swatch Exchange (`parseAse` with CMYK/Lab -> ARGB) and GIMP palettes (`parseGpl` / `writeGpl`).
- **Stroke Replay (`lib/replay/replay_timeline.dart`):** Aligns stroke sequences to audio `anchorsMs` (or estimates timing from point count) with optional pause compression (`maxPauseMs = 2000`, `shortPauseMs = 300`).
- **Spelling (`lib/spelling/`, `lib/ink/ink_spelling.dart`):** `HunspellDictionary` + `SpellChecker` (20k cache) + 11 on-demand LibreOffice `DictionaryLanguage` packs (`en_US`, `en_GB`, `de_DE`, `fr_FR`, `es_ES`, `it_IT`, `nl_NL`, `pt_PT`, `pt_BR`, `pl_PL`, `ru_RU`) + Hermit Dave frequency ranking. `SpellService.load()` auto-re-downloads missing active dictionary files. Ink spelling aligns words proportionally to stroke boxes (yellow underline for reader-unsure words, wavy red for misspelled).

---

## See Also
- [05 — PDF Engine, `pdf_overlay`, Import & Export](05-pdf-overlay-import-export.md)
- [07 — Handwriting OCR, Math OCR, Algebra, Speech & Audio](07-ink-math-algebra-speech-audio.md)
- [11 — UI Shell & Platform Internals](11-ui-shell-and-platforms.md)
