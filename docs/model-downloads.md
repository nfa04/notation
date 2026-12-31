# How models are downloaded

One mechanism, three layers. Anything that fetches a model or a runtime goes through it.

1. **Fetching** (`lib/llm/download.dart`, `downloadToFile`): one HTTP client for the whole app (timeouts, the bundled roots, a clear message
   for a certificate that is refused, and the browser variant that keeps the bytes in `lib/web/web_files_web.dart`).
2. **A model is a service** (`lib/llm/model_files.dart`, `ModelFilesService`): a folder under `models/`, a map `files` (name -> url, size),
   a status and progress for the settings. The base class does everything else:
   * each file goes to `<name>.part` and only takes its place when all of it came, so a model is never half there;
   * `checksums` (name -> SHA-256) pins the files **we publish ourselves**: a file that does not hash to it is thrown away and the download
     fails with "is not the one that was published". Files of other publishers (`onnx-community`, `Xenova`, `monkt`, `breezedeus`) are pinned by
     `lib/llm/model_pins.dart` instead (see "Pins of other publishers" below); only the spelling dictionaries (LibreOffice, hermitdave) follow their branch;
   * `keepExisting` services (the handwriting model, whose files change one at a time) leave files that are already right alone, and fetch a
     pinned file again if it is not the published one;
   * `remove`, `load` (are all files there), `sizeMb`.
   A subclass only says *which* files, and what it does with them once they are there (open, unload, drop unused files).
3. **A runtime pack** (`lib/llm/onnx_runtime_packs.dart`) is a folder of files with a `manifest.json` (every file with size and SHA-256), made
   by `tool/gpu_runtime/make_pack.sh`; it uses the same fetching and the same kind of check, and does not go through `models/`, because a
   runtime is not a model and is chosen at the start of the app.

## Rules

* Our own files (`nfa04/...` on Hugging Face or GitHub): **always pinned**. `test/model_downloads_test.dart` fails when a file of ours
  that a service downloads has no checksum.
* One service per kind of model. They do not share a catalogue on purpose: they differ in how they are opened and used.
* A new model: a `ModelFilesService` subclass with `files`, `folderName`, and `checksums` if we host it; a place in the settings; a German
  line for each new text (`test/german_coverage_test.dart`).
* Where a model is published: Hugging Face first (a browser can read it, GitHub's release files it cannot); a GitHub release only as a
  faster second place for big files (`MathService` does both, same checksums).
* A change of the files of a pinned model means new checksums in the same commit.

## Hosts today

| Service | Host | Pinned | Commit (looked at 2026-11-30) |
|---|---|---|---|
| Handwriting (GLM-OCR; vision 8-bit, 4-bit, 16-bit for graphics cards; text; words; tokenizer) | `nfa04/glm-ocr-onnx`; tokenizer from `zai-org/GLM-OCR` | yes (all), by checksum and table | ours; `zai-org/GLM-OCR` `2e85a62840cc` |
| Formulas (TexTeller 8-bit) | `nfa04/texteller-onnx-8bit` (+ release); 32-bit encoder from `OleehyO/TexTeller` | yes, by checksum | ours; OleehyO `7b96df06b9d8` (in the URL) |
| Formulas (pix2text, older) | `breezedeus/pix2text-mfr-1.5` | yes, table | `1cef9f0bdcd6` |
| Background removal | `nfa04/u2netp-onnx` (+ rembg release) | yes, by checksum | ours |
| Assistant (Qwen) | `onnx-community/`: `Qwen2.5-0.5B-Instruct` `22942cb7d7ba`, `Qwen2.5-1.5B-Instruct` `d54957e3af1b`, `Qwen3-0.6B-ONNX` `79346d370dfa`, `Qwen3-1.7B-ONNX` `3231b522c6e7`, `Qwen3-4B-Instruct-2507-ONNX` `2bdfea4417ee`, `Qwen3-8B-ONNX` `eab7c5b1ac46`, `Qwen3-14B-ONNX` `8a58d280ce22`, `Qwen3.5-0.8B-Text-ONNX` `25cdf33f386b`, `Qwen3.5-2B-ONNX` `315216e89303`, `Qwen3.5-4B-ONNX` `23ac3352f288` | yes, table | as listed |
| Scan OCR (PaddleOCR) | `monkt/paddleocr-onnx` | yes, table | `7b02d0a30a07` |
| Dictation (Whisper) | `onnx-community/whisper-tiny` `ff4177021cc4`, `whisper-base` `27a07b4b52b3` | yes, table | as listed |
| Search by meaning (MiniLM) | `Xenova/paraphrase-multilingual-MiniLM-L12-v2` `2c4055b12046`, `Xenova/all-MiniLM-L6-v2` `751bff37182d` | yes, table | as listed |
| PaddleOCR-VL | `onnx-community/PaddleOCR-VL-1.5-ONNX` | yes, table | `ebc8e65ff106` |
| Spelling dictionaries | LibreOffice, hermitdave (branch `master`) | no | none |
| Runtime packs | `nfa04/onnxruntime-packs` (not uploaded yet) | manifest | ours |

The commits of other publishers were taken from `main` of each repository on 2026-11-16 and checked again on 2026-11-30 (none had moved).

## Pins of other publishers

`lib/llm/model_pins_data.dart` (generated) lists, per repository, the commit and the SHA-256 of every file. The services keep their
`.../resolve/main/...` addresses; `ModelFilesService.install` asks `pinnedDownload` (`lib/llm/model_pins.dart`) for the address with the commit in
it and the hash the file must have, and the same check as for our own files runs (a different hash: the file is removed and the download fails).
A file of a listed repository that the table does not know throws, so nothing is fetched unchecked. `test/model_pins_test.dart` fails for any
address in the app that follows a branch without being ours, or has no checksum.

To bump a pin (a newer commit, or a new model): add the repository to the list at the top of `tool/pin_models.py` if it is new, run
`python3 tool/pin_models.py` from the project root (it asks the Hugging Face API for the commit and each file's `lfs.oid`, and hashes the small
non-LFS files itself), look at the diff of `model_pins_data.dart`, run `test/model_pins_test.dart` and `test/model_downloads_test.dart`, commit.
Files that are already on a device are not deleted for lacking a checksum and are not hashed again; they are checked when downloaded again.

What is still not unified: the settings screens each draw their own download row; there is no single "downloaded models" overview with
disk use.
