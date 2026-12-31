# Are the concepts and relations read from a page right?

Runs the app's own prompt, parser, quote check and merge (`ConceptExtractor`, `mergeConcepts`, `GraphService`) over a folder of text pages
and writes sheets that a person judges by hand. Nothing here judges itself: a script cannot tell whether a relation is right.

## The bars

Set before anything was measured; they are not moved afterwards.

- **At least 80 % of the relations are right.**
- **At most 5 % of the merges are wrong**, of all of them and also of those that join different names (a plural, an abbreviation, the
  model's yes). The same name in two notes is the easy majority; counted only together it would hide the others.

Each is read per language and model, on the share of what was judged, and only when everything of that language and model is judged. The
95 % interval (Wilson) is printed beside it. It treats the lines as independent, which lines from one page are not, so the true interval is
wider.

## The pages

About 30, half English and half German, one folder a language:

    PAGES/en/binary-search-tree.txt
    PAGES/de/suchbaum.txt
    PAGES/SOURCES.md          (for each file: the address, the version or date, the authors' page, the licence)

A file is one note; its name is the note's title (so name it like a title). A line that says only `=== page ===` starts the next page.
Put pages of the same subject in one language, or there is nothing to merge. All of one language are read as one library.

No pages are in the repository yet. The sources proposed, with what their own pages say (looked at on 2026-12-28):

| source | licence as the page states it |
|---|---|
| [English Wikipedia](https://en.wikipedia.org/wiki/Wikipedia:Copyrights) | most text "co-licensed under the Creative Commons Attribution-ShareAlike 4.0 International License (CC BY-SA) and the GNU Free Documentation License"; some text only under CC BY-SA |
| [German Wikipedia](https://de.wikipedia.org/wiki/Wikipedia:Lizenzbestimmungen) | "Creative-Commons-Lizenz Namensnennung - Weitergabe unter gleichen Bedingungen 4.0", and the GFDL for compatibility |
| [Serlo](https://de.serlo.org/license/detail/1) (German school and first-year maths) | "Dieses Werk steht unter der freien Lizenz CC BY-SA 4.0" |
| [English Wikibooks](https://en.wikibooks.org/wiki/Wikibooks:Copyrights) | "Most of Wikibooks' text is dual licensed under ... CC BY-SA 4.0 and the GNU Free Documentation License"; "Some text may be only available under" others: check each book |
| [Open Data Structures](https://opendatastructures.org/) (Pat Morin, English) | "released under a Creative Commons Attribution License" (no version on that page: read the book's own notice before taking a page) |

Left out: **OpenStax**, whose books say they "may not be used in the training of large language models or otherwise be ingested into large
language models or generative AI offerings" without permission. German Wikibooks states CC BY-SA 3.0, which does not fit the app's licence
as directly as 4.0 does.

A page taken from these stays under its own licence, with its attribution in `SOURCES.md`; it does not become AGPL.

What these pages are not: notes. They are edited prose, so the results say little about slides, fragments or misread handwriting, and a
model may know a Wikipedia article by heart. **Never put anyone's own notes into the folder.** The run reads only the `.txt` files there.

## Running it

On Colab (`colab new --high-mem`, a GPU for a local model), not on a laptop. It needs Flutter, the Linux build tools of CI, and
`pip install onnxruntime tokenizers numpy`. The sentence model that the merge uses is downloaded into `BENCH_OUT`.

    BENCH_PAGES=PAGES BENCH_OUT=OUT BENCH_LLM=http://localhost:11434/v1 BENCH_LLM_MODEL=NAME flutter test tool/concept_bench/run_test.dart

- `BENCH_LLM` is any OpenAI-compatible address, `BENCH_LLM_KEY` its key. A local model is one served on the machine (Ollama, llama.cpp):
  that is not the runtime the app uses for its model on the device, so it stands for the model, not for the device.
- `BENCH_CONTEXT_TOKENS` as in the app's settings (default 0: the app's default for a service). `1500` gives the small windows and short
  answers the app uses with a model on the device.
- A new `OUT` for each model; a run does not write over sheets.

## Measuring again without the model

Each run writes every request and its raw answer to `OUT/answers.jsonl`. With `BENCH_REPLAY=that file` a request whose system and user
text are the same is answered from it (identical requests in their order), so a change of the parser, the gate or the merge is measured
without a GPU. Other requests go to the model, so a changed prompt asks only what changed; without `BENCH_LLM` the run fails at the first
of them. `BENCH_OUT` is a new folder all the same. The file holds the text of the pages, so it is shared under their licences.

    BENCH_PAGES=PAGES BENCH_OUT=OUT2 BENCH_REPLAY=OUT/answers.jsonl flutter test tool/concept_bench/run_test.dart

## Judging

`relations.csv`, `concepts.csv`, `aliases.csv` and `merges.csv` have an empty first column, `verdict`: write `right` or `wrong`. Judge with the page open.

- A **relation** is right when the page states it, between these two, of this kind and in this direction. True but not said there is wrong.
  A quote that is on the page but says something else is wrong.
- A **concept** is right when the page speaks of it as a thing of its own and the definition, if any, says what the page says.
- An **other name** (`aliases.csv`) is right when the page says that both names mean the same thing.
- A **merge** (one line: two ways a concept was found) is wrong when `a` and `b` are different things. The column `how` says what joined
  them: the same name, a plural or abbreviation, the text saying so, or the model's yes.

Then:

    python3 tool/concept_bench/score.py OUT [OUT ...]

It also prints how many lines of the model the gate dropped, and how many of them because the quote was not on the page. The bench looks
for the quote in the whole note, the app in the part of the note the model was given, so the app can drop a few more than are counted.

`stats.json` counts what became of the relations; `relationsMadeRelated` are the *part of* and *example of* made *related to* after the second
look, because their quote had no word that says so (counted before the limits of *related to*).
