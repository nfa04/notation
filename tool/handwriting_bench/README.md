# Handwriting reader benchmark

The results, the method and the caveats are written up in [docs/benchmarks.md](../../docs/benchmarks.md). This file lists the scripts and how to run them.
Data lives outside the repo (`~/hw-bench`). The 68-line set used for the published numbers is the maintainer's own handwriting and is not published: you need your own lines.

## Scripts in this folder

| Script | What it does |
|---|---|
| `export_lines_test.dart` | Cuts real pages into lines the way the app does; writes `lines.json` and `paddle/` pictures. |
| `segment_view_test.dart` | Draws how the app cuts pages into blocks and lines, to look at. |
| `spell_marks_view_test.dart` | Draws the spelling marks of real pages (local only). |
| `render.py` | Draws the lines with PIL (height, pen, margin) for readers that are not given the app's pictures. |
| `run_hf.py` | Runs GLM-OCR, Paddle (full precision) or Florence-2 through transformers on CPU. |
| `run_paddle_onnx.py` | Runs the PaddleOCR-VL ONNX files the app downloads, the way the app does. |
| `score.py` | CER, exact lines and capital-letter effects for every `OUT/results/*.json` (`-v` per line, `-l` turns LaTeX into text). |
| `error_breakdown.py` | Error classes, language split, confidence table and the ceiling of re-reading, from saved results. |
| `glm_onnx/` | GLM-OCR export, quantisation and release (below). |
| `glm_onnx/lora/` | The personal adapter, the on-device train step and the accuracy experiments (below). |
| `code/` | Handwritten-code measurement (below). |

