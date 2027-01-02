# 06 — On-Device AI, ONNX Runtime, Hybrid RAG, Agents & Web Search

This volume documents Notation's AI stack end-to-end: the vendored `flutter_onnxruntime` plugin, hardware execution providers and Linux GPU runtime packs, `WarmSession` / `AcceleratorPlans`, bundled token-picking ONNX graphs, Qwen local inference, sentence embeddings, `ModelMemoryCoordinator`, cloud OpenAI-compatible providers, single-stage hybrid RAG with citation verification, Agent Mode (and its web-taint security rule), `ReadingAgent`, `NoteAi`, and `lib/web_search/`.

**Key source locations:** `packages/flutter_onnxruntime/`, `lib/llm/`, `lib/ai/` (incl. `command_catalog.dart`), `lib/web_search/`, `assets/onnx/`, `assets/diagnostics/accelerator_check.onnx`.

---

## 1. AI Providers, ONNX Sessions & Memory Coordinator

```mermaid
classDiagram
    class TextModelProvider {
        <<interface>>
        +ProviderState state
        +complete(AiPrompt, AiCancel)
    }
    class ToolCalling {
        <<mixin>>
        +completeWithTools(...)
    }
    class VisionCapable {
        <<mixin>>
        +bool supportsImages
    }
    class OffDevice {
        <<mixin>>
        +bool sendsOffDevice
        +string destination
    }
    class OnnxChatProvider {
        +Duration keepLoaded = 30s
        +int contextChars
        +OnnxQwen _model
    }
    class OpenAiProvider {
        +List~OpenAiProfile~ profiles
        +KeystoreSecretStore keys
        +postJson(...)
    }
    class AiService {
        +List~TextModelProvider~ providers
        +AiInputSize inputSize
        +condense(...)
        +completeWhole(...)
    }
    class ModelMemoryCoordinator {
        +float budgetShare = 0.7
        +evict largest idle first
    }
    class ModelFilesService {
        <<abstract>>
        +HandwritingStatus status
        +fetchFile(...)
        +SHA-256 verification
    }
    class WarmSession {
        +run(...)
        +prepare(...)
        +close()
    }
    class CausalLm {
        <<interface>>
        +generate(...)
        +close()
    }
    class OnnxQwen {
        +KV + linear-attention cache
        +shared prefix cache
        +48-token slicing
    }

    TextModelProvider <|.. OnnxChatProvider
    TextModelProvider <|.. OpenAiProvider
    ToolCalling <|.. OpenAiProvider
    VisionCapable <|.. OpenAiProvider
    OffDevice <|.. OpenAiProvider
    ModelFilesService <|-- OnnxChatProvider
    ModelFilesService <|-- LlmService
    ModelFilesService <|-- EmbeddingService
    ModelFilesService <|-- GlmOcrService
    ModelFilesService <|-- MathService
    ModelFilesService <|-- SpeechToText
    ModelFilesService <|-- OcrService
    ModelFilesService <|-- SubjectService
    AiService o-- TextModelProvider
    ModelMemoryCoordinator o-- ModelFilesService : coordinates 7 models
    OnnxChatProvider *-- OnnxQwen
    CausalLm <|.. OnnxQwen
    GlmOcrService ..> WarmSession
    MathService ..> WarmSession
    SpeechToText ..> WarmSession
```

---

## 2. Vendored `packages/flutter_onnxruntime/` & Execution Providers

