# 05 — Multi-PDF Engine, `pdf_overlay`, Import, Export & Citations

This volume documents Notation's multi-PDF architecture, priority-scheduled PDFium rendering, direct PDF content editing, the pure-Dart `pdf_overlay` incremental merger, the closed-note export pipeline (vector brushes, pressure runs, invisible handwriting text, SVG/PNG/ORA/Markdown/HTML/DOCX/LaTeX), all importers, and the citations/bibliography engine.

**Key source locations:** `lib/pdf/`, `packages/notation_content/lib/data/note_pdfs.dart`, `pdf_overlay/`, `lib/export/`, `lib/import/`, `lib/citations/`, `lib/markdown/document_export.dart`, `lib/markdown/latex_export.dart`.

---

## 1. Multi-PDF Architecture & Direct Editing (`lib/pdf/`)

```mermaid
classDiagram
    class NotePdfs {
        +int maxFiles = 500
        +int maxLayoutPages = 10000
        +List~NotePdf~ files
        +List~PdfPageRef~ layout
        +adding(file, at) NotePdfs
        +removing(file) NotePdfs
        +replacing(file, by) NotePdfs
        +withLayout(next) NotePdfs
    }
    class NotePdfDocument {
        +List~PdfDocument~ docs
        +List~PdfPageRef~ layout
        +shownPageOf(from, destPage) int
        +outline() List
    }
    class NotePdfEditor {
        -Map~int, PdfContentEditor~ _editors
        -Set~int~ _touched
        +where(page) file_and_page
        +objects(page) List
        +setText(...)
        +formatText(...)
        +save(file) bytes
    }
    class PdfContentEditor {
        <<conditional FFI/Web/Stub>>
        +objects(pageIndex)
        +arrange(order, blank)
        +insertPdf(bytes, at)
        +save() bytes
    }
    class PdfEditSession {
        +objects(pageIndex)
        +setText(...)
        +formatText(...)
        +save() bytes
    }
    class PdfiumBackend {
        <<interface>>
    }
    class FfiPdfiumBackend
    class WebPdfiumBackend

    NotePdfs --> NotePdfDocument : composes
    NotePdfs --> NotePdfEditor : maps note page -> file page
    NotePdfEditor o-- PdfContentEditor : lazy per file
    PdfContentEditor --> PdfEditSession : worker isolate / WASM
    PdfEditSession --> PdfiumBackend
    PdfiumBackend <|.. FfiPdfiumBackend : package:pdfium_dart
    PdfiumBackend <|.. WebPdfiumBackend : pdfium_sync.js WASM
```

### Multi-PDF Table (`packages/notation_content/lib/data/note_pdfs.dart`)
- A note holds up to `500` PDF files (`NotePdf {name, path, sha256, pages}`) plus a `layout` table of up to `10,000` `PdfPageRef(file, page)` entries (`file == -1` represents a blank notebook page).
- Adding, removing, or reordering pages mutates **only `layout`** — unreferenced pages stay hidden inside their source PDFs without rewriting bytes.
- Stored in `notes.pdf_files` (first file mirrored in `pdf_name`/`pdf_path`/`pdf_sha256` for compatibility) and in `.notation` as `source.pdf` + `pdfs/<n>.pdf`.
- `NotePdfDocument` presents a unified `pages[n]` facade, maps internal PDF links within the same source file (`shownPageOf`), and merges outlines across all documents while omitting hidden pages.

### `PageJobs` Priority & Cancellation Scheduler (`lib/pdf/page_jobs.dart`)

```mermaid
stateDiagram-v2
    [*] --> Waiting : schedule(PageJob)
    Waiting --> Dropped : ranker() returns null\n(page out of reach)
    Waiting --> Held : hold() active & !urgent\n(retry 80ms)
    Held --> Waiting : timer fires
    Waiting --> Running : best rank & slot free\n(or beats running by >= 1.0)
    Running --> Cancelled : ranker() returns null\n(pdfrx checks token every ~8ms)
    Cancelled --> Dropped : PageJobDropped thrown
    Running --> Done : completes (kept even if cancelled late)
```

