# 07 — Handwriting OCR, Math OCR, Computer Algebra, Scan, Speech & Audio

This volume documents Notation's perception and symbolic computation engines: GLM-OCR handwriting recognition (including dictionary re-picking and on-device LoRA rank-16 training), ink clustering and caching, TexTeller 3.0 / Pix2Text-MFR formula recognition, the symbolic algebra engine and step-by-step checker, camera document scanning, Whisper speech-to-text, G.711 mu-law lecture recording with `audio_marks`, transcripts, and the pure-Dart `pure_audio` media decoder package.

**Key source locations:** `lib/ink/`, `lib/algebra/`, `lib/scan/`, `lib/speech/`, `lib/audio/`, `lib/transcript/`, `pure_audio/`.

---

## 1. Handwriting Recognition & On-Device LoRA Training (`lib/ink/`)

```mermaid
flowchart TD
    S["DrawingStroke list\n(opaque & Brushes.writes)"] --> C["clusterStrokes() / groupIntoLines()\nInkCluster.keyOf (float32, translation-invariant)"]
    C --> R["renderInkForGlmOcr()\npen=0.045*h, rows=6|8|10, 3D M-RoPE"]
    R --> V["GLM-OCR Vision Encoder (WarmSession)\nvision.onnx (430MB int8) | vision-web.onnx (261MB 4-bit)\nvision-gpu.onnx (870MB fp16 / 5-part QNN)"]
    V --> D["GLM-OCR Text Decoder (KV Cache)\ntext.onnx or text-lora.onnx (297MB)"]
    EMB["embeddings.bin\n(lazy row-by-row int8 reader)"] --> D
    P["GlmPromptKind\nplain | p-de | p-en"] --> D
    D --> TP["TokenPicker\n(pick_token.onnx / pick_token_glm_bias.onnx)"]
    TP --> RP{"Unsure token\n(< unsureLimit) & dict?"}
    RP -- Yes --> DR["GlmRepick (KV-cache rollback)\n<=8 candidates, log_prob_of.onnx"]
    RP -- No --> OUT["GlmReading (tokens, confidence, logProbs)"]
    DR --> OUT

    COR["User Corrections\n(ink_text corrected=1, !synthetic)"] --> PREP["GlmExamplePreparer\ncache vision features (.f32)"]
    PREP --> TR["GlmAdapterTrainer (8 GB RAM gate, charging)\ntrain_step.onnx (586MB 4-bit fwd+bwd)\n192 LoRA rank-16 matrices (7.47M params, ~30MB)"]
    TR --> ADAM["Pure-Dart GlmAdam\nlr=1e-4, accum=4, passes=4, ckpt every 8"]
    ADAM --> AB["adapter.bin (GLMLORA1)\n-> glm.adapterChanged()"]
```

