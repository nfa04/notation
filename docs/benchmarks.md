# Reader benchmarks

This page records the measurements behind the handwriting reader and the formula reader: what was measured, how, the numbers, what we decided from them, and how to repeat them. The scripts are in `tool/handwriting_bench/` (see its README for the one-line list).

Read the numbers with these limits in mind:

* The handwriting set is small: **68 lines** from one writer (the maintainer), German, English and some maths, cut from lecture notes. The truth text was typed by hand from the pictures, so it can contain slips. Differences of a point or two between settings are within the noise of a set this size.
* The 68 lines are the maintainer's own notes and are **not published**. This page quotes no text from them. To reproduce the handwriting numbers you need your own line set (see "Your own line set" below).
* Numbers come from different dates and settings. Each table says which. Where two sources disagree, the later one is used and the earlier one is named.
* Nothing here was measured on a tablet unless it says so. CPU timings are from the maintainer's desktop (4 threads unless stated) or from a Colab high-memory CPU VM (8 cores).
* Training and the heavier measuring ran on Google Colab (an L4 GPU, or a high-memory CPU VM), not on the maintainer's laptop.

CER means character error rate: edit distance divided by the length of the truth, summed over all lines (lower is better). "Exact" is the number of lines that match the truth after normalising. `score.py` normalises text (Unicode, spaces, arrows) and, by default, counts LaTeX written by the reader (for example `$ \rightarrow $`) as errors, because the app has no step that removes it. With `-l` the LaTeX is turned into plain text first.

## 1. Which reader for handwriting (2026-11)

**Question.** The default reader at the time was TrOCR (a small handwriting model, trained on IAM). IAM is free for non-commercial research only, and the model card of the original carries no licence tag, so it could not be the default of an AGPL app that people may use commercially. Which reader should replace it?

**Method.** The 68 lines were cut out of real pages the way the app does it (`export_lines_test.dart`), and every reader got the same lines. Pictures were either the app's own, or neutral ones drawn by `render.py`.

| Reader | CER | Notes |
|---|---|---|
| GLM-OCR (zai-org, MIT, 0.9 B), PyTorch bf16 | 8.6 % | 23 of 68 lines exact. First run, LaTeX normalised away. About 4 s a line on the desktop. |
| GLM-OCR, fp32 ONNX | 11.2 % | Same files later scored strictly (LaTeX counts as errors); 8.5 % with LaTeX stripped. |
| PaddleOCR-VL as the app ran it (4-bit ONNX, replicated in Python) | 31.5 % | 14 outputs in all capitals; with a thinner pen 28.0 %. |
| Florence-2-base-ft (MIT) | 37.1 % | |
| TrOCR (what the app shipped then) | 42.6 % | 5 of 68 exact. English-only vocabulary, and the app squeezed three words into a 384 x 384 picture. |

The 8.6 % and the 11.2 % are the same model scored two ways; the later strict scoring is the one used in the rest of this page.

**What GLM-OCR gets wrong.** It sometimes "corrects" a German word into an English look-alike, and it writes maths as LaTeX. The error breakdown in section 5 measures how much of the error that is.

**Decision.** GLM-OCR became the standard reader and TrOCR was removed. PaddleOCR-VL stays as a second choice (it ties GLM-OCR at the Standard setting on speed, 2.23 s a line, but uses more memory: 3.9 GB against 2.5 GB, desktop, 4 threads). The licence reason is factual: IAM is non-commercial. The GLM-OCR model card says MIT; its code repository is Apache-2.0. Both notices are shipped (`assets/licenses/glm-ocr.txt`).

**Not measured.** Paddle at full precision through transformers took about 7 minutes a line and was not measured, so we do not know whether its 4-bit files or the app's plain running positions cost accuracy.

## 2. Making GLM-OCR small enough to ship (2026-11-09/10)

There is no official ONNX file of GLM-OCR. We exported it ourselves (`glm_onnx/`): a vision part and a text part, with the cache objects and Python loops of transformers removed. The exported fp32 graphs read token for token like PyTorch on three reference lines, and the vision part matches transformers to 1e-5.

