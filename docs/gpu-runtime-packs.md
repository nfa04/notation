# Graphics card runtimes on Linux and Windows

The ONNX Runtime that comes with the app runs on the processor only. For a graphics card the app opens a **runtime pack** instead:
a folder with a whole ONNX Runtime (`libonnxruntime.so` and provider libraries on Linux, or `onnxruntime.dll` and `DirectML.dll` on Windows). Settings > AI >
*Graphics card runtime* lists the packs and saves the pick; it takes effect when the app is started again.
Packs exist for x86_64 only: the arm64 build does not offer them.

Packs go in `<app data folder>/onnx_runtimes/<name>/`:
- **Linux:** `~/.local/share/<app id>/onnx_runtimes/`; choice saved in `~/.config/flutter_onnxruntime/library` (or `FLUTTER_ONNXRUNTIME_LIBRARY`).
- **Windows:** `%LOCALAPPDATA%\<app id>\onnx_runtimes\`; choice saved in `%LOCALAPPDATA%\flutter_onnxruntime\library` (or `FLUTTER_ONNXRUNTIME_LIBRARY`), loaded via `LoadLibraryExW(..., LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS)` with `OrtSessionOptionsAppendExecutionProvider_DML` (disabling mem pattern and forcing `ORT_SEQUENTIAL` as DirectML requires).

If a chosen pack cannot be opened, the bundled CPU runtime is used and the settings screen explains why.

## Windows DirectML pack

```powershell
.\tool\gpu_runtime\make_pack_windows.ps1 -OutDir .\dist
```

Downloads `Microsoft.ML.OnnxRuntime.DirectML` (default `1.28.0`) and `Microsoft.AI.DirectML` (`1.15.4`) from NuGet, extracts `onnxruntime.dll`, `DirectML.dll`, and licenses into `directml-ort-<version>`, and writes a SHA-256 `manifest.json` compatible with `downloadOnnxRuntimePack`.

## Download in the app

Settings > AI > *Graphics card runtime* has a **Download** button for the pack that fits the machine (found from the NVIDIA driver, `/dev/kfd`
for AMD, an Intel display adapter or NPU). It fetches the manifest and the files listed in it from:

- **GitHub Releases (primary, faster downloads):** `https://github.com/nfa04/notation/releases/download/gpu-runtime-packs/<kind>--<path>` (slashes replaced with `__`, manifest at `<kind>--manifest.json`).
- **Hugging Face (fallback if GitHub cannot be reached):** `https://huggingface.co/nfa04/onnxruntime-packs/resolve/main/<kind>/<path>` (manifest at `<kind>/manifest.json`).

It checks each file's SHA-256, moves the finished pack into the packs folder and selects it for the next start. The hosts are the constants
`onnxRuntimePackGithubHost`, `onnxRuntimePackHubHost`, and `onnxRuntimePackHost` in `lib/llm/onnx_runtime_packs.dart`.
**All 4 packs are published** (`cuda12-ort-1.28.3`, `cuda13-ort-1.28.3`, `migraphx-rocm-7.1`, `openvino-ort-1.24.1`), each with
`manifest.json` and license/notice files. To rebuild and publish them automatically to both GitHub Releases and Hugging Face, run
`.github/workflows/gpu-runtime-packs.yml` (runs on `workflow_dispatch` or pushes to `main` touching `tool/gpu_runtime/**`; Hugging Face
uploads require the `HF_TOKEN` repository secret). When publishing manually, run `make_pack.sh` for each kind, delete symlinks from the
staging directory (they remain in `manifest.json` as `"link"` entries that the app recreates on download), and upload the folder's content.
The pack's folder name (the manifest's `name`) must start with the kind (`cuda12-...`) so the list knows it is downloaded.

## Making a pack

    tool/gpu_runtime/make_pack.sh cuda12|cuda13|migraphx|openvino <folder>