- `PageJobKind`: `picture`, `words`, `links`, `forms`, `sharp`, `zoomBox`, `thumb`.
- Re-ranked **at start time** (not submission time): visible pictures -> sharp zoomed patches -> visible words -> pages ahead -> pages behind.
- Up to **2 concurrent jobs** only if the best waiting job beats every running job by `_overtake = 1.0`.
- During flings (`> 2 pages/s`), no new jobs start so passed pages never block the destination page.
- **Page cache (`page_cache.dart`, `pdf_page_loader.dart`):** `pageCacheBudget = 208 MiB`, `pagesKeptAround = 3`; evicts farthest pages first (behind before ahead). `pagePixelWidth` rounds screen width to 256 px steps (`[512, 2400]`), capped at `pageWidth * dpi / 72` (`dpi` presets `[150, 200, 250, 300]`, default `250` on >= 6 GB RAM else `200`).
- **`_SharpPatch` region rendering:** Waits 150 ms after zoom/scroll settles, renders visible rect + 25% margin at `hiResPixelWidth` (`1.25x` steps, 64 px aligned, max `16384`), stores per page in `ValueNotifier<_SharpPatch?>` so only that tile repaints.
- **Isolate word extraction:** `readPdfText()` extracts compact `PdfRawWords` on pdfrx's isolate; `pdfWordsOf()` runs `loadStructuredText()` inside a separate Dart isolate using a mock `_RawTextPage` (no PDFium needed).
- **`PdfTextLayer` (`lib/pdf/pdf_text_layer.dart`):** One `LeafRenderObjectWidget` / `RenderBox` per page registering a single `PdfTextSelectable` inside `SelectionContainer`. Builds row-grouped reading order in `< 1 ms`, lays out zero `TextPainter`s, and paints only active selection rects.
- **Other `lib/pdf/` helpers:** `pdf_forms.dart` (`formKey`, `readPdfForms`), `pdf_links.dart` (`http`/`https`/`mailto` + internal links), `pdf_pages.dart` (`combinePdfFiles`, `arrangePdfFile`), `pdf_labels*.dart` (`FPDF_GetPageLabel`), `sheet_read.dart`/`question_split.dart`, `slide_read.dart`/`slide_match.dart`/`slide_replace.dart` (8× downsampled perceptual matching).

### Direct PDF Content Editing & `_fileHeads` Undo Tracking

```mermaid
sequenceDiagram
    participant U as "User (PDF Edit Mode)"
    participant C as "PdfEditController"
    participant E as "NotePdfEditor"
    participant S as "PdfEditSession (PDFium)"
    participant D as "Disk & UndoStack"

    U->>E: setText(page, line, newText)
    E->>S: Route to file = layout[page].file (pdfrx isolate / WASM)
    alt Single-part, <=0xFFFF, _fontCanShow & space has width
        S->>S: Edit in-place with original PDF font
    else Subset/missing glyphs or bold/italic change
        S->>S: Split unchanged prefix/suffix (keep PDF font)
        S->>S: Fallback new glyphs to stand-in TTF (Liberation / DejaVuSans via TtfCoverage cmap)
    end
    S-->>E: save() -> generateContent() -> bytes
    E->>D: Write new timestamped PDF file
    D->>C: _showTableFile(file, newFile, doc)
    Note over C: Update _fileHeads[old.path] = newFile (chains prior entries so older table undos find edited head)
    C->>D: Push UndoStep (oldPath, oldSha, newPath; cap 20)
```

- **FFI isolation (`pdf_content_editor_ffi.dart`):** PDFium is not thread-safe, so sessions stay in `_sessions` on **pdfrx's worker isolate**, invoked via `PdfrxEntryFunctions.instance.compute`.
- **`PdfEditSession` (`pdf_edit_session.dart`):** Skips invisible text (`FPDF_TEXTRENDERMODE_INVISIBLE`), merges same-line runs via union-find (preserving `charOwners`), absorbs thin horizontal paths into underlines/strikes, and uses `_res = 100` (0.01 pt) `pageToDevice`/`deviceToPage` transforms to handle `/Rotate` and `/CropBox`.
- **Stand-in fonts (`pdf_stand_in_fonts.dart`):** Bundled `LiberationSans`, `LiberationSerif`, `LiberationMono`, and `DejaVuSans` (symbols fallback, 4 styles each); `fitStandIn()` matches metrics within 4% and clamps `sizeFactor` to `[minFactor, 1.2]`.
- **PDF translation (`editor_reference_coordinator.dart`):** Translates lines per page with `NoteTranslator.translateLines()`, matches mutated lines back by `(text, center distance < 1.5)`, shrinks fonts down to `minFactor = 0.6`, and records reversible undo steps.

