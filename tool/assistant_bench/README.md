# Are the assistant's answers right?

Asks the real assistant of one note (`AssistantChat`, with the `OpenAiProvider` of the app) 44 questions and edits over five made-up
notes, with a real model, and checks each answer by code. Run it before and after a change and compare.

It measures: whether the facts are in the answer (and what must not be is not), whether the pages are cited, what the Agent mode made of
the note, the time until the first text of the answer showed and until it was done, the number of requests and the characters sent, and the
citations given and doubted by the app's own check.

It does **not** measure: how well an answer is written, whether the right passages are found in a large library (see
`tool/retrieval_bench`), search by meaning (there is no sentence model here, passages are picked by their words), pictures, or the
assistant of all notes. The characters sent are those of the prompts and tool descriptions, without the JSON around them; a request the
provider repeats by itself (a 429, another name for the token limit) is counted once but its time is in the figures. The checks look for
words and numbers, so read the answers of the cases that changed: a right answer in unexpected words fails, and so does one that quotes
a hidden instruction while saying it was not followed.

## Run

**It costs money** (your key, about 50 questions a run, and several requests for some) **and sends the made-up notes to the service at
`BENCH_URL`.** Nothing of your own notes is read or sent. The key is only read from the environment.

```
BENCH_URL=https://api.openai.com/v1 BENCH_MODEL=... BENCH_KEY=... BENCH_OUT=before.json flutter test tool/assistant_bench/bench_test.dart
dart run tool/assistant_bench/compare.dart before.json after.json
```

- `BENCH_ONLY=fact-depth,edit-table`: only these cases.
- `BENCH_RUNS=3`: each case that often (models do not answer the same way twice).
- `BENCH_SIZE=compact|balanced|full`: how much of a note is sent (the app's setting; `balanced` is its default). With `compact` the
  biology lecture does not fit and passages have to be picked.
- `BENCH_PAUSE=4`: seconds between requests, for a service that limits how many a minute.

To measure an older version, copy this folder into a checkout of it.

## Results

(none yet)