Notation overrides `flutter_onnxruntime` (base v1.9.0) via `pubspec.yaml`. The full list of changes against upstream is in [`PATCHES.md`](../../packages/flutter_onnxruntime/PATCHES.md); the main ones:
1. **ORT 1.28.0 downloads:** Linux and Windows CMake (x64 and arm64) and the Flathub manifest fetch Microsoft's GitHub release, pinned by SHA-256; iOS and macOS use the `masicai` SPM fork `1.28.1`.
2. **Android arm64 QNN split:** Uses `com.microsoft.onnxruntime:onnxruntime-android-qnn:1.28.0` on `android-arm64`, standard `onnxruntime-android:1.28.0` elsewhere.
3. **Dynamic runtime packs (`linux/src/ort_runtime.cc`, `windows/src/ort_runtime.cc`):** Linux `dlopen()`s a user-installed `libonnxruntime.so` (`~/.config/flutter_onnxruntime/library` or `FLUTTER_ONNXRUNTIME_LIBRARY`) and Windows `LoadLibraryExW()`s a user-installed `onnxruntime.dll` + sibling `DirectML.dll` (`%LOCALAPPDATA%\flutter_onnxruntime\library` or `FLUTTER_ONNXRUNTIME_LIBRARY`). Both negotiate OrtApi `>= 22`, set `ORT_DISABLE_TELEMETRY=1`, and expose `getRuntimeInfo` / `chooseRuntime`. Windows appends DirectML via `OrtSessionOptionsAppendExecutionProvider_DML` (falling back to generic `"DML"`) with `DisableMemPattern()` and `ORT_SEQUENTIAL`. Linux leaks `Ort::Env` on exit when a pack is active to prevent HIP/CUDA teardown segfaults.
4. **Linux `ScopedCLocale` (`session_manager.cc`):** Forces `LC_NUMERIC="C"` during `Ort::Env` / `Ort::Session` creation so comma-decimal locales (`de_DE`, `fr_FR`) never parse operator constants as `0`.
5. **Linux multi-worker threading (`worker.h`):** Dedicated `normal_worker`, `low_worker` (nice 19), and per-session `own_workers` (`ownThread`) so multi-minute MIGraphX compiles never starve other models.
6. **Extended `OrtSessionOptions`:** Adds `lowPriority`, `ownThread`, `providerOptions`, `logSeverityLevel`, `profile` + `endProfiling()` (Android, Linux), `freeDimensions`, and global `OrtSession.onRun` callback.

*(Both `_ortValues` and `sessionId` in `flutter_onnxruntime_web_plugin.dart` use monotonic counters to prevent same-millisecond collisions.)*

### Platform Execution Provider Priority (`lib/llm/onnx_session.dart`)
| Platform | Provider Order | Key Notes |
| --- | --- | --- |
| **Web** | `WEB_GPU`, `CPU` (fallback `WEB_ASSEMBLY`) | `int64Value()` uses `createOrtValue('int64', ...)` (no `Int64List` on web). |
| **iOS / macOS** | `CORE_ML`, `CPU` | MLProgram, `MLComputeUnits: ALL`, cached in `cache/coreml/...`. `coreMlDropConvertedWeights()` removes duplicate `model/Data` once `compiled_model.mlmodelc` exists (1.6 GB -> 0.8 GB). |
| **Android** | `QNN`, `NNAPI`, `CPU` | QNN probes `htp` (NPU, fp16) then `gpu` using `assets/diagnostics/accelerator_check.onnx`. Caches contexts in `<modelDir>/qnn_cache/`. `onnxCompileLimit = 90s`, runtime profiling populates `onnxSplits`. |
| **Linux** | `CUDA`, `MIGRAPHX`, `OPEN_VINO`, `CPU` | Only providers present in the downloaded runtime pack (`lib/llm/onnx_runtime_packs.dart`: `cuda13`, `cuda12`, `migraphx` ROCm 7.1, `openvino`). Bundled ORT is CPU-only. |
| **Windows** | `DIRECT_ML`, `CPU` | Enabled via a DirectML runtime pack (`onnxruntime.dll` + `DirectML.dll`, built by `tool/gpu_runtime/make_pack_windows.ps1`). Bundled ORT is CPU-only. |
| **Other** | `[]` (CPU-only) | `ROCM`, `XNNPACK` exist in enum but are not requested. |