---

## 2. `pdf_overlay/` — Pure-Dart Zero-Rasterization Incremental Merger

Exported API (`pdf_overlay/lib/pdf_overlay.dart`): `mergeOverlay`, `readFormFields`, `PdfComment`, `PdfLinkAnnotation`, `PdfFormField`, `PdfFormKind`, `PdfFormMark`, `PdfFormWidget`, `UnsupportedPdfException`.

```mermaid
flowchart TD
    ORIG["Original PDF Bytes\n(preserved byte-for-byte)"] --> R["PdfReader\n%PDF- check, walk /Prev chain,\nclassic xref + hybrid /XRefStm + /XRef stream"]
    R --> CHK{"Encrypted (/Encrypt)\nor damaged?"}
    CHK -- Yes --> ERR["Throw UnsupportedPdfException\n(app falls back to rasterized PDF export)"]
    CHK -- No --> PT["Walk /Pages tree (cycle-safe)\nFold Resources, MediaBox, CropBox, Rotate"]
    OV["Vector Overlay PDF\n(from pw_widgets.Document)"] --> IMP["_import() recursively\nOverlay page -> /Subtype /Form XObject"]
    PT --> WRAP["Wrap /Contents with q ... Q\nAppend counter-rotated cm /UniOverlayN Do"]
    IMP --> WRAP
    FORM["AcroForm updates / flatten\n(Helvetica WinAnsi appearances)"] --> APP["Append new indirect objects\n+ new xref pointing /Prev to startxref"]
    CMT["Highlight + paired /Text + /Popup\n& restored /Link annotations"] --> APP
    WRAP --> APP
    APP --> OUT["Final Searchable Vector PDF"]
```

- **`parser.dart`:** ISO 32000-1 §7.3 tokenizer (names with `#XX`, nested literal strings, hex strings, dicts, streams using `/Length` or `endstream` scan).
- **`filters.dart`:** `FlateDecode`/`Fl` + PNG predictors (`Predictor >= 10`: None, Sub, Up, Average, Paeth). Rejects TIFF predictors `< 10` and unsupported filters.
- **`reader.dart`:** Strict parser — refuses to repair damaged PDFs. Lazily decodes `/ObjStm` object streams with cycle-safe caching. Rejects encrypted PDFs (`/Encrypt`).
- **`forms.dart`:** Walks `AcroForm/Fields` (depth limit 24), handles `Tx`, `Ch`, `Btn` (check/radio; skips push buttons/signatures), generates WinAnsi Helvetica appearance streams (`NeedAppearances: true` when non-WinAnsi chars appear), and flattens widgets into page Form XObjects when `flattenForms: true`.
- **`merger.dart`:** Keeps original PDF **byte-for-byte**, matching classic xref table vs xref stream format (`> 4 GiB` rejected in xref streams). Rotations (`0/90/180/270`) transform display coords back to unrotated page space via `_toPage()` and `/Matrix`.

---

## 3. Export Pipeline (`lib/export/`)

```mermaid
sequenceDiagram
    participant C as "Caller (UI / Automation / MCP / BulkExport)"
    participant S as "NoteExportService"
    participant SC as "ExportScene"
    participant Ink as "PdfInkText (<=60s budget)"
    participant B as "buildOverlayPage + pdf_brush"
    participant O as "pdf_overlay.mergeOverlay"

    C->>S: exportPdf(noteId) (refuses locked notes)
    S->>SC: scene() from loadNote (or open editor _exportScene)
    S->>Ink: Load cached ink_text + prefetch + read missing blocks
    Ink->>Ink: groupIntoLines + DP alignLines + plainText LaTeX
    S->>B: Render layers, rulings, images, highlights, brush outlines, pressure runs, markdown + math + citations
    B->>Ink: drawInkText() (PDF text mode 3 invisible, stretched Tz 0.2..5.0)
    alt Multi-PDF note
        S->>S: combinePdfFiles() + linksToRestore() + formsToWrite()
    end
    S->>O: mergeOverlay(original, overlay, comments, links, forms)
    alt UnsupportedPdfException
        S->>S: Fallback _exportPdfRasterized()
    end
    O-->>S: Final bytes -> atomic .part rename
```

