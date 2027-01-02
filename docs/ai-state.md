# AI support: where things stand (updated 2026-12-31)

For the complete architecture, UML diagrams, `ModelMemoryCoordinator`, `TokenPicker`, `DeviceStep`, and `web_search/` reference, see [docs/architecture/06-ai-llm-rag-and-agents.md](architecture/06-ai-llm-rag-and-agents.md).

Everything below runs on the device with ONNX Runtime through the local override `packages/flutter_onnxruntime`, except the optional
cloud provider. Everything described here is committed in the repository; items that have not yet been tested on real target hardware
are called out explicitly.

## 1. What uses a model

| Feature | Model (download) | Where it runs | Accelerator |
|---|---|---|---|
| Built-in assistant, summaries, quiz, titles | Qwen 0.5B ... 14B (see 2.) | processor, always | no: text models decode one token at a time, and the Qwen3.5 operators are not in MIGraphX or OpenVINO |
| Handwriting reader | GLM-OCR: vision (8-bit 430 MB, or 4-bit `vision-web.onnx` 261 MB), text 4-bit 310 MB, words 91 MB (`nfa04/glm-ocr-onnx`) | vision network may use the accelerator, the text model never | see 4. |
| Formula reader | TexTeller encoder 88 MB + decoder 229 MB (`nfa04/texteller-onnx-8bit`); pix2text as the older choice | encoder may use the accelerator | works on MIGraphX with the installed 8-bit file: 148 ms (an fp32 file 111 ms, the processor 320 ms with fp32); first compile 3 min, then cached. The AMD runtime's own processor build lacks `ConvInteger`, so this file cannot fall back to the processor there. On CUDA (Tesla T4, ORT 1.28.3): `encoder-gpu.onnx` runs 99.9% on CUDA at **21.4 ms** (full T4, 125x vs CPU); no new Hugging Face upload needed — strictly when `onnxReportedAccelerator() == OrtProvider.CUDA`, `onnxPrepareForCuda()` rewrites the published `encoder.onnx` to `MatMulNBits` + `DequantizeLinear` + `Conv` (**57.2 ms / 52.8x**, 0 `Memcpy`, CUDA vs CPU 0.00004), leaving CPU and all other runtimes untouched |
| Scan OCR | PaddleOCR detector + recogniser per language (`monkt/paddleocr-onnx`) | both may use the accelerator | not tried |
| Background removal | u2netp 5 MB | may use the accelerator | not tried |
| Dictation | Whisper tiny/base (`onnx-community`) | encoder may use the accelerator, decoder not | encoder (fp32, no quantised ops) 70 ms on MIGraphX against 200 ms on the processor for 30 s of audio; first compile 1 min, cached |
| Search by meaning | multilingual MiniLM, quantised | processor | no |
| Cloud assistant | any OpenAI-compatible endpoint (`openai_provider.dart`) | remote | n/a |

Each feature has its own `ModelFilesService` subclass (download, progress, folder under `models/`). They do not share a catalogue.

## 2. The on-device assistant

* Models are `ChatModelSpec`s in `lib/llm/chat_models.dart`, smallest first: Qwen3.5 0.8B, Qwen2.5 0.5B, Qwen3 0.6B,
  Qwen2.5 1.5B, Qwen3.5 2B, Qwen3 1.7B, Qwen3.5 4B, Qwen3 4B-2507, Qwen3 8B, Qwen3 14B. 4-bit weights, 32-bit cache.
* Qwen3.5 is a hybrid (three of four layers are linear attention), so a token costs about a quarter of Qwen3's. The 2B and 4B only
  exist as multimodal split exports: the app runs the decoder plus a separate word-embedding model and leaves the vision part out
  (`embedFile`). Measured in the app on the CPU: 0.8B 51 tokens in 3.3 s, 2B 24 tokens in 2.9 s, 4B 40 tokens in 7.4 s.
* **Models under 1B are hidden** in the picker until "Show extra small models" is pressed (still shown when selected or downloaded).
* **Default** with no choice: the biggest model that fits and is at most a 2.2 GB download; a device with 10 GB or more to use
  starts with Qwen3.5 4B (3.1 GB).