- **Settings (`onnx_acceleration_setting.dart`):** `onnx_acceleration` (`'cpu'` disables globally), `onnx_pad_fixed_sizes` (forced on for MIGraphX).
- **FP16 gating & CUDA int8 rewrite:** `onnxFp16Files = {'encoder-gpu.onnx', 'vision-gpu.onnx'}`. `onnxTakesOnlyFp16Files()` is true for `MIGRAPHX` and `CORE_ML`; `onnxPrefersFp16Files()` adds `CUDA`. Only when `onnxReportedAccelerator() == OrtProvider.CUDA` and opening a non-fp16 model, `onnxPrepareForCuda()` (`lib/llm/onnx_cuda_quant.dart`) caches an automatic protobuf rewrite of legacy dynamic-int8 `MatMulInteger`/`ConvInteger` graphs into `com.microsoft::MatMulNBits` (8-bit) + `DequantizeLinear` + `Conv` under `<appCache>/cuda_nb8/` (no-op for `MatMulNBits`, fp16, or fp32 models; CPU fallback and all other runtimes always load the original file untouched).
- **Refusal cooldown:** `_refused` caches failures for `onnxRefusalCooldown = 10 min`. `_tooSlow` remembers timed-out NNAPI/QNN models until restart.
- **Accelerator probe:** `assets/diagnostics/accelerator_check.onnx` (2 convs on `[1, 8, 32, 32]` sine input, tolerance `1e-3`).
- **`device_setup.dart`:** `DeviceStep` + `adviseDevice(DeviceFacts)` drives the Settings "This device" card.

### `ModelFilesService` Download & `WarmSession` State Machine

```mermaid
stateDiagram-v2
    [*] --> NotInstalled
    NotInstalled --> Downloading : fetch / downloadToFile
    Downloading --> Verifying : .part complete
    Verifying --> Installed : SHA-256 matches model_pins_data.dart -> atomic rename
    Verifying --> NotInstalled : Hash mismatch -> delete .part
    Downloading --> NotInstalled : Error -> delete .part

    state Installed {
        [*] --> Cold
        Cold --> Preparing : MIGraphX prepare() only\n(never compiles during live read)
        Preparing --> ReadyPlan : verified run + *.mxr + ready marker
        Cold --> Compiling : CoreML (8s grace -> CPU) /\nQNN (waitForPlan: true, no CPU copy)
        Compiling --> Active : Session open
        ReadyPlan --> Active : maxOpen=2 LRU (evict + malloc_trim)
        Active --> Cold : Idle timer / MemoryPressure (unless compiling != null)
    }
```

- **`AcceleratorPlans` (`accelerator_plans.dart`):** Isolates MIGraphX plans per model+size at `$XDG_CACHE_HOME/flutter_onnxruntime/migraphx/plans/<basename>-<bytes>-<mtime>/<size>/` with atomic `ready` marker (guards against ORT 1.23 loading wrong-shape `-0` plans).
- **`WarmSession` (`warm_session.dart`):** Supports per-size MIGraphX (`maxOpen = 2` + `trimHeap()` via glibc `malloc_trim`), single-session `OneSizeAtATime` (CoreML/QNN `freeDimensions`), and split-part execution (`WarmEngine.parts`, e.g. GLM-OCR 5-part vision on Android QNN with per-part CPU fallback). Set `NOTATION_CHECK_ACCELERATOR=1` to diff GPU output vs CPU.
- **Bundled Token-Picking ONNX Graphs (`lib/llm/token_picker.dart`, `assets/onnx/`):** Run on 1 CPU thread using FNV-1a-hashed temp asset copies:
  - `pick_token.onnx` — in-ORT argmax + logProb (saves ~7.5 ms/token by avoiding copying 59,392 logits to Dart).
  - `pick_token_glm_bias.onnx` — applies word-list bias + end-of-word boost, returning unbiased logProb.
  - `log_prob_of.onnx` — logProb for a candidate token (used by `GlmRepick`).

---

## 3. Local LLMs, Embeddings, Memory & Pinning (`lib/llm/`)