- **Vector brushes (`pdf_brush.dart`):** Writes `Outline` pieces directly (`OutlinePolygon`, `OutlineOval` as 4 cubic Beziers, uniform `OutlineRibbon` as stroked path), rounded to `0.01 pt`. Cuts airbrush output from 17.6 MiB to 2.7 MiB and ~10× faster. Opaque pressure strokes split into constant-width runs whenever width shifts by `pressureWidthStep = 0.1 pt`; translucent strokes fill once as exact ribbon.
- **Invisible handwriting text (`pdf_ink_text.dart`):** Controlled by `pdf_handwriting_text` (default on). Uses built-in Helvetica (zero embedded font bloat; skips unrepresentable glyphs like Greek) in PDF text mode 3 (`invisible`), stretched `Tz` (`0.2..5.0`) across each word's proportional span. Excludes hidden layers and `InkLook`-replaced strokes.
- **Other export formats:**
  - **PNG (`image_export.dart`, `note_pictures.dart`):** Presets `web` (1000px), `screen` (1600px), `print` (300 dpi), `square` (1080×1080), `slide` (1920×1080), `tall` (1080×1920), capped at `16e6` pixels; supports single-layer and cropped `area` export.
  - **SVG (`svg_export.dart`):** Vector paths, Inkscape layer groups, `<defs>` gradients and alpha clip masks; rasterizes only soft/blur brushes, labels, images, and text boxes.
  - **OpenRaster `.ora` (`ora_export.dart`):** Nested `<stack>`/`<layer>` XML with `svg:*` blend ops, layer PNGs, `mergedimage.png`, thumbnail. (Clipped layers are not clipped in PDF or `.ora`.)
  - **Markdown (`note_markdown.dart`):** YAML frontmatter (tags + typed properties), reading-order export (`_sameRow = 24.0`), relative image packaging (`.md` or `.zip`).
  - **Standalone HTML (`note_publisher.dart`, `published_page.dart`):** Single self-contained file with strict CSP (`default-src 'none'; img-src data:; style-src 'unsafe-inline';`), stripped external images, base64 page PNGs, optional Nextcloud public link upload.
  - **DOCX / HTML / LaTeX (`lib/markdown/document_export.dart`, `latex_export.dart`):** Written-document exports with inline citations and bibliography.
  - **`BulkExporter` (`bulk_export.dart`):** Folder/library/selection export to `pdf`, `markdown`, `notation`, ZIP, or merged PDF.
  - **`MarkdownMirror` (`markdown_mirror.dart`):** One-way folder mirror tracked by `.notation-mirror.json` (`version: 1`, `{path, hash, updated, attachments}`). Attachments live under `attachments/<safe-note-id>/`; never touches untracked files; removes deleted/locked/trashed notes; guards paths against traversal; checkpoints every 25 notes atomically.
  - **Library backup & Anki:** `library_backup.dart`/`backup_seal.dart` (see [02-data-schema-and-storage.md](02-data-schema-and-storage.md)) and `anki_export.dart`/`anki_import.dart` (see [08-knowledge-graph-study-mastery.md](08-knowledge-graph-study-mastery.md)).

### Files handed to another app (`lib/export/shared_files.dart`)
What "Send to another app", the print preview and the crash report write is put under `shared_out/` in the app's cache, one folder for each note (`SharedFiles.file`).

- After the share sheet on a phone is done, the file is removed (`SharedFiles.shared`). On Android the receiving app reads the copy of `share_plus`.
- At each start, files older than an hour go (`sweep`), which covers desktop, where nothing tells that the file was read.
- When a locked note is put away, its folder is emptied, and on Android the plugin's copies with it (`forgetNote`).

Nothing outside `shared_out/` and `share_plus/` is deleted.

---