| Pack | Hardware | Made from | The system must have |
|---|---|---|---|
| `cuda12`, `cuda13` | NVIDIA | Microsoft's GPU build of the same version as the app's runtime (MIT) | the driver, CUDA 12 / 13 runtime and cuDNN (NVIDIA's licence: install them from NVIDIA, they are not in the pack) |
| `migraphx` | AMD (RDNA/CDNA with ROCm) | AMD's wheel (ORT 1.23) and MIGraphX package (MIT) | ROCm of the same version (hip, hiprtc, MIOpen, rocBLAS, hipBLASLt); `/dev/kfd` |
| `openvino` | Intel CPU / iGPU / NPU | Intel's wheel (bundles OpenVINO 2025.4.1 in `onnxruntime/capi/` for ORT 1.24+, Apache-2.0) | the Intel compute runtime (`intel-opencl-icd`, `libze-intel-gpu1`), `firmware-intel-graphics`, and `render` group |

The app's own licence has an additional permission for these libraries (LICENSE-EXCEPTION).

## What was measured (AMD Radeon 780M, ROCm 7.1, 2026-11-12)

* MIGraphX works on the 780M (gfx1103) without `HSA_OVERRIDE_GFX_VERSION`. A 12-layer 1536-wide network: 26 ms against 76 ms on the
  CPU (3x), same output.
* The GLM vision encoder (fp32, 1024 patches): 1.4 s against 1.8-2.1 s on the CPU (1.3x), and the first open **compiles for 4.7 minutes**
  (MIGraphX compiles for fixed shapes; the compiled model is kept in `~/.cache/flutter_onnxruntime/migraphx` and opens in a second
  after that). Every new number of patches compiles again, so the reader would have to pad to a few fixed sizes first.
* Two HIP runtimes in one process break the provider ("std::get: wrong index for variant"); the pack takes the system's hip.
* CUDA and OpenVINO packs both work end-to-end (see below).

## What was measured (Intel Alder Lake-N UHD Graphics `8086:46d1`, OpenVINO 2025.4.1, ORT 1.24.1, 2027-01-01)

Tested via `dlopen` of the `make_pack.sh openvino` pack (`openvino-ort-1.24.1`, 215 MB) with the exact `AppendExecutionProvider("OpenVINO", {"device_type": "GPU", "cache_dir": ...})` call from `flutter_onnxruntime_plugin.cc` (Intel `compute-runtime` `26.44.40734.8`, OpenCL 3.0 NEO, 24 compute units, `i915` with `firmware-intel-graphics`):

* **Notation's `accelerator_check.onnx` (`[1, 8, 32, 32]`):** `OpenVINOExecutionProvider` loaded and ran cleanly — cold compile **1176 ms**, cached reload **9.9 ms** (**119x** faster via `cache_dir` blob `219 KB`), avg 0.76 ms vs 0.11 ms CPU (tiny model is launch-overhead bound), max abs diff `0.027` (rel L2 `0.0016`) due to default FP16 GPU execution.
* **3-layer 1024×1024 MLP (`batch=32`, 12.6 MB):** 100% `OpenVINOExecutionProvider` (21/21 profiled runs, 0 CPU fallback) — **1.73 ms** default/FP16 (**2.8x** vs 1-thread CPU `4.78 ms`, matching/beating 4-thread CPU `1.79 ms`); **2.01 ms** with `precision=FP32` (max abs diff `8.8e-10`).
* **Real Notation models (via unmodified `ort_runtime.cc` + `session_manager.cc`, `RTLD_NOW | RTLD_LOCAL`):**
  * **GLM-OCR `vision.onnx` (int8 `MatMulNBits`, 430 MB):** dynamic shapes `10x16` / `10x32` on one session, 100% OpenVINO — `1508 -> 597 ms` (**2.5x**), `3317 -> 984 ms` (**3.4x**), rel L2 `2.6e-2`.
  * **GLM-OCR `vision-gpu.onnx` (fp16, 830 MB):** dynamic shapes `10x16` / `10x32` on one session, 100% OpenVINO — `1071 -> 507 ms` (**2.1x**), `2244 -> 996 ms` (**2.3x**), rel L2 `2.8e-2`. Matches `onnxPrefersFp16Files() == false` for OpenVINO (int8 runs just as fast at half the size).
  * **TexTeller `encoder-gpu.onnx` (fp16, `1x1x448x448`):** 100% OpenVINO — `1569-1613 -> 532-562 ms` (**2.8-3.0x** vs CPU 4t, **1.5-1.6x** vs int8 on CPU `836 ms`), cold 2.7 s -> cached 0.79 s (**3.4x**), rel L2 `3.5e-2`.
  * **TexTeller `encoder.onnx` (dynamic int8):** fails in OpenVINO (`Error: the graph is not acyclic.`); `openOnnxSession` falls back safely to CPU (`836 ms`). `onnxTextellerPrefersFp16()` now selects `encoder-gpu.onnx` by default when OpenVINO is reported, while `onnxPrefersFp16Files()` stays `false` so GLM-OCR keeps `vision.onnx`.
  * **`u2netp.onnx` (`1x3x320x320`):** 100% OpenVINO — `360-382 -> 109 ms` (**3.3-3.5x**), cold 4.6 s -> cached 238 ms (**19x**).
  * **PaddleOCR `det.onnx` (`1x3x640x640`):** 100% OpenVINO — `124-131 -> 91-92 ms` (**1.3-1.4x**), cold 4.9 s -> cached 97 ms (**50x**), exact match (`max_abs=0`).
  * **PaddleOCR `rec.onnx` (`1x3x48x320`):** 100% OpenVINO — `24.3 -> 23.6 ms` (**1.03x**).
  * **Whisper tiny encoder (`1x80x3000`):** 100% OpenVINO — `365 -> 468 ms` (0.78x vs CPU 4t).
* **Fixes found:** `onnxruntime-openvino==1.24.1` already bundles `libopenvino*` and `libtbb*` inside `onnxruntime/capi/` (no `Requires-Dist: openvino` in `METADATA`), so `tool/gpu_runtime/make_pack.sh openvino` now copies those bundled libraries directly and only downloads a separate `openvino` wheel for older ORT releases.

## What was measured (NVIDIA Tesla T4, CUDA 13.0, ORT 1.28.3, 2026-12-31)

Tested via `ort_runtime.cc`, `session_manager.cc`, and `AppendExecutionProvider_CUDA_V2` against bundled CPU ORT 1.28.0:

* **GLM-OCR `vision-gpu.onnx` (fp16):** switched cleanly across dynamic shapes on a single CUDA session (`10x16`: 678 ms -> 40.5 ms, 16.7x; `10x32`: 1229 ms -> 54.3 ms, 22.7x; `10x48`: 1895 ms -> 86.9 ms, 21.8x), 98.0% CUDA time, rel L2 0.023-0.043 vs CPU.
* **GLM-OCR `vision.onnx` (int8, `MatMulNBits`):** 98.9% CUDA time, 8.4-11.0x faster than CPU (119 / 202 / 297 ms across `10x16` / `10x32` / `10x48`, rel L2 ~2e-5 vs CPU), about 3x slower than `vision-gpu.onnx`.
* **TexTeller `encoder-gpu.onnx` (fp16):** 99.9-100.0% CUDA time, 2668 ms -> **21.4 ms** (full T4, **124.6x**) / 890-933 ms -> 46-53 ms (contention), rel L2 0.015-0.021 vs fp32/CPU.
* **TexTeller `encoder.onnx` (8-bit on CUDA):** Legacy dynamic int8 (`MatMulInteger`/`DynamicQuantizeLinear`/`ConvInteger`) has no CUDA kernels (11.6% CUDA, 1,026 `Memcpy` nodes, 1412 ms, rel L2 0.369 vs fp32). No new Hugging Face model upload is required: strictly when `onnxReportedAccelerator() == OrtProvider.CUDA`, `onnxPrepareForCuda()` (`lib/llm/onnx_cuda_quant.dart`) rewrites the published `encoder.onnx` into `com.microsoft::MatMulNBits` + `DequantizeLinear` + `Conv` cached under `<appCache>/cuda_nb8/` (91.5 MB: **57.2 ms / 52.8x**, 99.7% CUDA, 0 `Memcpy`, CUDA vs CPU **0.00004**, rel L2 0.158 vs fp32). CPU fallback and all other runtimes keep the original 88.3 MB file untouched.
* **Whisper tiny encoder:** 99.3% CUDA time, 207 ms -> 30.5 ms (**6.8x**), rel L2 2.2e-6.
* **PaddleOCR `det.onnx` / `rec.onnx`:** 100.0% CUDA time, 70 ms -> 14.7 ms (**4.8x**, exact) / 17.2 ms -> 7.2 ms (**2.4x**, rel L2 4.4e-7).
* `make_pack.sh` writes `cuda13-ort-<ver>` / `cuda12-ort-<ver>` matching `acceleration_settings.dart`, and the Linux plugin implements `profile`/`endProfiling`.