- **`OnnxQwen` (`onnx_qwen.dart`):** Always runs on CPU (`accelerate: false`, `useArena: false`, `threads = clamp(cores ~/ 2, 2, 8)`). Auto-discovers `past_*` inputs to support both standard KV caches (Qwen2.5/3) and Qwen3.5 hybrid linear-attention states (`past_conv.*`). Supports split `embed_tokens_q4.onnx` with 3-row M-RoPE `position_ids` (`[3, 1, T]`), feeds prompts in 48-token slices with 8 ms `_breathe()` yields, caches shared system prefixes, and uses Dart `_argmax()` with optional repetition penalty.
- **10 `ChatModelSpec`s (`chat_models.dart`, smallest first):** `qwen3.5-0.8b` (526+18 MB), `qwen2.5-0.5b` (786+7 MB), `qwen3-0.6b` (919+9 MB), `qwen2.5-1.5b` (1787+7 MB), `qwen3.5-2b` (1536+20 MB, embedFile), `qwen3-1.7b` (2147+9 MB), `qwen3.5-4b` (3109+20 MB, embedFile), `qwen3-4b-2507` (3962+9 MB, no thinking), `qwen3-8b` (6077+11 MB), `qwen3-14b` (9982+11 MB). Web caps at `<= 1000 MB`. `contextChars`: `3500` (<1 GB), `6000` (<2.5 GB), `10000` (>=2.5 GB).
- **`LlmService` (`llm_service.dart`):** Dedicated Qwen3-0.6B (`model_int8.onnx`) for `shortTitle()` with `acceptTitle()` anti-hallucination word/date check (`keepLoaded = 30s`). Accepts an optional `fallbackTitle` callback wired in `lib/bootstrap/modules/ai_module.dart` to reuse the local `OnnxChatProvider` when the dedicated title model is not installed (still validated with `acceptTitle()`).
- **`EmbeddingService` (`embedding_service.dart`):** 384-dim L2-normalized mean-pooled embeddings, always on CPU (4 threads, `keepLoaded = 60s`, `memoryFactor = 2.0`): `multilingual-minilm` (118+17 MB, default, Unigram tokenizer) or `minilm-l6` (23+1 MB, WordPiece tokenizer).
- **`ModelMemoryCoordinator` (`model_memory.dart` + `lib/ai/device_memory.dart`) & `ModelRegistry` (`model_registry.dart`):** Coordinates 7 models within `0.7 * usableRamMb()`, evicting largest idle model first. `ModelRegistry` (`AiServices.models`) catalogs those 7 downloadable models with installation status, disk footprint (`totalDiskBytes()`), memory estimates, and isolated `unloadAll()`. Android usable RAM = `min(total*0.6, max(largeClassMb, total*0.4))` via `MethodChannel('notation/device')`; iOS = `0.7 * total` (with `increased-memory-limit` entitlement).
- **Pinned downloads (`model_pins.dart`, `model_pins_data.dart`):** Rewrites Hugging Face `resolve/main` URLs for **18 repos** to pinned commit SHAs and enforces exact SHA-256 checksums.

---

## 4. `AiService`, Cloud Providers, Hybrid RAG & Citation Verification (`lib/ai/`)

- **`OpenAiProvider` (`openai_provider.dart`):** Multi-profile OpenAI-compatible client. `https` allowed anywhere; `http` **only** on loopback (`localhost`, `127.0.0.1`, `::1`). API keys live in `KeystoreSecretStore` (`ai_openai_key` / `ai_openai_key_$id`). Supports SSE streaming, tool calling, vision (`_noVision` cache), pacing, and 429 retries (3 retries, max 90s).
- **`AiService` (`ai_service.dart`):** Manages `AiInputSize` (`compact: 0.25`, `balanced: 0.5` capped 120k off-device, `full: 1.0`), 47 user-editable `AiTask`s across 5 groups (`assistant`, `selection`, `study`, `notes`, `creative`), recursive `condense()` (up to 8 parts, 3 rounds), `_shrinking()` on 413/TPM/context errors, and `completeWhole()`.
- **`AiCancel`:** Hierarchical cancellation with `cutOff` detection. `AiSwitch` (`ai_enabled`) globally unloads local AI models when off.

### Single-Stage Hybrid RAG & Citation Verification

