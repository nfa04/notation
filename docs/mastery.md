# What is known: mastery

One measure of how well a place in the notes is known, read by the plans for exams, the graph and the Learning hub. It is worked out from
what the person did (cards answered, quizzes graded, exam questions marked), never guessed from the notes themselves. Code:
`lib/review/mastery.dart` (pure Dart: places, the index), `mastery_repository.dart` (the evidence log), `mastery_service.dart` (keeps the
index current), `topic_places.dart` (which graph topic lies in which plan part). For architecture and UML diagrams, see
[docs/architecture/08-knowledge-graph-study-mastery.md](architecture/08-knowledge-graph-study-mastery.md).

## Places

A **place** is a note and a page in it (zero-based), or the note as a whole (`Place(noteId, page)`). Everything that can be known sits at a
place:

* a card has the note it is kept with and the page it was made from (cards of the graph's old deck, pictures and Anki decks have none);
* a plan part is the pages `fromPage..toPage` of its note, or its note as a whole when it has no pages (`MasteryIndex.placesOfUnit`);
* a graph topic is the places of its facts (a fact with no page is its note), or its notes in a graph of notes (`placesOfTopic`);
* a course is its notes.

A place with a page takes the evidence of that page and of its note as a whole; a place without a page takes everything of its note. A
rollup counts each piece of evidence once, however many of its places it matches.

## Evidence

* **Cards.** Their FSRS state (stability and last review) is the evidence; a card never answered counts only in the card counts (cards,
  due, unseen). The cards come from the notes' decks, from flashcards made on a graph topic (kept in the deck of the fact's note) and from
  wrong quiz answers (an Again card in that note's deck).
* **`mastery_log`** (database schema 73): one row for each marked quiz answer (`recordQuizAnswer`, from the quiz runner: any saved quiz,
  for the questions that name a note) and each marked practice-exam question (`mock_exam_screen`): note, page (or none), time, score 0 to 1, kind (`quiz` or
  `mock`) and where from. Rows are only ever added, and go with their note. The id is random, so that two devices never make the same one.
  An oral exam writes one row for each answered question (kind `quiz`, `ref: 'oral'`, follow-ups included): 1 right at the
  first try, 0.5 half right, with a follow-up or after an example answer, 0 wrong or an example shown and not answered; a skipped or unmarked
  question writes none.
* **Problem sheets** (`lib/review/problem_sheet.dart`): a checked or marked problem writes a `quiz` row on each place it is about (else on its page of
  the sheet) - the row is kept at the problem's page of the sheet and names the problem, and counts where the problem is about at the time it is
  read, so it follows a place found or changed later, on any device: right without help 1, after a hint or a mistake 0.5, wrong or the solution asked for 0. Setting *Done* writes nothing. Here the id is
  made from the problem, the place and the score, so checking the same problem again does not add up. A question of a past paper marked in a
  practice exam counts for its places in the notes.

**Pages that move.** Rows keep the page they were written with (evidence is never changed). Each change of the pages of a note is added to
`page_moves` (database schema 90, synced as a union like the log, `PageMoveSync`), and the repositories give every card, log row, cited place
and quiz question on the page it is on now (`lib/core/page_moves.dart`). A study plan's parts keep where they were and are worked out from
that. While a page is deleted its evidence counts for the note as a whole; Undo and going back to an earlier version bring it back to its
page. An app of an older version keeps showing the old page. In a live session a notebook's page changes are told to the others
(`renumber`), so that their own study data follows too. The coach's notes on a page, a part split by hand and the question a practice
exam keeps follow too. Where a sync takes in another device's version over pages moved here and those
moves do not survive, they are voided (`keepMovesInStep`), so that the study data stays with the pages there are.

A card counts for its source note whichever deck it was moved to; a card written into a deck made by hand has no note and counts
nowhere. A suspended card is left out of the reviews, but what was answered on it stays evidence. It is never counted as due (the total
number of cards still includes it).

## Recall

`MasteryIndex.recallAt(places, when)` gives a `Mastery`: the chance of remembering, how much of it is known at all, and the counts of cards
(all, due, weak, never answered), with when something was last answered.

* A card's recall is its **FSRS-6** retrievability (`lib/core/fsrs.dart`, 21 default weights) at `when` (so it counts what has faded by an exam day). A card from before FSRS uses its
  interval as its stability.
* The log rows of one place are replayed through FSRS in the order they happened, as answers (a score of 0.8 or more is Good, 0.5 or more
  Hard, else Again) on a card that was never seen. That gives one stability and one last time for the place, which fades like a card.
* The recall of a set of places is the mean of these, weighted by the answers behind each: a card counts `clamp(reps + lapses, 1, 10)`, and
  the log of a place counts its rows, at most 10. So a card answered thirty times is not three times as certain as one answered ten times.
* **Unknown is not 0.** With no evidence the recall is `null`, and every surface says "Not tested yet" (grey) instead of showing 0 %.
  Below `weakRecall` (0.6) a place is weak; a part is *fading* when it is fine today and below that on the exam day (`isFading`).

## Rollups

The index is asked for any list of places: `forUnit` (a plan part), `forTopic` (a graph topic), `forNote`, `forNotes` (a course), and `weakestAt`, at today
or on any day. `dueCardIds(places, when)` gives the cards to go through for those places (what Practise and Review due open in the review
screen). `bestGraphFor` ranks covering graphs `facts > concepts > notes`, then preferred, then newest ID. `MasteryService` builds the index from the cards and the log, and builds it again a moment after either changes; it is a
`ChangeNotifier`, so each screen listens to the one index and they cannot disagree.

## Plans

* **Readiness** is coverage times recall on the exam day: each part counts what is covered of it (learnt, and gone over) times its recall
  on the exam day (1 when nothing was tested), weighed by how long the part takes to learn. The plan says "Covered c % · recall on exam day r %".
* **Coverage** comes from the sessions, or from strong checked results where these show more (`MasteryIndex.provenShare`); the two are not
  added up. A page is covered by results when the last logged answer there was right (0.8 or more) and the last three average at least 0.8;
  a part counts the share of its pages that are. An answer about the note as a whole covers no page. A part without pages needs three right
  answers in its note, and three for each part of the plan that goes by that note as a whole. Cards do not cover anything: they are graded by
  feeling. The plan says "Covered by your results: n %" where they add to the sessions. It is worked out each time and never written into the
  plan, and the booked sessions stay as they are.
* The **marker** on the ring (what the sessions that are over promised) is scaled by the same recall, so that a ring below it is behind by
  the same measure.
* **Pace** (on track, ahead, behind) compares coverage with coverage: a poor recall does not by itself say "behind".
* **Rebalance.** A new plan gives a part whose recall on the exam day is below 0.6 one and a half times the going-over and practice time, and
  one above 0.9 seventy per cent (`masteryFactor`). Session quizzes ask the weakest facts first.
* **Gaps** are the parts that are weak now or on the exam day, or fading (`StudyPlanner.gapUnits`); a plan asks to be made again when
  parts turned weak or fading since it was approved (kept per device).

## Guided sessions and routines

A session (of a plan, or "Study now" for any note or course) is gone through in the steps of a **routine**: overview of the parts and their summaries, a few warm-up questions, the pages, a standalone `StepKind.coach` step, the flashcards that are due, a quiz, the maths mistakes, oral exam, and steps of the person's own (with optional `Routine.byPart` interleaving). **Four** routines come with the app (`Routine.builtIns`): **Guided**, **Quick review**, **Exam drill**, and **Coach & recall** (`coach, cards, quiz`); they can be changed, reset and copied, and the person makes their own. One is the default, a plan can use another, and the routine can be switched while studying. The plan decides which parts and how long; the routine decides how they are worked through. They are kept in `learning_items` (group `routines`), so they sync.

* The **slides** step shows the pages of the session's parts as one deck, one slide at a time (`lib/screens/slide_pager.dart`): swipe, arrow keys, page up and down, space or the arrows on screen; a strip of thumbnails (left out where the screen is low), a grid of all slides and a "7 / 40" counter; two fingers zoom. A part of a written document is one slide with its text. Above the slide are the title of its part with *Walk me through* and *Open in the editor* (which opens at that slide). Where the coach is available, a *Read myself / With coach* switch (kept on the device, not synced) stands above the slides: with the coach, a button for each part starts the walk in the editor, with all slides below (a tap on one reads it). A walk gone through to its end and left with *Back to the session* marks the step as done once every part of it was walked, and the session goes on to the next step; leaving earlier changes nothing. The coach of a plan's session skips title and reference slides as the plan says. Forward from the last slide goes on like *Next*, and coming back (to the step, from the list, or from the editor) shows the slide that was left, as long as the app runs.
* The **oral exam** step (not in the built-in routines) asks about the pages of the session's parts. An older version leaves the step out of a
  routine, and an older version that saves that routine drops it.
* The **warm-up** asks about today's new content and leaves no evidence and no cards (it is a guess before reading). Questions about earlier material count like any quiz answer. The closing quiz counts as usual.
* Warm-up and quiz questions are saved quizzes, written in the background when the session opens (with a model; without one they are made from the flashcards of the parts), so they can be edited and are made once.
* Locked notes are not offered in "Study now", and their text is never put into a saved quiz.

## Focus time, maths hints and shared decks

* The **focus timer** (`lib/review/focus.dart`) measures time spent, not recall. Its minutes are kept per place and read only by
  `StudyPlanner.speedOf`, so a plan's pace is measured from them; the mastery index never sees them.
* Reaching the third **maths hint** on a wrong line writes one weak entry (kind quiz, `ref: 'maths hint'`, strength 0.1) for the note, once per
  line while the app runs. The first two hints write nothing.
* A **shared deck** (`lib/review/deck_share.dart`) carries cards only. Schedules, answers and the log of the person who receives it stay on
  their devices and nothing of the owner's can set them; cards the owner removed stay with the receiver, with their answers.
* Cards (and their log) are deleted with a note that is **deleted for good**; the trash keeps them.

## Where it is shown

* *Plan*: each part has a bar of its recall on the exam day (weak and fading marked), the graph topics inside it with theirs, **Practise**
  (the due cards of its places, then the quiz when a model can write one) and **Show in graph**.
* *Graph*: the *What I know* lens and a topic's panel ([graph-architecture.md](graph-architecture.md)).
* *Learning hub* (`lib/screens/learning_hub.dart`, five tabs: **Today**, **Cards**, **Quizzes** incl. Oral exam, **Exams**, and **Maps**, plus a global course filter and **Mistakes** chip): *Today* shows `LectureNowCard`, `StudySessionCard`, `FocusTodayCard`, due cards, "Your week" weekly review, routines, timetable, and "Weakest before *plan*" (up to three weak or fading parts of the plan whose exam is next, each with the weakest graph topic inside it, **Practise** and **Show in graph**). Without such a plan, "Weakest right now": the up-to-three weakest topics today of the default saved graph (the weakest notes when there is no graph), only those with evidence below `weakRecall`, each with **Practise** (its due cards), **Show in graph** (that graph's tab, the topic chosen, the lens on today) and, for a graph of **facts or concepts** (`g.graph.kind.studied`) while a model is ready, **Quiz** (a saved quiz; answers go to the mastery log). The recall of each note is in the deck rows of the *Cards* tab. The *Exams* tab has the study plans and also lists the practice exams (course, date, score; a tap opens the result) and **New practice exam**, which starts the same flow as a course's *Practice exam*; it shows without the study plans when there are courses, cards or practice exams. An exam can be renamed, retaken, edited and deleted there; deleting writes a removed line under its setting (`mock_exam:<id>`), so that the other devices learn of it.
* *Course*: the recall of its notes next to the grade.

All of this needs cards or the study plans, and works without an AI model; only writing quiz questions needs one.

## Sync

The log goes between devices as the union of both sides' rows (`lib/devicesync/mastery_sync.dart`, a note at a time); a device of an older
version never sees it. The cloud folder keeps one file per note (`m/...`), encrypted with the rest when the folder is. The index itself is
never stored: every device works it out from the cards and the rows it has.

## Recall horizon and failed answers

Recall "at" a time is measured one day later (`recallHorizon`): right after an answer, FSRS says about 1 whatever the answer was, so
"today" asks whether it will still be remembered tomorrow. On an exam day this means through that day. On top of that a place whose last
answer was a failure (a wrong quiz or mock-exam answer, an Again on a card not yet learned again) shows at most `failedRecall` (0.5, weak)
until a later answer succeeds, because a day of forgetting alone leaves a fresh wrong answer near 0.77. Measured (recall at now / +1 d /
+3 d): one wrong answer 0.50 / 0.50 / 0.50 (before: 1.00 / 0.77 / 0.66); one right answer 0.95 / 0.91 / 0.86 (1.00 / 0.95 / 0.88);
a mature card just answered Again 0.50 / 0.50 / 0.50 (1.00 / 0.97 / 0.92).
