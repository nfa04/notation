# The graph view: design

This is the design the graph view in the app (`lib/graph/`, `lib/screens/graph_view.dart`) is built from (for UML diagrams and the full class/pipeline map, see [docs/architecture/08-knowledge-graph-study-mastery.md](architecture/08-knowledge-graph-study-mastery.md)). It starts from
what OpenKnowledgeBase (`~/Documents/OpenKnowledgeBase`, Python) does and says what was changed and why.

## What OpenKnowledgeBase does

1. A document is cut into chunks; an LLM turns each chunk into *knowledge leaves* (title of 2-5 words, a tag - Fact,
   Explanation, Data, Method, Result, Claim -, keywords, a standalone sentence, the excerpt and where it is).
2. A leaf is embedded (its keywords only) and put in a tree of `KnowledgeNode`s. Every node owns a FAISS index.
3. After each ingest the tree is *sorted* again: distance-threshold clustering that gets stricter with depth, an LLM
   that names and routes the clusters, merging of nodes whose centroids are alike (> 0.95), nesting (> 0.9), removal of
   lonely nodes, and "lateral links" between nodes whose centroids are alike (> 0.9) but that are not kin.
4. The tree is drawn with igraph (Reingold-Tilford, circular layout) in a GTK drawing area, with pan and zoom.

## What is not good about it

* **The graph is mutable state.** Nodes, indexes and links are changed in place by one long pass; a failure half-way
  leaves a tree nobody can reason about, and any change means sorting again from the root.
* **The LLM sits in the middle of the structure** (naming, routing, consolidating). That makes the shape of the graph
  non-deterministic and slow, and impossible without a model.
* **Everything is recomputed**, nothing is kept per source: one changed paragraph means extracting its facts again,
  and the layout starts from nothing.
* **One tree, one idea of closeness.** A tree has to put a fact in exactly one place; the real structure (a fact that
  belongs to two topics, a note that points at another) is only approximated by the "lateral" links.
* The layout is computed while drawing and the drawing is tied to one toolkit.

## The design

Four layers, each a pure step over the one before, with what is expensive kept in the database:

```
 notes ──▶ 1 extraction ──▶ 2 vectors ──▶ 3 structure ──▶ 4 layout ──▶ view
          (facts, kept)    (kept)        (pure function)   (isolate, kept)
```