```mermaid
sequenceDiagram
    participant U as "User Question"
    participant RG as "retrieval_gate.dart"
    participant NK as "NoteKnowledge (Isolate)"
    participant LLM as "Active Provider"
    participant CV as "citations.dart (checkAnswer)"

    U->>RG: retrievalNeed() -> none | focused | broad
    alt focused or broad
        RG->>NK: rewriteQuery() / comparedSides()
        NK->>NK: Exclude lock_mode != 0 & trashed notes
        NK->>NK: BM25 over hashed words + cosine by 8 bits, then exact for the best
        NK->>NK: Reciprocal Rank Fusion (_rrfK = 60, top 100 each)
        Note over NK: Passages without vectors scaled 2x; rare-term top-3 bypass weak-fit pruning; citation-link boost (+1.0 score / +0.5 rank)
        NK-->>LLM: Top passages labeled [Page 3] or [Title - Page 3]
    end
    LLM-->>CV: Raw answer with inline citations
    CV->>CV: Parse citations (skip code/math via replaceInProse)
    CV->>CV: Flag unknown/fabricated citations
    CV->>CV: Check word overlap (>=20% or cosine >=0.5) & numbers
    CV->>CV: Extract 6-word quote + handwriting flag + better passage if wrong page
    CV-->>U: Verified answer with [¹](cite:1) links
```

*(Note: RAG does **not** use SQLite FTS5 — it runs its own BM25 + vector cosine + RRF, in `runApart()` when large. For the assistant, a question about how things are connected also follows the relations of the kept concepts, as a third order beside words and vectors: `_connected`, setting `assistant_follow_concepts` (`conceptBoostSetting`, on unless `0`, `ConceptBoostSwitch` in the settings). The search, the place finder and extensions ask without it (`connect: false`).)*

**What is held for a search (`lib/ai/passage_index.dart`).** Of a kept passage memory holds its place, the 32-bit hashes of its words with their counts (`note_chunks.terms`, `PassageTerms`) and its vector in 8 bits (`SmallVector`); no text and no word. The text and exact vector are read from `note_chunks` for the 600 passages closest by the 8 bits, the 100 best by words and those a question goes on to give; the cosine of those is exact. A note whose passages are behind (`dirty`), have no words yet or were read by another model is cut up from its text for the question, with the same result.

Bounds, the newest notes first: 100,000 passages compared by meaning and 400,000 looked in at all (40,000 and 150,000 in a browser and on phones and tablets). Past the first a passage is found by its words; past the second older notes are left out. A locked note leaves the index at once (`noteLockChangedStream`); its rows, with the words and vectors, are deleted by the purge.

While the app is idle `NoteKnowledge.indexInBackground` makes the passages of the notes that changed, a few at a time. A note it has seen as it is (its time, the version of its read text and the model) is not looked at again in that run of the app, and notes are not held in memory to find that out; once all are done, the newest ones are taken into memory.

---

## 5. Assistant, Agent Mode, `ReadingAgent`, `NoteAi` & Web Search

### Agent Mode Tool Execution, Web-Taint Gating & Undo

```mermaid
sequenceDiagram
    participant U as "User Message"
    participant AC as "AssistantChat (assistant_rounds.dart)"
    participant W as "WebSearch (if enabled)"
    participant AP as "Approval Gate (_needsLeave)"
    participant ED as "AgentEditable / NotesAgentApi"
    participant CH as "AgentChanges (Undo)"

    U->>AC: Send prompt (with optional ChatScope)
    opt Web tool called
        AC->>AP: Always show WebAsk card (exact query & host)
        AP->>W: Approved -> fetch (DNS-pinned, max 3 MB, 5 redirects)
        W-->>AC: Sanitized page text -> sets _webRead = true (TAINTED)
    end
    AC->>AC: Model requests tool (60 built-in + startEditing + ext/web/maker/job)
    AC->>AP: _needsLeave(tool)
    alt _webRead == true & non-read-only tool
        AP-->>U: MANDATORY approval (never persisted to _allowFor)
    else other foreign text was read & the tool reaches beyond the open note
        AP-->>U: approval that says why (never persisted to _allowFor)
    else asksForChange(userText) & tool in agentFreeInNote / agentFreeAnywhere
        AP->>ED: Execute without prompting
    else startEditing or privileged/destructive tool
        AP-->>U: Prompt AgentChoice (once / always / deny)
    end
    U-->>AP: Approved
    AP->>ED: Execute within ScopedNotesApi allow-list
    ED->>CH: Record before/after AgentTextChange / AgentOtherChange
    CH-->>U: Reversible via note.undo (refuses if user edited since)
```

