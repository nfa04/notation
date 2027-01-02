# Does the assistant find what was asked about?

Asks the real assistant of all notes (`AssistantChat`, `NoteKnowledge`) about a thousand questions over a made library of about 550 notes, with a
model that only keeps what it is sent, and looks whether the text with the answer is in it. No language model answers anything.

- `make_library.py DIR` makes `library.json`: courses of five notes ("Lecture 1" to "Lecture 5"), single notes and short readings in five languages, as
  written documents, text boxes, PDF text and handwriting with about 10 % of the letters misread. Texts and questions are of `google/xquad` and
  `facebook/belebele` (CC BY-SA 4.0); they are downloaded, never committed, and nothing of anyone's notes is in it.
- `library_test.dart` asks: `BENCH_DIR=DIR BENCH_MODEL=minilm|english|e5 BENCH_OUT=FILE flutter test tool/retrieval_bench/library_test.dart`. To measure an older
  version, copy this folder into a checkout of it.
- `BENCH_MODEL=none` asks without a sentence model: it needs no model and no Python packages for it. Each line of the answers carries `sent`, a hash of
  the whole text the model was given, so two versions that must give the same text can be compared line by line.
- `embed.py` is the sentence model (the files the app downloads, by ONNX Runtime in Python).
- `score.py before=FILE after=FILE` compares.

Run it on Colab (`colab new --high-mem`), not on a laptop on battery: it needs `onnxruntime tokenizers pandas pyarrow` and the Linux build tools of CI.

## The boost by the relations between concepts

The setting `assistant_follow_concepts` (`conceptBoostSetting` in `lib/ai/note_knowledge.dart`) is on unless switched off. Run each set twice,
`BENCH_BOOST=0` and `1`, and compare with `score.py off=FILE on=FILE`. The boost needs concepts: `concepts-SET.json` in `BENCH_DIR`, which the first run with `BENCH_BOOST=1` makes with the
model at `BENCH_LLM` (an OpenAI-compatible address; `BENCH_LLM_MODEL`, `BENCH_LLM_KEY`, `BENCH_PARALLEL` for several requests at a time, and `BENCH_ANSWERS`, a file that keeps every answer, so that a run that was broken off goes on where it was). Without concepts the two runs are the same by construction.

For the multi-hop set, `make_multihop.py MUSIQUE.jsonl DIR` makes `multihop.json` from a MuSiQue file (not downloaded by it, never committed);
run with `BENCH_SET=multihop`. Its questions are in English only and written to need several paragraphs, unlike most that people ask.
MuSiQue ([official repository](https://github.com/StonyBrookNLP/musique)) says: "MuSiQue is distributed under a CC BY 4.0 License".

Results (2027-01-01, concepts read by qwen3.5 4B, MiniLM). The limits set beforehand were at least +5 points on "every step reaches" and at most
0.5 lost on any line of the ordinary questions. Both were missed by a little; it is on by the decision of the app's author, as a setting.

| in %, room 3 500 / 48 000 | without | with | |
|---|---|---|---|
| multi-hop: every step reaches (200) | 13.5 / 18.5 | 18.0 / 23.0 | +4.5 (about ±3.5); 10 won and 1 lost / 11 won and 2 lost |
| multi-hop: share of the steps (200) | 47.1 / 53.4 | 50.3 / 56.7 | +3.2 / +3.3 |
| the text with the answer reaches the model (400) | 96.5 / 96.5 | 96.2 / 96.2 | one question lost |
| of these, answers in handwriting (140) | 92.1 / 91.4 | 91.4 / 90.7 | the same question |
| at least half of the right passage, question in another language (200) | 51.0 / 57.0 | 51.5 / 57.5 | one question won |

All other lines were the same, and so was the time.

## Results (2026-12-25)

`before` is the app at 3cacad0, `after` the better-retrieval branch; both with the MiniLM model. Share of the questions, in %, with the room of a cloud
model (48 000 characters at the default size) and of the model on the device (3 500).

| | before, cloud | after, cloud | before, device | after, device |
|---|---|---|---|---|
| the text with the answer reaches the model (400) | 76.2 | 96.8 | 75.0 | 96.5 |
| of these, answers in handwriting (140) | 48.6 | 92.1 | 47.9 | 92.1 |
| the link to it is right, and no other note has the same mark | 89.2 | 97.5 | 89.2 | 97.0 |
| at least half of the right passage, question in the language of the note (200) | 69.5 | 95.5 | 69.5 | 94.0 |
| the same, question in another language (200) | 47.5 | 60.0 | 47.0 | 51.5 |
| "Summarise this course": notes given (22) | 17.3 | 100 | 17.3 | 100 |
| overview of a subject: notes given (42) | 62.9 | 100 | 56.2 | 100 |
| comparison: something of both sides (42) | 64.3 | 100 | 38.1 | 100 |
| nothing is given when nothing fits (120) | 0 | 0 | 0 | 0 |

- **Handwriting passages of 320 characters** were chosen here, on the questions with an even number; on the odd ones they were better than 700 too.
- **multilingual-e5-small** (centred, with the app's limits as they are; passages of 700) was no better in the same language and worse across languages (45.5 against 54.5 for MiniLM with the
  same passages, cloud), so it is not on offer.
- Letting the word search count for less when few of the words of a question are in the notes made things worse.
- **Questions the notes do not answer** were given passages all the same (the 0 above). Since then a best passage has to reach a limit (`_fits` in
  `lib/ai/note_knowledge.dart`, set on half of the questions). Of 905 such questions with the standard model 21 % are now given nothing and 52 % a few passages with the
  word that they may not fit; with the English model 49 % and 39 % of 217. It costs: answers that reach the model 96.8 -> 96.5 %; right passage for a question in another
  language 60.0 -> 56.5 %, in handwriting 75.6 -> 63.4 % (5 of 41); 4.5 % of the questions the notes do answer come with the doubt or with nothing. The scores of answered and unanswered
  questions overlap, so a stricter limit hides real answers: emptying 9 in 10 of them would lose about 40 % of the right passages across languages.
- The texts are clean encyclopedia and news paragraphs and the misreadings are made up: the differences say more than the numbers themselves.