- **Reader facade (`handwriting_service.dart`):** Defaults to `GlmOcrService`; optional legacy `PaddleVlService` (PaddleOCR-VL 1.5, ~900 MB, 31.5% CER vs GLM-OCR's 10.8% CER). `limitFor(uncertainty)` maps `[0,1]` slider (`0.5` default) to token log-prob threshold `[-1.5, -0.17]` (default `-0.5`).
- **GLM-OCR architecture (`glm_ocr.dart`, `glm_ocr_service.dart`, `onnx_glm_ocr.dart`):** Patch 14, merge 2, hidden 1536, 16 layers, 8 KV heads, headDim 128, vocab 59,392. Language prompt hints (`GlmPromptKind`): `plain` (`Text Recognition:`), `german` (`p-de`), `english` (`p-en`). **Previous-line context is intentionally NOT used** (benchmarked worse on ScaDS.AI German: 8.9% -> 11.7% / 14.5% CER).
- **Vision qualities (`GlmQuality`):** `standard(10)`, `quick(8)`, `light(6)` patch rows. Supports `glmPaddedWidths` and `glmCoreMlWidths = [32, 64, 128]`. Idle keep-open: `2 min` (`15s` web); immediately released on memory pressure unless `compiling != null`.
- **Dictionary re-picking (`glm_repick.dart`, on by default):** Rolls back immutable KV state when a cleanly ended word has a token below `unsureBelow`, scores up to 8 edit-distance candidates via `glmScoreWord`, prunes early at `base - 1.0`.
- **Word bias (`glm_word_bias.dart`, off by default):** Hurt CER slightly (`11.7% -> 11.8%`).
- **On-device LoRA (`glm_adapter.dart`, `glm_adapter_trainer.dart`, `adapter_auto_training.dart`):** `adapter.bin` (`GLMLORA1`, 192 matrices = 16 layers × 6 modules × A/B, rank 16, 7,471,104 floats). Checkpointed (`GLMCKPT1`) every 8 steps; requires `>= 7000 MB` RAM and charging. `AdapterAutoTraining` checks every 3 min (`defaultNewLines = 30`, `startIdle = 2 min`). Benchmark: 68 mixed lines drop `10.8% -> 7.2%` CER (22 -> 33 exact).
- **`readerTag()`:** `glm`, `glm+lora<steps>-<msBase36>`, plus `/p-de` or `/p-en`. `waitForPrompt()` holds launch reads until spell dictionaries load to prevent false cache invalidation.

---

## 2. Clustering, Caching, Background Reading & Math OCR

```mermaid
sequenceDiagram
    participant E as "Open Editor / Background"
    participant NIR as "NoteInkReader / InkPrefetcher"
    participant DB as "SQLite (ink_text / ink_reads)"
    participant OCR as "GlmOcrService"
    participant MATH as "MathService (TexTeller 3.0)"
    participant ALG as "algebra/checker.dart"

    E->>NIR: restore() (holding = true)
    NIR->>DB: Load saved ink_text, ink_reads, corrected keys
    DB-->>NIR: Hydrated cache (prevents re-reading)
    NIR->>NIR: Release hold -> idle 2500ms
    NIR->>NIR: clusterStrokes() -> InkCluster.keyOf()
    NIR->>OCR: Burst <=12 text blocks (4 if rows=true)
    OCR-->>NIR: Text + unsure words
    NIR->>MATH: Read math-looking clusters (448x448, thin pen 0.02)
    opt Sequence logProb < SecondLook threshold (-0.8)
        MATH->>MATH: Re-read with otherPens = [0.7, 1.4], keep max logProb
    end
    MATH-->>NIR: LaTeX (decodeRaw)
    NIR->>DB: Debounced save (2s) -> ink_text & ink_reads
    E->>ALG: checkLines(rows) -> Verdict + Reason + Hint
```

- **`InkCluster.keyOf` (`ink_clusters.dart`):** Translation-invariant hash rounding coordinates through a 1-element `Float32List` so live 64-bit strokes match reloaded 32-bit DB strokes exactly. Output: `'<count>-<hex>'`.
- **`clusterStrokes()`:** Strips underlines, union-finds by letter-size-adaptive gaps, preserves matrices, splits oversized clusters (`> 120` strokes or `> 350.0` tall) via `groupIntoLines` or `rowsOf`.
- **`ink_text` vs `ink_reads`:** Block/row text lives in `ink_text` (indexed for search, PDF invisible text, and ink spelling); formulas and non-block lasso conversions live in `ink_reads`. Nothing is cached for locked notes.
- **`InkIndexer` (`lib/search/ink_indexer.dart`):** Indexes closed notes sequentially (text first, then math) when `index_handwriting != '0'`.
- **`MathService` (`math_service.dart`):**
  - **TexTeller 3.0 (default, Apache-2.0, ~320 MB):** `encoder.onnx` (88 MB dynamic int8, unchanged on Hugging Face) / `encoder-gpu.onnx` (172 MB fp16) / `encoder-fp32.onnx` (344 MB) + `decoder.onnx` (229 MB int8, 12 layers, 16 heads). Only when `onnxReportedAccelerator() == OrtProvider.CUDA`, `onnxPrepareForCuda()` (`lib/llm/onnx_cuda_quant.dart`) caches an automatic rewrite of `encoder.onnx` into `com.microsoft::MatMulNBits` + `DequantizeLinear` + `Conv` under `<appCache>/cuda_nb8/` (57.2 ms / 52.8x, 99.7% CUDA, 0 `Memcpy` nodes); CPU and all other runtimes continue using the original published file untouched. **Thin-pen rendering (`renderInkForTexTeller`, `0.02` of letter height)** lifts MathWriting exact accuracy from 25% (thick pen 0.16) to **74.1%** (76% ideal). Uses `MathVocab.decodeRaw()` (NOT `tidyLatex`) so `\partial u` stays valid. Two-stage idle teardown on chip-compiled accelerators (decoder closes at `keepOpen`, encoder stays `_chipKeep = 45s`).
  - **Pix2Text-MFR (fallback, MIT, ~120 MB):** 384×384 stretched RGB, no KV cache, uses `tidyLatex()`, 12.5% exact on MathWriting.
- **`SecondLook`:** `off`, `rarely(-1.5)`, `normal(-0.8)`, `often(-0.3)` — re-reads with pens `[0.7, 1.4]` (+2.0 pts on valid set).

---

## 3. Computer Algebra & Step-by-Step Solution Checker (`lib/algebra/`)

```mermaid
classDiagram
    class Expr {
        <<sealed>>
        +evaluate(vars) double
        +freeVariables() Set
    }
    class Num { +double v }
    class Sym { +string name +bool constant }
    class Add { +List~Expr~ terms }
    class Mul { +List~Expr~ factors }
    class Pow { +Expr base +Expr exp }
    class Fn { +string name +Expr arg }
    class Series { +bool sum +string variable +Expr from +Expr to +Expr body }
    class Call { +string name +List~Expr~ args }
    class Checker {
        +checkLines(lines) List~LineCheck~
        +relations (checker_relations.dart)
        +matrix (checker_matrix.dart)
        +logic (checker_logic.dart)
        +units (checker_units.dart)
        +chemistry (chemistry.dart)
    }
    class MathHelp {
        +explanation() string
        +hint(level 1..3) string
        +correctedLine() string
        +aiPrompt() string
    }

    Expr <|-- Num
    Expr <|-- Sym
    Expr <|-- Add
    Expr <|-- Mul
    Expr <|-- Pow
    Expr <|-- Fn
    Expr <|-- Series
    Expr <|-- Call
    Checker ..> Expr : symbolic + numeric probe
    MathHelp ..> Checker : verifies corrected line
```

- **Parser (`latex_parser.dart`):** Normalizes Unicode symbols, mixed numbers, German decimal commas, statistical brackets (`\E`, `\Var`, `\Cov`, `\P`, `\Pc`), and `\bar{x}` sample means.
- **Statistics (`statistics.dart`):** Evaluates probability/expectation/variance expressions across **3 deterministic synthetic spaces** (general, independent, mutually exclusive) requiring unanimity.
- **Calculus & Solver (`calculus.dart`, `equation_solver.dart`, `calculator.dart`):** Symbolic differentiation, polynomial/parts/exp·trig/depth-1 u-substitution integration, exact linear/quadratic solver, outward bisection scan `[-1000, 1000]` (up to 6 roots).
- **Step Checker (`checker.dart` + 4 `part` files):** Verdicts `right`, `rounded`, `wrong`, `widened`, `lost`. Checks:
  - Own lines: arithmetic, identities (7 fixed + 40 random numeric points), derivatives, indefinite/definite/improper integrals (Simpson's rule), one/two-sided limits.
  - Step transitions: leading `=`, proportional equations, root-set comparison (detects lost/extra solutions), multi-variable substitution.
  - Extensions: inequalities/chains (`checker_relations.dart`), matrices (`MExpr`, shape/singularity), propositional logic (exhaustive truth tables up to 10 vars / 1024 rows) & congruences (`checker_logic.dart`), SI dimensional homogeneity (`checker_units.dart`), opt-in exact rational chemistry balancing (`chemistry.dart`, gated by `chemistryChecking`).
- **Hints (`math_hint.dart`):** Detects `SpotKind` (`sign`, `number`, `termsLost`, `factorLost`, `power`, etc.), generates 3-level progressive hints, and verifies the suggested correction via `checkLines`.
- **Lab Data (`uncertain.dart`, `fit.dart`, `data_plot.dart`, `plot.dart`):** `Uncertain` tracks partial derivatives per measurement so correlated terms cancel (`x - x = 0 ± 0`); QR linear least squares + Levenberg-Marquardt nonlinear curve fitting (`line`, `polynomial <= 5`, `exponential`, `power`) with `R²` and reduced chi-squared; `dataplot` fenced blocks link tables to plots.

---

## 4. Camera & Paper Scan (`lib/scan/`)

- **`doc_scan.dart` (pure Dart `package:image`):** Downscales to 200 px -> grayscale -> **Otsu threshold** -> largest 4-connected bright component (>=12%) -> 4 diagonal extreme corners -> 8×8 projective homography (`Gaussian elimination`) -> bilinear inverse warp (`maxSide = 2400`). Filters: `original`, `clean` (shadow removal via blurred local-max background division), `blackWhite`.
- **`ocr_service.dart` & `ocr_geometry.dart`:** PaddleOCR DB text detector (`side = 960`, unclip `1.5`) + CRNN/CTC line reader (`height = 48`, max width `2400`). 6 on-demand language packs (`latin`, `eslav`, `greek`, `korean`, `thai`, `chinese`, 8–84 MB) from `monkt/paddleocr-onnx`, geometry pre/post-processing run off-UI via `runApart`.

---

## 5. Speech, Audio, Transcripts & `pure_audio/`

```mermaid
sequenceDiagram
    participant MIC as "MicRecorder (16kHz PCM)"
    participant LR as "LectureRecorder"
    participant WAV as "SpeechWavWriter (8kHz mu-law)"
    participant FILE as "Media File (MP4/MKV/Ogg/FLAC/WAV)"
    participant ISO as "pure_audio Isolate (openMediaPcm)"
    participant WH as "Whisper ONNX (SpeechToText)"
    participant TR as "RecordingTranscript + saidAround"

    alt Live recording while writing
        MIC->>LR: Float32 chunks (2s flush)
        LR->>WAV: Downsample -> G.711 mu-law (~29 MB/hr)
        LR->>TR: Record SoundMark(elementId, page, offsetMs)
    else Imported video/audio or saved recording
        FILE->>ISO: MemoryByteSource / 256KB cached _FileSource
        Note over ISO: Credit backpressure (_creditsAhead=4), TransferableTypedData zero-copy
        ISO->>ISO: Demux (MP4/MKV/Ogg/WAV/FLAC) -> Decode (AAC/MP3/Opus/Vorbis) -> mono16k
    end
    WAV->>WH: Queue transcription (idle/charging/no open note)
    ISO->>WH: Stream 16kHz mono PCM
    WH->>WH: logMelSpectrogram (16kHz, 30s, 80 mels, prime-factor FFT)
    WH->>WH: Encoder (WarmSession) -> KV decoder + timestamp tokens
    WH-->>TR: HeardSegment[] (separate from user Correction[])
    TR->>TR: saidAround(elementIds, +-30s) links ink to speech
```

- **Whisper (`lib/speech/`):** `base` (83+54 MB) and `tiny` (33+31 MB, recommended `< 2500 MB` RAM). Auto-detects 99 languages, truncates 1–4 token loops, keeps loaded `3 min`, buffers ~90s split at quiet (`loudness < 0.004`). `logMelSpectrogram` runs directly inside `OnnxWhisper._decode` (no separate mel isolate; isolation is used for `openMediaPcm` media decoding).
- **TTS & playback (`read_aloud.dart`, `speakable_text.dart`, `sound_player.dart`):** `flutter_tts` on Android/iOS/macOS/Windows; `spd-say`/`espeak-ng`/`espeak` on Linux; `just_audio` (Android/iOS/macOS/web) or `ffplay`/`paplay`/`aplay`/PowerShell (Linux/Windows).
- **Audio marks (`sound_marks.dart` in `packages/notation_content/`):** `SoundMark(elementId, page, offsetMs)` and `SoundTimeline` (`span = 3s`, `hold = 30s`, `lead = 2s`). Stored in `note_audio` + `audio_marks`, synced independently via `AudioSync`.
- **Transcripts (`lib/models/recording_transcript.dart`, `lib/transcript/`):** `RecordingTranscript` (`<sound>.transcript.json`, caps 8 MB / 200k lines) separates machine `HeardSegment`s from user `Correction`s. `parseCaptions` handles WebVTT, SRT, YouTube `json3`, XML.
- **`pure_audio/` package:** Zero native code, zero ffmpeg, hardened via `GuardedByteSource` (768 kHz / 64 ch caps, 128 MB `maxPieceBytes` for one piece of a file, 24 h `maxAudioSeconds` in `mono16k`; the transcript import reads at most 512 MB into memory). No platform decoder is used, see [decision 0012](../decisions/0012-no-platform-audio-decoders.md).
  - Demuxers: MP4/M4A/MOV (incl. fragmented), Matroska/WebM/MKA, Ogg, WAV (PCM/float/A-law/mu-law), FLAC.
  - Codecs: AAC-LC, MP3 (MPEG-1/2/2.5 Layer III), Opus (full CELT/SILK/hybrid port of libopus 1.5.2), Vorbis I floor 1.
  - Used by `transcribe_media.dart`, `recording_transcriber.dart`, `media_decode_{io,web}.dart`, `media_source_{io,web}.dart`, `screens/transcript_import.dart`.

---

## See Also
- [06 — On-Device AI, ONNX Runtime, Hybrid RAG & Agents](06-ai-llm-rag-and-agents.md)
- [09 — Device Sync, Collaboration, Cloud & Calendar](09-sync-collab-cloud-calendar.md)
- [docs/benchmarks.md](../benchmarks.md)