- **Built-in Agent Tool Inventory (`lib/ai/note_agent.dart`, 60 tools + `startEditing`):**
  - Read-only: `work.check`, `note.get`, `note.inspect`, `pages.list`, `textBoxes.list`, `images.list`, `pdf.read`/`pdf.search` (no `id`).
  - `noteWrite`: `note.insertText`, `arrange`, `moveText`, `replaceText`, `deleteText`, `undo`, `format`, `setTitle`, `resolveChanges`, `textBoxes.add/move/delete`, `images.move/delete`.
  - `pagesEdit`: `pages.add/delete/move/setup`. `drawPage`: `draw.shape/strokes`. `cardsAdd`: `cards.add`.
  - `notesReadAll`: `notes.search/read/concept/list`, `folders.list`, `pdf.read/search` (with `id`).
  - `notesManage`: `notes.create/addText/replaceText/favorite/move/tag`, `note.addTags/moveToFolder`, `folders.create/rename`.
  - `notesDelete`: `notes.trash/restore`.
  - `tasks` / `tasksManage`: `tasks.add/list/complete/update/remove`, `study.list/replan`.
  - `calendarManage`: `calendar.events/addEvent`. `remindersManage`: `reminders.add/list/remove`. `clipboard`: `clipboard.write`.
  - Extensions: `ext_<extId>_<toolId>` (blocked if extension requests `network`).
  - Assistant extras: `web.search`, `web.read`, `job.plan` (2–8 step multi-maker plans), `MakerTool`s.
- **Tools at hand:** `agentCoreTools` are given from the start; the rest is in `agentToolGroups` (`format`, `study`, `pdf`, `library`, `layout`, `planner`) and is opened by `tools.more`, by calling a tool by its name, or from the first round when the words of the request name it (`toolsNamedIn` in `lib/ai/app_request.dart`). `agentGroupsWhenReading` stay at hand in a turn that only answers.
- **Study plans** (`study.list`, `study.replan`, which also takes a new day for the exam) work through the mixin `StudyPlansApi` (`lib/ai/study_plans_api.dart`), beside a note (`_EditorAgentApi`) and for all notes (`NotesAgentApi`) alike.
- **Writing into another note** (`notes.addText`, `notes.replaceText`): the work of `note.insertText` and `note.replaceText` done through `ExtensionApi.changeOtherNote` (`ManageNotesApi`), on `StoredNoteApi` or, when a tab has the note open, through its editor (`AgentEditable`). A version is kept before and after. Each asks first, and no extension can call it. A request that names another note (`writesIntoOther`) is not carried out in the open one.
- **Names on cards:** `namedAction` puts the name of a note, task, reminder, study plan or text box in the place of its id before the person is asked ("Delete the task "Buy milk"").

### What the App Checks Around a Model's Answer

What the person's words want is read by `lib/ai/change_request.dart` (changes to the note) and `lib/ai/app_request.dart` (tasks, reminders, plans, other notes), both free of Flutter and in five languages. They allow nothing: every tool keeps its own leave.

```mermaid
flowchart TD
    Q["User message"] --> H["Hints before the request (assistant_tutor.dart: _aboutRequest, _aboutApp)"]
    H --> M["Model round"]
    M -->|"tool calls"| P{"_prepare: does the call fit the request?"}
    P -->|"no, first time"| R["Refused with the reason, nothing done"]
    R --> M
    P -->|"yes"| L["_needsLeave, namedAction, run"]
    L --> M
    M -->|"an answer"| C{"Was it done?"}
    C -->|"change not tried, part forgotten (stillAsked), not looked up (toLookUp)"| O["Told once what is missing"]
    O --> M
    C -->|"yes, or told already"| A["Shown to the user"]
```