* **Memory rule:** a model is offered when the device's usable memory is at least its `minRamMb` (`usableRamMb`, `lib/ai/device_memory.dart`). On iOS and iPadOS usable is 70 % of physical RAM; on **Android** it is `min(total * 0.6, max(largeClassMb, total * 0.4))` (queried via `MethodChannel('notation/device')`); elsewhere all of physical RAM. `ModelMemoryCoordinator` (`lib/llm/model_memory.dart`) enforces a 70 % active budget across all 7 registered models, evicting the largest idle model first. `ModelRegistry` (`lib/llm/model_registry.dart`, exposed via `AiServices.models`) catalogs those models with disk footprint and `unloadAll()`, and `LlmService.fallbackTitle` reuses the local chat model for short titles when the dedicated title model is not installed. `ios/Runner/Runner.entitlements` requests `com.apple.developer.kernel.increased-memory-limit`.
* Not done: Qwen3.5 9B; an export with `num_logits_to_keep` (the 2B/4B compute scores for every prompt position); the Qwen3 GPU
  export (36 ms/token on MIGraphX against 65 ms CPU) was not hosted, because Qwen3.5 0.8B on the CPU (17 ms) beats it.

## 3. Acceleration

* **Setting** (Settings > AI > Run models on): "Accelerator when available" / "Processor only". Models opened with
  `openOnnxSession(..., accelerate: true)` get the accelerators of `onnxPlatformAccelerators()`; `accelerate: false` is chosen per call site.
* **macOS / iOS:** CoreML (`MLProgram`, `MLComputeUnits: ALL`, fp16-only via `onnxTakesOnlyFp16Files()`, `OneSizeAtATime` per-size caching, and `coreMlDropConvertedWeights()` halving cache disk usage from 1.6 GB to 0.8 GB). Exercised by CI via `.github/workflows/coreml-check.yml` and `coreml-probe.yml`.
* **Android:** **QNN** (`onnxruntime-android-qnn:1.28.0` on `arm64`) -> NNAPI -> CPU. QNN probes `htp` (NPU, fp16) and `gpu` via `assets/diagnostics/accelerator_check.onnx`, caches compiled contexts under `<modelDir>/qnn_cache/`, supports split-part GLM-OCR vision execution (`WarmEngine.parts`), sets `onnxCompileLimit = 90s`, and records runtime profiling in `onnxSplits`.
* **Browser:** WebGPU (fallback `WEB_ASSEMBLY`, `CPU`).
* **Linux:** the bundled ONNX Runtime 1.28.0 (from a SHA-256-pinned mirror, see `packages/flutter_onnxruntime/linux/CMakeLists.txt`) is the processor build. A graphics card needs a **runtime pack** (a whole ONNX Runtime
  with the provider libraries), chosen in the same settings section and used from the next start. Kinds: `cuda12`, `cuda13`
  (Microsoft's GPU build), `migraphx` (AMD's ORT 1.23.1 + MIGraphX, uses the system ROCm), `openvino` (Intel). Built by
  `tool/gpu_runtime/make_pack.sh`, which also writes `manifest.json`. The settings screen has a Download button for the pack that
  fits the machine; the host (`nfa04/onnxruntime-packs` on Hugging Face) **is empty**, so it fails today. Details: `docs/gpu-runtime-packs.md`.
* **Windows:** processor by default; DirectML GPU acceleration is implemented in the vendored plugin (`packages/flutter_onnxruntime/windows/src/ort_runtime.{h,cc}`) with dynamic runtime-pack loading (`onnxruntime.dll` + `DirectML.dll`, `tool/gpu_runtime/make_pack_windows.ps1`) and wired to `OrtProvider.DIRECT_ML`.
* The AGPL section 7 exception for the vendor libraries is in `LICENSE-EXCEPTION`. The packs do not yet carry the upstream licence
  texts (needed for MIT and Apache-2.0), and AMD's MIGraphX package licence was not read.
* **Verified** (780M, MIGraphX): a 12-layer MLP 3x faster; TexTeller encoder compiles in about 3 min, then is cached;
  GLM vision fp32 1.4 s against 1.8-2.1 s on the CPU; **GLM vision fp16 0.24-0.35 s** (about 6x); compile 4-5 min per input size.
* **Verified** (Colab Tesla T4, CUDA 13.0, ORT 1.28.3): `vision-gpu.onnx` 17-23x across dynamic shapes (`10x16`/`10x32`/`10x48`), `vision.onnx` (`MatMulNBits`) 8.4-11x, `encoder-gpu.onnx` 21.4 ms (**125x**), published `encoder.onnx` rewritten CUDA-only via `onnxPrepareForCuda()` **57.2 ms (52.8x)** with 0 `Memcpy`, Whisper tiny encoder 6.8x, PaddleOCR det/rec 4.8x/2.4x. Linux `profile`/`endProfiling` implemented in `flutter_onnxruntime`.
* **Not verified:** OpenVINO packs (never run), a GTX 1050 Mobile (Pascal; may lack kernels in current builds), CoreML, NNAPI.