The files are the original model converted and quantised after training (round-to-nearest weight-only, no calibration data). They are not retrained. They are published with the scripts at `huggingface.co/nfa04/glm-ocr-onnx`.

CER on the 68 lines, strict scoring, one part changed at a time:

| Part | Setting | CER | Size |
|---|---|---|---|
| none | fp32 | 11.2 % | |
| text | 4-bit, block 128 | 10.8 % | 295 MB |
| text | 4-bit, block 32 / 16 | 11.5 % / 11.4 % | 347 / 416 MB |
| text | 8-bit | 11.4 % | 624 MB |
| text | dynamic int8 | 11.2 % | 555 MB |
| text | 4-bit, output layer kept fp32 | 11.8 % | 640 MB |
| vision | 8-bit weight-only, block 32 | 11.5 % | 466 MB |
| vision | 8-bit weight-only, block 128 (with 4-bit text) | 10.9 % | 428 MB |
| vision | 4-bit, block 32 | 13.3 % | 259 MB |
| vision | 4-bit, block 16 / 128 | 13.6 % / 15.5 % | |
| vision | 4-bit asymmetric | 13.2 % | |
| vision | attention 8-bit, rest 4-bit, block 128 / 32 | 12.5 % / 13.4 % | 269 / 307 MB |
| vision | dynamic int8 (activations too) | 94 % | broken: activation outliers |
| embeddings | fp32 / fp16 / int8 per row | 11.1 % for all three | int8 rows are 91 MB |

Findings:

* The text part can be quantised freely. The vision part cannot go below 8 bits without a loss of about 2.5 points, and dynamic int8 destroys it.
* Shipped: vision 8-bit block 128 (428 MB) + text 4-bit block 128 (295 MB) + int8-row embeddings (91 MB), about 815 MB, 10.8 to 10.9 % CER.
* Weight-only quantisation saves memory (about 5.4 GB to about 2.5 GB peak, including Python), not time. Dynamic int8 of the text part cuts the prefill from 414 to 149 ms but was not shipped.
* The vision encoder is about 75 % of the time of a line (1.1 to 1.7 s); prefill 0.1 to 0.4 s; decoding 17 to 19 ms a token, about 9 tokens a line. Two threads are 1.4 to 1.5 times slower than four.

**Picture height is the lever.** Vision work grows with the number of patches, so with the height squared. Rows of 14-pixel patches (pictures from `render.py`: ink height 100 or 80, pen 0.045, margin 0.2):

| Rows | CER | Time a line (desktop, 4 threads) | App setting |
|---|---|---|---|
| 12 | 10.7 % | | |
| 10 | 10.8 % | 2.25 s (4-bit text: 2.26, dynamic int8 text: 2.02) | Standard |
| 8 | 12.0 % | 1.5 s (1.56 / 1.37) | Quick |
| 6 | 14.3 % | 1.0 s | Light |

The app's own Dart runtime was checked against the Python one: on 12 lines it read the same text as Python on 12 of 12, and with its own picture renderer it had 11.7 % CER on those 12 (`integration_test/glm_ocr_onnx_test.dart`).

**Pen width** (10 rows): 0.045 gives 10.8 %, 0.03 gives 12.7 %, 0.065 gives 12.5 %. The reader does not care about the drawing style much (same 8.6 % on two picture styles in the first run), but a very thin or thick pen costs about two points.

**Not measured:** tablet speed and memory for GLM-OCR in these runs.

### Later checks of the same files

* Reading each line three times with three pen widths and keeping the most confident gave 10.0 % (from 10.8 %); the best possible choice per line (an oracle) only 9.4 %. A confidence-gated re-read (below log probability -1.0) re-read 35 of 68 lines for 10.8 to 10.1 %. Not built: small, noisy gain at about twice the time.
* The sequence log probability separates right from wrong lines well (see section 5). The app uses a per-word version of it for the yellow "unsure" underline: a word is flagged when its least likely token is below log probability -0.5. On the 68 lines that flags 22 % of words, and 60 % of the flagged words are really wrong (29 % of all words are). At -0.7, 13 % are flagged and 72 % of those are wrong.