- `toLookUp`: a question about other notes (`asksOtherNotes`) or about plans, appointments and tasks (`asksOwnPlans`) is not answered with "not there" (`saysNotThere`) before a tool that knows it was used (`AiTexts.lookUp`). In the conversation about all notes this holds for every question. An answer that cites a passage stands unless it says outright that nothing was found ("no pencil" is then what the note says).
- `toLookUp` also names `textBoxes.list` and `study.list` when a text box or an existing study plan is meant; a task to tick off is not written into the note as text; what was to be done for all notes (move and tag) is checked for each of them.
- `mended`: the app's own words are understood when typed in a hurry ("mkae a taks"). `daysToLook`: a calendar question that names no day looks a month ahead when the model takes today only.
- `countAsked`: "Add three tasks" is not done after the first. `titleMeant`: the task list says which task the user speaks of, so that its new name is not searched for.
- `busyThen`: an event that runs at the time of day a question asks about is pointed out with the result of `calendar.events`.
- Errors inside a stream (`OpenAiProvider._ask`): a call the service refused (`tool_use_failed`, Groq) is passed on as it was meant; any other error is shown, or ends the answer as one that was cut off when text was there already.
- An answer whose stream stops without the service having said that it is at its end (`_saysEnd` in `OpenAiProvider`) is asked for once more; when it breaks off again, it is kept as one that was cut off.
- `saysWhen`: a due day for a new task, when nobody said anything of when, is asked about once (a note that was read may name it).
- `oldEventStands`: an event that is added in place of an older one leaves that in the calendar, and the model is told. `asksHowInApp`: the assistant does not make up where the buttons are, it offers to do it. `isReminderRequest`: a reminder says what to do, not "remind me".
- What was made in an answer (a task, a reminder, an event, cards) is not made a second time in it. `putsOff`: a task there already gets its new day instead of a second one. `onlyLooks`: a request about the looks keeps every word.
- `notesThatFit`: a note is not put in the trash or written into while the words of the request fit the title of more than one ("my biology note"): the model is told to ask which, and its question stands.
- `clockFor`: a request that depends on the time ("remind me in 20 minutes", "am I free now?") is given the time and the moment it means, worked out by the app, beside the next days (`daysAhead`). A time in the past is refused with the time it is now.
- "At the start" of a page whose text is in text boxes is the start of its topmost text box (`topTextBox`), in the editor and through MCP.
- `reminders.remove` is refused unless the request wants the reminder gone (`endsReminder`): moving one is `reminders.update`, which keeps the note it opens; its day stays unless another is named (`movedToOtherDay`).
- `ShortIds` (`lib/ai/short_ids.dart`): a model is given `id3` for a long id and the app puts the real one back into the calls; small models copy long ids wrongly.
- `_saysNothing`: "Done.", an empty answer or a piece of JSON after only looking things up is sent back once (`AiTexts.nothingSaid`).
- `dayOfAnother`, `asksForDue`, `plansSessions`: a day given for one task is not taken for the next, a task is not held up by asking for a day, and learning sessions are proposed (`study.propose`) instead of written into the note.
- `meansAllNotes`: "all my notes about ..." is not left at the notes that were at hand without a look for others (`AiTexts.allMeant`).
- `_webUnused`: an answer after a web search that opened no page and names none is sent back once (`AiTexts.webUnread`).
- `tasks.add` is refused once when the due day is today and nobody said so (`mayMeanToday`), when a reminder was wanted (`wantsReminder`), or when the request is about a task that should be there already (`aboutTaskThere`).
- `notes.restore` after `notes.trash` in the answer before takes the note that was put away.

- **`ReadingAgent` (`reading_agent.dart`):** Autonomous read-only loop (`rounds = 8`, `callsPerRound = 6`), hard-restricted to `notes.search/read/concept/list`, `pdf.read/search`, `tasks.list`. Used by `WeeklyReviewService`.
- **`NoteAi` (`note_ai.dart`):** Cached `summary`, `presentation`, `studyGuide`, `quiz`, `actions` with `sourceHash` staleness & `editedPrefix` manual-edit protection. Also `StudyMakers`, `NoteTranslator` (`protectMarkdown()` `§N§` placeholders, 14 languages), `tutor.dart`, `work_check.dart`, `creative_ideas.dart`, `spoken_make.dart`, `student_context.dart`.