## Steps
1. `python3 -P` a dump of the strokes of some pages to `select.json` (`[{id, strokes: [{c, b, pts}]}]`).
2. `flutter test tool/handwriting_bench/export_lines_test.dart --dart-define=SELECT=... --dart-define=OUT=...` cuts them into lines like the app's ink index and writes `lines.json` and `paddle/` pictures.
3. Write `OUT/truth.json` (line id -> text) by hand for the lines worth scoring.
4. Readers: `run_paddle_onnx.py` (the app's PaddleOCR-VL files), `run_hf.py` (GLM-OCR, Paddle fp32, Florence-2 through transformers; needs `huggingface_hub<2` and `torchvision` in a venv), `render.py` (neutral pictures).
5. `score.py OUT` prints CER per reader (`-v` lists every line).
6. `error_breakdown.py OUT` shows where the errors come from.

## GLM-OCR in the app (2026-11-10)

`glm_onnx/` makes the files the app downloads (`make_release.py` -> `~/hw-bench/glm_release/`: `vision.onnx`, `text.onnx`,
`embeddings.bin`, `SHA256SUMS`; the checksums are copied into `lib/ink/glm_ocr_service.dart`). They are published, with these scripts, a model card and the MIT notice,
at https://huggingface.co/nfa04/glm-ocr-onnx (`GlmOcrService.defaultRepo`); the card says it is the original GLM-OCR converted and
quantised, not retrained.
`glm_onnx/patches_check.py test/fixtures` writes the numbers `test/glm_ocr_test.dart` compares the Dart code with.
End to end with the real files: `integration_test/glm_ocr_onnx_test.dart` (the command is at the top of it).

Measured on 68 lines of the author's handwriting (more in docs/benchmarks.md) (CER, lower is better; LaTeX counts as errors): GLM-OCR fp32 11.2 %; 8-bit vision +
4-bit text 10.8 %; 4-bit vision 13.3-15.5 %; picture of 12 / 10 / 8 / 6 rows of patches 10.7 / 10.8 / 12.0 / 14.3 %; PaddleOCR-VL as the
app ran it 31.5 %; Florence-2 37.1 %.

### glm_onnx/ scripts

| Script | What it does |
|---|---|
| `glm_parts.py` | GLM-OCR as two graphs (vision, text) without cache objects, so they export. |
| `export_glm.py` | Exports the two parts to fp32 ONNX and checks them against PyTorch. |
| `ref_capture.py` | Keeps PyTorch inputs and outputs of a few lines as reference. |
| `check_vision.py` | Checks the exported vision part. |
| `quantize.py`, `quantize2.py` | Quantise a part (4/8-bit weight-only, dynamic int8, fp16); `quantize2.py` makes one named variant. |
| `fix_norm_fp16.py` | Makes an fp16 vision file safe for runtimes that compute in plain fp16 (MIGraphX). |
| `run_glm_onnx.py` | Reads lines with the exported graphs, greedy. |
| `patches_check.py` | Checks the picture-to-patches layout against the HF processor; writes the Dart test fixtures. |
| `make_release.py` | Makes the files the app downloads, with checksums. |

### glm_onnx/lora/ scripts (run on Colab, not a laptop)

| Script | What it does |
|---|---|
| `spike.py` | PyTorch LoRA spike: 3 folds, settings, 2/4/8 passes (GPU). |
| `diag.py` | Why training started at a high loss (end-token check). |
| `bias_eval.py` | Word bias towards common words (GPU). |
| `repick_eval.py` | Dictionary re-pick of unsure words, whole-line scoring (GPU). |
| `repick_live.py` | The re-pick inside the decoding, CPU onnxruntime, as the app runs it. |
| `final_adapter.py` | Trains the chosen setting on all lines and writes the adapter files. |
| `add_lora_input.py` | Adds adapter inputs to the released `text.onnx` (`text_lora.onnx`). |
| `verify_lora_onnx.py` | Checks `text_lora.onnx` against the released file and PyTorch. |
| `text_speed.py` | Times a decode step with and without adapter inputs. |
| `export_train_step.py` | Makes `train_step.onnx`, one training step, forward and backward (GPU). |
| `ts_4bit.py` | Turns the train step's weights into 4-bit. |
| `ts_memory.py` | Peak memory and time of the train step per onnxruntime setting. |
| `verify_train_step.py` | Checks the train step against PyTorch and trains end to end. |
| `bench_app_route.py` | The reproducible benchmark of the adapter as the app makes it (`AUG=K` for turned and shifted pictures). |
| `bench_prompt.py` | Prompt variants (language hints, previous readings); `--selftest` checks the positions. Results: docs/benchmarks.md 3.7. |
| `gnhk_prep.py`, `gnhk_breakdown.py` | Turn GNHK test pages into line pictures and count its error classes, on a separate VM only. |

## Handwritten code (2026-11-17, `code/`)

Measures how well the readers do on code, and which simple repair rules (`code/repair.py`) would pay for themselves, before anything is
built into the app. Needs about 56 lines of the author's own handwriting.

1. `python3 -P code/make_sheet.py` prints the sheet (31 snippets in 10 languages, indentation included; `--md FILE` writes it as Markdown).
   Write it by hand on ONE page of a note, a line to a line, top to bottom, in order, a free line between snippets.
2. Dump the page and cut it into lines as in steps 1-2 above (`select.json`, `export_lines_test.dart`).
3. `python3 -P code/make_truth.py OUT` matches the lines to the sheet by order and writes `truth.json` + `truth_meta.json` (if the app cut
   the lines differently it lists where each line starts; `OUT/map.json` can name the right ones by hand).
4. Run the readers (`run_hf.py`, `glm_onnx/run_glm_onnx.py`) as usual: they read `truth.json`.
5. `python3 -P code/score_code.py OUT [-v]`: CER (also without spaces), lines right, how many of the symbols `{}[]()<>;:=...` came out
   right, CER by language, the most common mix-ups, what each repair rule does (CER change, lines helped / harmed), and how well the
   indentation can be told from where the lines start (the best size of one level, as a multiple of the line height).

`python3 -P code/selftest.py` checks the scripts with made-up lines. It already found that a repair rule must not treat a word that
differs from a keyword only by capitals as a mistake (the variable `list` is not Dart's `List`).

What decides the feature: symbols right (below ~90 % code is not usable without a code-aware step), whether `ALL` helps more lines than it
harms, and whether indentation is predictable from geometry (one level a stable multiple of the line height).