1. **Extraction** (`fact_extractor.dart`). Per note, only when the note's text changed (hash and prompt version kept in
   `fact_state`). The AI provider that is chosen (the same choice as everywhere: on the device, or a service; the graph
   screen shows who writes and has the switch) reads the note in windows - about 800 tokens for a small model, more
   for a service, cut at pages (slides) - with OpenKnowledgeBase's extraction prompt: abstract definitions,
   mechanisms, causes, rules and categories only; no fluff, situational examples or pointers to other slides; a title in
   the form "Parent Concept: Specific Mechanism"; a sentence that stands on its own (no pronouns, no "the slide says").
   The answer is one `Title | Tag | Sentence | keywords` line per fact (small models keep to lines better than JSON).
   A window with no usable line is asked again (twice), and a fact that still leans on its context ("It ...", "In this
   example ...") or repeats another is dropped. **Without a model there are no facts**: pieces of slides are not facts,
   and the person is told to set a model up. Facts are rows (`facts`), so they can later be listed and searched; the rows are not edited
   (what the person changes is changed on the graph, see *Editing by hand*).
2. **Vectors**. A fact is embedded by its title and its sentence (the keywords alone, as OpenKnowledgeBase embeds them, left out what is
   said of them), by the sentence model that is installed; without one a
   hashed bag of words stands in (`LexicalEmbedder`), so the graph is lexical rather than missing. Notes use the
   vectors that the sorting of notes keeps (`note_embeddings`).
3. **Structure** (`graph_builder.dart`, a pure function of nodes and vectors, so it is testable and repeatable):
   * *edges*: each node is joined to its few nearest neighbours above a similarity bar (mutual and strong ones weigh
     more); a note that links to another note (`note:<id>` in a text) is an explicit edge that always shows; two notes that cite the same source (`[@key]`, see the citations) are joined by an edge of their own (`cites`) that also always shows, the stronger the more sources they share - a source that more than 12 notes cite joins nobody; cross-note facts with differing normalized numbers and high word/vector overlap (`overlap >= 0.6` or `cosine >= 0.85`, capped at 200) emit a **`contradicts`** edge (`lib/graph/contradictions.dart`);
   * *fact tags*: `parseFacts` (`fact_extractor.dart`) accepts seven tags: `fact`, `explanation`, `data`, `method`, `result`, `claim`, and `definition`;
   * *communities* (topics): the Leiden algorithm (modularity) over the weighted edges, small ones folded into
     the nearest big one - no tree, so a fact can sit between two topics through its edges. Nothing is random (the same
     graph gives the same topics) and every community it finds is connected (`communities.dart`);
   * *themes*: the same algorithm once more over the topics, coarser. They are not shown or named: the layout only uses
     them to put the topics of one theme near each other. Neither resolution (topics 1, themes 0.3) is tuned on real notes;
   * *names* of a topic (`_nameTopics` in `graph_builder.dart`): tries (1) shared `"Parent: ..."` prefix (facts only, `>= 50%` & `>= 2` members), (2) most central non-nameless member title, (3) TF-IDF telling words against all topics, (4) `#n`;
   * *topic hubs*: one node per topic with at least 3 members, joined to them; *note hubs* (optional): a note joined
     to its facts. This gives the hierarchy OpenKnowledgeBase has (topic - fact, note - fact) without moving
     anything around.
4. **Layout** (`graph_layout.dart`). Force-directed (Fruchterman-Reingold) with repulsion limited to a grid of
   neighbouring cells, so it is O(n) per step and runs in an isolate; it starts from a seed where each topic has its
   own place on a spiral, so it settles in few steps, and the result (positions) is kept with the graph.

A built graph is kept (`saved_graphs`: a name, the kind - notes, facts or concepts -, the folder it was made of, when, and the graph with its
layout) and the view shows the kept graphs as **tabs**, so one can switch between them without making them again. **A graph is never
made on its own** (a blank one, to be filled by hand, holds nothing to make): the "+" button (or "Generate graph" while there is none) asks for the kind, the notes to use and the sliders, runs the
steps (with progress and a stop button) and keeps the result as a new tab, named after its kind and folder ("Facts: All notes", with a
number when that name is taken). The menu of the tab in front renames it, makes it again in place (same kind and folder, newer picture,
same name) or deletes it (the notes and facts stay). A stopped or failed run keeps what there was. The tab in front is remembered while
the app runs; what was chosen or filtered in a graph starts again when another tab comes to the front. Version 50 databases had one
graph per kind (`graph_snapshots`): the migration turns each into a tab named "Facts" / "Notes".

**Between devices.** A kept graph goes by a `uid` that is the same on every device of the profile (the tab's number is only this
device's) and has an `updated_at` (made, made again or renamed). It travels with the rest of the profile sync (see
[profile-sync.md](profile-sync.md)), over a direct connection and through a cloud folder alike: the manifest has a line for each graph
(`SyncGraph`: uid, name, kind, folder, when), the picture is asked for only when the other device's line is newer, and a removed graph
leaves a tombstone (`graph` in `sync_tombstones`) so that it goes from the other devices too and does not come back. A graph is taken
over **as a whole and the newer wins** (a tie goes to the lower device id); unlike a note no copy of the older one is kept, because a graph
can be made again. Graphs of concepts are listed under a key of their own (`cgraphs`), which versions that do not know the kind never read,
so they are not sent to them. So a rename on one device and a new picture on another at nearly the same time end as one of the two. A picture that
cannot be read, or whose kind is not the one its line says, is not taken over. The pictures are never part of a share (a share's library
has no graphs), and, like notes, travel sealed. A graph made, renamed or removed here tells the sync (`graph:<uid>` on
`NoteRepository.changes`), one the sync took in does not (no echo). The tab list is read again whenever the view opens; a graph that
arrives while the view is open shows the next time it is opened.

**Export.** The menu of a tab saves the whole graph as it is shown, with the person's edits (what the filter hides is included), as a file (`lib/graph/graph_export.dart`):

* *JSON*: `{format: "notation-graph", version: 1, name, kind, madeAt, embedder, topics: [{id, label, size}], nodes: [{id, type, label,
  detail?, tag?, topic, note?: {id, title, page}, x, y, size}], edges: [{source, target, type, weight}]}` (a concept also has `aliases`
  and `places` with quotes, an edge of type `relation` its `relations` with evidence); an edge names its nodes by
  `id` (a link drawn by hand has the type `user`), `page` counts from 1, `x`/`y`/`size` are the layout the app drew.
* *SVG*: a picture on white with the lines (a contradiction red and dashed, links and shared sources stronger), the nodes in the colour of
  their topic (a note among facts a square, a topic hub with a ring), the names of topics and notes beside them (and of the facts while
  there are at most 300 nodes), a list of the topics to the right, and each node's text as a `<title>` that a browser shows on hover.

Three kinds, because they answer three questions:

* **Notes**: one node per note, edges from similarity and links, colour by topic (or folder).
* **Facts**: one node per extracted fact, topic hubs and optionally note hubs; selecting a node shows the sentence and the
  note and page it came from, and opens the note there.
* **Concepts**: one node per thing the notes speak of, and lines for the relations the notes state between them (below).

## Concepts and their relations

**The relations are read by an AI model and can be wrong.** A check (below) makes sure the quoted words are in the note; it cannot tell
whether they say what the model claims. How often relations or merges are right has not been measured: `tool/concept_bench/` is there to
measure it. None of the numbers in this section (shares, similarity bars) is tuned or measured on real notes.

**Extraction** (`concept_extractor.dart`). Per note, only when its text changed. The chosen AI model reads the note in windows of 1600 to
4800 characters (by what it can read at once; at most 40 windows a note, spread evenly over a longer one) and writes lines: a concept
(name, kind - concept, method, theorem, person, event, term -, a one-sentence definition, a quote) or a relation (from, one of *is a*,
*part of*, *requires*, *causes*, *used for*, *contrasts with*, *example of*, *related to*, to, a quote). A window with nothing usable is
asked again twice.
An answer that reaches its limit is asked for once more with twice the room, and what is half written at its end is then left out.

**Runaway answers** (`RunawayWatch`). A small model often goes on listing what it has listed until it reaches the limit. The answer is
watched as it is written (`onPartial`): after 20 lines in a row that say nothing new (a concept with a name written before, the same
relation between the same two, the same way round, or a line the parser makes nothing of that was written before) that one request is
ended, by a cancel of its own and not the person's. The whole lines written until then are used, and the window is not asked again for
more room. A provider that gives no text before the end answers as without this. The 20 comes from kept answers of five runs (a 4B and
a larger model): whole answers have at most 3 such lines in a row, apart from three that were going round in circles themselves and lose
nothing the quote check would keep by being ended. In the 4B run it ends all 16 answers that reached the limit, saves more than half of
all the text written and loses no relation.

A third kind of line gives **another name** of a concept, when the text itself says so.

**The quote check** (`QuoteFinder`, `gateConcepts`). A line counts only when its quote is found in the window it came from: at least 75 %
of its words, in order and close together (a quote of up to three words whole), a few wrong letters in a longer word allowed (misread
handwriting). The place found gives the page. A relation is kept between two concepts of the note; an end that was not listed as a concept
is made, without a definition, only when the quote names it. Another name is kept only when both names stand in the quote and words there
say so (*also called*, *synonym*, a translation in brackets, and the like, in the five languages of the app; `concept_names.dart`;
*known as* without *also* or *sometimes* does not count after *a X*, and a bare *or* never does; an abbreviation counts, and its plural is the same concept; after *such as* what is listed is a kind of what stands before it; a relative clause after *a X* names it only with *also* right after the pronoun); an *is a*
whose quote says that becomes another name, as does any other relation where the words are sure and close. A line whose words give one end as another name of something they do not name, or say that the one is not the other (*contrasts with* aside), is left out, as is one between two forms of one word, one with a single letter or a running time at an end, and *requires* where *used for* says the same of the same two. The words decide some more: "is a special case (kind, type, variant, form, instance) of" makes any specific relation *is a*; with *example of*, what the quote gives as the example (after "such as", "for example" ...) is turned round or left out; nothing *is a* mere "concept" or a whole field (it may be part of one); a bound like `Θ(…` is notation, as a running time is, and a function like `BF(t)` is an example of nothing. *Related to* needs both names in its quote and no other relation between the two, and a note
keeps at most as many of them as it has other relations (three at least), a concept at most three.

**The second look.** Every kept relation that claims a direction (all but *related to* and *contrasts with*) is put to the model again:
its quote, then a choice of the statement as it was read (always first), the same the other way round, for *part of* "is a kind of", for
*is a* and *example of* "two names of the same thing", and "none of these". It stays, is turned round or becomes *is a*; "two names" and
"none" drop it; with no answer it becomes *related to*. 10 relations go in one request, more where that would take more requests than the
note has windows, so reading a note takes at most two requests for each of its windows (which is what the dialogs say and the background
reading counts). If the request fails or is stopped, nothing of the note is kept.

**After the look**, *part of* and *example of* keep their kind only if the quote has a word that says so beside the two names (*part*,
*consists*, *step*, *Teil-*, *besteht*, *hat* ...; *example*, *such as*, *Beispiel* ...; in the five languages, `concept_names.dart`).
Otherwise they become *related to*: under its limits, and before the other *related to* where a limit bites (`demoteUnsaid`).

**Merging** (`concept_merge.dart`, pure and repeatable). Mentions are one concept by their name, without case, accents and punctuation; a
plural joins its singular only where the singular is written too; an abbreviation written beside a name joins it, unless it stands for the last words only (*Production of adenosine triphosphate (ATP)*); what a note calls by
another name joins it, unless the person said no. One name with
definitions far apart (cosine below 0.35) is two concepts (a *kernel* twice). Names that differ but whose definitions are close (0.82, or
0.65 when one name is inside the other), both with a definition and never mentioned in one same note, are put to the model as "are these the same?": at most 3 questions per concept, 20 per request, 10
requests a run, the closest first. The answers are kept, so a pair is asked once. Without a sentence model no name is split into two, and
only names inside one another are asked about.

**The graph** (`concept_graph.dart`). A concept mentioned once with no definition and no relation is left out. Lines of likeness count for
less here: the bar is high (0.6, without a sentence model 0.45), a node has at most two, at half the weight.

**Storage** (schema 92; `concept_repository.dart`): `concept_mentions`, `concept_relations`, `concept_state` (what a note was read
from), `concept_same` (the yes and no answers) and `concept_wrong` (relations taken out). They are derived from the notes: not synced, not
shared, not in backups, and gone with the note or its locking, as are kept names that no unlocked note mentions any more.

**Edits and removed relations.** A concept graph is edited like any other (below). In addition two things are told to the concept layer
itself, so that they hold in graphs made later and in the look-up of concepts: merging two concepts by hand, and removing a link between
two (*Remove this link* in the concept's panel, or unjoining them). A removed relation stays out whatever other names the two go by; the
concepts stay. Undo, or bringing the link back, forgets it. These are kept on this device; the edit of the graph itself syncs like other
edits.

**Looking one up & related modules.** The assistant and agents on the computer can ask for a concept, or for how two are connected (`concept_answer.dart`, `concept_index.dart`, `concept_lookup.dart`, `concept_rank.dart` personalized PageRank, `connecting_question.dart`, see [mcp.md](mcp.md)); the answer quotes the notes and says who read the relations. `echoes.dart` / `echo_prefs.dart` and `join_reason.dart` power cross-note echo surfacing. Concept anchors store `'note'` only when the label is unique to a single note so locking it pulls the edit into its encrypted block. Single-graph workspace tabs use `GraphView(pinned: true, graphId: ...)` with `onOpenCited` quote highlighting.

## Looking at a big graph

* **Overview** (`graph_overview.dart`): a graph that shows more than 60 nodes in at least 3 topics opens as one bubble per topic. Tapping a
  bubble, or zooming in, shows the nodes; zooming out brings the bubbles back.
* **Focus**: tapping a node shows it with what is 1 or 2 steps around it, with all their lines; *Escape* or back returns along the way
  taken.
* **Fewer lines** (`graph_skeleton.dart`): written lines (links, sources, relations, lines drawn by hand) are always drawn. Of the lines of
  likeness only the strongest are: enough to keep together what hangs together, and two for each node. A chosen node shows all of its own;
  *Show all links* in the filter shows everything.
* **Learning order** (`prerequisites.dart`): *What do I need first?* on a concept lists everything it rests on by *requires* relations, the
  first things first, each with the words of the notes that say so, coloured by what you know of it. Relations that run in a circle cannot
  all count for an order: the weakest of a circle is left out of the order and listed as such.

## What changed, updating, and reading in the background

On the device that made a graph, it keeps for each note a stamp and a hash of the text read (`graph_changes.dart`). When notes were added,
changed or removed since, a line over the graph says how many, with **Update** (and a button that puts the line away until the notes change
again). Update makes the graph again from the same folder; if anything is sent to an AI model a dialog first says about how many requests,
to which model (without a number when it is not known what changed). Only changed notes are read again. A graph made on another device, or an earlier picture brought back, says it is not known
what changed.

**Background reading** (`graph_reader.dart`, *Settings*, off unless switched on; not in the browser) reads changed notes for kept concept
graphs ahead of time, so that Update is quick. It does not change any graph. One note at a time, only a note left unedited for 10 minutes,
only while the app is in front and nothing was touched for a minute, on a phone or tablet only while charging, and with at most a set
number of requests a day (50 unless changed), metered via `meteringRequests` (`_Metered`). Consent is bound to the destination (`graph_background_destination` / `graphReadingOnDevice`): this device, or one service; see
[privacy.md](privacy.md).

## Editing by hand

A graph can be changed by hand (`graph_edits.dart`, pure; `graph_edit_store.dart`; the edit mode of the view is
`lib/screens/graph_editor.dart`): add, rename, change the text of, delete and merge nodes, join and unjoin them, move one to a topic, drag
it to a place, **pin/unpin** a node or topic hub (`pin: true` keeps exact uncentered coordinates in `layoutGraph(pinned: ...)`), and add, rename, merge and delete topics. Deleted and merged things and removed links can be brought back
(*Hidden items*), and steps are undone and redone while the view is open. It needs no model and works with the AI off.

The graph that was made is never changed. The edits are rows of `learning_items` in the group `g:<graph uid>`, one for each thing changed,
and are laid over the picture when it is shown (`GraphService.load`; `loadRaw` gives the graph as made, which is what making it again and
comparing use). So they survive *Generate again* and a newer picture from another device. A node of a made graph has no lasting id, so an
edit remembers what it meant: a note by its id; a fact by its id and sentence, else the same sentence in the same note, else a sentence of
that note with at least 60 % of the same words; a topic by its members (60 % in common, 40 % when the name is the same). What the person
added has ids of its own. This cannot always succeed (a changed note, another model): an edit that finds nothing is kept and listed (*N
edits no longer fit*), to be attached to another node or topic, kept as the person's own, or discarded.

A **blank graph** (*New blank graph* in the view, the library and the Learning hub's *Maps* tab) is a `saved_graphs` row of the facts kind
with the embedder `manual` and nothing in it; its whole content is edits, and it has no *Generate again*. Deleting a graph deletes its
edits.

The edits go between devices row by row (the later change of a row wins), over a direct connection and a cloud folder, apart from the graph
itself, and are in the library backup. A device with an older version of the app is sent none of them: it shows the graph as it was made,
and a blank graph as empty.

## Layout, making a graph again, and the build step

* *Build*: the similarity of all pairs (the one quadratic step, 96 % of the build) runs over one array of the vectors (zero-padded to a
  multiple of four), tile by tile so that a tile stays in the cache, four numbers at a time (`Float32x4` on native; the browser build keeps
  a scalar loop because the types are emulated there). 6000 nodes of 384 numbers: 10 s before, 2.7 s after (JIT, synthetic vectors).
  `test/graph_nearest_test.dart` checks the edges against a loop over all pairs.
* *Layout* (`graph_layout.dart`): stops when the nodes hardly move, then pushes apart dots that touch (`test/graph_layout_test.dart`).
  A graph made again starts from the places of the old one by node id (`placesOf` / `start`): new nodes begin among their placed
  neighbours, the run is cool and short, and a graph that shares less than half of its nodes with the old one is laid out afresh.

## The graph library, earlier pictures, comparing

When a graph is made again (or a newer picture from another device takes its place) the picture it had goes into `graph_versions` (schema
57; the newest five per graph, `KnowledgeRepository.keptVersions`; **this device only, not synced**; removed with the graph). The graph
library (`lib/screens/graph_library.dart`, the button in the app bar) lists every graph with its pictures: open, rename, delete a graph;
compare a picture with the graph in front, bring a picture back (the current one takes its place in the list, and the graph counts as
changed, so the other devices take it over), delete a picture.

`graph_diff.dart` (pure): the nodes of two graphs are told apart by id, so graphs made of the same notes line up (a fact's id is its row;
re-extracting a changed note gives it new rows, which is why changed notes show as gone + new). It gives new / changed (title or text) /
gone nodes, links that appeared or went between nodes both graphs have, and topics that came or went by name. Topic hubs and their
`member` / `source` lines are left out (their ids are numbers of the run). The view shows a bar ("Compared with ...: n new, n gone, n
changed", with a sheet that lists them), rings new nodes green and changed ones amber, and shows it by itself after "Generate again". The tab menu's "Compare
with..." offers the earlier pictures and the other graphs of the same kind.

## Naming topics, and the sentence model

A topic is named by its most telling words; the generate dialog can instead have the AI model name them (`topic_namer.dart`: one request
for up to 20 topics, "number | name" lines, titles of the 8 best joined nodes as the evidence; only when a model is ready). The model never
decides which node is in which topic, so the graph is the same with or without it. A name is marked in the picture (`GraphCluster.named`);
when a graph is made again a topic whose members overlap (Jaccard >= 0.6) with a named topic of the old picture keeps that name and costs
no request. A failed request leaves the words and says why in the notice. Graphs made without the sentence model (`embedder == 'lexical'`)
show a bar saying topics follow shared words; the generate dialog says so before making one.

## Is it possible in Flutter?

Yes. Nothing here needs a native toolkit: the layout is plain Dart in an isolate; drawing is a `CustomPainter` under an
`InteractiveViewer` (pan, pinch, wheel zoom), with edges and labels left out when they are off screen or too small to
read, and a node found for a tap through the same grid the layout used. A graph of a few thousand nodes draws in one
frame; beyond that the view draws only the strongest edges. That is why the design keeps layout and structure out of the
widget.

## Filters

The filter button (top right of the picture, with a badge for the settings in use) narrows what is *shown*; nothing is made again
and the layout stays. `GraphFilter` (`lib/graph/graph_filter.dart`, plain Dart) leaves out nodes and lines:

* *Kinds of fact* (Definition, Data...) and *notes* (a topic stays while one of its nodes does).
* *Lines*: by kind (similarity, links written in notes, same source cited) and a weakest similarity.
* *Hide topics and notes as nodes* (the facts alone), and *hide nodes without lines*. A topic with no node left to join always goes.

Search, the topic list and the neighbours of a chosen node work on what is left. The filter starts again with another mode or a new graph.

## Study tools

Taken from OpenKnowledgeBase's flashcard, question, grade and search prompts, on top of the facts (and, in a concept graph, the
definitions and relations stated in the notes). Selecting a topic (or
nothing, for all of them) offers **Flashcards**, **Quiz** and **Ask the assistant** (`lib/graph/study.dart`, `lib/screens/graph_study.dart`):

* *Flashcards*: the facts go to the model in batches of 10 with the assistant's flashcard prompt. Each card cites the fact it was made from
  (`[n]`; by word overlap when the model leaves it out) and is kept in the deck of that fact's note, with the page, among the note's other
  cards; it is gone through in the normal review screen (`ReviewScreen`, `cardIds`). Facts with no note go to the old deck of the graph.
  Offered only when flashcards are on.
* *Quiz*: comprehension questions with a reference answer, each citing its fact. They are kept as a saved quiz and taken in the quiz runner
  of the Learning hub (`lib/screens/quiz_runner.dart`), where they can be edited and taken again. The student answers in words and marks the
  answer, or has the model grade it (score 1-10, correct, feedback; the idea counts, not the wording). Every marked answer about a note is
  kept as evidence at the place of its fact (`mastery_log`), and a wrong one also becomes an Again card in that note's deck, with its page.
* *Ask the assistant*: goes to the notes assistant, which answers from the notes themselves and shows where; the graph answers nothing itself.

Flashcards and questions are made when asked for (they need a model that is ready; the facts are what is sent, not the notes); what is kept
is the cards, the quiz and the evidence of its answers. Facts of locked notes are left out of a quiz. See [mastery.md](mastery.md) for how that evidence is used.

## What I know

A toolbar button (the graduation cap, shown when cards or the study plans are on) turns on the *What I know* lens
(`lib/screens/graph_view.dart`, reading `MasteryService`, see [mastery.md](mastery.md)):

* Each topic's nodes are coloured by its recall: red below 60 %, amber up to 85 %, green above, grey when nothing was tried there (unknown is
  not 0). A legend under the toolbar says so.
* The picker in the legend row chooses *Today* or one of the plans: the colours then show the recall on that plan's exam day, and topics with
  no place in the plan's included parts are dimmed.
* A topic's panel says "Recall r % · n due · w weak" (or "Not tested yet"), in which plan parts the topic lies ("In plan X: part"), and has a
  **Review due** button that goes through the due cards of the topic's places. It is there for graphs of notes too.
* "Show in graph" on a part of a plan hands the graph a `GraphFocus` (through a notifier of the shell): the lens turns to that plan and the
  part's weakest topic is chosen.

The lens needs no model; only the Quiz button does.