## 3. The personal adapter and the other accuracy ideas (2026-12)

**Question.** Can GLM-OCR read one person's handwriting better if a small adapter (LoRA) is trained on their corrected lines, on their own device? Plus two cheaper ideas: pushing the decoder towards known words, and re-picking doubtful words from a dictionary.

All of this used the same 68 lines. Training lines and reading lines never overlap: the lines are split into 3 folds, an adapter is trained on two folds and read on the third, and the three held-out parts together give the CER.

### 3.1 Word bias: did not help, shipped off

Pushing the decoder towards the 30,000 most common German and English words (FrequencyWords lists, the same lists as the spell checker; no words from anyone's notes):

| Setting | CER |
|---|---|
| no bias | 11.7 % |
| bias strength 0.75 / 1.5 / 2.5 / 4, with a boost for ending a word | 12.0 / 12.1 / 12.3 / 12.7 % |
| strength 0.75 / 1.5 / 2.5, no end boost | 11.8 / 11.9 / 12.0 % |

It is worse in every setting: the words that go wrong are not common words, and a blanket push disturbs words that were right. The code stays, the setting "Keep to my words" is off by default (strength 0.75, end boost 0). It was not tested with a person's own typed words.

### 3.2 The adapter: PyTorch spike (Colab L4, 8 passes)

| Setting | CER | CER with notation evened out |
|---|---|---|
| no adapter | 11.8 % | 7.1 % |
| `qv_r8` (query and value, rank 8, 0.8 M numbers) | 8.2 % | 8.2 % |
| `all_r16` (all projections of the 16 layers, rank 16, 7.5 M numbers, about 30 MB) | 6.4 % | 6.1 % |

"Notation evened out" turns `->` and `\rightarrow`, `·` and `\cdot`, `$` wrapping, ß and ss, spaces and case into one form. About half of the drop from 11.8 to 6.4 is the adapter learning how this writer writes things down (arrows as `->`, no LaTeX in a text line). The reading gain proper is about one point (7.1 to 6.1). A first run was invalid because it trained with the wrong end token; a diagnostic script (`diag.py`) found it.

### 3.3 The adapter as the app makes it (app-route benchmark, 2026-12-20)

`bench_app_route.py` uses the same folds as the spike and the exact route of the app: the 4-bit ONNX train step, Adam (learning rate 1e-4, 4 lines a step), the adapter read through `text_lora.onnx`. Every setting is a results file scored by `score.py`; a manifest records checksums and the onnxruntime version. It ran on a Colab high-memory CPU VM (8 cores), 2.2 to 2.5 s a training line. Held-out lines only:

| Setting | CER | CER `-l` | Exact lines |
|---|---|---|---|
| released reader | 10.8 % | 7.7 % | 22 |
| + dictionary re-pick | 10.6 % | 7.4 % | 24 |
| adapter, 2 passes | 9.3 % | 9.1 % | 28 |
| **adapter, 4 passes** | **7.2 %** | **7.2 %** | **33** |
| adapter, 4 passes + re-pick | 7.1 % | 7.1 % | 33 |
| adapter, 8 passes | 8.5 % | 8.5 % | 28 |
| adapter, 4 passes, 4 turned and shifted pictures a line | 7.0 % | 7.0 % | 33 |
| adapter, 8 passes, 4 turned and shifted pictures a line | 7.7 % | 7.7 % | 31 |
| PyTorch spike `all_r16`, 8 passes, augmented pictures | 6.3 % | 6.3 % | 33 |

* The app's route matches PyTorch at 4 passes. At 8 passes it overfits (training loss 0.01); with `-l` the 8-pass adapter is worse than none.
* Turned and shifted pictures soften the overfitting but do not stop it, and at 4 passes gain 0.2 points for four times the picture work.
* Decision (commit 64168c4): the trainer makes 4 passes and starts afresh each run. Going on from the last adapter would show the old lines again every run, which is the same overfitting.
* With `-l` the adapter moves 7.7 % to 7.0 to 7.2 %: the reading gain is about half a point. The rest is learning the writer's notation. The visible effect is 33 against 22 exact lines.
* The spike's 6.4 % and the app route's 7.2 % are different runs (8 passes with augmented pictures against 4 passes without); use the app-route numbers.

### 3.4 The adapter and the train step in ONNX

* `text_lora.onnx` is the released text part with adapter inputs added by graph surgery (`add_lora_input.py`; weights untouched). With zero adapter inputs it reads 68 of 68 lines token for token like the released file. With a trained adapter, the 4-bit ONNX and PyTorch (bf16) read 68 of 68 lines the same. Cost per decoded token on an idle CPU: +0.5 % at 12 threads, +3 % at 4 threads.
* `train_step.onnx` is one training step (forward and backward) as a plain ONNX graph that the onnxruntime the app already ships can run (onnxruntime's own training packages were given up after 1.19). Loss equals PyTorch's; the gradient has a relative error of 5.5e-6. Training with it plus Adam in numpy took the loss from 0.70 to 0.38 to 0.17 over three passes.
* Memory decided the design. Colab, 12 CPU cores, a line of 161 tokens:

| Graph | Peak memory | Seconds a line |
|---|---|---|
| first version (16-bit weights) | 7.8 to 17 GB | 2.7 to 6 |
| layers worked out again in the backward (checkpointed), 16-bit | 5.2 to 7.5 GB | 1.3 to 3.9 |
| checkpointed, 4-bit weights (shipped) | 1.3 GB (1.6 GB with the memory arena), opens in 0.7 GB | 2.0 |

  The shipped graph is 29 MB plus 586 MB of weights. Its 4-bit gradient is approximate (cosine 0.975 to the exact one) but learns the same.
* Not measured: the trainer on a real device against the real graph.

### 3.5 Dictionary re-pick of unsure words

Only for words the reader was unsure of (a token below log probability -0.5) that are not dictionary words: the candidates are dictionary words within two edits, and the model scores them from the state before the word.

| Test | Result |
|---|---|
| offline, whole-line scoring, margin 0 | 11.7 % to 11.5 %, 2 words changed, both right |
| offline, larger margins | wrong picks appear |
| as the app runs it (inside the decoding, ONNX), margin 0 | no change |
| as the app runs it, **margin 1** | **10.8 % to 10.6 %, 22 to 24 exact lines, 4 words changed, all right** |
| 295 English lines of other writers (GNHK, see below), margin 0 | 105 to 106 exact, 2 right fixes |
| same, margin 1 | 105 exact, 8 words changed (some doubtful), CER the same |

The cost is about three extra decode steps a line. It is on whenever a spell-check dictionary is on, margin 1. On the real model inside the app it has only been run in Python on Colab, and in Dart tests with fakes.

### 3.6 GNHK: other writers

GNHK (GoodNotes Handwriting Kollection) is a set of handwritten English notes: Lee, Chung, Lee, *GNHK: A Dataset for English Handwriting in the Wild*, ICDAR 2021; licence CC BY 4.0; <https://github.com/GoodNotes/GNHK-dataset>. It is **photos of paper**, so it is not representative of digital ink (no pen order, different noise), and we used it only as a check that the re-pick does not hurt other hands. The data was handled on a separate Colab VM only. The reading on 295 English lines was 40.3 % CER with 105 lines exact; that high CER next to many exact lines means a few badly read lines carry it, but the breakdown of those lines was lost with the VM. We did not train on it and did not publish anything from it.

### 3.7 The prompt: language hints and previous lines (2026-12-21)

GLM-OCR reads a line with the question `Text Recognition:`. `glm_onnx/lora/bench_prompt.py` reads every line once per prompt variant (greedy, no re-pick, no adapter), building the chat template as the app does: the prompt text sits in the user turn after the picture, and the positions are the model's 3-D rope positions. All runs use the app's ONNX reader (vision 8-bit, text 4-bit) and onnxruntime 1.28 on Colab CPU VMs. No line texts are quoted here. Numbers are CER, with the count of exactly right lines in brackets.

| Line set | `Text Recognition:` (base) | `... (German and English):` | `Handwritten German text. ...` | `Handwritten English text. ...` |
|---|---|---|---|---|
| 68 mixed German and English lines (the maintainer's, not published) | 10.8 % | 10.4 % | 9.9 % | |
| GNHK, 295 English lines (CC BY 4.0) | 40.3 % (105) | 37.4 % (107) | 44.0 % (106) | 40.2 % (105) |
| ScaDS.AI German lines, 609 lines of 39 pages (CC BY 4.0) | 8.9 % (145) | 9.0 % (137) | 8.8 % (149) | |

The ScaDS.AI set is the German handwriting line data set of ScaDS.AI (Zenodo record 18301532, CC BY 4.0), every 10th page; lines under 140 px were scaled up to 140. On it `(German)` gave 9.1 % (142 exact). Giving the previous line as context made it worse: 11.7 % (141 exact) alone, 12.0 % with the language hint, 14.5 % (148) with the two previous lines.

What it shows:

* Previous-line context hurts, and more of it hurts more. It is not built.
* A hint of one language helps that language and hurts the other: the German hint is best on German and on the mixed lines, and costs 3.7 points on English (GNHK). The hint of both languages helps English (40.3 to 37.4 %) and is neutral on German.
* The gains are small (0.1 to 3 points) and the line sets are small, so this is a direction, not a proof.

**What we decided.** The prompt follows the person's spelling dictionaries (`GlmPromptKind` in `lib/ink/glm_ocr.dart`): German alone gets `Handwritten German text. Text Recognition:`; English, alone or together with German, gets `Text Recognition (German and English):`; no dictionary or any other language keeps `Text Recognition:`. Formula and table reading are not changed. The reader's tag carries the prompt (`glm/p-de`, `glm/p-en`; none for the plain one), so a change of dictionaries makes the readings come again a burst at a time, and the adapter trainer uses the same prompt as the reader.

## 4. Formula reader (2026-11)

**Question.** The installed formula model (Pix2Text-MFR, trained on printed formulas) read handwritten maths poorly. Is there a better pre-trained model?

**Data.** MathWriting (Google, CC BY-NC-SA), used for **measuring only**; nothing trained on it and none of it is shipped. 1500 inks from the test split (seed 22), drawn as clean anti-aliased strokes. Exact match after normalising the LaTeX; "school" is the 785 inks with simple labels.

| Model | Exact | CER | School exact |
|---|---|---|---|
| installed model (squeezed to 384 x 384, 4.5 px pen) | 12.5 % | 0.54 | 17 % |
| UniMERNet-Tiny (Apache-2.0, 107 M) | 16.9 % | 0.43 | 27 % |
| **TexTeller 3.0** (Apache-2.0, about 300 M) | **72.5 %** | **0.094** | 78.7 % |

The 95 % interval of TexTeller's gain over the installed model is +57 to +62 points. These were PyTorch runs without the cache. Later runs with the ONNX files the app uses:

| Run | Result |
|---|---|
| ONNX fp32 with cache, first 300 test inks | 76.7 % exact |
| encoder int8 + fp32 decoder | 75.0 % |
| fully 8-bit (what is shipped) | 72.3 % exact, CER 0.078 |
| fully 8-bit, all 1500 inks, Python | 74.1 % exact, CER 0.070, school 80.8 % |
| through the app's own code, 300 inks, profile build | 72.7 % exact, median 561 ms, p90 864 ms, first read 2.0 s (installed model: 14.0 %, median 666 ms) |
| 400 non-symbol inks of the MathWriting excerpt, Python replica of the app | 72.0 % exact |

8-bit costs about three points against fp32. Time on one desktop thread: 1.7 s a formula; two threads 1.3 s; four or eight 1.05 s (first 30 inks). Threads stop helping at four. A Galaxy Tab S6 Lite (2020, 4 GB) was tried by the maintainer: it works, a few seconds a formula, and accuracy was judged much better than before; it was not timed.

**Pen thickness is the biggest lever.** TexTeller wants the ink's proportions kept (longer side 448 pixels, padded bottom and right, grey, no squeezing) and a thin pen:

| Pen (share of letter height) | Exact (dev inks) |
|---|---|
| 0.02 | 76 % |
| 0.10 | 39 % |
| 0.16 | 25 % |

UniMERNet barely reacts (15 to 20 %). The app draws the model picture separately from the page, so the page keeps its normal pen.

**Contamination.** The TexTeller README says the released 3.0 weights include the test sets of the handwritten benchmarks it used. Its handwritten online set shares 3.8 % of labels with MathWriting test, and TexTeller scores the same on those (71 % against 72.5 %). There is no sign that MathWriting test is memorised, but it cannot be excluded.

**Re-read of doubtful formulas.** A formula whose sequence log probability is below -0.8 (about 10 % of lines) is read again with pens 0.7 and 1.4 and the surest reading is kept. Measured on 1000 MathWriting valid inks (loose normalisation, so compare only relatively):

| Setting | Exact | CER |
|---|---|---|
| 8-bit greedy (shipped) | 78.7 % | 0.0504 |
| per-channel 8-bit | 78.5 % | 0.0482 (no gain, dropped) |
| beam search, 4 beams | 79.7 % | 0.0465 (about twice the time, not built) |
| pen 0.7 / 1.4 alone | 74.7 % / 75.7 % | |
| surest of three pens | 80.7 % | |
| same, re-reading only the least sure 10 % | 80.7 % | |
| best possible pen per ink (oracle) | 84.9 % | |

Exact rate is 93 % above log probability -0.1 (52 % of lines) and 63 % below. Remaining misreads are mostly look-alikes (C and c, X and x, w and omega).

**Not measured:** the maintainer's own formulas, ONNX int8 speed and memory on a low-end tablet, printed formulas.

## 5. Where the handwriting errors come from (2026-12-21)

`error_breakdown.py` works on saved results of the 68 lines, without running a model. Strict scoring. "Base" is the released reader (46 wrong lines, 10.8 %); "adapter" is the 4-pass adapter of section 3.3 (35 wrong lines, 7.2 %).

| Error class (share of character errors) | Base | Adapter |
|---|---|---|
| notation only (arrows, `$`, dots) | 20.7 % | 2.5 % |
| German word turned into an English look-alike | 1.1 % | 2.5 % |
| misread letters inside words | 45.8 % | 76.5 % |
| words missing or extra | 3.4 % | 0 |
| other (words split or merged) | 29.1 % | 18.5 % |

* Language: base German 38 lines, 10.6 % CER; English 28 lines, 10.4 %. With the adapter German is 8.4 % and English 4.8 %.
* Line cutting is not an error source: single-chunk lines 9.6 % against multi-chunk 11.4 % (base), 7.5 % against 7.0 % (adapter).
* The language-turning error is small, so a language hint in the prompt could only address 1 to 3 % of the errors. GLM-OCR was trained with fixed prompts, so it was not clear that free-form prompts do anything. They do, a little: see section 3.7 (`bench_prompt.py`).

**Confidence.** Mean log probability per line separates the lines: right lines average -0.51, wrong lines -1.84, area under the ROC curve 0.83. Only 22 of the 68 lines are exactly right, so most lines are doubtful at weak thresholds:

| Doubtful if below | Lines flagged | Flagged that are wrong | Wrong lines caught | Character errors caught |
|---|---|---|---|---|
| -0.1 | 61 | 70 % | 93 % | 98 % |
| -0.3 | 53 | 77 % | 89 % | 96 % |
| -0.5 | 50 | 82 % | 89 % | 96 % |
| -0.8 | 36 | 92 % | 72 % | 81 % |

**Ceiling of re-reading** (three pen widths of 0.03, 0.045, 0.065):

| Strategy | CER | Exact | Lines re-read |
|---|---|---|---|
| today, pen 0.045 | 10.8 % | 22 | 0 |
| pen 0.03 only / 0.065 only | 12.7 % / 12.5 % | 20 / 23 | 0 |
| most confident of three pens | 10.0 % | 27 | 68 |
| re-read below -0.1 / -0.2 / -0.3 / -0.5 | 10.0 % | 27 | 61 / 56 / 53 / 50 |
| best per line (oracle) | 9.4 % | 28 | 68 |
| picture 12 rows, oracle over rows 10 and 12 | 9.2 % | 26 | |

(The 12-row picture alone reads 10.7 %, the 10-row 10.8 %.)

**What we decided.** The measured room is in the personal adapter (10.8 to 7.2 %). Re-reading with other pens gains 0.8 points at best for three reads a line, so it is not built. After the adapter, 77 % of the remaining character errors are misread letters, mostly in German; the way down is more adapter training data and German words, not re-reading tricks. With 68 lines this is a direction, not a proof.

## Reproducing

Everything below runs on your own machine or a Colab VM. The model and data folders live outside the repo (the maintainer uses `~/hw-bench`).

### Your own line set

The scripts read one folder, `OUT`:

* `lines.json`: every line with its strokes and chunk boxes. Written by `export_lines_test.dart`.
* `truth.json`: line id to the correct text, typed by you for the lines worth scoring.
* `pictures/ID.png` (or the folder a script names): the picture of each line as the app draws it; `paddle/` holds the pictures the Paddle reader gets. `render.py` makes neutral pictures.
* `results/NAME.json`: line id to the text a reader produced (what the readers write and `score.py` reads). A reading may have `NAME.conf.json` with `{"logprob": {id: mean token log probability}}`.

Steps:

1. Dump the strokes of some pages to `select.json` (a list of `{id, strokes: [{c, b, pts}]}`).
2. `flutter test tool/handwriting_bench/export_lines_test.dart --dart-define=SELECT=select.json --dart-define=OUT=OUT` cuts the lines as the app does.
3. Write `OUT/truth.json` by hand. Use at least a few dozen lines, and expect noise at that size.
4. Run a reader (`glm_onnx/run_glm_onnx.py`, `run_hf.py`, `run_paddle_onnx.py`) so that it writes `OUT/results/NAME.json`.
5. `python3 -P score.py OUT [-v] [-l]` prints CER, exact lines and capital-letter effects per result file.
6. `python3 -P error_breakdown.py OUT [READING ...]` prints the error classes, language split, confidence table and re-read ceiling (needs `lines.json`, `truth.json`, results and `.conf.json`).

The adapter and re-pick benchmarks (`glm_onnx/lora/`) need the release files of the reader, `text_lora.onnx` (from `add_lora_input.py`), `train_step.onnx` (from `export_train_step.py`, then `ts_4bit.py`) and the same `OUT` folder. The folds are a JSON list of lists of line ids. They run on CPU through onnxruntime, so a Colab high-memory CPU VM does (we used it); export and the PyTorch spike need a GPU (we used an L4). Run `bench_app_route.py REL TS DATA FOLDS OUT de,en`, then `score.py OUT`; with `AUG=4` it uses turned and shifted pictures.

The formula numbers need MathWriting (CC BY-NC-SA, download from Google's release) and the TexTeller files; the harness that produced them was a scratch script and is not in the repo. To rebuild it, use the app's drawing rule from section 4 (`renderInkForTexTeller` in `lib/ink/ink_image.dart`) and the greedy decoder with cache in `lib/ink/texteller_decoder.dart`.

Licences, stated plainly: GLM-OCR is MIT; TexTeller and UniMERNet are Apache-2.0; MathWriting is CC BY-NC-SA and is used for measuring only; IAM is non-commercial, which is why TrOCR was dropped; GNHK is CC BY 4.0 with the credit given in section 3.6.