## 4. Import Pipeline (`lib/import/`, `lib/markdown/`)

- **Sources (`import_source.dart`, `path_index.dart`):** Directory or ZIP (`decodeZipLimited`, recurses into nested ZIPs up to depth 2 for split Notion exports, skips dotfiles/`__MACOSX`). `PathIndex` resolves relative, bare, suffix, and 32-hex Notion ID links.
- **Obsidian (`obsidian_import.dart`):** Frontmatter YAML tags + typed properties, strips `%%comments%%`, converts callouts, resolves `[[wiki]]`, `[[Note#Heading]]`, `[[Note#^block]]`, `![[embed]]`, `#tags`, multi-line `$$` math.
- **Notion (`notion_import.dart`):** Strips 32-hex IDs / `_all`, converts `<aside>`, `<details>`/`<summary>`, DB row properties, CSV tables -> Markdown tables linking rows.
- **PDFs & GoodNotes (`goodnotes_import.dart`):** `.goodnotes` archives are scanned entry-by-entry for `%PDF` magic in first 1024 bytes (proprietary GoodNotes ink is not parsed).
- **PowerPoint `.pptx` (`pptx_import.dart`, `pptx_convert.dart`):** Isolate PresentationML XML -> real-text PDF conversion (limits: 400 slides, 12 MB XML, 24 MB image, 1500 shapes, 600 MB ZIP). Handles theme color HSL transforms, EMU transforms, stand-in fonts, bullets, shapes, pictures, tables; replaces unsupported charts/diagrams/media with labeled grey boxes (`skipped`). Extracts speaker notes into the note's written document page (`documentPage = slides`).
- **Extension importers (`extension_import.dart`):** Ingests `ImportedNote` lists with incremental `sourceId -> noteId` mapping and link rewriting.
- **Document-level imports (`lib/markdown/document_import.dart`):** `docx`, `html`/`htm`, `md`/`markdown`, `txt`, `pdf` (text separated by `\pagebreak`).

---

## 5. Citations & Bibliography (`lib/citations/`)

- **Model (`source.dart`):** CSL-JSON-compatible `CitationSource` (`Person`, 7 `SourceType`s: `book`, `chapter`, `article`, `conference`, `thesis`, `report`, `webpage`, validated dates, DOI/URL/ISBN, `makeKey()` -> `<authorOrTitle><year>[a..z]`).
- **Storage (`citation_repository.dart`, `citation_service.dart`):** Synced via `SettingsRepository` (`cite:<key>`, `citation_style`, `citation_style_note:<id>`, `citation_style_folder:<id>`). Precedence: note -> nearest ancestor folder -> global. Deduplicates imports by DOI or `(title, year, first author)`. Exposed via `CitationScope` and `CitationStyleScope`.
- **Syntax & Resolution (`citation_document.dart`):** Pandoc-style bracket `[see @smith2020, p. 42; -@doe2019]` and narrative `@smith2020 [p. 4]`. Assigns numeric indices or `a`/`b` year suffixes (`_tellApart()`).
- **6 Built-in Styles (`citation_style.dart`):** Pure-Dart `ApaStyle` (`apa`), `MlaStyle` (`mla`), `ChicagoStyle` (`chicago`), `HarvardStyle` (`harvard`), `IeeeStyle` (`ieee`, numeric), `Iso690Style` (`iso690`). No external CSL XML engine.
- **Import / Export / Lookup:** `import.dart` auto-detects **BibTeX/BibLaTeX**, **RIS**, and **CSL-JSON**; `export.dart` writes all three; `lookup.dart` resolves DOIs via Crossref (`api.crossref.org/works/...`) and ISBN-10/13 (check-digit validated) via Open Library.
- **Rendering:** Parsed as `MdRun.cite` and `MdBlockType.bibliography`; rendered in live view, PDF export, DOCX/HTML/plain exports, and LaTeX export.

---

## See Also
- [04 — Canvas, Editors & Markdown](04-canvas-editors-and-markdown.md)
- [07 — Handwriting OCR, Math OCR, Algebra, Speech & Audio](07-ink-math-algebra-speech-audio.md)
- [10 — Automations, Extensions, MCP & Capture](10-automations-extensions-mcp-capture.md)