## 4. Why the AMD path is not usable yet

1. **MIGraphX compiles for exact input sizes**, 3-5 min each, cached in `~/.cache/flutter_onnxruntime/migraphx`. It has no generic
   kernels (the old ROCm provider that had them was removed in ONNX Runtime 1.23).
2. **The handwriting vision model changes size with every line** (the width is a multiple of 28 pixels), so it would compile for
   almost every line.
3. **The file the app uses is quantised.** `vision-web.onnx` (4-bit) has 126 `MatMulNBits` nodes; the 8-bit `vision.onnx` is
   quantised too. MIGraphX cannot run those operators, so it cuts the graph into many pieces, compiles each, and runs the rest on the
   processor (symptom: the processor at 170 %, memory growing, the GPU idle). The fast result above was with an **unquantised** file.

## 5. Current Architecture (Committed)

* **fp16 vision file** `vision-gpu.onnx` (+ `.data`, 870 MB; split into 5 parts for Android QNN) published in `nfa04/glm-ocr-onnx`. Hardware/file selection rules now exist in `lib/llm/onnx_session.dart` (`onnxFp16Files`, `onnxTakesOnlyFp16Files()`, `onnxPrefersFp16Files()`), paired with `DeviceStep` / `adviseDevice()` (`lib/llm/device_setup.dart`) and the model disk-use screen (`lib/screens/model_disk_use.dart`).
* **Pad to fixed sizes** (Settings > AI > Run models on): default on, locked on while MIGraphX is the accelerator. Pictures get one of the widths in `glmPaddedWidths` (7 distinct widths on the benchmark instead of 66, 21 % more patches; measured CER cost 11.1 % -> 12.5 %).
* **Per-size `AcceleratorPlans` & `WarmSession`** (`lib/llm/accelerator_plans.dart`, `lib/llm/warm_session.dart`):
  * **MIGraphX (`_sized`):** isolates compiled plans per model+size under `$XDG_CACHE_HOME/flutter_onnxruntime/migraphx/plans/<file>-<bytes>-<mtime>/<size>/` with an atomic `ready` marker; **never compiles during live reading** (only explicit `prepare()` compiles); keeps at most `maxOpen = 2` GPU sessions open (LRU eviction + glibc `malloc_trim()` via `lib/llm/heap_trim_ffi.dart`). Whisper encoder stays on CPU under MIGraphX.
  * **CoreML & QNN (`_compiling`):** `OneSizeAtATime` with `freeDimensions` (8 s CoreML grace window with CPU fallback; `waitForPlan: true` on QNN to avoid Android OOM).
  * **Refusal cooldown:** failed accelerator probes cache for `10 min` (`onnxRefusalCooldown`) rather than permanently.
* **Bundled token-picking ONNX graphs** (`lib/llm/token_picker.dart`, `assets/onnx/`): `pick_token.onnx`, `pick_token_glm_bias.onnx`, `log_prob_of.onnx` run on 1 CPU thread to avoid copying full vocab logits to Dart.
* **Model downloads & web search:** downloads are consolidated with SHA-256 pinning across 18 repos (`docs/model-downloads.md`). Optional privacy-gated web search lives in `lib/web_search/` (`WikipediaSearch` and allowlisted `ServiceSearch` for `openrouter.ai`, `api.openai.com`, `ollama.com`).

## 6. What is messy (honest list)

* One download service per feature, with different file hosts (Hugging Face, GitHub releases, nfa04 mirrors).
* Three handwriting readers in the tree (GLM-OCR standard, PaddleOCR-VL, the older pix2text path for formulas); only GLM and
  TexTeller are the standard ones.
* The web plugin now uses a monotonic counter for both `sessionId` and `_ortValues` IDs (`packages/flutter_onnxruntime/lib/web/flutter_onnxruntime_web_plugin.dart`).
* macOS native ORT plugin has not been extended with dynamic runtime packs (CoreML is bundled natively on Apple platforms). Windows DirectML runtime packs have not yet been benchmarked on Windows GPU hardware or uploaded to the pack host.
* `integration_test/migraphx_gpu_test.dart` covers Linux GPU execution when hardware and packs are present.