### Web Search (`lib/web_search/`)
- **`WikipediaSearch`:** MediaWiki API in the language of the question (`WebSearchByLanguage`), then the app language, then English (`explaintext=1`, 429 retries max 20s).
- **`ServiceSearch`:** Strictly allowlisted to `openrouter.ai` (Exa plugin), `api.openai.com` (`/v1/responses`, `store: false`), and `ollama.com` (`/api/web_search`). Sends **only** the approved query — zero note content or history.
- **Safety (`web_fetch.dart`, `page_text.dart`):** `checkPublicHost` + `publicPinnedHttpClient`, max 3 MB, max 5 redirects, strips all links/URLs, isolates article parsing (`> 100 KB`), max 20k chars, caps `maxWebHits = 8`, `maxWebPages = 3`, `maxFreeSearches = 5`, `maxFreePages = 8`.

### Foreign text (`foreign_text.dart`, `assistant_foreign.dart`)

Text that somebody else may have written reaches the model from more places than web search. `TextSource` (`lib/core/text_source.dart`) names them: `imported`, `shared`, `web`, `unknown`; no source means written here.

- **Where a note's text is from** (`textSourcesOf`, `lib/data/text_sources.dart`): an imported PDF (`pdf_path` / `pdf_files`: `imported`); an entry in `native_share_items`, or anything on strokes, text boxes or pictures by somebody else (`shared`: an id that is neither `profile_id` nor in `profile_ids_before`, or, without an id, a name other than `collab_name`; a matching name never makes another id one's own; ids replaced before `profile_ids_before` existed are not known, so notes written under them count as shared, as does what was written without an id under an earlier name); a `Source: <url>` line near the start (`web`); an origin record written over MCP, or the mark every MCP tool that puts words into a note leaves, whether the note is open or not (`mcpTextTools`; `unknown`); and the marks `markTextSource` keeps as `note_ai` rows of kind `origin` with the key `foreign:<source>`. Every mark carries the same fixed time, so that the same mark made on two devices compares equal; a mark that only one side has survives a merge and reaches the other device.
- **Who marks:** `CaptureService` (clips: `web`; shared text, pictures, text files: `imported`), note files opened by the person, the app importers, transcripts, extension importers (`imported`), shared copies and live sessions with other people (`shared`; not the sessions between one person's own devices), and the assistant when it saves into a note after reading foreign text (the open one, one it made, or another one it wrote into: `writesInOtherNote`). A lookup that fails counts as `unknown`. Older notes with none of these records count as written here: asking about every old note would teach people to approve without reading.
- **What a conversation has read** (`AssistantChat.foreignRead`): looked up before the calls of each reply and at the end of each turn, from the open note, the notes named, read or drawn on, `calendar.events` (`shared`) and extension tools (`unknown`). It is kept with the chat (`from` beside `web`) and cleared and restored as `webRead` is.
- **What is asked** (`asksAfterForeignText`): changes in `changesKeptInNote` (the open note, taken back by its undo) follow the usual rules. Study material and a new note that the person asked for do too. Everything else that changes something (pages deleted, tags, folders, other notes, tasks, calendar, reminders, clipboard, extension tools, jobs) is asked about each time, with the reason on the card; "for this chat" is not offered. Web text read in the conversation keeps its stricter rule.
- **Not covered:** text the person pasted themselves; MCP clients and extensions have their own approvals and permissions; an extension's `ai.complete` and the automations' AI actions only return or add text.

---

## See Also
- [07 — Handwriting OCR, Math OCR, Algebra, Speech & Audio](07-ink-math-algebra-speech-audio.md)
- [08 — Knowledge Graph, Study Plans, Mastery & Coach](08-knowledge-graph-study-mastery.md)
- [docs/ai-state.md](../ai-state.md) & [docs/gpu-runtime-packs.md](../gpu-runtime-packs.md)
