# What Notation does, feature by feature

The full reference for what each feature does for the person using it, with the code it lives in. For a short overview see the [README](../README.md); for how the code is organised see [architecture.md](architecture.md).

## Note files (`.notation`)

A note can be saved as a single file: a ZIP archive with `manifest.json` (text, text boxes,
highlights, page setup), `strokes.bin` (packed pen strokes), `source.pdf` for a note made from a
PDF, and `media/` for pictures. The exact layout is documented at the top of
`packages/notation_content/lib/data/note_file.dart`. Save one from a note (the save button in the top bar, or the note's
menu), open one from the dashboard or a folder's menu, or add the automation "Save the note as a
file" (Automations tab) to have a file written by itself, into a folder, when a note was changed.

The file is a Notation file (`.notation`). Files from earlier versions (`.uninote`) open the same way, and what is written now
still carries `"format": "uninote"` in its manifest, so an older app opens it too (use "Open file"). Inside the cloud folder the
notes keep the name `.uninote`, because devices on an older version look for them under it.

### Backing up the whole library

Settings, Data: "Back up now" writes the whole library into one file (`notation-backup-<time>.notationbackup`, a ZIP):
`backup.json` (what is in it), `notes/<id>.notation` for every note (also the ones in the trash; written one at a time straight
into the file, so the memory used does not grow with the library), `locks/<id>.json` for locked notes (only their sealed record: a
locked note is never written out in plain), and `tables/<name>/<n>.jsonl` for folders, tags, tasks, reminders, flashcards and their
log, quizzes, decks, suspended cards and hand edits of graphs, saved graphs, own calendars and events, followed calendars, templates, styles and the settings. Passwords, keys, the data keys of
locked notes and the pairing of your devices are not in it (the list, and why, is in `lib/export/library_backup.dart`): on a new
device the sync is paired again and a locked note is opened with its passphrase.

A backup can be sealed with a passphrase (XChaCha20-Poly1305 in pieces of 1 MB, the key made from the passphrase with
Argon2id, 64 MiB and 3 passes; backups sealed by earlier versions, with PBKDF2-HMAC-SHA256, still open, but a version from before
Argon2id says it does not know how a new one was sealed; a cut-off, reordered or changed file is refused). There is no way to open a sealed backup
without the passphrase. "Restore from a backup..." shows what is in the file and asks twice (a step on the page itself) before it
changes anything: *into an empty library* (a new installation; refused when there are notes) or *merge* (a note that is here keeps its
newer version and the older one is kept as a copy; other rows are added, and the newer one wins). The file is checked as a whole first
(passphrase, every piece, every checksum), so a wrong passphrase or a damaged file changes nothing. The automation "Back up the whole
library into a folder" (when the app starts, once a day at most) keeps the last N backups; its passphrase is kept in the keystore of the
device, not in the rule. Android's own Auto Backup stays off: the database is not copied by the system.

**A Markdown copy for people who worry about lock-in.** Settings, Data, "Keep a Markdown copy in a folder" (it makes the automation
"Keep a Markdown copy of the notes in a folder", which can also be set up by hand, for all notes or one folder and below) keeps a
folder of plain `.md` files in step with your notes, one way (notes to folder; nothing is read back). The folder tree follows
your folders, pictures and PDFs go to `attachments/<note>/` with relative links, handwriting appears as the text the reader made of
it. A manifest (`.notation-mirror.json`) lists what the app wrote, so a run writes only changed notes, renames files when a title or
folder changed, and removes files of deleted, trashed or locked notes; a file the app did not write is never changed or removed.
It runs when you leave a note and every few hours, one note at a time in the background. Current export limits: drawings, PDF annotations (PDFs are copied unannotated), and audio/transcripts are not written into the `.md` files.

## Live collaboration

Several people can work on one note at the same time. Start a session from the group button in a
note's top bar, send the invite link (`notation://join?s=<server>#<secret>`) and let people in when
they ask; they get a copy of the note, and everything drawn or written shows up for everyone.

- **Zero knowledge.** Every message, including the connection set-up, is sealed with
  XChaCha20-Poly1305 under a key derived from the secret in the link. The secret is after the `#`,
  so it never reaches a server. The signalling server and any TURN relay see only ciphertext (and
  metadata: addresses, sizes, timing).
- **Joining.** The host sees who asks and a six-digit code that appears on both screens.
- **Transport.** WebRTC data channels, host in the middle (guests connect to the host, which relays).
  A *signalling server* introduces the devices. There are three interchangeable implementations in
  `tool/signaling/` (Node, Dart; the Cloudflare Workers one is in its own repository, `note-signaling-cf-worker`) that share one protocol and one conformance test
  suite (`SIGNALING_URL=ws://... flutter test test/collab/signaling_test.dart`). The app uses the
  built-in server (`lib/collab/defaults.dart`) unless you choose your own in Settings → Live collaboration
  (the settings can test an address before using it).
- **Merging.** Elements (strokes, pictures and highlights) merge per element: a change replaces the element and the later one wins (Lamport clock), and a deletion beats a change made without knowing of it within the same generation. Text box position, size and style merge per part. Text boxes and the written document merge **character by character** (RGA CRDT with anchored formatting) in protocol v2, falling back to whole-text replacement only with older protocol v1 apps.
- **Limits of this version.** Pen strokes stream live while being drawn (`wet_ink.dart`), and warm host succession can hand a session over if a successor is connected, though a session ends when no host remains; every admitted guest can edit (there is no read-only viewer role and no removing a single guest without ending the session); presence shows only which page others are viewing (no live cursors or carets); undo is local and can undo only what it still finds.
- Code: `lib/collab/` (replica = merging, session = protocol, signaling, WebRTC), UI in
  `lib/screens/collab_ui.dart` and `editor_collab.dart`.

### Who is looking at which page

In a live session every device tells the others which page it has in view (a small message, sealed like the rest). On the
page itself a coloured border and a tag with the person's name show where somebody else is; beside the scrollbar a dot with
their initial sits at the height of their page, and the live panel lists everyone with their page and a "Go to the page"
button. Your own page is not framed. (`lib/screens/presence.dart`, `CollabSession.announcePage`)

### Copies that work while you are offline

A live session needs the host online. *Share a copy that works offline* (in the live panel) seals a copy
of the note with a fresh key, puts the sealed file in `Notation shared/` on the Nextcloud connected in the
calendar settings, makes a public link to it (for 30 days) and gives out
`notation://copy?u=<download address>#<key>`. The key is only in the part after the `#`, so the Nextcloud
holds a file it cannot read. Whoever opens the link downloads it, opens it with the key and gets a note of
their own. (`lib/collab/cloud_share.dart`)

The storage is a `ShareStorage` (`lib/collab/share_storage.dart`): a name, `available`, `upload(sealed)` that returns a
public address, and optionally `handles`/`fetch` for links that need the service's own way of downloading. Services:

| Service | Set up by | Link lasts | Notes |
| --- | --- | --- | --- |
| Nextcloud / ownCloud | the calendar connection | 30 days | WebDAV + sharing API |
| S3-compatible (R2, B2, Wasabi, MinIO, S3) | Settings → Sharing copies | 7 days | own SigV4 signing, signed link; no app registration |
| Dropbox | sign-in in the browser | 30 days (the app deletes its copies) | needs `dropboxAppKey` in `collab/defaults.dart` |
| OneDrive (personal) | sign-in in the browser | 30 days (the app deletes its copies) | needs `oneDriveClientId`; work/school accounts often forbid anonymous links |
| Google Drive | sign-in in the browser | 30 days (the app deletes its copies) | needs the `googleDrive...ClientId` values in `collab/defaults.dart`; the permission is `drive.file` only (the app sees just its own files); steps in [docs/google-drive-setup.md](google-drive-setup.md) |

Dropbox, OneDrive and Google Drive are always listed in the settings but need an app registration: the build's (the steps and the
redirect `notation://oauth/<service>` are in `collab/defaults.dart`) or one the person enters in the settings; the sign-in is OAuth with PKCE, no secret in the app.
Copies on S3, Dropbox, OneDrive and Google Drive are deleted from the service the next time something is shared after they are
past their time. Another service is one more class (`store` and `replace`, plus `handles`/`fetch` if its links are not plain
downloads) and one more entry in the list in `main.dart`.

**Marker and knocking.** Next to each copy there is a second small file (`lib/collab/live_marker.dart`), sealed
with a key derived from the secret of the copy's link, so that the public file says nothing without the link. It
holds the invite to a room on the signalling server (and until when it counts). While the owner's app runs it
waits in that room (`lib/collab/standby.dart`) and renews the marker every 4 minutes; a marker that is not renewed
runs out after 10 minutes (and says "not here" at once when the app goes to the background). Whoever opens the
link while the marker is fresh joins the room and knocks; the owner's app answers by starting a live session in
that room (in the editor if the note is open, else without a screen) and tells the owner. The guest proves that they
have the copy's link (a keyed proof in the join request), so they come in without the owner being asked; anyone
who only has the room's invite is still asked. The storage provider sees a file being rewritten now and then, not
what is in it.

**Edits made while the owner is away.** A copy remembers how it was when it was received (digests of its
elements, `packages/notation_content/lib/collab/note_delta.dart`). What the guest changes since is sealed and left in the *inbox* of the
copy (a Nextcloud folder shared as a "file drop": guests can add files but not read or change any;
`lib/collab/inbox.dart`). The owner's app looks in the inbox now and then and takes in what is new into the note
(into the running session, the open editor or the saved note), once per change. When the owner comes online
instead, the copy joins their session by itself and its changes go with it. Only Nextcloud has an inbox:
Dropbox and OneDrive give no upload-only address that works without the guest signing in (Dropbox's temporary
upload links are single-use and last 4 hours; OneDrive's anonymous "edit" links ask for a sign-in), so on
those, edits made offline reach the owner when both are online at the same time. (S3 could have one with
pre-signed upload addresses in the marker; not done.)

**Edits the owner makes while the guest is away.** The owner's app puts the copy up again (in place, same
address) when the note changed since it was last put up: when the note is left, when the app goes to the background
or the window is closed, and at every renewal of the marker (4 minutes). The marker carries the copy's version. The
guest's app reads it every minute and, when it is newer than what it took in, downloads the copy and takes in what the
owner changed since: new, changed and deleted things, except those the guest changed meanwhile, which stay (and still
go to the owner's inbox). Without a network nothing is lost: an upload that fails is tried again at the next renewal
or when the app is back, and a failed write never stops the ones after it. Copies shared before this existed are not
kept up to date (the app did not keep their address).

**Shared notes.** Notes that came from other people (a copy opened from a link, or a session joined) are in the
folder "Shared with me" of the folder view, and notes that are shared in either direction have a group symbol on the
dashboard and in the folder view (`lib/collab/shared_notes.dart`).

### Sharing with people at the same cloud service

Besides links, a note or a whole folder can be shared **with a person who has an account at the same cloud service**, as the service
itself understands sharing: you invite them by name, they see it in their own account, you give them *Can view* or *Can edit*, and you can
take them out again. Both sides then keep their copies in step in the background, like the sync of one's own devices (it is an extension of
the cloud sync: the same engine, `FolderSync`, run for the shared note or folder only). The files are **not sealed** (the service does the
access control, and can read them); locked notes cannot be shared. A note of a share that is open on two people's devices at once is worked on **live**, like one that is open on two of your own devices. From the note's *Share…* sheet (*Share with people...*), or the
folder menu (*Share with people...*); what was shared with you waits in *Settings → Sharing and files → Shared with people*. Nextcloud
works against a real server; OneDrive and Dropbox are built from their documentation and tested against fakes only (a OneDrive share is found from a link the sender passes on; Dropbox needs an app with access to the whole Dropbox). How it works, what a participant can and cannot reach, and what each service needs:
[docs/native-sharing.md](native-sharing.md). (`lib/nativeshare/`)

## Sync profile: several devices, one person

*Settings → Sync profile* (and the first screen of the app) connects your devices: the same id and name, the same notes and
folders (with their pictures), the same settings. Add a device with a link or the QR code next to it (the new device scans it
with the button in "Use a link from another device"); both screens show six digits to compare and you say yes on the first one.
The devices then connect directly (WebRTC), prove who they are to each other with a secret each device keeps to itself, and
bring their libraries together. With "Keep my devices in sync automatically" on (opt-in: it tells the signalling server that a
device of yours is online) they do it again whenever two of them are online together; otherwise press "Sync now" on both. How
it works, what is and is not shared, and the server side: [docs/profile-sync.md](profile-sync.md). A notebook that was changed on two devices is put
together from both; where one of them put pages in, took pages out or moved them, what the other wrote stays on the page it wrote it on. Page settings changed on different devices (the paper on one, a layer on the other) are all kept.

With the automatic sync on, a note that is open on two of your devices at once is worked on **live**: the two copies follow each
other as you draw and type, like a shared session but with no link and no asking (the devices have proved who they are).

Devices that are never online together can sync through a **cloud folder** (Nextcloud, S3, Dropbox, OneDrive or Google Drive): *Settings → Sync
profile → Sync through a cloud folder*. The files are encrypted or plain, as you choose, and the cloud accounts themselves are handed
to your other devices when two of them sync directly. Working on a note live goes through the signalling server either way (what the
devices tell each other there is encrypted); when nobody else is left in a session, the host puts the changed note up.

## Reading handwriting ahead of time

The automation *A note is opened → Read the writing and formulas ahead of time* (choose handwriting, formulas or both)
makes converting writing instant. While the note is open, the pen strokes that lie close together on a page are
grouped into blocks (`lib/ink/ink_clusters.dart`: a letter's size apart counts as close; the highlighter, long lines and
frames, and lone dots are left out; a page of writing is cut into lines). After things have been quiet for a moment,
and never while a stroke is being drawn, each block whose ink is new or changed is read in the background, one at a
time, with the handwriting reader and, where the text has signs of maths in it or parts are stacked (a fraction, a
power), also with the formula reader (`lib/ink/ink_prefetcher.dart`). What the models read is kept by the block's strokes
as they are: another stroke, a moved one or an erased one is another block and is read again; blocks that are gone are
forgotten. Selecting some blocks with the lasso (exactly whole blocks) and choosing *Convert handwriting to text* or
*Convert a handwritten formula to LaTeX* then shows the result at once instead of reading it then; a green dot on the
button says the result is ready. A selection that cuts a block is read as before. The readers are used one job at a
time: a conversion that is asked for goes after the piece being read and before the next. Nothing in the note is
changed by the reading. It needs the models from the settings, and the AI switch and the tools *Handwriting to text* /
*Handwritten maths* on.

**Reading what was never opened, formulas on the side, and what is missing** (integration plan P1). *Notes never opened with the reader installed* (imported, old) are read in the background by `BackgroundInkReading` (`lib/search/background_ink_reader.dart`, started in `main.dart`): every 30 seconds it looks, and when no note is open (`NoteInkReader.anyOpen`: one reader at a time), the person has not touched the screen, pen or keyboard for two minutes (`UserActivity`), the AI and the handwriting reader are on and installed, the setting *Make handwriting searchable* (`index_handwriting`) is not off, and the device may use power (`backgroundReadingMayRun`: a phone or a tablet only while charging, a computer unless it says it runs on its battery, a browser never), it runs `InkIndexer` over the notes changed last first (`noteIdsWithInkByRecent`; locked and trashed notes are not in it; a note read completely and not changed since is not looked at again in the session). It stops between two blocks as soon as one of those stops being true. The automation *read all notes* works as before. *Formulas by the formula reader:* while a note's writing is read for the search (and in the background reading of the library), a block whose text the handwriting reader wrote as maths (`onlyMaths`, or `looksLikeMaths` for a mixed block) also goes to TexTeller, after the text of all blocks is read (`InkPrefetcher.mathAfterText`; `InkIndexer.readMath` does the same in two passes), even with the maths check off; on 200 real formulas TexTeller reads 8.3 % of the characters wrong against 29.4 % for the text reader's LaTeX. The formula is kept in `ink_reads`, and a block that is only a formula is kept in `ink_text` as `$latex$` of the formula reader (`InkReading.bestText`), so the search, the assistant, the cards and the summaries get it; `inkFormulas` leaves out a formula that is the text of its block already. *Say what is missing:* the assistant panel (Ask, flashcards, Made) and the list of what the AI can make (summary...) show a quiet line "N handwritten parts not read yet - Read now" (`UnreadInkLine`, `NoteInkReader.unreadCount` / `readNow`); Read now puts those blocks first in the queue (`InkPrefetcher.readFirst`). The line is not shown for 0 or without an installed handwriting reader. Not covered: the hub's card maker for several notes (the library reading above is what fills them in).

The handwriting reader is **GLM-OCR** (MIT) or PaddleOCR-VL 1.5 (Apache 2.0), a choice in Settings, *Handwriting*, kept in `handwriting_reader` (GLM-OCR unless chosen otherwise). **GLM-OCR** (`lib/ink/glm_ocr*.dart`, `onnx_glm_ocr.dart`) is a vision-language model of 0.9 billion parameters that reads a whole line of ink as a picture (`renderInkForGlmOcr`: 140 pixels high, a multiple of 28 wide, cut into 14 x 14 patches in blocks of 2 x 2) and writes the text with a language model's idea of which words are likely. The app runs two ONNX networks made from it by `tool/handwriting_bench/glm_onnx/` (the vision network with 8-bit weights, 430 MB; the language model with 4-bit weights, 297 MB; plus its table of word vectors as int8 rows, 88 MB: about 815 MB to download from `huggingface.co/nfa04/glm-ocr-onnx` (the original model converted and quantised, not retrained), checked against SHA-256 sums); unlike the Paddle files the language model is given the three-part rotary positions of the picture (`glmPromptPositions`, checked against the Python of the model). On 68 lines of real handwriting (German, English and a little maths; `tool/handwriting_bench/`) it reads with a character error rate of 11 % against 31 % for PaddleOCR-VL as the app ran it; the 8-bit/4-bit files read as well as the full ones (11.2 %). The vision network is three quarters of the time (about 2.3 seconds a line on a desktop at 10 rows of patches, 1.5 at 8 and 1.0 at 6: the *Standard*, *Quick* and *Light* choices, with 10.8, 12.0 and 14.3 % error; it grows with the square of the rows). It tends to write maths as LaTeX and to turn a German word into the English one; nothing corrects that. The quantisation, speeds and every number are in `tool/handwriting_bench/README.md`. PaddleOCR-VL (`lib/ink/paddle_vl*.dart`, `onnx_paddle_vl.dart`) is a vision-language model of 0.9 billion parameters, run in ONNX Runtime from the 4-bit files of `onnx-community` (vision network 231 MB, language model 234 MB, table of embeddings 424 MB read row by row from its file, tokenizer 11 MB: about 900 MB to download, a gigabyte or two of memory while it reads). Each line of ink is drawn 112 pixels high, cut into 14 x 14 patches, and the model is asked `OCR:`; it writes the line with a language model's idea of which words are likely, which the small readers lack. On printed text set in an italic font (two lines, English and German with umlauts) it read both exactly, about 6 seconds a line on a desktop in a debug build (`integration_test/paddle_vl_onnx_test.dart`); on a tablet it will be slower. The decoder has no input for the 3-D positions the model was trained with, so the picture's tokens get plain running positions; that read fine on those lines. A line it cannot read may come out as LaTeX (`\(x^{2}\)`), and a loop it falls into is cut off.

## Checking maths

The tool *Handwritten maths* (Maths group, with the turning of a handwritten formula into LaTeX; it was *Check my maths* and *Handwritten formulas*; off or on in the settings, on with the maths preset) marks what you write
as right or wrong, a little behind the pen. While it is on and the formula model is installed, the writing is read in
the background (`lib/ink/ink_prefetcher.dart`, in rows mode: a block of several lines is cut into rows by
`rowsOf` in `lib/ink/ink_clusters.dart`; the parts of a fraction or a power stay in their row: a bar with its numerator and denominator, also in a line of
several fractions, and the stroke over a root with what is under it, are one piece before the rows are told apart; and a flat stroke such as the bars of `=` reaches further when
strokes are grouped into a block, because the room people leave around a sign is wide; lines that touch, such as a heading with its underline over the line below it, are
cut where the middles of their symbols step from one line to the next, flat strokes and dots not counting; and a word with a colon, then a good way off a formula (`Translation:   m g - 2F = m a`), is cut into
the label and the formula, so that the formula reader is not given the word). Rows that follow each
other (below, close, about under each other, and each read as maths) are one worked solution
(`lib/ink/math_marks.dart`), checked by `checkLines` in `lib/algebra/checker.dart`. A tick, a cross or a warning appears
beside the line; tapping it (not while drawing) says what was found, with an example, and what it should be.
**Is it a misreading?** A line that is marked as a mistake is read once more in the background, with a thinner and a thicker pen than usual (0.7 and 1.4 times
the pen of the picture TexTeller gets: `MathService.recognizeAgain`, `InkPrefetcher.lookAgain`). If one of those readings is not a mistake in its place (the lines around it as they are), the mark is an
orange question mark, "I am not sure I read this right", instead of the red cross; a mistake that every reading shows stays a cross. The sheet of a mark offers the other readings (*Or did you write:*, tap to take one) and
has a *Read it again* button for any line (once for each; it then says when the line reads the same). Measured on 400 MathWriting inks (`tool` harness, not in the repository): reading at 0.5, 0.7, 1, 1.4 and 2 times the
pen gives 65.5 %, 67.5 %, 69.0 %, 64.5 % and 59.0 % exact; where the three readings 0.7, 1 and 1.4 agree (296 inks) the usual one is right for 78 %, where they differ (104 inks) for 42 %; when the usual
reading is wrong, one of the other two is right for 20 % (and they differ from it for 48 %); a majority vote of the three gains only 0.5 points, so the usual reading is not replaced by itself. The old reader has no other way to look.

In the sheet of a mark and of the manual check, what was read is in a field: if the model misread the writing, correct it and the line is
checked again at once (a correction in a mark's sheet stays while the note is open and the line is not written over).
**Step-by-step hints.** The sheet of a line that is marked as a mistake has *Why is this wrong?*, *Give me a hint* and, when an assistant is set
up, *Explain with the assistant*. *Why is this wrong?* says which step (from line a to line b) failed, the kind of mistake (a sign, a number,
a lost or added term or factor, a power, a bracket not multiplied out, a side not treated like the other, a solution lost or let in, matrix
sizes, units and so on) and the numbers the checker found. *Give me a hint* gives up to three hints, one more at each press (*Hint 1 of 3*):
where to look, which rule to check, then the corrected line (or the two lines side by side when it cannot be worked out for certain).
*Explain with the assistant* asks it for a Socratic hint; only that button sends the line to it. The explanation and the hints are worked out
on the device from what the checker found. Going all the way to the third hint is counted once for the line as a small, weak entry in what
you know (see [docs/mastery.md](mastery.md)), so a line you needed the answer to does not look mastered. `lib/algebra/math_hint.dart`,
`lib/screens/editor_math_hint.dart`.

**Chemistry.** For someone who chose *Chemistry, biology and medicine* in the intro (or later in *Settings > Sync and sharing > You*), a line that is a chemical equation
(`2H2 + O2 -> 2H2O`, with `->`, `<=>`, `=` or the arrows, or LaTeX such as `\rightarrow` or `\xrightarrow{}`) is checked for the atoms of every element and
the charge on both sides. A balanced one gets a tick and its molar masses; one that is not says which element or charge differs, hints to
change the coefficients and not the formulas, and shows the balanced version when there is one. A formula on its own (`H2SO4`) gets its
molar mass in g/mol. Without that choice the maths checker reads such lines as it always did. `lib/algebra/chemistry.dart`.

Circling some maths with the lasso and pressing the *rule* button next to the trash button checks just that, now: each
line is read and the sheet lists them one by one (also for lines the background check has not reached).

Everything is worked out numerically with the app's own small algebra engine (`lib/algebra`): two expressions are the same
when they agree at many points (fixed ones and random ones from ranges that also suit roots and logarithms), which is
robust for the algebra of a course. What is checked: arithmetic (with rounding: `1/3 = 0.333` is right up to rounding),
chains `a = b = c`, identities, lines that go on with `=`, derivatives, integrals (the derivative of the result has to be the
integrand; definite ones by number), limits (from both sides, or towards infinity), sums with whole-number limits,
factorials and binomials, and steps of solving an equation: a line is right when it has the same solutions as the one above
(same up to a factor, else the real roots are compared). A step that drops a solution (dividing by x) or adds one (squaring)
is flagged with a warning and names it, unless the line is joined to the one above by an arrow: `\Rightarrow`, `\rightarrow`, `\to`, `⇒`, `→` say that the new line follows (squaring is fine, dropping a solution is not: `x^2 = 4 \Rightarrow x = 2` is wrong, and the sheet names `x = -2`); `\iff`, `⇔` say both ways. An arrow at the start of a line goes on from the line above. `x = \pm 2`, "or" and lists of solutions work. A line that ends with `=` gets its result
(a value, a derivative, an integral).

**Sums, products and factorials with a letter** (`\sum_{k=1}^{n} k = \frac{n(n+1)}{2}`, `\prod_{k=1}^{n} k = n!`, `(n+1)! = (n+1) \cdot n!`,
`\binom{n}{k}`, the step of an induction proof) are tried for whole numbers of the letter in the limits, 1 to 12 (`Series` in `lib/algebra/expr.dart`);
with such a sum or factorial on a side the line is a claim, not an equation to solve. `\sum_{k=1}^{n} k = 55` (the letter on one side only) is
still an equation and says nothing.

**Inequalities** (`<`, `>`, `\le`, `\ge`, `\ne`, also joined by "or" / "and", `lib/algebra/checker_relations.dart`): one with numbers only is right or not
(`5 < 3`, and the sheet says `5 > 3`). A line against the one above it must have the same solutions, found by trying the points where the sides meet,
the stretches between them and a grid: a sign that was not turned over after dividing by a negative number (`-2x < 6` then `x < -3`) is wrong, and the
sheet gives the solutions of the line above (`x > -3`); a line that drops part of the solutions (`x^2 \ge 4` then `x \ge 2`) *loses* them and says which
(`x \le -2`); one that lets in more *widens* them. After an arrow (`\Rightarrow`) the new line only has to follow, so squaring is fine and a stricter
line is not. Lines about sets (`\in`, `\cup` ...) are left alone.

**Matrices** (`lib/algebra/matrix.dart`, `checker_matrix.dart`): `pmatrix`, `bmatrix`, `matrix`, `array` and `vmatrix` (its determinant) of numbers or
formulas, with sums, products, a number times a matrix, `^T`, `^{-1}`, whole powers, `\det A`, `|A|` and `I`. A letter can name a matrix (`A = \begin{pmatrix}...`,
also `A = ..., B = ...` in one line and `\mathbf{A}`) for the lines after it. A wrong product is flagged with the right matrix; sizes that do not fit
(`2 \times 3` times `2 \times 3`) and an inverse that does not exist are told as such. A matrix with letters is tried at several values. The matrices of a line
are taken out before it is split at `\\` and `&`.

**Rounding, remainders and divisors**: `\lfloor x \rfloor`, `\lceil x \rceil` (also `⌊ ⌋ ⌈ ⌉`), `a \bmod m` (also `\mod`, `mod`; `a + b \bmod m` is the sum taken
mod m, as in number theory), `\gcd(a, b, ...)`, `\lcm`, `\min`, `\max` (`Call` in `lib/algebra/expr.dart`). A letter in `\bmod`, `\gcd` or `\lcm` is tried at whole
numbers only, and so is one in a floor or ceiling when it is a letter people count with (`i`-`n`): `\lfloor n/2 \rfloor + \lceil n/2 \rceil = n` holds,
`\lfloor n/2 \rfloor + \lfloor n/2 \rfloor = n` does not (`\lfloor x \rfloor = x` is left alone: it may ask for the x). Euclid's algorithm line by line, `(a + b) \bmod m = ((a \bmod m) + (b \bmod m)) \bmod m`
and the like are checked. **Congruences**, `a \equiv b \pmod{m}` (also `(\mod m)`, chains `a \equiv b \equiv c \pmod m`): the difference has to be a multiple of m; with letters they
are whole numbers, and the sheet says what the left side is mod m.

**Logic** (`lib/algebra/logic.dart`, `checker_logic.dart`): lines with `\land`, `\lor`, `\neg`, `\oplus`, `\to`, `\leftrightarrow` (also `∧ ∨ ¬ ⊕ → ↔`, `\overline{p}`, `p'`, `\top`, `\bot`) are
compared by their truth tables, up to ten letters. `\equiv`, `\iff` and `=` (when a sign that is only logic is in the line) say "the same"; an arrow on its own says "so"
(the new formula has to follow: no row makes the first true and the second false); a line that begins with such a sign goes on from the line above, so a derivation
`\neg(p \to q)`, `\equiv \neg(\neg p \lor q)`, `\equiv p \land \neg q` is checked step by step. A wrong one shows the row that tells the two apart (`p = 0, q = 1: 1 \neq 0`).
Binding, strongest first: `¬`, `∧`, `⊕`, `∨`, `→` (to the right), `↔`. A list of solutions with "or" (`x = 2 \lor x = 3`) and the transpose (`A^\top`) are not logic
and are read as before; the line is only read as logic when all of it is.

**Truth tables** (`lib/algebra/truth_table.dart`, `lib/screens/truth_table_dialog.dart`): the grid button in the insert bar (with *Tables* on) and the *Truth table* button in the sheet of a line
of logic open a dialog. Type a formula as `p -> q`, `!p | q`, `(p and q) or not r` or in LaTeX (`\land \lor \neg \oplus \to \leftrightarrow`, `∧ ∨ ¬ ⊕ → ↔`, `0`/`1`/`true`/`false`), or two
to compare with `=` (the same in every row?) or `|=` (does the second follow?). The table has a column for every part of the formula (the letters first, the whole last and shaded), rows
counted up from all false or down from all true, `1 0` or `T F`; it says whether the formula is always true, never true or sometimes (and in how many rows), and under *Other forms* gives the
rows that are true and false, the shortest sum of products and product of sums (Quine-McCluskey, up to ten letters) and the canonical forms. *Copy as Markdown / LaTeX* copies the table, *Put on the
page* makes a table text box (the written document: a Markdown table at the cursor; up to 64 rows).

**Text that runs on from page to page** (`lib/editor/text_chain.dart`, `editor_text_chains.dart`, `TextBoxController`): *Continue on next page* in a text box's tools, or pulling the box's corner past the end of its page, splits it into linked frames (a page is added in a PDF when there is none). The text of a chain is the text of its first frame (chain id and order are stored on the boxes, schema 72, `.notation` `chain`; one text that merges between devices as before); later frames store no text and show the part that does not fit before them, cut at the end of a Markdown source line (not inside a fenced block or a table while another place fits), and an old version of the app shows them as empty boxes. Deleting a middle frame lets its text flow on, deleting the first frame moves the whole text into the next one; PDF and picture exports draw each frame's part on its page, Markdown, search and the handwriting layer see the text once.

**Statistics** (`lib/algebra/statistics.dart`, the sample mean in `latex_parser.dart`):
- *Values and their mean.* `x_i` inside a sum is the i-th value of some data (the same made-up data on both sides of a line), so
  `\sum_{i=1}^{n}(x_i - \bar{x})^2 = \sum_{i=1}^{n} x_i^2 - n\bar{x}^2`, the variance shortcut and a derivation of it are checked step by step. `\bar{x}` (or `\overline{x}`)
  is the mean of `x_1 ... x_n` when the lines have it next to values `x_i` (`n` is the upper limit of the sum, else `n`); with no values it is a letter with a bar,
  so `\bar{x} = 5` is not a claim. `\hat{p}`, `\tilde{x}` and the like are letters. `\sigma^2 = \frac{1}{n}\sum(x_i - \mu)^2` is a definition (the letters differ) and is left alone.
- *Expectation, variance, covariance, probability*: `E[X]` (`\mathbb{E}`), `\operatorname{Var}(X)` (`\mathrm{Var}`), `\operatorname{Cov}(X, Y)`, `P(A)` (`\Pr`, `\mathbb{P}`), `P(A \mid B)` (`P(A|B)`),
  with `\cup`, `\cap`, `\setminus`, `A^c`, `A'`, `\bar{A}` and comparisons (`P(X \le 2)`, `P(X = 3)`). Capital letters inside are random variables and the letters A to H are events;
  they are worked out on a small made-up probability space (an identity that holds for every random variable holds there, and a wrong one almost never does), so
  `\mathrm{Var}(X) = E[X^2] - E[X]^2`, linearity, `\mathrm{Cov}(X,Y) = E[XY] - E[X]E[Y]`, inclusion-exclusion, Bayes' rule, the law of total probability and the complement rule are right
  and `\mathrm{Var}(X) = E[X^2] + E[X]^2` is flagged. **A formula is only called wrong when it fails in all three kinds of space** (any, independent variables / events, events that cannot
  happen together), because a note often says "X and Y are independent" or "A and B are disjoint" in words: `E[XY] = E[X]E[Y]`, `\mathrm{Var}(X+Y) = \mathrm{Var}(X) + \mathrm{Var}(Y)`,
  `P(A \cap B) = P(A)P(B)` and `P(A \cup B) = P(A) + P(B)` are left alone, and so, because of that, is a missing `2\mathrm{Cov}`. A formula with `\cap` or a condition is not excused as disjoint. `P(x)` with a lowercase
  letter is still a function, and `E[X] = \mu`, `P(A) = 0.3` (a definition, a value) say nothing.
- *Numbers*: `P(X = 3) = \binom{10}{3} 0.5^{10} \approx 0.1172`, `\Phi(1.96) \approx 0.975` (the standard normal distribution function of a number; `\Phi(x)` stays an unknown function), percent (`\frac{3}{8} = 37.5\%`,
  `38\%` is rounded), and `\approx` followed by decimals means rounded or cut off *there* (`\sqrt{10} \approx 3.16` is fine, `3.17` is not). Integrals to infinity (`\int_{-\infty}^{\infty} e^{-x^2} dx = \sqrt{\pi}`, `\int_0^\infty e^{-x} dx = 1`)
  are worked out by number when they settle on a value; a divergent one is left alone.

**Units** (`lib/algebra/units.dart`, `checker_units.dart`): a unit after a number (`9.81 m/s^2`, `0.5\,\mathrm{kg}`, `4.81 N`, `5 cm`, `\frac{kg}{m^3}`) is worked out into SI numbers before the line is
checked, so `0.5 kg \cdot (9.81 m/s^2 - 0.192 m/s^2) \approx 4.81 N` is right up to rounding, `5 cm = 0.05 m` is right and `5 cm = 0.5 m` is not. The units themselves are checked as well: both sides of `=`
and `\approx` must have the same units (`... \approx 4.81 J` is flagged: `N \neq J`), and a length may not be added to a mass. Only a side made of numbers and units is looked at (with a letter in it, such as
`m g h`, its units are not known), a sine or an exponential of a quantity with units is left alone, and a number that has lost its unit on the way (`0.5 kg \cdot 9.81 = 4.905 N`) is a mismatch of units and is said to be one.
A letter after a number is only a unit when that is likely: `kg`, `cm`, `Pa`, `µs` and a quotient (`m/s`) are; a lone `m`, `s`, `g`, `N`, `J` is one only when something in the same line is (`0.5 kg \cdot 3 m`),
and never when a letter or a function follows it (`0.5 m v^2` is a product of quantities).

Said nothing about, on purpose: an equation to solve (`2x + 3 = 11`), formulas (`E = mc^2`), unrelated lines, an inequality with letters on its own,
a matrix of a single number, sums with a limit that is not a whole number, and anything that cannot be read. A misread character makes a wrong mark,
so the sheet says what was read. The formula reader is TexTeller (see the model settings); the check works on the tablet.

## Lab data: from a table to the report

**Measured values in tables.** A cell reads `4.2 ± 0.1` (also `+-`, `+/-`, a decimal comma, a unit, `± 2 %`). Formulas carry the error on by the derivatives, for errors that do not depend on each other (`lib/algebra/uncertain.dart`); a value used twice counts once (`x - x` is `0 ± 0`). Results are shown with the error to two digits (one when the second is a zero) and the value to the same place, and calculated unrounded. A result has no unit.

**Fits** (`lib/algebra/fit.dart`, no model): a straight line, polynomials to degree 5, exponential and power law, by least squares, with the uncertainty of each parameter, R², reduced chi squared and residuals. When every point has an error the points are weighted by it and the errors are taken as absolute; without, the uncertainties come from the scatter. Exponential and power law are fitted to the values themselves, starting from the straight line through the logarithms. The fit uses the errors up, not those across. When there is no fit the figure says why. The tests check against NIST StRD (Norris, Pontius, DanWood, Misra1a).

**The figure.** With the caret in a table, the table menu has *Plot this table* (areas that have *Plots*): series in columns or rows, across and up, error bars (from the `±` in the cells or from a column of errors), points or a line, linear or logarithmic axes, the fit, residuals, labels and a caption. It goes under the table as a fenced block `dataplot` (one `key: value` a line, `lib/algebra/data_plot.dart`) with a numbered `Figure:` caption that can be referred to. An older version of the app shows the block as code and keeps it. The figure is drawn from the nearest table above (else below) that has both heads, so it follows the table; cells that are not numbers are left out and counted under the figure. The button on the figure opens its settings (a sheet on a phone), where the result of the fit can also be written into the text. It is drawn in the PDF, web page and LaTeX exports as vectors, in Word as a picture. Search, the assistant, cards and study plans leave the block's lines out. A report is no evidence of what is known, so it logs nothing for mastery. No model is used.

## Spell checking

The tool *Spell checking* (Writing group; on in the basics) puts a wavy red line under misspelled words in text boxes (while
one is edited) and in the written document, and offers what was meant: a tap on a misspelled word opens a small menu with the suggestions, *Add to
dictionary* and *Ignore* (`SpellTapRegion`); a long press or a right click has the same at the top of the usual menu. Nothing is checked until a language is turned on in *Settings > Spell
checking*; turning one on downloads its dictionary, as the other models are (`lib/spelling/spell_service.dart`).

The checker is plain Dart, so it is the same on every platform, and runs on the device (`lib/spelling/hunspell.dart`): it reads
Hunspell dictionaries (a `.dic` word list and an `.aff` file of affix rules): prefixes and suffixes (also several together and
suffixes that allow others), the flags for words that keep their case, are forbidden or only occur in compounds, the
compounds German forms (`COMPOUNDBEGIN`/`MIDDLE`/`END`, also the suffixes that carry those flags), the character sets of
the files, hyphenated words, and the `TRY` and `REP` tables that suggestions come from. Suggestions are the words one letter more,
fewer, swapped or different, the replacements of the dictionary, a word split in two, and (only if there are few) two letters
fewer or swapped, put in order by a cost for each kind of slip (a swap or a key next to the right one is likely, a letter far away is
not), what is no ordinary word (abbreviations, odd capitals, apostrophes) set back, the common word before the rare one (from a
list of the 50,000 most common words of the language, FrequencyWords by Hermit Dave, CC BY-SA 4.0, downloaded with the
dictionary and optional), and a capital kept at the start of a sentence; the first language that is on is asked first. The menu
opens under the word. Left out: `COMPOUNDRULE` patterns (numbers with endings such
as `3rd` are simply not checked), `MAP`, `PHONE` and `KEY`. A word is right if the dictionary of *any* language that is on
takes it, so a note in two languages works without detecting the language. Not checked: words with digits, single letters,
code, formulas (`$...$`), addresses, link targets, `\commands`, `#tags` and `@mentions` (`spellWords`).

The dictionaries are those of the LibreOffice project (`github.com/LibreOffice/dictionaries`), downloaded from there when a language
is turned on; they are not part of the app and have licences of their own (for example German GPL v2/v3, English (US) BSD-style, English
(UK) LGPL, French MPL 2.0): the settings show what is known and link to the README of each. The person's own words are kept in the
settings (`spell_personal`) and apply to every note.

Not done yet: handwriting (the text the handwriting reader makes could be checked the way the maths is), text outside of text
boxes being edited, grammar (a language model or a LanguageTool server could be added behind the same marks).

## When something goes wrong

What the app tells a person is a short sentence in plain words ("The request took too long. Check the connection and try again.", not "SocketException: ..."), made by
`userMessage(error)` (`lib/util/user_message.dart`); the raw text goes to the debug log only. Wording rules are in
[docs/glossary.md](glossary.md).

**Database check.** The database is checked for damage before the app opens when the last run did not end properly or an update
changed it, and otherwise once a week after the start. A phone that stopped the app while it was out of sight does not count as
such a run. A damaged database found by the weekly check is said in a note at the bottom of
the window, with the advice to export a backup: the next start does not open a damaged file.

**Tidying the database, once.** Deleted content is overwritten in the database file. In a library with a locked note the file is also
written anew one time, at a moment when nothing is open or syncing; a note at the bottom of the window says so. It takes seconds, in a
very large library minutes, during which opening and saving notes wait, and needs free space of about twice the database; without it,
or when the app is closed meanwhile, it is done at a later start.

**The crash log** (`lib/util/error_log.dart`) is on by default. When something goes wrong, a short note (time, version, platform, the error
and where it happened, never what a note says) is kept in two small files on the device (256 KB at most, 20 lines to an entry). *Settings >
General > About > Keep a crash log on this device* turns it off: nothing is written then and the existing log is cleared. While it is on, the
*Crash log* button shows it and offers *Share report* and *Clear the log*. After an unexpected close the notes page says "Notation closed
unexpectedly last time." with *Send report* and *Dismiss*; *Send report* only opens the text of the report in a field you can edit (take out whatever you do not want to share), with *Copy* and *Open a GitHub issue* as the two ways to pass it on. Nothing is ever sent by the app by itself.

## Closing the window

Closing the window (`lib/screens/window_close.dart`) does the last work after the window is gone. The note on screen is saved first (local,
at most 3 s). If shared copies have markers that must say "not here", the window is hidden at once (Linux: a method channel
`notation/window` in `linux/runner/my_application.cc`; the process stays because the app answers the request to close with "do not
exit yet"), the copies are put up in the background (at most 10 s, e.g. no network) and the process then ends itself. Where the window
cannot be hidden (other platforms) the copies are put up first, for at most 3 s, then the app exits. If the process is still alive 3 s
after the app said it may go (a native library that does not let go) it is ended. A second click on the button changes nothing. The
steps print `[exit] ...` lines with their times.

## Automations that work for you

The Automations tab holds rules: *when* something happens, *do* something. The whole list of events and actions, with every setting, is in
[docs/extensions.md](extensions.md#automations); this is what it adds up to for the person using it.

* **Events** are more than a note being opened or closed: a note left alone for half a minute, a page, a highlight, a link or a PDF added to
  a note, a recording kept, a task ticked off, a calendar event about to start (or a meeting over), a to-do line found in a note, something
  kept from the web or shared to the app, and *You press a trigger* (a key you bind in the settings of the shortcuts, or the side button of the pen).
* **Actions** include flashcards from a note, a task a day while cards are due, a title for a note without one, text added to a note or to a
  daily note, a tag, a star, a translation, a summary or an outline as a text box, a note from a template, a prepared meeting note, a reminder,
  pictures of the pages, the page a note came from as a source of the citations, and *Ask me what to do about the note* (a card on the
  dashboard: keep it, archive it, remind me, make flashcards, not now).
* **To-do lines**: a line like `to do: call the landlord by Friday`, `Aufgabe: ...` or one that starts with an empty box (`☐`, `- [ ]`) becomes a task
  on its day when the note is closed (also from handwriting that was read for the search). A ticked box is done.
* **Meetings**: ten minutes before a calendar event a rule can make a note for it, with what was left open in the last note of that name; when the
  event is over the rules for *A meeting with a note of its own is over* (summarize it, file it, remind me) work on that note.
* **Steps**: a rule can go on after its first action (*Then also, one after the other*): summarize, then add a task with `{result}`, then save the note
  as a file. Steps run in the background and stop at the first one that cannot do its work.
* **What a rule did** (the clock on its card): the last runs, with the note, what was said and, where it can be taken back (a tag, a star, a move,
  a task, a text box, a title, a reminder, flashcards, a note that was made), a *Take back* button.
* **Describe a rule**: say in your own words what should happen; the assistant writes the rule, which comes switched off, with a sentence that says
  what it does and what it would have touched among your notes now. Needs the assistant.
* Rules travel with the sync profile one by one, so rules made on two devices at once are all kept. A device with version 0.3 or older can
  still add, change and delete rules; where it cannot be told what it meant, the rule is kept (a changed one may show up twice, the older
  copy switched off).
* Code: `lib/automations/` (rules, the service, `todo_finder.dart`, `meeting.dart`, `rule_writer.dart`), `lib/events/event_sources.dart` (where events come from),
  UI in `lib/screens/automations_view.dart`, `automation_log.dart`, `rule_writer_dialog.dart` and `ask_card.dart`.

### Recording while you write

The *Record while writing* mode of the one *Sound* button (`sound-button` in the note part of the top bar; while recording the button shows a red stop with the time, and a press stops it) records the sound while you go on writing (not in a dialog): every stroke and text box that appears is tied to the moment it
appeared, and the marks are kept with the recording. Select a line and *Play the sound from when this was written* starts the recording two seconds
before it. While a recording plays (from the sound panel or from that button) the lines that were written at that moment are lit, and the page they are
on is brought into view when the light moves to another page (not while it stays on one, so scrolling away meanwhile is fine). In the *Select* mode a tap
on a line goes to its moment in the sound that plays (and starts it again if it was paused; not for sounds that cannot be moved within). The bar of the
playing sound shows ticks where lines were written. (`lib/audio/lecture_recorder.dart`, `sound_marks.dart` with `SoundTimeline`, table `audio_marks`,
`lib/screens/editor_lecture.dart`, ticks in `audio_panel.dart`.) The microphone is never started by a
rule: it needs this button. For a lecture, rules on *A note is closed* in a folder can make flashcards, an outline and a summary afterwards.

A note file (`.notation`) and a library backup carry a recording together with its marks (`media/audio/<id>.marks.json`), so a note exported and opened again, or
restored from a backup, keeps the follow-along (marks of lines that are no longer in the note are dropped; an older app ignores the entry).

The recordings and their marks follow the note to the person's other devices (a lecture recorded on the tablet plays, with its lit lines, on the laptop),
by device sync and through a cloud folder alike. A recording keeps its id, so it is the same on every device; its file comes over in pieces and is checked
by SHA-256 and length, and only the files the other device lacks are sent. Through a cloud folder a recording is up there as pieces of 4 MB, each sealed
on its own, read and written one at a time, so that neither end ever holds the whole file in memory, and it is up there once: the pieces and a small marker
file (written last, so that a half-written copy is never taken for a whole one) are in one directory of the folder that all devices share, under a name
every device works out the same from the note, the recording and its SHA-256 under the profile's key. A device that finds a whole copy there writes
nothing; one that holds the same recording puts it up only when there is none. The copy is taken away when the recording is removed (a tombstone, or its
note deleted for good), not when a device merely lets go of it, and the pieces of an upload that was cut (no marker) are taken away after a day. A title changed on another device (a rename) reaches
the others: the later change wins, by the same clock the notes use. The marks of a recording are one set that is saved as a whole, and the later set wins
as a whole - a mark left out when the marks were saved again does not come back from the other device - while two devices that record into one note at
once keep both recordings, each with its own marks. Removing a recording on one device removes it on the others, unless it was put in again afterwards
(opening a note file or restoring a backup on purpose brings a removed recording back and sends it on). Recordings of a locked note are never sent, and a
device of an older version is sent nothing it would not understand (its manifest has no `audio`). The sound is not sent twice: the note files of a sync
leave the recordings out when the other device syncs them itself, and a note file without a recording never removes the one that is here; a device of
an older version gets the sound inside the note file as before, and in a cloud folder the note files keep it for as long as one device of the folder is
not known to sync recordings (exports, shares and backups always carry it). A recording added, renamed or removed in a note that did not change is a change of
the note file for such a device, so the note's version is made later (its time of editing stays) while some other device of the profile is not known to sync
recordings; between devices that all do, nothing about the note is sent for a recording. The real folder services (Nextcloud by WebDAV, S3, Dropbox,
OneDrive, Google Drive) are tested with the pieces through fake HTTP adapters (`test/cloudsync/backend_pieces_test.dart`): a sealed piece (4194345 bytes)
is under every service's limit for one request (Dropbox 150 MB, S3 5 GB, a proxy in front of Nextcloud commonly 100 MB, Drive 5 MB for a multipart upload,
OneDrive 4 MB for a simple upload, which is why a piece goes up there in a session of fragments). (`lib/devicesync/audio_sync.dart`, tombstones of kind `audio`, tests in
`test/devicesync/audio_sync_test.dart`.)

**Transcripts.** A recording made with *Record while writing* (lines or none) is written down by itself with Whisper, where that is switched on in the settings (it is off at first) and a speech model is installed, under
the rule of the background reading of handwriting: the app is left alone for two minutes, no note is open, nothing is being recorded, and a phone or a tablet
is charging (a laptop on its battery writes nothing down, a browser never does it by itself). One recording at a time, the newest first; it gives way at once
and goes on later from the piece it got to (another model begins again). No model is downloaded for it. The switch *Transcribe recordings by itself* in the
speech settings turns it on and off. A recording has *Transcribe now* (at once, whatever the rule says, also for other recordings) and its menu *Transcribe
again*, and it shows where it stands (waiting, a percentage with a *Stop*, failed with the reason). *Stop* holds until the app starts again or
*Transcribe now*; a failure is not tried again by itself in the same run.

In the sound panel the lines stand under their recording: the one being said is lit, a press plays from it and lines can be selected. A line has the menu
of every selection (*Ask about this*, *Explain*, *Make cards*, *Link to...*, *Copy as text*; a sheet on a phone) and *Correct*. A corrected line is marked and
is kept beside what the model heard, so a new transcription does not overwrite it (another model may cut the sentences elsewhere, so a few words next to a
corrected line can then stand twice). The corrected words are what is read everywhere below.

**What was said, elsewhere in the app.**

* **In the margin**, writing made while a recording ran has the mark *Said*: what was said from 30 seconds before to 30 seconds after it, with a button
  that plays from there. Handwriting and text boxes on pages have it; the written document does not. It can be switched off like the other marks.
* **Ask** reads transcripts as a source, within the chosen sources, and cites a moment as *▶ 14:32* (*▶ 14:32 (2)* for the second recording of a note). A tap
  on the citation plays from there, also in another note. The model is given what was said in passages of up to about 45 seconds; when a recording is too
  long for it, the passages that fit the question are chosen (an even spread for a question about all of it), it is given the room the writing leaves and at
  least half, and *What the AI read* says how many stretches of how many were given. What rests on a moment shows in the margin as *Used in*, and stays
  there when the recording is removed (playing it then says that it is gone).
* **Search** finds what was said (the place *Recordings*, also by meaning) and a tap on a hit plays the moment. The transcript files are read while the search
  screen is open (one query and one small file for each recording, at most about 8 million characters, the newest notes first); nothing is kept in the database.
* **Made from speech**, only when asked for in a recording's menu: *Summarise this recording* (kept under *Made*, with buttons that play the moments it takes
  most of its words from), *Make flashcards* and *Make a quiz* (each card and question cites the passage it was made from).
* **Locked notes**: nothing said in them reaches the search, the assistant, the cards or the margin, also while the note is open; a line can only be copied
  and corrected.

A transcript is the file `media/audio/<id>.transcript.json` beside the marks (segments with their times, the language, the model, a version number and the
corrections; no database change). It travels with note files, library backups, device sync and folder sync (the manifest field `transcripts`, apart from
`audio`, so that older versions compare as before and ignore it); a part heard so far stays on its device, and two devices end up with the same: a whole
hearing before a part, of two the later, the corrections of both. It goes with its recording. A locked note is never written down, open or not, and its
transcripts are sealed with the note and wiped from the open with the sounds.
(`lib/transcript/` with `said_around.dart` and `spoken.dart`, `lib/screens/audio_panel.dart`, `lib/margin/margin_said.dart`, `lib/ai/spoken_make.dart`,
tests in `test/transcript/`.)

### Notes that say the same

While you write or read, a small note at the bottom ("Also in *Linear algebra 3*") names other notes about the same thing as **what is on the screen
now**: the text boxes and read handwriting in view, and the part of the written document that is in view. Scroll away and it goes; scroll back and it
returns. Two ways find notes, and either can be switched off:

- **Same words**: the facts of the graph view have the same terms (two terms, or one phrase of several words, and not a word that nearly every note has).
  Nothing is shown from this until facts were made in the graph view.
- **Same meaning**: with the sentence model, passages of other notes that say something similar in other words; tapping opens the note at that passage.

Settings → *Notes that say the same*: how alike a note must be, how many are named (1 to 5), how long the writing rests before it looks, and the two
switches. (`lib/graph/echoes.dart`, `lib/graph/echo_prefs.dart`, `lib/screens/editor_echoes.dart`, `lib/ai/note_knowledge.dart`, switch *Notes that say the same* in the tools.)

### The margin

A column just outside the right edge of each page (a thin rail inside the edge on a phone or when there is no room, whose rows open a bottom
sheet) holds small marks, one row per block of handwriting, level with it. Marks now: **Reading** (`Aa`, with an orange dot) beside writing the
reader was unsure of some words in, or could not read; its popover shows the reading with the unsure words underlined, offers the dictionary's
near words (or *keep it as read*), *Edit…*, and *Ask about this* (opens the assistant with the reading). Choosing writes the person's correction
of the reading, the same one as the lasso's *Correct what it says*, so the search, the spell check and the personal reader's training use it.
**Same in other notes** is the old floating echo chip, now a mark on the page at the top of the screen (same settings, *Notes that say the
same*). **Recall** marks each page that has cards or quiz answers, with *Practise this* (see *Studying straight from your pages*). **Used in** lists what was
made from the block or page (see *Sources, in both directions*). The **Lens** button at
the top of the column draws every reading as small grey text under its ink (unsure words dotted orange). The view controls (top left) have a
Margin menu: show the margin, the lens, *Quiet margin* (only marks that need a look). Settings → *The margin* turns each kind off. Kept per
device. Not on the infinite canvas. In the rail of a phone the lens button is a 44 dp round button at its top, and a row takes a finger (44 dp).
**The written document** has the same margin beside its blocks, in the page view and in a phone's text view: a mark can be anchored to a block
(`DocBlock`: the block's ` ^id` anchor, or a place in the text) and stands at its first line wherever the document is scrolled or edited.
Later phases add marks through `MarginRegistry`.
**Question marks** (off until turned on: Settings → *Pen and fingers* → *A "?" written beside something asks about it*). A "?" written by hand
beside something, apart from other writing (the "?" that ends a sentence is not one), becomes a *?* mark; the ink stays. A tap opens the assistant
with what is beside it quoted: the nearest handwriting, text box, block of the written document or paragraph of the PDF; without an assistant or
without a reading of the handwriting it says what is missing. Nothing is stored: the marks are found in the strokes (`lib/ink/question_mark.dart`),
so they go when the ink is erased or undone and show on every device that has it, with no model installed. A "?" drawn while *typing* the written
document with a pen is taken by the pen gestures or the system's handwriting as before: it leaves no ink, so it is no mark.
A correction carries the time it was made (`ink_text.corrected_at`, `ca` in the note file): of two corrections of the same strokes on two
devices the later wins, and any correction beats a machine reading. In a live session a guest's correction goes to the host (`inkfix`), which
keeps it and passes it on with its readings. (`lib/margin/`, `lib/screens/editor_margin.dart`, `lib/screens/margin_settings.dart`.)

### Studying straight from your pages

**Recall on the page.** The *Recall* mark says how well a page is remembered (the mean over its cards and quiz answers, as everywhere else: see
[mastery.md](mastery.md)): a ring when weak (also orange), half filled when fair, filled when strong. *Recall band on the page edge* (Settings → *The margin*, off
until turned on) adds a faint line at the left of each page for the **weakest** single thing on it: short wide dashes when weak, long dashes when
fair, unbroken when strong, with the percentage for a screen reader. *Quiet margin* keeps only the weak ones.

**Cards worth making.** In a **lecture note** (one written while its sound was recorded), and after *Make cards* was used, the margin offers for
example "4 definitions and 2 formulas look worth a card" (the *Cards to make* mark). Leaving a lecture note says the same, with *Show*; leaving
does not wait for it. The blocks are what the reader already read, or what was typed (text boxes, the written document): `term: what it means`
(not times, addresses, ratios, headings that end in a colon, or notes to yourself such as *Homework:* or *Room:*) and formulas set on their own
with a left side (not `x = 3`, not arithmetic, not a formula inside a sentence). No model is started for it. *Choose cards* lists them all ticked;
take single ones out, then *Make cards*: handwriting becomes a picture card of your own ink (the term, or the left side of the formula, asks; the
ink answers), typed text a question and answer card, each linked to its page. Nothing is made without that tap. Blocks that have a card already
are not offered; what was put away or taken out is not offered again (kept per device, as hashes). *Pages* → *Cards from definitions and
formulas...* lists them in any note, also the put-away ones. A locked note is offered nothing.

**Practise this page** (the *Recall* mark, and the *Pages* menu) goes through the cards of the page that are due, then asks the saved quiz
questions about it in the quiz screen (answers count for what you know and wrong ones become cards as their quiz says; the round is not listed
under a quiz's earlier attempts). Cards and questions about the note as a whole count for each of its pages. With neither, it says so. Not on
the infinite canvas. (`lib/review/card_worthy.dart`, `lib/margin/margin_cards.dart`, `lib/screens/editor_card_offer.dart`,
`lib/screens/practise_page.dart`.)

### Coach mode
The coach goes through a note with you, page by page (sparse slides that follow each other, under about 40 words and with nothing added
on them, are taken together: up to 4 slides or 150 words, with one explanation and one check; the panel says "Slides 3-6" and has a chip
for each): it lights up the lines that matter (only words that really are on the page), explains them, asks one small question and takes yours. It stands beside the pages (below them on a phone). Open it from a note's menu ("Coach me through it"), the assistant, *Study now*, or in a study session (the *With coach* choice of the slides step, or "Walk me through"), which brings you back to the session afterwards; going back after the walk's end marks the step done. The highlights are only shown while the coach is there; *Keep highlights* writes them into the note. At the end it sums up what you went through and can quiz you on it; the quiz counts for what you know, the questions on the way do not. It needs an AI model to explain; without one you can still go through the pages and keep your questions. Switch it off under Features.

### Tutor and Check my work

**The tutor** is a switch under the question field of the assistant, kept for each note and each library chat. It asks one question at a time on a card (a choice or a short answer), gives a hint, then a step, then the answer, and writes down what you knew; *just tell me* gives the answer at once and counts as not known. An empty conversation offers ways to start: a page that is fading, what is weak for the next exam, the cards that are due (they open in the review), *Ask me about this page* and *Check my work on this page*. Nothing is asked until you tap one. *What the tutor knows about you* (there, and beside the switch) shows the whole list it is given and switches it off.

**Check my work** reads the handwritten lines of a page and marks each beside the page: right, wrong, carrying an earlier mistake, or not sure. The conversation shows the same lines as a list (a tap goes to the line), and it is kept with the conversation. It works without an AI model as far as the app's own checker can judge. *Ask the tutor* on a mark switches the tutor on and asks about that line.

### Show as text

*Show as text* keeps the handwriting and draws its reading instead: typeset in the box the ink takes, in the ink's colour, formulas typeset as
formulas. It is in the lasso's selection menu (the sheet on a phone), in the margin's reading popover, and is the default in the convert dialog
(*Add text box* and *Replace drawing* stay). It never happens by itself. Whole blocks of writing get one look each; a selection that cuts a block
gets one look of its own.

- **A tap** shows the ink for a few seconds, with *Show ink* (ink again, for good) and *Edit text*. Editing is a correction of the reading (the one
  the margin makes), not a text box. For a selection that is not a whole block the typed words are kept with the look and are found by the search,
  Ask, read aloud and the Markdown export from there.
- **A change falls back to ink.** A stroke erased, added to the block or close beside it, resized or made thicker: the ink is drawn again, the
  margin says *Changed since* (with *Show as text* and *Keep the ink*), and the block is read again. Moving the whole block is no change. Undo
  brings the text back.
- **The pen** writes over shown text as anywhere (which changes the block, so the ink comes back); a short tap writes no dot there. **The lasso**
  takes the hidden ink, and what is selected is drawn as ink while it is selected. **The eraser** takes nothing of hidden ink on its first pass: it
  shows the ink, and erases from the next pass.
- **Everywhere a page is shown** it has the text and not the ink: PDF and print (the text once: nothing invisible is put under it; elsewhere the
  ink keeps its invisible text), PNG, OpenRaster and SVG (the text goes into an SVG as a picture of it), web publishing, the small pictures of the
  notes and of pages, presenting, history previews and study pages. The ink is shown where the lines are what is looked at (history coloured by
  author or version, and writing that a comparison marks as changed; replay; the zoom writing box; onion skin), and where there is no app on screen
  to set the text in (a preview or export made without one; the PDF has the text there too).
- **The written document's page** takes a tap on shown text like any page; a tap beside it is the document's.
- **History.** Restoring a version makes its looks choices of now, so another device's later choice does not undo the restore.
- **Kept** in the note file (`inkLooks`, named by stroke ids) and in `notes.ink_looks`, so it goes with device sync, backups, history, copies,
  locked notes (sealed) and live sessions. Of two devices the later choice wins, *Show ink* included; strokes are never changed by it. An older
  version of the app shows the ink. (`lib/ink/ink_looks.dart`, `lib/screens/editor_ink_looks.dart`, `lib/widgets/shown_ink_text.dart`.)

### Facts that disagree

In the facts graph, two facts of different notes that are about the same thing and give different numbers ("the exam is on 20 June" and "... on 21 June";
343 m/s and 330 m/s) are joined by a red line, listed under the warning sign and shown in the details of either fact. It is worked out from numbers
alone (`lib/graph/contradictions.dart`); a difference in a definition is not found.

### Plan for an exam

*Review cards → Plan for an exam*: say when the exam is, which cards (all, or those of a note), how many minutes a day and which weekdays are free. The app
works backwards from the exam: new cards over the first 70% of the time, going over what was learned every day, the weak spots (forgotten more than once)
in the last three days, a short look at them on the day of the exam. Each day is a task on the calendar ("Study Biology: 10 new, 24 to go over (about 12 min)").
The plan is made again every day and whenever cards were answered, so it follows what was got right; it says when the minutes do not fit the cards.
(`lib/review/study_plan.dart`, `study_planner.dart`, `lib/screens/study_plan_screen.dart`.)

## Problem sheets

A PDF of up to 12 pages with numbered problems is recognised as a problem sheet and offered as one (or choose *Use as a problem sheet* in the pages
menu; it can be undone). A strip above the note lists the problems with their state (open, working on it, stuck, done), which only you set. From it a
problem gets a page of its own with the question pinned on top, and *Help me with this* gives a hint, then the first step, then the solution (in a
course that does it first, the solution comes only when asked for and the problem then counts as not known). Where problems begin can be changed by
hand. Each problem is looked for in the course's notes (it works without an AI model): the place found is shown and can be changed or removed, and
what you get right or wrong counts there, also for results from before the place was known. *Hand in...* names the open problems, makes a PDF of the pages you choose and can mark the graded part of the course as handed in. Problems that
are stuck, failed or left can be added as parts of a study plan (*Edit parts*) or to a practice exam.

## Past papers by question

*Past papers* in a course reads each paper question by question, looks for where each is in the course's notes (you can correct it) and lists the
topics with how many papers they came up in and how much of them you remember, the ones that come up often and are weak first. A practice exam can be
made from a topic or from all questions.

## Mistakes in one place

The *Mistakes* filter of the Learning hub lists forgotten flashcards, kept maths mistakes, quiz questions answered wrong the last time and practice
exam questions that lost points.

## Exam sheet

*Exam sheet* beside an exam in a course (or in its study plan) makes the sheet you may bring: paper, one or two sides, margins, smallest text, typed
or by hand. What your exam allows is for you to check. The formulas and definitions of the course's notes are listed with what you know least first,
each with its page. Typed, you choose lines (in a course that drafts first, a proposal fills the sheet, without any AI model), order them, and a
gauge shows how full each side is and what no longer fits, which is marked and never cut off. By hand, you write on an empty page of the true size
beside the list and tick off what you wrote; writing too small to read on paper is warned about. *Save as PDF* makes pages of exactly the paper's
size, to be printed at 100 %. A study plan can hold a time to make the sheet. The sheet is no evidence of what you know. It syncs and is in backups;
lines from a note that is locked are taken off it; it is not part of a live session.

## Changing what the AI is told

*Settings > AI assistant* (with *Advanced* on) > **Prompts** holds everything the app itself tells a model: the prompt of each task (standing
instructions and request), the form each answer has to have, the coach's way of teaching, what the assistant is told about tools and about the
passages it is given, the descriptions of its tools, and the instructions for agents connected from outside. Each one can be changed and taken
back to the standard wording. Changing the form of an answer can stop the app from understanding it (a quiz that does not parse, say); taking
it back undoes that. Not listed, because they are not instructions: your own text and notes, the date and page numbers, what a tool answers, the
markers the handwriting and formula models were trained on, and the connection test. Kept in `lib/ai/ai_texts.dart` and `lib/ai/ai_prompt.dart`
(a test fails when a system prompt or an answer form is written straight into the code). These wordings stay on the device they were changed on.

## Extensions

Scripts the person installs add tools to the menu of selected text (text boxes and the written document) and actions to the automations
(*Run an action of an extension*). They are written in JavaScript and run in QuickJS (the `jsf` package, which builds the engine for
every platform), see `docs/extensions.md` for how to write one. Install them in *Settings > Extensions* from a `.zip` or by writing one there.

**Create with AI** (*Settings > Extensions* and the Automations tab): describe in your own words what you want, e.g. "a tool that turns the
selected lines into a checklist" or "when a note has not been opened for a month, add a task to look at it". The AI you chose in Settings
(on the device or in the cloud) is given the API (`lib/extensions/magic_prompt.dart`, a short version of `docs/extensions.md`) and your request, and
nothing else; it answers with a manifest, a script, the automations that use the extension's actions and an explanation. `MagicExtension` checks the
answer like anything installed (the manifest, a handler for every tool and action, the permissions the script uses are asked for, the script reads in
the engine when it is here, the rules name real events and actions), tells the model what is wrong and asks again (up to three times), and shows you
the result: what it adds, the permissions it asks for, the rules, the script, and a box to ask for a change. *Install* puts it in the list switched off
and without permissions; *Install and allow* also switches it on, gives the permissions you read and turns its rules on.

Beyond tools and actions, an extension can add **importers** (bring in notes from another app), **exporters** (save the open note in a format of its own), **commands** (in the note menu, on the dashboard and in the palette), **settings** the person sets,
**blocks** (a code block of a language that the extension draws), **transcript sources**, **tools for the assistant** (`agentTools`), and read what the handwriting reader has read and use the AI the person chose. `docs/extensions.md` has each one, with its permission.

**The extension store** (*Settings > Extensions > Browse the store*, not on the web): a list of reviewed packages from a store server. The app checks the catalogue's signature with a public key it trusts, the size and checksums of the package, and that its files are the ones the store reviewed; then it shows
what the extension asks for, and nothing is switched on until the person approves. A store of your own can be set in *Settings > Advanced > Extension store* (its address and its public key). `lib/extensions/extension_store.dart`, `lib/screens/extension_store.dart`.

Design (`lib/extensions/`): an extension is `manifest.json` and a script in the app's storage. It is **off** until switched on and has
**no permission** until the person gives it (`note.read`, `note.write`, `tasks.add`, `clipboard.write`, `network` with the websites it
lists); a newer version keeps what was decided as far as it still asks for it. Each run gets its own engine (`ExtensionRuntime`) in which the
script sees ECMAScript, `console` and one object, `notation`; there is no `fetch`, `require`, `process`, file or timer access beyond the
engine's own. Every call goes through one host function that checks the permission in Dart before doing anything (so reaching for
the host by hand gains nothing). Limits: 1.5 s for a piece of the script that computes (the engine interrupts it), 15 s for a run, 32 MB, a
512 KB stack, 64 callbacks, a script of at most 256 KB, 64 KB of storage, answers of at most 1 MB; the network is https only, only the listed
hosts, no redirects. Runs go one after the other. `ExtensionApi` is what a place (the editor, an automation) gives a script; what a place
cannot do fails with an error the script can catch.

Each run happens on an isolate of its own (`isolate_engine.dart`), so what a script computes never holds up the screen; its calls into the
app travel back as text and are checked on the main isolate. Not a hostile-code boundary on its own: the engine runs in the app's process (a
bug in QuickJS would be a bug in the app). Extensions shared through the store are reviewed before they are listed (see the store paragraphs above). The engine's native library is built with the
app (`libjsf.so` on Linux); under `flutter test` it is not there, so the tests that run scripts are skipped unless it is found:
`flutter build linux --debug` and then `LD_LIBRARY_PATH=build/linux/x64/debug/bundle/lib flutter test test/extensions`.

## Finding things, favourites and templates

- **Command palette and quick switcher** (Ctrl/Cmd+K, and Ctrl/Cmd+P for notes only; on a phone: *Search notes, commands and settings* at the
  bottom of the menu): one box that finds notes (the one opened last first), the commands the keyboard shortcuts do, the commands of your
  extensions and the pages of the settings. Arrows move, Enter runs, Esc closes. Both keys are listed in *Settings → Keyboard* and can be
  rebound like the others (`app.palette`, `app.quickSwitcher`). Code: `lib/screens/command_palette.dart`.
- **Search** (the magnifier in the menu on the left, or Ctrl+F inside a note): plain words or a regular expression, with match
  case and whole words. Across all notes it looks in titles, written documents, text boxes and the text of PDFs (read once, in
  the background, when the search is opened: `PdfIndexer`); inside a note it marks the places and steps between them. Patterns run
  on an isolate of their own and are given up on after a few seconds, so one that backtracks without end cannot freeze the app.
  Handwriting is searched too, once it was read: a note's writing is read while the note is open (*Make handwriting searchable*
  in the settings), and notes not opened since can be read all at once by an automation (`InkIndexer`).
  Where the notes from before are still being indexed for the search (once, after an update), the page says how far
  it is; titles are found at once.
  A search index that was damaged (nothing else being wrong) is made again when the app starts; other damage to the database is
  still reported, and the app does not open it.
- **Favourites**: the star on a note (dashboard, folders, the note itself). They have a row of their own in the folders and come first.
- **Templates**: "New note from a template" on the dashboard and in the folders, with a few pages that come with the app (an infinite canvas,
  lined and graph paper, lecture, Cornell, meeting, daily plan, to-do) and the notes you saved as templates ("Save as a template" in a
  note's menu). A saved template is a note file kept in the database.
- **Undo**: the arrows at the top of a note take back and redo any change, not only drawings: the title, the pages' look, the
  written document, text boxes, pictures and highlights (looked at a moment after they changed, so a burst of typing is one
  step), mixed in order with the drawing steps. Ctrl+Z, Ctrl+Shift+Z / Ctrl+Y when no text is being edited.

## Scanning and reading text

The picture button of a note scans a page from the camera (phones and tablets) or from a picture file: the four corners of the
page are found (and can be pulled into place), the page is straightened and cleaned up (original, clean, black and white) and put
on the note. With the text reader installed (Settings, AI and models) the text on it is read too and put in a text box.

The reader is PaddleOCR (Apache 2.0) as converted to ONNX by monkt: a 2 MB model finds the lines and an 8 MB one, for the script
chosen, reads each. They run in ONNX Runtime like the other models, so it works wherever the app does; nothing is sent away.
`lib/scan/ocr_geometry.dart` is the part that needs no model (getting the picture ready, finding the lines in the detector's
map, decoding the reader's answer) and was checked against the Python reference on a real page. The ONNX part itself has not been
run on a device yet.

## Shapes

Rectangle, rounded rectangle, ellipse, triangle, right triangle, diamond, parallelogram, pentagon, hexagon, star, heart, cross, speech
bubble, line, arrow and double arrow (`ShapeTool`; each is the points the drag from one corner to the other gives, so it is a stroke like
any other, and Shift makes the box a square or a line go along 45 degrees). The menu draws each shape's outline as its icon. A shape can be filled (any closed line can), dashed or dotted, and its
colour and width changed afterwards: select it and use the palette button (or the shape-style button of the drawing bar for the
next shapes). Stored with the stroke (`fill`, `dash`); older files and databases still open.

**Gradient fills.** The style dialog has a *Gradient* choice under the fill: *Linear* (from the fill colour to a second colour along an angle you
set, 0 to 360 degrees) or *Radial* (from the middle outwards); the second colour is picked like the first and shares the fill's opacity. It
applies to any closed line (also those of the pen for curves and the results of shape operations), is changed afterwards through the
palette button of the selection, and follows the layer's opacity. `FillGradient` (`lib/models/gradient.dart`: second colour, angle, kind)
is kept with the stroke (`DrawingStroke.gradient`; database column `strokes.gradient` since schema 47, `gradients` in the note file's manifest,
`gd` in live sessions) and the PDF export draws it as a real PDF gradient (axial or radial shading clipped to the shape). Pressure-sensitive
pen lines and brush shapes have no fill, so there is nothing for a gradient to run over there.

**Ideas from the assistant.** The light-bulb button in the top bar (next to the assistant button; it needs the assistant and the *Ideas from
the assistant* tool in Settings → Tools) opens a dialog with two uses. *Colours*: describe a mood or a subject ("a quiet harbour at dawn")
and the assistant suggests a palette of six colours from dark to light; a tap keeps one, *Add all* keeps them all, among the person's own
colours (the same place as the palette taken from a picture), and the first becomes the pen colour. *Ideas*: choose what for (a drawing,
a character, a story, a song, a design), optionally a topic, and it gives five specific ideas; each can be added to the page as a text box,
or all of them together. Both go through `AiService.generate` with a form that is read by a program (`lib/ai/creative_ideas.dart`:
`palettePrompt`/`parsePalette` read `#RRGGBB`, `#RGB` and `rgb(r, g, b)`, `ideasPrompt`/`parseIdeas` read bullet or numbered lists), so any
provider works; a model that has to be downloaded first is offered for download in the dialog, as for summaries. The text model cannot see the
page, so there is no sketch clean-up by the assistant; nothing of the note is sent to it, only what is typed in the dialog.

**One Export... and one Share... in the editor.** The note bar has two buttons that open a sheet each, instead of a row of format buttons. *Export...* lists every way to save the note: *Export as PDF* (with *Flatten form fields* for a PDF with forms), *Export as pictures*, *Export as SVG*, *Export with layers* (OpenRaster), *Export the whole note as Markdown*, *Save this note as a Notation file*, *Export to Anki* (the cards of the note), the written document (*Print preview...*), and the exporters of your extensions. *Share...* lists the ways to give it away: *Share with people...*, *Publish...*, *Send to another app...* and the live session (*Work on this note together, live*, or *Live session: n here* when one is on). Only what applies to the note and the device is listed.

**Export a folder or several notes.** The menu of a folder (*Export folder...*) and the selection bar of the dashboard and the folder view (*Export*) write many notes at once, without opening them: one PDF, one Markdown file or one note file (`.notation`) each, or all as one PDF, into a folder you pick. A folder keeps its subfolders as folders, titles that are the same get " (2)", locked notes are skipped and listed, and a note that fails is listed at the end while the rest go on. A progress window with Cancel stays open, and one note is made at a time. The logic is in `lib/export/bulk_export.dart` (`BulkExporter`), on top of `NoteExportService` and `NoteFileService.exportBytes`.

**Filling in PDF forms.** The form fields of an imported PDF (AcroForm: text, checkboxes, radio buttons, drop-downs and lists) are read apart from the page's picture (a `PageJobKind.forms` job; `lib/pdf/pdf_forms.dart`, which reads the file with `pdf_overlay`'s `readFormFields`, since pdfrx has no form API; not on the web) and shown over the page by `PdfFormLayer`, with their state in `PdfFormsController`. In the select mode a tap fills a field in (a text field is written in where it is, a checkbox or radio button is switched, a choice opens a menu); what was filled in is drawn over the field in every mode, and the pen always writes (the layer is below the one the pen writes through). The values are the note's (`NoteData.formValues`, column `notes.form_values` from schema version 71, `formValues` in the note file, element kind `field` in `Replica` so they sync and merge per field), by a key that is the field's name in the first file and `<file>:<name>` in the others of a note with several PDFs. The PDF export writes them into the file's fields (`mergeOverlay(formValues:)`, appearances included, the fields stay fillable); the menu beside the export button (shown for a PDF with fields) has *Flatten form fields*, which draws every widget into its page and removes the form (`flattenForms:`). A note made of several PDFs loses the fields of every file but the first when PDFium puts the pages together, so there what was filled in is written into the pages as plain content (`formMarks:`) and the form is flattened. Not done: free text in an editable drop-down, filling in while the pen mode is on (switch to select), signature and push-button fields.

**Files in the web version.** With the browser's private file system (OPFS), opening the app reads only the names and sizes of the notes' PDFs, pictures and sounds; each is read when it is first used, and about 150 MB stay in memory. Browsers without OPFS read everything at the start.

**Publish a note.** *Publish...* in the menu of a note (dashboard and folder view; not for a locked note) makes one web page of it: the written document as text, every page with handwriting as a picture in the file, its own CSS with a dark mode and a phone-sized layout, no script and no request to the web. *Save the page to a folder...* writes the `.html` where you choose; *Upload to my Nextcloud* puts it in the `Notation published` folder of the connected Nextcloud and makes a read-only public link with the Share API (copy it from the dialog). Publishing again overwrites the same file and keeps the link; *Unpublish* deletes the link and the file. A server without the Share API keeps the file and the dialog says where it is. Nothing goes anywhere but your own account. The logic is in `lib/export/note_publisher.dart` and `lib/export/published_page.dart`.

**Export as pictures.** *Export as pictures* in the note's *Export…* sheet (the *Export as pictures* tool in Settings → Tools; it works on an infinite canvas
too) saves the pages as PNG pictures in a size chosen from presets: *Web* (1000 pixels across), *Screen* (1600), *Print* (300 dots per inch at
the size of the paper, so an A4 sheet is 2480 across) and three fixed sizes that put the page in the middle on white, or on nothing:
*Square* (1080 × 1080), *Slide* (1920 × 1080) and *Tall* (1080 × 1920, for a story). The dialog says how many pixels each makes for the page
in view; a picture of more than 16 million pixels is made smaller with the same shape. *This page* saves one PNG, *All pages* a ZIP with one
PNG per page. *See-through background* leaves out the white paper and its ruling (the page of an imported PDF stays), so that only what was
put on the page shows. A page is drawn out of sight the way the editor shows it: the paper and its ruling or the page of the PDF (as sharp as
the picture is), the written document and the text boxes (formulas, lists and code included, drawn by the same widgets as on the page and
taken as pictures), pictures, highlights and lines, in the order of the layers (`PageStacking`); hidden layers are left out, see-through
layers keep their opacity. The sizes are in `lib/models/image_preset.dart` (`ImagePreset`), the drawing in `lib/export/image_export.dart` (`planImage`, `drawImage`), the
widgets-to-pictures in `lib/export/widget_pictures.dart`, the page in `lib/export/note_pictures.dart`. An infinite canvas is one
picture of the part that has something on it.

**Text on lines and shapes.** The *Text on lines and shapes* tool (Settings → Tools) adds a button with a rotated *A* to the bar of a
selected line, curve or shape. It opens a dialog for the words and where they go: *Along the line* writes them letter by letter along the
line, turning with it round bends and curves (a line drawn from right to left is read from the other end, and *Read it from the other end*
turns that round); the text starts at the start, in the middle or at the end of the line, and runs above it, on it or under it. Round a
closed shape it starts at the top and goes clockwise (the top reads left to right, the outside is *above*, the inside *below*), centred on
the top by default. Text longer than the line is made smaller to fit it. *Inside the shape* breaks the words into lines at the spaces,
centres them in the shape (a round or pointed shape leaves less room than a box) and makes the letters smaller if there are too many for it.
Size, bold and colour can be set; the colour is the line's for text along it and black or white, whichever shows on the fill, for text
inside, unless one is chosen. The text belongs to the drawing (`DrawingStroke.label`, `packages/notation_content/lib/models/stroke_label.dart`): it moves, resizes,
copies, hides with its layer, and is saved with the note (database column `strokes.label`, `labels` in a note file, `lb` in live work). It
is drawn by `paintStrokes` right after its line, so the editor, the previews, the presentation and the picture export all show it; the PDF
export writes it as real text in Helvetica, each letter placed and turned along the line (`lib/export/pdf_label.dart`), so letters outside
Latin-1 (for example Chinese) are left out of the PDF. The layout (`layoutLabel`) takes the width of text as a function, so the canvas and
the PDF each measure with their own font.

**The pen for curves** (`ShapeTool.bezier`, `packages/notation_content/lib/models/bezier.dart`, `editor_pen_tool.dart`; the key B). Points are put on the page one
by one; a drag at a new point pulls its two handles (the other goes the opposite way) and so bends the line through it, a plain tap is a
corner. A point or a handle already there is pulled to another place by a drag; a tap on a point between the others makes it a corner. A tap
on the last point finishes the line, a tap on the first point closes it, and four buttons beside the last point do the same (finish, close,
take the last point back, drop the line). The line follows the pen as it hovers. Putting the pen down (another tool or mode) finishes the
line in hand. The result is one stroke of the page - the curves sampled every few units - with the pen's colour and width, the shape dash and
(closed) the shape fill, as one step to take back. The points and handles are kept with the line (`DrawingStroke.curve`, as JSON:
column `strokes.curve`, `curves` of the strokes in the manifest of a note file, `cv` in live sessions): select the line and use *Edit the
points of this line* to see them again and pull them; the line follows when they are let go of, as one step to take back. A line that
was moved or resized since (even in another copy of the note) is fitted again from its box (`CurvedPath.fittedTo`); one that was changed
some other way has lost its points.

**Straight lines and shapes.** (Part of the tool *Shapes*, which was a tool of its own; the toggle in the drawing bar and the switch in Settings, *Line and shape correction*, keep it on or off.) With the toggle in the drawing bar on (the default), a stroke drawn nearly straight - from about 5 mm
on - is made straight (and exactly horizontal or vertical when it was nearly so), and a closed drawing that is very close to a rectangle,
ellipse, triangle or diamond is replaced by that shape (`lib/models/straighten.dart`, `shape_snap.dart`). Small loops - a letter "o" -
are left alone, and so is anything that is not clearly one of them; the replacement can be taken back like any stroke.

**Resizing.** Whatever is selected (drawings, shapes, and the text boxes and pictures the lasso took) has a round handle at each
corner. Pull one and the selection gets bigger or smaller around the opposite corner, keeping its proportions (hold Shift with a
mouse to pull the width and height on their own). The line width stays as it is; one step to take back.

## Two notes side by side

The "open beside" button sits in the title bar of a note, next to undo and redo, outside the toolbar sections: it never scrolls out of sight and cannot be hidden by a profile (the second pane has its close button in the strip above it, which does not scroll either). It shows a second note next to it (windows wide enough for two, about 900 px), with a side-by-side icon and the tooltip "Open another note beside this one".
narrow window (at least 600 wide and 900 high, such as a tablet held upright) the two are stacked instead (the icon and tooltip then say "below"), one above the other, which
suits slides in a PDF above and handwritten notes below; each gets about 440 px of height or more (585 each on 820x1180). The bar
between them is dragged to resize (sideways or up and down, the share is kept when the window is turned and both notes stay open,
only the direction changes), and the keyboard shortcuts belong to the note last touched (marked by a line on top). The second
note's own button closes it again. A phone stays with one note. This is a split view inside the window rather than a second
operating-system window, so it works the same on tablets and computers.

## Accessibility

Settings, General: text size on top of the system's, more contrast, bold text, roomier text (more space between lines, words and letters),
less motion and bigger buttons (with bigger icons). More contrast also reaches the grey helper texts (they take the theme's colour, as
do the buttons' outlines, cards and the focus highlight), and less motion stops the few fades and card flips too. Buttons have
labels for screen readers, colours have names, the pages say "Page 3 of 12" and the page scrollbar is a slider they can step.

## The pen

Settings, Tools and writing: lines get thicker where a pressure-sensitive pen presses harder (sensitivity can be set; the
pressure is stored with the line), what the button on the side of the pen does while held (erase, select or nothing), whether
fingers write, scroll or decide by themselves, and a ring where the pen hovers as big as the line it would draw. Apple Pencil's
double tap has no Flutter API and is not used.

**Predict ink.** *Settings > Tools and writing > Pen and fingers > Predict ink* shows the line a little ahead of the pen tip, so that it trails
the pen less. *How far ahead* (0 to 2 frames) appears once it is on. The predicted piece is painted on a copy of the line only while the pen
moves: it is never saved, never sent to a live session and never exported.

**One menu for any selection.** Handwriting you circled with the lasso, a text box, selected text of the written document and the text of a PDF
all begin with the same actions, in the same order (`lib/screens/selection_actions.dart`, `SharedAction`): *Ask about this*, *Explain*,
*Make cards*, *Link to...* and *Copy as text* (*as LaTeX* for a formula). They work on a `SelectionReading` (`lib/ai/selection_reading.dart`: what
the selection says, its place and kind): handwriting is its stored reading, or read now; text is the text. *Ask about this* opens the assistant
(not a dialog) with the selection quoted above the field (`AssistantPanel.quote`); the quote goes to the model with the next question and is shown
in the question's bubble (`ChatMessage.quote`). Where there is no assistant the question is asked in the summary dialog. *Explain* writes the
explanation under the selection; *Make cards* is the picture card for handwriting and a question-and-answer card for text; *Link to...* is the
note/page/web link of handwriting, and for text it copies a Markdown link. On handwriting and text boxes the shared actions stand in the pill
(compact buttons), then a 1 px rule, then the kind's own (handwriting: convert, correct, maths, neaten, style, transform; the rarely used ones -
diagram, table, vocabulary, tape, label, edit points, stamp - are behind *More*). The menu of selected
text (document, PDF, text box fields) is the same pill (`selectionPillMenu`): the shared actions, the rule, cut/copy/paste, and the rest behind *More*,
which opens in the pill itself. What has no icon there (spelling suggestions, look-ups, the tools of extensions) is shown as its words; with nothing selected
(the cursor in a misspelled word) *More* is open from the start, and a pill that is
too wide for the screen goes on in further rows. On a phone (narrower than 600) the pill is one button that opens a bottom sheet (`showSelectionSheet`): the reading as its header, 44 dp rows
for the shared actions, a rule and *More for handwriting* / *More for text*. *Show as text* is a hook (`SharedHandlers.showAsText`) that stays hidden
until it has a handler.

**Neaten handwriting.** Select some writing and press the neaten button in the selection bar (the tool is *Neaten handwriting*, in the
*Writing and drawing* group). The lines are turned level, the words put on one baseline, and their size and spacing evened out; shapes and large
drawings in the selection are left alone, and "Nothing to neaten" says when nothing in it is writing. One step to take back.

**On a phone.** In Draw and Document mode the top row is slim (title, undo and redo, the mode menu, more) and the toolbar sections sit
behind a plus button (*Insert, page and other tools of the note*). Draw has one row of tools below the page: pen, highlighter, eraser, lasso, colour and width are pinned at first, and
*More tools* opens a sheet with every tool, and its *Choose the tools in the row* button lets you pick which are pinned. In landscape the row is a slim scrolling
column. In Document mode the format row (style, size, text formatting) sits above the keyboard; the other groups open in a sheet. Buttons
are at least 44 px. *Arrange the toolbars* (the "..." menu of the top row) has an *Only on this device* switch: off, all your devices share
the arrangement and the profiles (as before); on, this device keeps its own, which are not synced, and the shared ones are left as they were.

## Creative tools

Tools of their own group in *Settings → Tools* (`Feature.brushes`, `symmetry`, `stabiliser`, `layers`, `pictureEdit`, `guides`, `arrange`, `stamps`); the first six have a button in the drawing bar.

- **More brushes** (`lib/models/brush.dart`): pencil, fountain pen, calligraphy nib, marker and charcoal are `ParamBrush` presets (pressure,
  taper, jitter, a flat nib at an angle); the airbrush and the watercolour wash are `SoftBrush`es, the same line drawn in layers that get
  narrower, each at a low opacity, so the middle is strongest and the edges soft (the watercolour's edges wander, from the line's id so that it
  always looks the same). The soft ones and the roller *paint*: they are left out when handwriting and formulas are read
  (`Brushes.writes`). A line keeps only the brush's id, so a note drawn with one still opens where the brush is missing (drawn as the pen).
  The brushes are in the menu of the brush button; the pen and the roller stay there with the tool off.
- **Designed brushes** (`packages/notation_content/lib/models/brush_desc.dart`, `lib/models/brush_build.dart`, `lib/screens/brush_designer.dart`, [docs/strokedesc.md](strokedesc.md)): *Design a brush...* at the end
  of the brush menu. Every kind of brush - ink, roller, soft, charcoal, stamp (dabs of dots, stars, leaves...), and a *mix* of two of them - is a set of numbers with sliders (or typed in), an *Advanced* part under headings (pressure and speed as curves you drag, own start and end, hand wobble, colour that varies or runs along the line - gradient, rainbow, fade, shade by pressure - dashes and dots, shadow, glow and border, a darkening blend) and a live line; *Start from* takes the
  numbers of a brush the app comes with or a ready-made effect. A brush can also be copied as a line of text and pasted on another device, and saved as a copy of itself. A brush is a `.strokedesc` file (JSON: `format`, `version`, `name`, `kind`, `params`) that can be exported and
  imported. A line keeps the id of its brush, which is made of the numbers, so changing a brush makes a new one and old lines keep their look. The
  `.notation` file takes the designed brushes its lines use along as `brushes/<id>.strokedesc` and a device that opens it keeps them (out of the
  menu until the person adds them); the library travels with the profile like the other settings. The brushes that come with the app are held to
  their exact look by `test/brush_look_frozen_test.dart`.
- **Symmetry drawing** (`lib/models/symmetry.dart`, `editor_symmetry.dart`): a mirror (left-right, up-down, both), turns around the centre of the page
  (3 to 12), or both together (a kaleidoscope). Every line is drawn again as lines of its own, live while the pen is down (they join
  the page when it is lifted, so one undo takes the line and all its images back); faint dashed guides show the axes while it is on.
  The centre starts at the middle of the page and is moved by the ring-and-cross handle on the page (drag it; a double tap, or *Centre it on
  the page again* in the symmetry menu, brings it back); it is kept as a part of the page's width and height, so that it is in the same
  place on every page. It does not apply to connectors or to the drawing tools of extensions.
- **Line stabiliser** (`lib/models/stabilizer.dart`): the line is drawn by a point on a "rope" behind the pen, off, light, medium or
  strong (up to about a centimetre of rope). Wobbles inside the rope never reach the line; on lifting the pen the line catches up with it.
  The strength is remembered (`stabiliser_strength`).
- **Zoom writing box** (`lib/screens/zoom_box_controller.dart`, `editor_zoom_box.dart`): a magnified strip (2x-4x) at the bottom shows the target, a part of the page outlined on it (drag its grip, or use the arrows); what is written in the strip reaches the page through the page's own pen handling (same brush, undo, sync, live ink). After a line that ends in the last fifth of the strip the target moves on by half its width, to the next line (the ruling, else its height) at the end of a line, and to the next page at the bottom. Button in *More tools* of the drawing bar and the command *Zoom writing box*. The strip shows paper, ruling and ink, not a PDF's own picture.
- **Layers** (`packages/notation_content/lib/models/layers.dart`, `layers_dialog.dart`, `editor_layers.dart`): the layers button opens a panel with the layers, the top one
  first: choose the one to draw on, show or hide, lock, rename, move up or down, set the opacity of the chosen one, add (above the chosen
  one) and delete. *Move the selected drawings here* (in a layer's menu) puts what the lasso or a tap selected onto it, as one step.
  A hidden or locked layer can be neither drawn on, nor erased, nor selected (the pen says so instead of drawing nothing). A
  see-through layer is faded as a whole, not line by line (two lines of it crossing do not get darker); a PDF export instead
  multiplies the opacity into the colour of the lines. Each line has a `layer` (`DrawingStroke.layer`); a note keeps the layers beyond
  the base one as JSON (`notes.layers`, null for a plain note, and `strokes.layer`; migration 43 → 44). They are in note files (the
  `layers` of the manifest, and stroke blocks from version 6; older ones read as the base layer) and in live sessions (the line's `ly`
  and the `layers` of the page setup; a device that sends no `layers` does not clear them). *Delete* only removes the layer from the
  list: its lines, boxes and pictures are drawn as the base layer's from then on, which is also why one undo brings it back with them. The
  base layer (id `""`) cannot be deleted. Text boxes and pictures are on layers too (`TextBoxWidgetModel.layer`, `ImageItem.layer`; `text_boxes.layer`
  and `images.layer`, migration 44 → 45; the manifest's `textBoxes` and `images`; `ly` in live sessions): a hidden layer's are not shown,
  a locked layer's are only to be seen (no handle, no editing, not taken by the lasso), a see-through layer fades them as a whole, and
  *Move the selected drawings here* moves everything that is selected, in one step. New boxes and pictures go on the layer being
  drawn on (a double click for a box is refused with a hint when that layer is hidden or locked; a picture, plot or diagram put by the app falls
  back to the base layer then). Stacking follows the layers (`PageStacking`): on a layer the pictures are at the
  bottom, the lines over them and the boxes on top, and a layer lies over the one below. A page needs that worked out only where a higher
  layer's picture is over a lower layer's lines (or a box under a higher layer's lines); then the rest from there on is built part by part
  (`_stackedAbove`: a picture, a painter for that layer's lines - `InkLayerPainter.only` - and its boxes), otherwise it is the usual
  pictures, lines, boxes. The PDF export puts them in the same order.
  Handwriting and maths are read from all lines, hidden layers included.

  *Blend modes, clipping and groups* (`LayerBlend`, `NoteLayer.blend/clip/isGroup/group/collapsed`; JSON keys `b`, `c`, `g`, `p`, `x`, which a
  stack without them does not write): the chosen layer's settings hold a blend mode (multiply, screen, overlay, soft light, darken, lighten,
  color dodge, color burn, difference) and *Clip to the layer below*. A layer's menu puts it in a new group or an existing one (groups are
  one level deep, a group's layers lie together right above it - `LayerStack` makes it so whatever order it is given, also from sync - and a
  group folds away in the list). A group has its own visibility, lock, opacity and blend, and is composed as a whole (`paintLayered` /
  `series`: a `saveLayer` per see-through or blended layer or group; a clipped layer is drawn inside the base's layer and masked with the
  base again by `dstIn`). `LayerStack.byId` gives the layer as it counts (its group's hide, lock, opacity and blend folded in, so every
  place that asks `byId(..).visible/.editable/.opacity` works unchanged); the entries of `layers` are as they were set. A blend mode
  acts on the lines under it in the same drawing, not on pictures, the paper or a PDF page, which are layers of their own (on white paper
  multiply looks as normal does). A PDF export draws the lines of a blended layer with the PDF blend mode; a *clipped* layer is not clipped
  there. A layer's pictures and text boxes only take the group's and layer's hide, lock and opacity.
- **Picture editing** (`lib/images/picture_edit.dart`, `lib/screens/picture_edit_dialog.dart`): a selected picture has an *Edit picture* button (a
  slider icon) that opens a panel with the result shown at once (on a checkerboard, so that see-through parts show): turn left and
  right, flip both ways, crop by the part cut off each side, brightness, contrast, saturation, a filter (grayscale, sepia, invert,
  black and white) and the *background*. The background is taken out by colour, with no model to download: *Remove the
  background* works from the edges inwards as far as the colour stays close to that of the edge (so the white of an eye inside the
  subject stays), *Remove this colour everywhere* takes every pixel of about that colour (a signature on white paper). The colour is
  that most of the edge has, or the one tapped on the picture; *How much* is how different a colour may be and *Soft edge* how
  gradual the end of it is. *Find the subject* (`lib/images/subject_service.dart`) finds the person, animal or object with U²-Net-small
  (`u2netp.onnx`, 4.6 MB, Apache-2.0, as published by the rembg project; the web build downloads an unchanged copy from https://huggingface.co/nfa04/u2netp-onnx, because GitHub's release files cannot be read from a web page; the SHA-256 is checked), a model that is downloaded on request (from the panel itself, or
  *Settings → AI and models → Subjects in pictures*) and runs in ONNX Runtime on the device. The picture is made 320 by 320 (the average of
  what each pixel covers, scaled by the brightest value, with the ImageNet mean and spread), the model answers how sure it is of each
  pixel, that is stretched to 0..1 and made the size of the picture (`SubjectMatte`), and turned, flipped and cut with it; what the model
  is surer of than *How sure* stays, with *Soft edge* between. It was checked against the real model on photographs of an animal, a car
  and a person (Dart makes the input, ONNX Runtime run from Python answers, Dart makes the cut-out). It is one subject at a time, and misses
  thin parts (the model is the small one).
  The work is on RGBA bytes in plain Dart (`applyPictureEdit`, run in an isolate; the `image` package only decodes, turns by EXIF
  and encodes; a photo of more than 4096 pixels on a side is made smaller first). Applying makes a new file, a PNG (a JPEG stays one
  unless the background went) and puts a *new* picture with a new id where the old one was, so that other devices in a live session
  get its file; the part of the page it fills follows what was cut off and turned. It is one step to take back (the old file stays).
- **Guides and rulers** (`lib/models/guides.dart`, `lib/painters/guides_painter.dart`, `editor_guides.dart`): the menu of the guides button has
  three groups and a switch. *Composition* lays an overlay over the pages (rule of thirds, golden ratio at 0.382 and 0.618, centre
  lines, diagonals, a grid of centimetres); *Perspective* gives one, two or three vanishing points (each a handle on the page, kept as
  a part of the page's size so that they are the same on every page; spokes go out of each, and a horizon through one or two); *Ruler
  and set squares* lays a ruler (with a scale in millimetres and numbered centimetres), a 45° or a 30°-60° set square on the page in
  view. A ruler is moved by its pivot handle and turned and resized by the handle at its end; everything else of it is left to the
  pen, which draws along its edges. Guides are not part of the page (they are not saved, printed or exported).
  *Lines follow the guides* (on by default) makes a line **begin on an edge**: a line started within 16 units of an edge of the ruler or
  set square (also its very first point) is straight along that edge, wherever the hand wobbles, and ends where the edge does. With
  perspective on, a line that goes straight enough (not more than 15 % longer than the line from its start to the pen) towards a
  vanishing point, or up and down (and, with one point, across), within 8 degrees, once it has gone 20 units, is made exactly that
  line, from where it began; one that goes none of those ways for 160 units is left free for good. The decision is made on the line from
  the start to the pen, not on the first few units, because a hand is unsteady at the start. It works with symmetry (the copies are made
  again from the snapped line) and the stabiliser. The **protractor** (a half circle, its radius the length; a scale of degrees every 5, the
  30s counted) and the **circle stencil** (three circles about one centre, in two thirds and one third of the size) have curved edges:
  a line begun within 16 units of an arc (`SnapArc`) goes round it wherever the pen is, so a circle is drawn by going round the stencil;
  the straight side of the protractor is followed like a ruler's.
- **Align and distribute** (`lib/models/arrange.dart`, `editor_arrange.dart`; `Feature.arrange`): with two or more things selected the
  selection's tools have a menu to align them on the left, centres, right, top, middles or bottoms (of the box around all of them) and,
  with three or more, to space them evenly across or down (the outer two stay). A *thing* is a text box, a picture, or the drawings that
  lie over each other (a shape with the lines drawn over it is one thing; connectors go with what they join). One step to take back.
- **Alignment lines while moving** (`lib/models/align_snap.dart`, `editor_align.dart`, `AlignLinesPainter`; `Feature.arrange` (*Align, distribute and group*), on by default): dragging a text
  box, picture or the selection shows a line wherever its left/middle/right or top/middle/bottom meets that of another text box, picture
  or shape on the page (or the page's edges and middle), and pulls it onto the line when it is within 6 page units. Handwriting is
  not a target (only closed, filled, curved or straight lines of at least 24 units). Hold Alt to move freely.
- **Groups** (`editor_groups.dart`, with *Align and distribute*; `DrawingStroke.group`, `TextBoxWidgetModel.group`, `ImageItem.group`; columns
  `grp`, migration 45 → 46; `groups` of the strokes and `group` of the boxes and pictures in a note file; `gr` in live sessions):
  *Group* in the selection's tools keeps two or more selected things together, *Ungroup* lets them go; each is a step to take back.
  Whatever selects something in a group (the lasso, a tap, a pull at a text box or picture) takes the whole group (but not what is on a
  hidden or locked layer, and only on the same page), so it is moved, resized, put on a layer, deleted and copied together; a copy of a
  whole group is a new group, a member copied alone is in none. A group is one thing for aligning and distributing.
- **Putting shapes together** (`lib/models/shape_ops.dart`, `editor_shape_ops.dart`): with two or more closed shapes selected, the
  selection's tools join them, keep the overlap, cut the upper shapes out of the lowest, or keep all but the overlap
  (`Path.combine`). The result has the look of the lowest shape; where it has a hole or several pieces each is an outline of its own and
  the hole is not filled. One step to take back.
- **Stamps** (`lib/models/stamps.dart`, `stamps_dialog.dart`, `editor_stamps.dart`; `Feature.stamps`): the selected drawings are kept
  as a stamp (*Save as a stamp*, with a name) in `stamps.json` of the app's folder (the strokes packed like a note file's); the stamps
  button of the top bar lists them, and a tap puts one in the middle of the page on screen, selected (made smaller if it is wider or
  taller than half the page). Stamps are drawings only; the selection's text boxes and pictures are not kept.
- **Eyedropper** (`lib/screens/editor_eyedropper.dart`, `lib/models/color_sample.dart`; `Feature.colorPicker`): the button beside the
  colours, or the I key, and a touch anywhere picks the colour shown there for the pen (a line, a brush, a gradient, a picture, a PDF, the
  paper). The area is taken as a picture once when the pointer goes down (`RenderRepaintBoundary.toImage` of the pages or canvas, at the
  screen's sharpness, without the tools over them); moving reads that picture again, so a ring above the pointer shows the colour under it
  next to the pen's colour, and letting go chooses it. It picks once and the pen draws again; a colour not on the bar joins the added
  colours. The pen's side button can be set to *Pick a color* (`BarrelAction.pickColor`).
- **Fill bucket** (`lib/screens/editor_fill_bucket.dart`, `lib/models/region_fill.dart`; `Feature.fillBucket`): the button beside the
  colours, or the G key; a touch inside a closed area fills it with the pen colour. `regionAround` draws the lines of the visible layers
  onto a grid (their own width, at least two cells), grows them by half of the chosen gap (*Gap closing*: none, 5, 12 or 26 page units),
  floods from the touch, pushes the area back under the lines to their middle and traces its edges; a hole in it (a ring) is joined to the
  outline by a seam walked there and back. The fill is a shape of its own (`isBucketFill`: a closed line with a `fill` and a fully
  see-through line colour), put under the lines of its layer, so it is recolored, moved, hidden with its layer, taken back and
  exported (PDF, pictures) like any shape; filling the same area again replaces it. On a paged note the edge of the paper closes the
  area; on the infinite canvas an area that runs out is "not closed". Only lines are walls (not pictures or text boxes).
- **Insert space** (`lib/screens/editor_insert_space.dart`; `Feature.insertSpace`): the button after the fill bucket, or the J key; press on a
  page at a height and drag down, and everything on that page whose top is below that height (drawings, shapes, text boxes, pictures, and
  connectors whose items all move) goes down by the drag, live, with a line, a band and an arrow showing it; dragging up takes space out
  and nothing goes above the line. A thing that crosses the line stays. Hidden or locked layers are left alone, as with the lasso. The
  drag stops where the lowest moved thing reaches the bottom of a fixed-size page (nothing is pushed off and lost; the infinite canvas has
  no page edge, only the end of its 100000-unit surface). Letting go is one undo step; the live move is always worked out from the
  positions at pen-down. A text box's height comes from its laid-out size when it is on screen and otherwise from its text measured as
  the live renderer lays it out (`measuredBoxHeight`), never from the least height it was pulled to. On the infinite canvas the tool
  works in the canvas's own coordinates: zoomed or moved, the drag is in canvas units; turned, the line is the canvas's horizontal (drawn
  turned with it) and only the part of the drag along the canvas's vertical counts, with the arrow at the pen. On a page with a PDF the
  PDF does not move, and neither does what hangs on its text: highlights, comment boxes (also when the window is too narrow to put
  them beside the page), PDF edit objects and form fields; the writing, boxes and pictures on it do. Sound marks and the saved readings
  of handwriting follow their strokes by id and by a key that does not depend on where the writing lies, so nothing is re-read for a
  block that moved whole; a block that was split (one line crossed the line) is read again as usual. Bookmarks, guides and the symmetry
  axis are of the page, not of its contents, and stay. `test/insert_space_canvas_test.dart` covers the canvas, the PDF page and the
  text box heights.
- **SVG export** (`lib/export/svg_export.dart`, `lib/screens/editor_svg_export.dart`; `Feature.exportImages`, the button beside *Export as
  pictures*): a page as an SVG file (all pages: a ZIP; the paper can be left out). A pen line is a `<path>` with its colour, width, round
  ends and dashes; a closed shape has its fill (a gradient is written once into `<defs>`); a line drawn with pressure and a brush are
  their outlines (`Outline` pieces: polygons and ovals as one path, a ribbon of one thickness as its line stroked that thick), brush
  layers and `multiply` as groups with `opacity` and `mix-blend-mode`; a fill made by the bucket is a plain fill. Layers are Inkscape
  layers (`inkscape:groupmode="layer"`, `inkscape:label` = the name) with their opacity and blend mode, groups nest, hidden ones are left
  out; within a layer the pictures are at the bottom, then the lines, then the boxes. What cannot be shapes is a picture in the file
  (PNG, base64): text boxes and the written document (drawn as the editor draws them, formulas included), a PDF page under the lines,
  a brush that blurs (`BrushShape.soft`) and a line with text along it. A clipped layer is clipped in SVG using an alpha `<mask>` built from the base layer's lines (PDF and OpenRaster do not clip it). The ruling of
  an infinite canvas is left out. `exportSvgTo` on the editor state is the hook for automations and tests.
- **Pen response** (`StylusSettings.curve` / `tilt`, Settings → Pen and fingers): a pressure curve from soft to firm (a power curve, so a light or hard press can be tuned to the tablet), tilt that thickens the line when the pen is held flat (the pen's reported lean is added to the pressure), and a test pad with the curve drawn beside it. Both are folded into the pressure stored with a line, so exports (PDF, SVG) keep them.
- **OpenRaster export** (`lib/export/ora_export.dart`, `lib/screens/editor_ora_export.dart`): the layers button beside SVG writes a .ora file for Krita, GIMP and others: one PNG per layer (name, opacity, visibility, blend mode, groups as groups), the paper (with a PDF page, the written document and highlights) as the bottom layer, the whole picture and a thumbnail. Sizes as for pictures. Text boxes and pictures are on the layer they belong to; a clipped layer is not clipped in the file.
- **More tools**: the draw bar folds its rarely used tools (clear page, guides, stabiliser, symmetry, straightening, empty plot) behind the `more-tools` button; whether it is open is remembered.
- **Color harmonies**: the color wheel dialog (the add-color button) offers complementary, triadic and analogous palettes from the color on the wheel; take one of them, or add the whole palette to the bar.
- **Neaten** (`lib/models/neaten_ink.dart`, `lib/screens/editor_neaten.dart`; `Feature.neaten`): the neaten button over a selection of handwriting levels each line (robust baseline fit), puts the words on one baseline, draws their sizes (60 %, 0.8-1.25x) and gaps (70 %) towards the middle ones; shapes, fills, connectors and drawing-sized strokes are left alone. One step to take back.
- **Make a table** (`lib/screens/editor_ink_table.dart`): draw a grid by hand (lines across and lines down that make at least two cells), lasso it with the writing in its cells and press *Make a table*. The handwriting reader (the handwriting model; it is offered for download if it is missing) reads each cell ("Reading the table... 3 of 12 cells"), and the table is put on the page as a real table, beside the drawing or, with *Replace my drawing with the table* on, in its place. One undo step. A cell that cannot be read is left empty and listed; a line that does not reach across leaves the cells it should divide as one.
- **Links from ink** (`lib/screens/editor_ink_link.dart`): the button *Link to a note, page or web address* over a selection of drawings makes the selected ink a link (*Link this writing*): to another note (and a page of it), to a web address (asks *Open this web address?* before it opens) or to a page of the same note. A thin line under the ink shows it. A tap opens it in Select mode; in Draw mode, Ctrl or Cmd with a click, or a finger that is not writing, does. *Remove the link* takes it off again. A link is part of the note: it is saved, in the `.notation` file, and in live sessions. A note linked to this way lists it under *Handwriting that links here*.
- **Replay writing** (`lib/screens/replay_screen.dart`, `lib/replay/replay_timeline.dart`): *Replay writing* in the page menu (the replay button of a note with fixed pages) draws the writing again stroke by stroke, with play and pause, speeds of 1x, 2x, 5x and 10x, a scrubber, and *Skip pauses* to shorten the waits between strokes. When the note has a lecture recording with sound marks, the marks decide when each line appears, so that it follows the lecture. Nothing is changed in the note.
- **Colour palettes** (`lib/screens/palette_library_dialog.dart`): *Palettes...* in the colour wheel dialog (the add-colour button) imports a palette from an `.ase` (Adobe) or `.gpl` (GIMP, Inkscape) file, lists its colours, takes colours into the pen colours, and removes it. *Export my colours...* writes the pen colours you added as a `.gpl` file; each imported palette can also be exported with *Export palette* (always as `.gpl`). Other files are left out, and a message says how many.
- **Free transform** (`lib/models/free_transform.dart`, `lib/screens/editor_free_transform.dart`; `Feature.freeTransform`): the transform button in the
  tools over a selection bends the selected drawings. *Distort* pulls the four corners anywhere, *Perspective* pulls a corner and the next one
  mirrors it (a trapezoid), *Skew* slides an edge along itself, *Rotate* turns about the middle by any angle (Shift: 15° steps) and *Warp* bends
  the drawing with a 4 × 4 net (a cubic through the net points; long steps get extra points first, pressures are interpolated). Distort,
  perspective, skew and rotate are one perspective map (`Homography`), so straight lines stay straight; a shape that would fold is not followed.
  Changing the kind keeps what was done; the whole go is one step to take back, "start again" and "cancel" return to the lines at the start.
  Connectors, text boxes and pictures in the selection are not bent. A fill of the bucket can be selected by touching inside it (`pickedAt`).
- **Onion skin** (`lib/painters/onion_skin.dart`, `lib/screens/editor_onion_skin.dart`; `Feature.present` (*Play pages*), paged notes only): the
  layers-shaped button in the drawing bar lets up to three earlier pages show through behind the lines (red, 30 / 18 / 10 %) and,
  if chosen, the next page (green, 25 %), to draw the frames of an animation that the flipbook then plays. Each ghost is the page's
  lines drawn as they are (visible layers, `paintLayered`) and taken to one colour by a `srcIn` colour filter in a `saveLayer`; it sits
  under the page's own lines, takes no touch and is not in any export. The choice is kept (`onion_back`, `onion_next` settings).
- **Mood boards** (`lib/models/collage.dart`): the top bar's *Add several pictures as a mood board* takes several files and lays them out
  in rows of the same height that each fill the page's width (the last row keeps its height), as pictures like any other.
- **Reference to trace**: a picture's own toolbar has *Use as a reference*, which puts it on a layer `reference` at the very bottom
  (locked, 40 % opaque) so that the pen draws over it and it stays where it is; the layers' panel unlocks it.
- **Colours of a picture**: the picture's toolbar takes the dominant colours of the picture (`dominantColours`: boxes of 16 levels, the
  fullest taken one after the other if they differ enough) and offers them; a tap chooses one for the pen, *Add all* keeps them with
  the colours of the drawing bar.
- **Sketch and line drawing**: two more filters of the picture editor (`PictureFilter.sketch`, the grey picture dodged by its blurred
  negative; `lineDrawing`, Sobel edges, dark on white).
- **Flipbook** (`Feature.present`, *Play pages*, the *As animation* choice of the one *Play pages* button, `play-pages-button`): the presentation screen with the pages following each other by
  themselves, 2 to 24 to a second, round and round; the bar has a play/stop button and the speed.

## Paper and templates for creative work

- **Papers** (`packages/notation_content/lib/models/page_background.dart`), next to blank, grid and lines in the page-background menu: a *dot grid*, an *isometric grid*
  (a triangular lattice, 30 degrees up and down, all lines meeting in points), *music staff* (staves of five lines with a bar line at each
  end) and *guitar tab* (six lines). Staves are drawn darker than other ruling (`paperInk`). They are drawn on screen, in note previews
  and in the PDF export from the same `paperLines` / `paperDots`. An infinite canvas offers only the papers that go on for ever
  (`PageBackground.fitsCanvas`: blank, grid, lines, dots).
- **Where the paper is kept.** The `background` column of the notes table has a CHECK that only allows blank, grid and lines, and widening
  it would mean making the table again (which, with foreign keys on, would take every stroke and picture with it). So the other papers
  are in a column of their own, `paper` (migration 42 → 43); `background` says "blank" for them, which is what an older version shows.
  A row whose `background` names grid or lines wins over a stale `paper` (an older version wrote it). Note files and live sessions
  carry the name as it is; a version that does not know it shows a blank page.
- **Templates** (`lib/templates/templates.dart`): *Music paper*, *Guitar tab*, *Dot grid*, *Isometric paper*, *Storyboard* (six 16:9 frames,
  each with a box under it for the action, and a box for sound and dialogue), *Comic page* (six panels with gutters), *Character sheet*,
  *Story outline* (three acts) and *Song sheet*. Frames and panels are empty text boxes with a hard edge, so the pen draws over them
  and the eraser leaves them alone.

## Locking notes

The lock button of a note offers two ways, chosen per note. Both encrypt the note; they differ in the secret and in how the note behaves:

- **Passcode**: a code of at least 6 characters, quick to type. (A lock made with a shorter one goes on opening; the length is only asked
  of a new or changed secret.) The note is encrypted like an encrypted note (below), but a short code can be guessed
  by someone who has the app's files and time, which the lock dialog says. Failed guesses make the next try wait longer, also after a restart.
- **Encrypted**: a passphrase of at least 8 characters. The whole note, its title too, is a note file encrypted with AES-256-GCM under a random key of its own
  (the *data key*); the passphrase only wraps that key (Argon2id, 46 MiB and 2 passes, 19 MiB for a lock made in a browser, with a salt of its own;
  a lock from before it, made with PBKDF2-HMAC-SHA256, is made again with Argon2id when its secret is next entered), and both are kept in `note_locks`. Nothing of it is in the other tables, its picture and PDF files are overwritten and
  deleted, and its earlier versions are removed. Opening it (`NoteLockService.unlock`) puts it back for as long as it is open; while it
  is open its encrypted copy is written again after a save (at most every 20 seconds, and at once when the app goes out of sight), so if
  the app stops, the next start removes the plain content and at most the last 20 seconds of edits are lost. Leaving it, or the app going
  out of sight or closing, writes it into the block again (`seal`). There is no way back from a forgotten passphrase.

Both can also be opened with the device's fingerprint, face or screen lock if the person allows it when locking: the note's data key
(never the passcode or passphrase) is then kept in the platform keystore (`local_auth`, not run on a device yet). Hardware-enforced per-operation biometric key access (`biometricSecureStorage`) applies on Android and iOS; on desktop (macOS, Windows, Linux) the key is stored in the regular system keystore and biometrics act as an in-app unlock gate. A note locked before
this way of storing keys is converted when it is next opened. A locked note cannot be shared or put in a live session until the lock is
taken off. The bits in `lib/lock/` are tested against a real database and files; the screens in `test/lock/`.

## Duplicating

The button next to the trash button over a selection (drawings the lasso took, with the text boxes and pictures in the
same selection), over a selected text box and over a selected picture makes a copy
(`lib/screens/editor_duplicate.dart`). The copy lands 24 units down and to the right of the original, or up and left
where there is no room, is selected afterwards (so it can be dragged away, or duplicated again), is made by the person
who copied it (the author of the original stays on the original), and is one step to take back. A copied picture gets
a file of its own.

## The intro, your name and the tools

The first time the app opens (also after an update that brings this, and from *Settings → You → Show the intro
again*) an intro asks three things (`lib/screens/intro_screen.dart`): what to call you, what you use the app for
(mathematics and physics; chemistry, biology and medicine; computer science and engineering; philosophy, history and
literature; languages; law, business, economics and social sciences; art and design; working with others, as many as
fit) and, from that, which tools to switch on, which can be changed before it starts. *Skip* (or *Show me everything*)
leaves every tool on, which is also how the app behaves for anyone who was never asked.

After the tools the intro goes on with three more steps:

- **Smart features** (`intro_models.dart`): the switch for all AI features (the same one as in the settings; off means nothing
  is offered and nothing is downloaded) and a card for each model that can be downloaded: handwriting to text, formulas and
  the maths check, the assistant. A model is ticked when a tool that needs it is on; the assistant is never ticked for you
  (it is 0.6 to 2.3 GB). Pressing *Next* starts the downloads; the steps that follow show how far they are and say that
  the intro can be finished while they run on in the background.
- **Language, colour and pen** (`intro_look.dart`): the language, the accent colour, what a finger does, and a box to try
  the pen in, which says whether it found a pen, a finger or a mouse.
- **Where your notes live**: the notes stay on the device; a button opens the syncing settings (only when syncing is there).

**First steps for your use.** After the intro, the notes page offers once a card for the first use you chose: an example note, made for that use and
safe to change or delete, and three short steps that make you do its key thing once (everyday: write a line, make it a favourite, find it
again; mathematics: write a sum, let the checker mark it, ask for a result with `=`; chemistry, biology and medicine, philosophy, history and
literature, languages, and law, business and economics: write a line, turn it into a card, review it; computer science: a list of parts,
a diagram of it, a card; art and design: pick a brush, put a drawing on a layer, export a picture; working with others: write, share, see the
history). A step that reads handwriting shows the *needs a model* card with a *Download* button when the model is missing. The card can be
skipped. *Settings > General > Help > First steps for your use* lists the first steps of every use (the ones you chose first) to do again or
for the first time. `lib/templates/first_win.dart`, `lib/screens/first_win_screen.dart`.

The last step offers a note that shows the tools you have on (`lib/templates/welcome_note.dart`), to write on and delete. Page one is a written document (Markdown: table of contents, the checked working, a truth table, a footnote); the diagrams (mind map, automaton, tree, graph) are on the notebook page after it.

- **Tools** (`lib/features/feature.dart`): twenty-six tools can be switched on or off, in groups: writing and drawing
  (highlighter, shapes, lasso, straight lines, pictures, theme images, tables), creative tools (more brushes, symmetry
  drawing, the line stabiliser, layers, picture editing, guides and rulers; the intro's "art and design" switches them on), maths (calculate and solve, plots,
  handwritten formulas), reading (PDF, look things up), assistant (handwriting to text, assistant, flashcards) and
  organising (calendar and tasks, automations, history, working together, note files). The pen, the eraser, text boxes,
  the written document, folders, the dashboard and the settings are always there. *Settings → Tools* has the presets
  (*Show everything*, *Only the basics*, and a chip for each use, which adds that use's tools to the basics) and a switch
  for every tool. A tool that is off is out of the menus, buttons and bars (the calendar and the automations out of the
  menu on the left); nothing is deleted, and notes that use it stay as they are. Flashcards need the assistant. What is
  chosen is kept in the settings (`features_enabled`, `features_areas`). The history keeps making its safety-net versions
  (before something from elsewhere changes a note) even with its tool off, and an open sharing keeps working: only the
  way in is hidden.
- **You** (`lib/profile/user_profile.dart`): the name (the one the live settings always had) and an id made the first
  time the app starts (16 random hex digits, kept). The id is not a secret or a login: it tells two people who call
  themselves "Ben" apart. It goes with the name in live sessions (the host sees it on a request to join, and the list of who is
  there shows "Ben (#2222)" and "Ben (#3333)" when two have one name) and on everything a person adds to a note: the
  author of a thing is stored as `<id>:<name>` (`packages/notation_content/lib/models/authorship.dart`; older ones are just a name), so the history
  tells people apart even when they have the same name.

**Opening a note from the cloud folder.** A note opens from what is on the device at once; then, in the background, one small file per
other device (its manifest) is read, and if one of them has a newer copy of that note it is taken in and the note reloads ("Updated:
a newer copy of this note came from the cloud"). That is only done if the person has not started changing the note by then and no live
session is on (`FolderSync.pullNote`; an open note is otherwise left alone by a sync).

## Page size, margins and code

- **Page size.** A page has the size of its paper (`PageFormat.widthUnits`): an A4 sheet is 800 units across, so A5 is narrower, A3 and
  a page on its side wider, and the height follows. (Before, every size was 800 wide and only the height differed, and A3, A4, A5 and B5
  have almost the same shape, so changing the size looked like it did nothing.) The pages of an imported PDF are still fitted to 800.
  The previews and the history use the same width.
- **Infinite canvas.** "Infinite canvas" in *New note from a template* makes a note that is one surface without edges instead of pages
  (`PageFormat.infinite`, so the note keeps it in the database, the `.notation` file and a live session like any other page setup; an
  older version of the app opens such a note as an A4 page). Pen, shapes, lasso, text boxes, pictures, tables, undo, find and live
  work are the ones of a page, because everything is on page 0 of the note: the surface is 100,000 units square (some hundred A4
  sheets each way) and a new canvas starts in the middle of it. It is seen through a window (`editor_canvas.dart`) that a finger drags
  (also the pen, while the tool is not the pen), the wheel moves (Shift: sideways), two fingers on a trackpad move, the middle mouse
  button drags, and a pinch or Ctrl and the wheel zoom (5% to 800%; the button beside the zoom lock shows everything on the canvas).
  Two fingers (or a trackpad's turn) also **turn the view** about where they are, Ctrl+[ and Ctrl+] turn it in steps of 15 degrees and
  Ctrl+Shift+[ puts it straight; it settles on straight or a quarter turn within 4 degrees (`settledTurn`), the angle shows beside the
  zoom and a tap on it puts the canvas straight, and the zoom lock stops it. Only the view turns (`_viewTurn`, about the middle of
  the window, not saved): every point from the screen goes through `_areaToCanvas`, so the pen, panning, zoom and dragging follow it.
  Only the part of the ruling that is on the screen is drawn (`CanvasBackgroundPainter`). There are no page size, margins, written
  document, banner or page scrollbar, a canvas cannot be turned into a notebook or get a PDF, and **it cannot be exported as a PDF**
  (the pages of a PDF have a fixed size, the canvas has none to cut it into). A card's picture and a version in the history show
  the part that has something on it (`canvasWindow`).
- **Canvas board.** "New board" (dashboard menu, the folder bar, and "Board" in *New note from a template*) makes an infinite canvas whose
  items are **note cards** and the connectors between them (`PageFormat.board`, which `isInfinite` too, so the canvas code is the one
  above; an older version of the app opens a board as an A4 page). "Add a note card" in the Insert tools asks for a note (the picker of
  the split view) and puts a card in view. A card is **not a new element kind**: it is a text box whose whole text is one note link,
  `[title](note:id)` (`lib/models/note_card.dart`). So it is moved, resized, grouped, put on layers, saved, synced (`box:` elements),
  merged (`NoteDelta`), written to `.notation` and linked by the connector tool like any text box, no schema change, and
  `LinkRepository.linksTo` finds it, so a note on a board lists the board among its backlinks. On a board such a box is drawn as a card
  (`board_card.dart`, `editor_board.dart` hooks into `_floatingTextBoxBody`): the note's title **read live** (`BoardController`, which
  listens to `NoteRepository.changes`; the title in the link is only the one from when the card was made and is not shown), a few words
  of the note, and its folder's name and colour (a hue from the folder id). A double tap or double click, or Enter on a selected card,
  opens the note through `onOpenNote` (the same path as a link in a text box). A card of a deleted note says "Note deleted" and has a
  "Remove the card" button. A connector's label is the line's own text (*Text on a line*). Exports: pictures and SVG draw the cards
  (title, preview, folder) and the connectors; **PDF is not offered for any canvas**. Markdown (`noteToMarkdown(cardTitles:)`) lists the
  cards as `- [[Title]]` (title as it is now; `(deleted note)` for a gone one) and the connectors under "Connections" as
  `- [[A]] -> [[B]]: label`. Not done: dragging a note from the folder list onto a board (the picker is the way to add cards).
- **Margins in document mode.** The left and right margins have the ruler above the page; the top and bottom margins have the same
  ruler down the side of the first page (`VerticalMarginRuler`): same ticks, same lighter text area, same handles. It is as high on the
  screen as the page is and starts where the page starts, so it follows the page's zoom and scroll, and a drag moves the margin by what the
  pen moved on the page.
- **Code.** A block between fences (three or more backticks or tildes, the language after the opening one, further words after it
  are ignored; `{.python}` and names like `shell`, `tsx`, `latex` work) is coloured in the preview *and* in the raw text while it is
  typed, in a fixed-width font (`codeBlockSpans`, `RichInlineTextController`). A closing fence of another length than the opening one
  (five backticks to open, four to close) still closes the block. A block with no language is coloured when it is clearly code
  (brackets, semicolons, equal signs, and one of the common languages reads it well: `detectLanguage`); text stays plain. Naming the
  language is more reliable.
- **Export of the document.** The document menu saves the **written document only** (not canvas drawings, text boxes or PDF pages) as a PDF cut into pages, a Word document, a web page, Markdown, plain
  text or **LaTeX** (`lib/markdown/latex_export.dart`): an `article` with sections, lists, task boxes, quotes, tables, code (`listings`), formulas as they are
  written, footnotes, links, citations as they read in the text with the list of sources at the end, the header and footer of the document, and a title. Word writes formulas as plain italic LaTeX rather than Word equations, and HTML writes raw LaTeX without a math renderer. Pictures come
  as `figures/1.png` ...: a ZIP of the `.tex` and `figures/` when there are any, else the plain file. Packages that not every TeX has (`ulem`, `adjustbox`, `enumitem`,
  `lastpage`, `listings`) are only asked for when the document needs them. Not carried over: the fonts and sizes picked for words (the class decides), named styles, paragraph indent and spacing.

## Note history

The clock button in the editor's top bar opens the history of the note beside it (`lib/history/note_history.dart`,
`lib/screens/history_panel.dart`), in a panel that can be made wider by dragging its edge, like the web pages (on a
narrow screen it is a page of its own). It has two tabs:

- **Automatic**: versions the app makes. While a note is changed, at most one every 10 minutes (10 seconds after
  the last save, so not in the middle of a stroke of changes); when the note is left; and always just before
  something from elsewhere changes it: changes of a guest taken in from the inbox, the owner's newer copy, joining a
  live session with a note you have, restoring a version. A version is only made if the note differs from the newest
  one. They are thinned out as they get older: all of the last day, one an hour for a week, one a day for a month (at
  most 300 per note).
- **Saved by you**: *Save this version* keeps the note as it is, with a name, until you delete it. An automatic
  version can be kept the same way (*Keep...*).

A version opens in the panel as a read-only view of its pages. *Compare with* shows what differs from *the note now*
or *the version before* (`lib/history/version_diff.dart`): what did not change is faded; drawings that were added are
drawn in green, removed ones in red, and a changed one both ways (red as it was, green as it is); text boxes,
pictures and highlights that changed are framed (green, red, orange). Above it are the counts, and the note's fields
that changed (title, page setup, written document). *Restore* makes the note what it was, after keeping the note as it is now as a
version, so a restore can be undone. In a live session the others get the restore like any other change.

A note locked with a passcode gets no version by itself: those you make in the panel are kept only while it is open (an encrypted note has none).

**Who added what.** Every stroke, text box, picture and highlight carries the name of the person who made it (the
name in the live settings, `packages/notation_content/lib/models/authorship.dart`; nothing if there is none, as for everything from before). It is
kept in all three places a note lives: in the database (an `author` column on `strokes`, `text_boxes`, `highlights` and
`images`, added by the step from schema 16 to 17), in the note file (`author` on boxes, pictures and highlights; the
strokes have `authors`, the names, and `by`, stroke id to number of its name, in the manifest) and in live sessions
and offline changes (the data of every change has it, so it arrives with the thing and stays the creator's when someone
else changes it). Versions are note files, so they have it too. The history shows it: *Compare with* counts what was
added, removed and changed per person ("Added since: 3 (Ben 2, Anna 1)"), and *Who added what* draws each person's
strokes in their colour and frames their boxes, pictures and highlights in it, with a legend.

**What the counts mean.** *Added*, *Removed* and *Changed* count things (a drawing is one stroke, so a word is several), with
what they are in brackets ("Added since: 3 [3 drawings]") and per person. A thing that moved to another page is one change,
not one removed and one added (both pages still mark it). The written document is counted by line ("Written text: 2 lines new,
1 line gone"), by the longest run of lines in the same order.

**Branches.** Above the lists is a branch selector (`NoteHistory.branches`). A note starts on `main`. *New branch from the note now*
(or *Branch from this version* in a version's menu) makes a branch and puts the note on it: the versions made from then on belong to
it, and the note as it was is kept first on the branch it leaves. *Switch the note to...* keeps the note as it is and makes it what the
other branch is at. A branch can be deleted with its versions, except the main one, the one the note is on, or one another began from.

**The versions are a graph** (schema 86). Each version names the one it was made from (two for a merge) and has a commit hash over
those, its content, author, time and reason (`packages/notation_content/lib/history/commit_graph.dart`). Where the branches are, what
they began from, what tags and stashes name, and what two branches last had in common are never thinned out; deleting a version
joins what was made from it to what it was made from. Versions from before the graph are linked by branch and time when the database
is upgraded, and their hashes are worked out after start-up.

**Merging, cherry-picking and reverting** are one three-way merge (`history/three_way.dart`): what the other side changed since the
common version is put into the note; what only the note changed stays. It follows pages that were put in or taken out, merges the
written document line by line, and brings the layer or comment text that a picked thing needs. Where both changed the same thing it
is a conflict: the note's stays unless you choose theirs or both. A merge is a version of its own, so a branch can be merged again.

**The pages of a PDF** are merged with the rest (`history/pdf_page_merge.dart`): pages added, taken out, moved or edited on either
side. A page is known by what is on it (its text and how it looks) and the things on it, never by its number, and a page that cannot
be told for sure to be another's counts as a new one, so ink never moves to a page it was not on. A page one side took out stays if
the other side drew on it or edited it. Where both changed the order, or the same page differently, you are asked. No PDF is
rewritten for it: the note gets a table of pages of the files both sides have, so it can end up holding two copies of a PDF.
Restoring a version and switching branches bring that version's pages with it. It cannot be done between a state with a PDF and one
without, or during a live session, and a rebase over changed pages is refused (merge instead).

**With the advanced settings shown:**

- *Merge* opens a **review** of what will happen, before and after on the pages. Untick what to leave (handwriting is offered by word
  or line), and settle conflicts: nothing is chosen for you, and *Apply* waits until each is. Taking only a part does not count as merged: the rest is offered again.
- A version's menu has **Cherry-pick changes...** (put just what that version changed into the note) and **Revert changes...** (take
  it back out, keeping what came after), both through the same review. In the graph a version can also be dragged to cherry-pick it:
  onto the version the note is at, or onto the strip that shows while dragging (a folded run of versions is picked as a whole).
- A version's preview compares it with the note now, with the version before or with **any other version**, marked on the pages or
  **side by side**, scrolled together.
- A **Graph** tab draws the lines of work, with branches and tags named. Runs of automatic versions are one node, which can be opened
  or combined into one. Versions can be tagged.
- **Set changes aside** (a stash) keeps what changed since the last version you saved, puts the note back to that version, and offers
  the changes again when you want them.

History goes with your notes when your own devices sync directly with each other: versions, branches, tags and set-aside changes, and which branch a note is on. Where two devices went on separately, the other's line is added as a branch named after it; nothing is replaced. It also goes through your cloud folder when your devices sync that way, always sealed with your sync key, even if you chose to keep the notes there readable; it takes space in your cloud storage, and it is removed from the folder when you lock the note. Folders you share with other people carry none. Library backups include it (so a backup also holds what you have since erased, and restoring one brings the versions back beside what is there). It is never sent when a note is shared with someone else. The history of a locked note never leaves the device. When you save a note that has earlier versions as a file (with advanced features on), you are asked whether to include them; without them is the first choice. The same is asked when you make a link to a copy of a note, and the link keeps your answer. A copy given away without its history also leaves out readings of erased handwriting and AI texts made from an earlier version (those you wrote or saved yourself stay). Live sessions and sharing with people send the note without its history.

A branch can also be rebased onto another (from the graph, with advanced features on): the note takes the other branch's content with this branch's saved and tagged versions, and its newest, put on top again. If both changed the same things nothing is done, and where the branch was is kept under a tag.

## The trash, previews and PDF notes

Deleting a note puts it in the **Trash** (left bar); it stays there 30 days and can be restored or deleted for good. The cards of
the dashboard and the list of the folders show the first page of each note faintly over its theme image; the little pictures are
drawn once and kept (`previews/` in the app folder), a new one when the note changed. The button with the PDF symbol next to
"New Note" makes a note around a PDF you pick.

**Cards go with their note.** While a note is in the trash its flashcards, answers and quizzes stay, so a restored note is as it was. When
a note is deleted for good (by hand, or after the 30 days) the flashcards made from it, your answers to them, the pictures nothing else
shows and the saved quizzes that are only about that note are deleted with it, on your other devices too (`CardSync` tombstones). Cards of
other sources (Anki decks, decks written by hand, the graph) are kept.

## Asking all your notes

The "Assistant" page in the left menu ("Ask your notes", it takes the whole page; it is gone while the AI is off) answers questions from every note. The passages of all notes are compared with the question by
their words and by their meaning, the notes with the best ones are chosen, and their passages are given to the assistant; the answer names the notes and pages
(tap to open). Without the sentence model the words alone find the passages, and words of another language are not matched. `lib/ai/note_knowledge.dart`.

The search of the assistant's tools and of extensions (`notes.search`) without the model, or without the passages, goes by the words: small words do not
count, notes with all the other words come first and then those with some of them, a word that few notes have counting more.

- **Large libraries.** Of each passage only its words as numbers and a small form of its vector are held in memory; the text is read for the passages a
  question comes to. There is a bound, the newest notes first: past 100,000 passages (40,000 in a browser and on phones and tablets) older ones are found by their words only, and
  past 400,000 (150,000) they are left out.
- **Every note takes part in every question** (up to those bounds). Vectors are made in the background only (`note_chunks`; of a changed note only the passages that changed). A note
  the model has not read yet, or not as it is now, is found by its words, and the line under the answer says how many notes that were.
- **Passages** (`lib/ai/search_passages.dart`): the handwriting of a page together in reading order (in pieces of about 320 characters), its text boxes together, the written document on its real page,
  the PDF by page, the title with the name of the PDF. The model reads each with the title of the note and the heading it is under. `chunksOfNote` is another cut of the
  same text that must not change: summaries and facts are kept with its hash.
- **Words** (`lib/ai/rank_terms.dart`): endings and accents do not matter, short names and numbers do ("OS", "lecture 7"), a rare word counts for more than a common
  one, and the folders and tags of a note count like its title.

### Sources, in both directions

**From an answer to the note.** A cited passage of handwriting outlines the writing where it lies for two seconds (also in another note); other text is
lit up by the find. A long press on the citation, or the button beside it, shows *What the AI read*: the writing beside its reading, with *Edit*
(the same correction as in the margin). Words selected in an answer have the actions every selection has.

**What it looks in.** Chips under the panel's tabs name the sources: *This note*, other notes, courses, folders or *All notes*, each switched on or
off, `+` adds one. The choice is kept with the conversation and limits what the provider is sent; a locked note never contributes. With only
*This note* on, the note's assistant works as before (its tools may still search the other notes); with anything else it is the assistant of the
notes. An earlier answer that drew on a source that is off now is not given along. A course has *Ask this course*. (`lib/ai/chat_scope.dart`)

While the sources are a choice (not *This note* alone and not *All notes*), the assistant's tools read, list and file only the chosen notes and
those it makes. Tools that could name other notes are not offered then: the lists of tasks, reminders, calendar events and study plans (their
titles carry note titles), and the tools of extensions (which run code of their own and may have kept text of any note). Adding a task, an event or
a reminder still works. (`lib/ai/scoped_api.dart`: the one place that decides; a new call is refused until it is written down there.)

**Made from several sources.** In the *Made* tab, with other sources chosen, a summary or a study guide can be made from them. It is kept with the
course when the sources are one course, else with the open note, and lists the notes it drew on. A kept answer of the assistant that drew on
another note is kept the same way.

Such an item may say what is in any of its notes, so it is locked with any of them: locking a source, or the note it is kept with, takes it into
that note's encrypted block and out of the database. It comes back once none of its notes is locked and put away; with several locked, all have to
be opened. Taking the lock off the note that holds it while another of its notes is still locked would delete it, so the app asks first and
cancels unless told otherwise; opening the other note first keeps it. A lock taken off on another device asks nobody: where only the block
here has such an item, the block is kept as a locked note of its own, and opening it brings the item back. Deleting the note that holds it
for good deletes it. It travels by device
sync and backup (not in a single note's file), and is deleted when the note it is kept with is deleted for good. A device that had it
before a lock reached it by sync puts it away, with the note's cards and quizzes, as described below. (`learning_items` groups `mc:<folder>` and
`mn:<note>`, `lib/data/locked_study.dart`)

**What other places say of a locked note.** A question and answer of the assistant that drew on a note (in another note's conversation, a course's
or the one about all notes) are taken out of the conversation when that note is put away: a line says that something is hidden, without naming
the note, and they are not given to the AI as history. They come back in their place when the note is open, also when the conversation has grown
since; an answer that drew on several locked notes needs all of them open. Text the person added to another note stays (the record of where it
came from loses the page, strokes and words of the locked one). Conversations stay on their device and the note's block travels, so these are not
put in the block: they are kept in the settings, encrypted with a key of this device that is in the system's keystore (`lib/data/hidden_text.dart`).
The same is done with cards, quizzes and made items where there is no key of the note to write its block with: a lock that comes from another
device, or what an earlier version left in the open (at the next start). This is protected by the keystore, not by the passphrase. Without a
keystore nothing is moved. A backup restored on another device cannot bring hidden messages back. Deleting the locked note for good leaves them
hidden, and the line then says they cannot be shown. Not found: an answer that says something of the note without having been recorded as drawing on it (a follow-up such as "make that
shorter", a conversation kept by an early version without that record), and what a published or shared deck has already given to others.

**From the note to what was made.** Kept answers, summaries, study guides, cards and quiz questions write down where they rest (`cited_places`: note,
page, stroke ids). The margin's **Used in** mark beside that place lists them and opens one. These rows are part of the made item: they are in note
files (for what a note file holds), decks, backups and device sync, are removed with it, and are purged with a locked note. (`lib/data/cited_places_repository.dart`,
`lib/ai/cite_places.dart`, `lib/margin/margin_used.dart`)

## The assistant as an agent

Ask the assistant to change or make something and it works on the open note (a lock button under the question field limits it to answering). It can format it (headings, lists, bold, colours, alignment...), replace and add text, change the title,
add tasks, use the clipboard. It uses the same API as the extensions (`note.format`, `note.replaceText`, ... see `docs/extensions.md`). What you asked for in the open note is done at once, listed under the answer, and is a step of the
note's undo; new flashcards and a new note are made at once too. Everything else (the trash, other notes, folders, tags, tasks, reminders, calendar, extension tools) it asks about
first (*Allow*, *Allow for this chat*, *Don't allow*), several things of one kind on one card. It can also look at how text is formatted (fonts, sizes, colours: `note.inspect`) and copy the formatting of one passage onto another (`like`), put the exam of a study plan on another day and plan its sessions again, add text after or before a line, write into another note than the open one (it asks each time unless allowed for the chat, and a version of that note is kept before and after), search and read your other notes, create notes in a folder, and tag and file the open one, add, delete and move its pages, look at, change and tick off your tasks, set reminders, make flashcards, read the calendar and add events, keep folders and the trash in order, and place text boxes, move pictures, draw shapes and set up the paper. `lib/ai/note_agent.dart`, `lib/extensions/note_format.dart`.

## Whole jobs: several things made at once

An empty chat offers ready-made jobs: *Prepare for an exam* (with an exam in a study plan ahead), *Catch up on a lecture*, *Turn this note into a study set* and *Weekly review*. They need an AI service that can use tools and takes a lot of text, and are not shown with the tutor on or while the chat only answers. Before one starts you see its steps (untick what you do not want), the notes it is made from (*Change*), where their text goes and how many locked notes are left out. Nothing is sent before *Start*.

The conversation then holds a checklist that follows the job: open or start what was made, try a failed step again, stop, go on, or take it all back with *Undo all* (what you have used since stays, and it says so). Study sessions are only proposed; they reach your calendar when you approve them. A job goes on when you leave the note, and a line at the bottom says when it is done. After the app is closed it waits until you tap *Go on*. (`lib/jobs/`, `lib/screens/job_start.dart`, `job_card.dart`, `job_notice.dart`)

## Web, for one question

Beside the Tutor switch, **Web** lets the next question be looked up (with an AI service that can use tools and takes a lot of text). It is off by default and switches itself off when the question is sent. When the assistant wants to search, a card shows the search words and where they go; you can change them, and nothing is sent until you tap **Search** (or press Enter in that field). **Search freely for this question** lets the assistant pick the later words itself, up to five searches in all, for that one answer. While it reads, the pages are listed; only pages from the list are opened. The answer keeps *From your notes* and *From the web* apart, each web source with its server and *Open page*, which shows where it leads first. The line above the answer keeps the exact words of every search. Once web pages were read, every change is asked about, one at a time, until you start a new conversation. A conversation that has read other text somebody else may have written (an imported PDF or file, a shared note or live session, a page saved from the web, a calendar event) still changes the open note when you ask it to, where Undo takes it back, and still makes new notes and study material; before anything further (deleting a page, other notes, folders and tags, tasks, calendar, reminders, the clipboard, extension tools, jobs) it asks each time, and the card says why. Pictures in answers are never loaded from the web.

*Settings → AI and models → Web search*: your AI service (OpenRouter, OpenAI, ollama.com and Groq can search), else Wikipedia; or Wikipedia only; and whether the button is offered at all. (`lib/web_search/`, `lib/screens/web_view.dart`, `web_settings.dart`)

## An AI agent on your computer can use your notes

On Linux, macOS and Windows, *Settings > Extensions > Connect an AI agent* lets a program such as Claude Code find, read and write your notes, folders, tags and tasks
through the Model Context Protocol. It is off until you turn it on, listens on this computer only and needs a token you give the agent; locked notes are never available to it,
it cannot delete anything for good, and every change to a note keeps a version before and after. A note that is open is changed through its editor. *Read only* keeps it from writing.
Extensions (with *read all notes*) and agents over MCP can also look, read only, at your handwriting as it was read, with your corrections
marked; at which text the assistant or a program wrote and from which notes; and at what was made from a note. Nothing comes from a locked
note, and a locked note, or one somebody shared with you, is not named as a source. `lib/ai/provenance.dart`.
`docs/mcp.md`, `lib/mcp/`.

## What the AI makes of a note is kept

The assistant of a note (the sparkle button; there is no second AI button) has two tabs, *Chat* and *Made*. *Made* lists what the AI can make of the note: summary, presentation (view it, export it as a PDF), study guide,
quiz, and action items (add them to the calendar). Each is made once, kept in the database (`note_ai`) **and in the note file**
(`ai` in `manifest.json`), and shown from then on; the list says when the note has changed since and offers to make it again.
The flashcards of the assistant are kept the same way, and are started from *Made* too.

All of it except the quiz can also be **written and changed by hand** (Markdown with `$formulas$`, with a preview): *Write my own* where
nothing was made yet, *Edit* on what is there, also on the answers you kept. No model is needed. Making a text again over one you wrote
or changed asks first. Such an edit counts as an edit of the note, so sync carries it. A quiz is opened in the quiz runner and saved with
your other quizzes (see *Courses, practice exams and study plans* below), where its questions can be changed; the text kept with the note
stays as the AI wrote it.

What was made also stays open **beside the page** under the *Made* tab of the assistant (it is one panel, so the chat is a click away): read the
summary or the study guide there, copy it, open slides and quizzes, or make what is not made yet. *Add to the note* (under an
assistant answer, in the sheet, and in the panel) asks where the text goes: **at the end of the written document** (under the name of
what it is, as a heading), **on a page of its own** (after a `\pagebreak`, so that exports keep it on its own page), or as a text box on
the page as before. For an assistant answer there is a fourth choice, **keep with the note, apart from its pages**: it is not put on a
page or in the written document at all, but kept in the same store as the summaries (so it goes with the note and its file) and shows
in the panel, where it can be read, copied, put in the note later or removed. A note without a written document (a PDF, a canvas) takes
the other choices as a text box. `lib/screens/add_to_note.dart`,
`lib/screens/generated_panel.dart`.

## AI text keeps where it came from

Text put into a note by *Add to the note* (the written document, a text box, a page of its own), by the agent or by a program over MCP keeps a
span that names a record of what it was made from. The span stays through editing, splitting and joining blocks, undo, cut, copy and paste
within the note, saving, history, live sessions, sync and note files; what is typed before or after it is the person's. Small fixes of the
agent (a word, a typo) are not marked.

The margin shows an **AI** mark beside it (margin menu and Settings → *The margin* turn it off). It names the sources, and the small numbers
in the text lead to the cited place. When a cited place has changed, the mark says *Out of date* and offers *Make again*, which replaces only
that stretch, as one step to take back, and asks first if the person had changed it. *Make it mine* takes the mark off (undo puts it back);
it is offered in particular when more than half of the text was changed. Whether a place changed is looked at when
the note is opened, and some seconds after a note it drew on was saved, once nothing is being written.

**Exports** print nothing of this. The export sheet of a note with such text has *Say in footnotes what the assistant made* (off unless
chosen): PDF, Word, web page, Markdown, LaTeX, plain text and publishing then carry footnotes. Pictures, SVG and layered files cannot. A locked
note, or a note somebody else shared, is never named. Locking a note also takes what other records kept of its places.

**Limits.** A live session carries the span but not the record, so a guest sees the mark without sources. A version of the app from before this
keeps the text, and drops the span when it saves or imports the note; its links in the text do nothing. An infinite canvas has no margin.
Copying only a part that runs across the edge of a span does not mark the copy. (`lib/ai/origin.dart`, `lib/editor/origin_spans.dart`,
`lib/margin/margin_ai.dart`, `lib/screens/editor_origin.dart`)

## Calendar: events, tasks on a calendar, kept events

* **New event** (calendar bar) writes an event to a calendar of the server (CalDAV) or of the phone, if it allows writing.
* **Tasks on a calendar** puts the tasks with a day on a calendar as all-day events - by default the ones made by automations or
  found in a note - and takes them away again when the task is done or deleted (`task_events`, `lib/sync/task_calendar_mirror.dart`).
* **The app's own calendars** (`local_calendars`, `local_events`): calendars and events that need no server and no phone calendar. An event has a place, a link, notes, reminders, people and a repeat; *Calendar* in the
  event's dialog moves it to another calendar. The calendar view shows them next to the others and the reminders go off like those of other events. `lib/data/event_repository.dart`, `lib/sync/local_events.dart`, `lib/screens/event_dialogs.dart`.
* The events of the server are kept in the database (`event_cache`): the calendar shows them at once, asks the server again when it
  is opened, and shows what was kept when the server cannot be reached.
* **Timetable layer**: the weekly slots of the courses (see *Class timetable* under *Courses, practice exams and study plans*) are shown in the calendar view as a read-only layer called *Timetable*, with a switch (*Hide the timetable* / *Show the timetable*) that is a setting of this device. The layer writes nothing to a calendar; *Add to my calendar* in the timetable does, as repeating events.
* **Deadlines layer**: every graded part of a course that has a date and no grade yet is shown as *Course · part*, read-only, with its own
  switch (a setting of this device). Tapping one says how much it counts, opens the course and, for an exam, makes or opens its study plan. A part that is already on the calendar
  as a task or an event of the same name on that day is not shown a second time; practice exams are results, not deadlines.
  `lib/review/deadlines.dart`, `lib/screens/deadline_sheet.dart`.
* **Due next** (dashboard): the next four deadlines of all courses with the days left. A part that is past and has no grade stays for two
  weeks (at most two of them). Nothing is shown when there are no deadlines. `lib/screens/due_next.dart`.

## The graph

The **Graph** tab shows the concepts or the facts in your notes (or the notes themselves) as a graph with topics. It is only made when you press
"Generate graph", or made blank and filled by hand. The facts are written by the AI provider that is chosen (on the device or a service; the graph screen says which and has the
switch) with the extraction prompt of OpenKnowledgeBase: abstract definitions, mechanisms, causes, rules and categories, each
a standalone sentence, never a piece of a slide. Without a model there are no facts. The design, and what was changed from
OpenKnowledgeBase, is in [docs/graph-architecture.md](graph-architecture.md).

**Concepts.** A graph of concepts has one node for each thing your notes speak of, with its definition, the places that mention it and
lines such as *is a*, *part of*, *requires* or *causes*. **An AI model reads these out of your notes, and they can be wrong**: each comes
with the words of the note it was taken from, so check it there. Nobody has measured yet how often they are right. With it you can:

* open a concept to read what your notes say of it, and go to the note and page;
* ask **What do I need first?** and get what it rests on, in order, coloured by what you already know;
* take out a link that is wrong (it stays out when the graph is made again), or merge two concepts that are one;
* make flashcards and a quiz from a topic, or ask the assistant, which can also look up how two concepts are connected.

**Questions that connect several notes.** Once you have a graph of concepts, asking the assistant how things are connected also takes it to the
notes that the graph links to them. It is on at first; *Settings > AI and models > Let the assistant follow connections between concepts*
switches it off. Other questions, and the search of your notes, are answered as without it.

**Finding your way.** A big graph opens as one bubble per topic. Tap a node to see only what is around it. Only the strongest lines of
likeness are drawn unless you ask for all.

**Keeping it current.** When notes changed, a line over the graph says how many and offers **Update**; before anything is sent to an AI
model you are asked, with about how many requests it takes when that is known. If you like, switch on in the settings that changed notes are read in the background
(off at first, a daily limit, on a phone only while charging).

**Editing by hand.** The pencil on a graph starts editing: add, rename and delete nodes, join and unjoin them, merge two into one, move a
node to another topic or drag it elsewhere, and add, rename, merge and delete topics, with undo and redo. *New blank graph* (in the graph
view, the graph library and the Learning hub's *Maps* tab) starts an empty one to fill yourself. All of this works without a model and
with the AI switched off. The edits are kept apart from the graph that was made and survive *Generate again*; one whose node or topic is
no longer there (a rewritten note, another model) is not lost but listed as *N edits no longer fit*, to attach elsewhere, keep as a node
of your own or discard. The notes and their facts are never changed.

**Back to the notes.** A chosen topic (in the list of topics, or its node) lists the places it cites: the note, the page and the facts from
there. *Show in note* (there and on a single fact) opens the note and outlines the handwriting that says it for two seconds. The facts are
in the model's own words, so the writing is picked by the words they share with what was read from it (from that page to the next one that has facts of the note);
where no handwriting shares enough, as with typed text and PDFs, the note just opens at the page. In a graph of notes the places are the
notes themselves. (`citedSpotsOf`, `inkSaying`)

## Selecting several notes

On the dashboard and in the folders, the checklist button (or *Select* in the menu of a note, a long press in the folders, a
Ctrl/Cmd click) starts selecting. Tap notes to add or remove them; the bar at the top stars, moves or throws away all of them
at once, and in the folders a selected note that is dragged onto a folder takes the other selected notes along.

## Speech

* **Writing down speech** (Whisper, MIT and Apache-2.0 licences, on the device): "Record a meeting" on the dashboard makes a note of what was said;
  the microphone button in a note dictates into it. The text appears while you speak. The model (about 136 MB, or 64 MB for the
  faster one) is downloaded on request in the Settings. The encoder is kept in full precision: the 8-bit one makes the small model
  write nonsense. `lib/speech/`; checked against the reference implementation (`test/whisper_audio_test.dart`) and run with the real model
  (`integration_test/whisper_onnx_test.dart`).
* **Answering aloud**: the tutor's written questions and the written questions of a quiz have a microphone (*Answer aloud*). What was said
  is written down on the device and put into the answer field, where you correct it before it is marked. Typing always works. A recording
  of a note that is running is not disturbed: stop it first. `lib/screens/speak_answer.dart`.
* **Reading a note aloud** uses the voices of the system (`flutter_tts`; on Linux `spd-say` or `espeak-ng`).

## Reminders and notifications

*Reminders* (the bell on the dashboard) lists what will tell you something and when. A reminder is a note to come back to
(*Remind me...* in the menu of a note, or the bell in the note's top bar), a text of your own, or the due date of a task. Quick choices
(in an hour, this evening, tomorrow morning, next week) or a date and time of your own, and it can repeat every day, week, month or year
(a 31st in a short month comes on the last day, and one short month does not move the later ones). Tasks with a due date are announced on
that day at a time you choose (9:00 to begin with), and the reminder follows the task when its date changes, and goes when it is done.
Tapping a notification opens the note, or the calendar for a task.

* Android, iOS and macOS are given the coming reminders (the next 30 days, up to 56) to show by themselves, also when the app is closed
  (`flutter_local_notifications`, inexact alarms: a few minutes either way, no special permission). On Linux and Windows the system cannot
  be asked to do that, so the app shows them while it runs; one missed while it was closed is shown once when it starts again.
* The permission is asked for when you first set a reminder up, not at the start. *Reminders* says when notifications are off.
* `lib/reminders/` (the model with its recurrence, the service with the timer, the sink that is replaced in tests), `lib/data/reminder_repository.dart`.

## Backlinks, contents and bookmarks

The *Outline* button in a note's top bar opens three lists. **Contents**: the headings (`#`, `##`...) written in the document and in the text
boxes, in page order, and the outline of an imported PDF. **Bookmarks**: mark the page in view, name it, jump to it; the marks stay on
their pages when pages are added, moved or deleted (and come back with Undo). So does what you study from the
pages: cards, quiz questions, what you have shown you know, and the parts of a study plan follow their page; while a page is deleted, what
was known of it counts for the note as a whole.

**Corrected slides.** *Replace the slides...* (in the Pages menu, or *Replace ...* in the menu of a note with several PDFs) puts a new PDF or
PowerPoint file in the place of an old one: you see which slide is which and can change it, and your writing, highlights, bookmarks and study
data move with their slide, as one step to undo. An old slide with something of yours on it that the new file lacks stays in the note with the
bookmark “old slide”; a study plan is not changed by this, so read the note again in the plan to take in new slides.

**Links**: the notes that link here (the `@` mentions) with
the words around the link and the page, and the notes that only write this note's title without a link. Locked notes, and notes in the
trash, are not read. `lib/outline/`, `lib/data/bookmark_repository.dart`, `lib/data/link_repository.dart`.

## Embedding notes and linking to blocks

In the written document, a line that is only `![[Note]]` shows a live, read-only view of that note (`![[Note#Heading]]`: the section under
that heading, up to the next heading as high or higher; `![[Note#^id]]`: one block). It follows the source note when that changes, a tap opens
the source, a note that is not there shows a quiet "Note not found", and a note is never shown inside itself (A embeds B embeds A stops at the
second A) or more than three levels deep. A note of fixed pages is shown as a card with its title and the picture of its first page. A block
is a paragraph or list item that ends with an anchor ` ^abc123` (shown faint); *Copy link to block* in the text menu gives the block an
anchor when it has none and copies `[Title](note:ID#^abc123)` (by id, so it still works after a rename, and the title stays visible), which jumps to the block when tapped, also in a note that is already open (`[[Note#^abc123]]`, `[[Note]]`, `[[Note#Heading]]` and
`[[Note|text]]` are links too). The Obsidian import keeps embeds, anchors and block links. Embeds and these links count as backlinks.
Markdown export keeps the `![[...]]` text; the PDF, Word and HTML exports write it as it is, they do not put the embedded text inline.
`lib/markdown/note_embeds.dart`, `lib/markdown/note_embed_view.dart`, `lib/data/link_repository.dart`.

## Tags

*Tags...* in the menu of a note gives it tags (`school/maths` nests; `#`, capitals and spaces are cleaned up). The folder list has a *Tags*
part with the tags nested as deep as they go; choosing one shows the notes with it or with a tag nested under it. *Manage tags*
renames a tag (with the tags under it; a name that exists already merges the two) or takes it off every note. `lib/tags/`,
`lib/data/tag_repository.dart`. (Tags are kept on the device; they are not in the `.notation` file.)

## Properties and views

A row of chips above every open note holds its **properties**: typed `key: value` pairs like the frontmatter of a text note. Types: text, number,
date, checkbox, select, multi-select and link to a note. *Add a property* asks for a name (the names already used elsewhere are offered, and
choosing one takes its type), the type and the value (a select offers the values used before). A chip opens the property to change or remove it.
They are kept in the table `note_properties` (schema step 70; the value is always TEXT, a number too, so no integer size matters in a browser)
and travel inside the note's `.notation` file (`manifest.json`, `properties`), so the device sync, the cloud folder, a single-note export and the
library backup carry them. Every property has its own version (`Hlc`): two devices that changed different properties of one note keep both, the
newest version of one key wins, and a removal is kept as a mark so that it travels (`lib/devicesync/note_merge.dart`, `mergeProperties`).
`lib/properties/`, `lib/data/property_repository.dart`, `lib/widgets/note_properties_strip.dart`.

A **view** shows notes as a table (the title and chosen property columns, a click on a heading sorts) or as a kanban (columns are the values of a
select property; dragging a card to another column sets the property, to *No value* removes it). A view filters by folder (with the folders in
it), tag and conditions on properties (is, contains, is before, is after, is set, is not set), and is saved under the name given (a setting
`view:<id>` holding JSON, so views sync between the devices of a profile and are in the library backup). They are listed under the folders in
the folder list (*Views*), and *New view of this folder* in a folder's menu makes one. `lib/properties/note_view.dart`, `lib/screens/note_view_screen.dart`.
The Obsidian importer turns the frontmatter of a page, and the Notion importer the columns of a database row, into properties.

**PowerPoint import.** *Bring your notes from another app* also takes lecture slides (.pptx). Every slide is drawn as a page of a PDF (slide size, background, text boxes with bullets, levels, bold/italic, sizes and colours, PNG and JPEG pictures, simple shapes and lines, tables; the positions of placeholders come from the slide layout and master) and that PDF is imported like any other, so the slides can be written on, selected from and searched. Charts, diagrams and videos become a grey box with their description. The speaker notes go into the note's written document, on an extra page after the slides, one heading per slide. Pure Dart, nothing external is run; the file is read with the usual zip size limits on another isolate. `lib/import/pptx_convert.dart`, `lib/import/pptx_import.dart`.

## Spaced repetition

*Keep for review* on flashcards (the assistant's, and those made in the graph) puts the cards in a store with a schedule. The schedule is FSRS: it keeps
for each card how firmly it is known (its stability) and how hard it is, and brings the card back on the day you are 90 % likely to still remember it. A new or forgotten
card comes back after ten minutes until it is answered good or easy. Old cards, scheduled before FSRS, are taken over on their first answer (the interval becomes the stability, the ease the difficulty).
*How often cards come back* (*Card settings* on the Learning hub's *Cards* tab, which also sets how many new cards of each deck are shown a day) moves that chance between 70 and 97 %: higher means more reviews and less forgotten. The *Review cards* button on the dashboard, with the number of cards due,
goes through them; a card answered "again" comes back in the same round. `lib/core/spaced_repetition.dart`, `lib/core/fsrs.dart`, `lib/data/card_repository.dart`, `lib/screens/review_view.dart`, `lib/screens/study_card.dart`.

**Kinds of cards.** Besides question and answer there are **cloze** cards (words of a text are hidden, one card for each hidden part, `{{c1::...}}`) and cards of **a part of a page**: select a part of a page and *Make cards* offers the picture
as a question or an answer, covers over parts of it that are asked one at a time (image occlusion, with the other covers kept on or taken off), or a text with words hidden. A card of a part of a page opens its note at that page.
`lib/ai/flashcards.dart` (`RegionCard`), `lib/screens/card_from_selection.dart`, `lib/screens/editor_cards.dart`.

**Writing and editing cards.** *New card* on the *Cards* tab (or in the card list) writes a question and answer or a cloze card by hand, in
Markdown with `$formulas$` beside a preview of the card; no model is needed. It goes into a deck of your own or into the deck of a note. A
card can also be edited from the card list and during a review, and keeps its schedule and history; in a cloze text each number keeps its
card, a new number adds one and a number that is gone takes its card with it. *All cards* lists them with a search and a deck filter: edit,
suspend (not asked and not counted as due until taken back), move to another deck or delete, one card or several. Cards of notes that are
gone are collected under *Deleted notes*. `lib/screens/card_editor.dart`, `lib/screens/card_browser.dart`.

**Make cards from a note.** *New > Make cards from a note...* on the *Cards* tab asks which note (the note picker, locked notes are left out), then the
assistant reads the note's text and writes about eight cards, kept for review with the note as their source (the same writer as the assistant's
*Flashcards* and the automation, `ai.flashcards` and `parseFlashcards`; a card that is kept already is not added again). Without the assistant (not
set up, or the AI switched off) it says plainly that this needs it and offers *Write a card*, the card editor with that note as the deck. `lib/screens/hub/make_cards.dart`.

**Decks.** Every note, Anki deck and so on has its deck, and you can make empty ones with a name. A deck can be renamed (a note keeps its
title), merged into another, given to a course or deleted with the cards in it, and cards can be moved between decks. A moved card still
counts for the note it comes from, in the plans and the recall figures. The daily limit of new cards is per deck.

**Decks on several devices.** The cards, their schedules and every answer given travel between devices, directly (device sync) and through the cloud folder, a deck (the cards of one note, Anki deck or graph) at a time. A card answered on two devices
while they were apart counts both answers, worked out again in the order they were given; deleted cards are told by tombstones. The retention setting is synced too. A device of an older version is sent no cards.
`lib/data/card_sync.dart`, `lib/cloudsync/folder_sync.dart`.

Decks, suspensions, saved quizzes with their results and the hand edits of graphs travel the same two ways, and are in the library backup.
Each deck, card setting, question, attempt and graph edit is merged on its own (the later change wins), so two devices that changed
different questions keep both. A device with an older version of the app is sent none of this: it gets hand-written cards and changed card
texts (hand-written ones under the name of a deleted note), but no named decks, suspensions, quizzes or graph edits, and a blank graph is
empty there. `lib/data/learning_repository.dart`, `lib/data/learning_sync.dart`.

**Export to Anki.** The share button in the review's top bar saves the cards (all of them, or those of one note) as an Anki package, `.apkg`
(`lib/export/anki_export.dart`, `lib/screens/review_export.dart`). The same button is on the *Cards* tab. One note type (Front, Back, Source), one Anki deck for each deck of cards below a deck *Notation*, the deck's
name as a tag, formulas written the way Anki shows them (`$x$` becomes `\(x\)`, `$$x$$` becomes `\[x\]`). Cloze cards come as Anki cloze notes (one note for the text, a card for each part), and the
cards of a part of a page as pictures (a file of the package for each). Anki has no FSRS data here: a card that was answered comes as a review card with
the interval, the ease that goes with its difficulty, repetitions, lapses and due day (an overdue card is due on the day of the import), the others as new cards; when importing, Anki asks
whether to include the scheduling information, which is what carries these over. Every card keeps its id, so a second import updates the first. It is
built with the SQLite and ZIP libraries the app already has (no program is run), as the format of Anki's collection file up to 2.1.x, which every version imports; checked by importing a package into
the real Anki library (notes, decks, tags, fields and schedule came through; a second import made no duplicates).

**Study tape.** *Study tape* (Writing and drawing tools, on in the chemistry/biology/medicine, humanities, languages and law/business uses; on the draw bar as *Study tape: drag over an answer to hide it, tap the tape to peel it back*) covers an answer with an opaque strip: drag it on the page, or select something and use *Tape over this, to hide it*. A tap on the tape peels it back and another tap puts it on again; the menu *Study tape: hide or show all, make cards* has *Hide all* and *Show all* for every strip of the page. *Make cards from tape* turns each taped part into a flashcard of the page. The tape is left out of exports unless *Include study tape* is ticked in that menu. `packages/notation_content/lib/models/study_tape.dart`, `lib/screens/editor_study_tape.dart`.

**Vocabulary lists** (the *Vocabulary* tool, on in the languages use). The template *Vocabulary list* is a page with two columns, the word and what it means, written by hand or typed, one row per word. *Make vocabulary cards of this list* (over a selection of a list written by hand, which is read first) and *Make vocabulary cards from the tables of the note* make two cards of every row, one asking for the meaning and one for the word, in the note's deck, scheduled like any card; a table whose first columns are not a word and its meaning says "No vocabulary rows found". In the review, the cards of a list are answered by typing: the "Typing the answers of vocabulary cards" menu has *Type the answer* (on) and *Accents have to be right* (off at first: "cafe" is taken for "café"); the answer says "Right" or "Not quite: you typed ...". `lib/review/vocabulary.dart`, `lib/screens/editor_vocabulary.dart`.

**Image occlusion.** *Learning hub > Cards > New > New occlusion card from picture...* (or the *Add boxes...* button in the review bar on a card of a picture) opens `lib/screens/occlusion_editor.dart`: drag over the picture to draw a box, drag a box to move it, its corner to resize it, *Delete the box* removes the selected one, and each box can have a label (the answer on the back). *Hide one* covers only the box asked, *Hide all, reveal one* covers all and marks the asked one. Saving makes one card for each box (`CardRepository.saveOcclusion`); editing later updates the same cards: a box keeps its number, so its card keeps its schedule and history, and a box that was taken away takes its card with it (its place stays empty in the list of covers). The covers are in the card media (`masks`, `hideAll`, `rev`), the picture in `card_pictures`, so they sync with the cards; of two edited versions of a card the one with the higher `rev` wins on both devices. The Anki export writes such cards as two pictures with the covers drawn on, which every Anki shows. `ankiCardOf(..., occlusionNotes: true)` writes one note of an *Image Occlusion* note type per picture instead (fields Occlusion, Image, Header, Back Extra, Comments; `{{c1::image-occlusion:rect:left=.1:top=.2:width=.3:height=.1[:oi=1]}}` with parts of the picture) for Anki 23.10 or later; it was written from Anki's documentation and source and becomes the default once it has been tried in a real Anki. Tests: `test/occlusion_test.dart`.

**Import from Anki.** *Import from Anki* under *New* on the *Cards* tab reads an `.apkg` (`lib/export/anki_import.dart`) and keeps the cards for review, one source for each deck
(`anki:<deck>`; the *Notation* deck of this app's own packages is dropped from the name, so a round trip keeps the names). A basic note gives a card with
the first field as the question and the second as the answer, a note with a card in the other direction gives that card turned round, a cloze note one
card for each hidden part (`[...]`, or the hint). The scheduling is taken over (interval, ease, repetitions, lapses, the due day); markup becomes plain text, `\(a\)`
becomes `$a$`, pictures show as `[image]` (no media is imported, except the pictures of the cards of a part of a page that this app exported, which come back as such). The same card imported twice is kept once. Anki's newest export format (`collection.anki21b`,
compressed with Zstandard) is not read: the error says to export again with "Support older Anki versions" ticked. Checked against a package made by the real Anki
library (basic, cloze and reversed notes, a review card with its schedule).

## Quotes from your reading

What you highlighted in PDFs can be used as quotes (part of *Citations*). The marker button in the note's top bar opens **Quotes** beside the note (a sheet on a phone): the highlights of this note and, with *All of ...*, of every note of its course, with the words under them, the comment and the page as it is printed in the PDF. Lines of the highlighter or marker pen over PDF text count too. A passage over several lines or two pages is one quote, and a word cut at a line's end is put together again. On a scan the text reader is used if it is installed; else the row says so and you can type the words. Filter by colour, source or *Not used yet*, search, and order by source, colour or your headings. *Go to it* shows the place. *Insert* (or dragging the quote onto the page) puts it into the written document as a block quote with `[@key, p. N]` and a small link back to the place; the source is asked for once for each PDF. A quote counts as used while its words stand in the text. The link, the source, typed words and headings belong to the highlight itself, so they stay right after pages are moved or the slides are replaced. Words you typed and the headings are kept in the encrypted copy of a locked note while it is closed. *Name the colours* gives the colours a meaning for the course (yellow claim, green evidence, red disagree ...); the names show in the panel and in the highlighter's colour menu, and go to your other devices.

With the quotes open while you write, *By heading* is an essay desk: your headings are the outline (tap one to go there), quotes are dragged or put under them, and used ones are marked. With a model installed, *Look over my argument* names claims that have no support and passages you have not used, and asks questions; it does not write your essay. In a course set to *Drafts first* it may also propose an outline, marked as a proposal and put in only when you accept it. A quoted passage in its answer that is not word for word in your draft or sources is left out. Everything else works without a model.

For law and similar subjects there is a **Case brief** template (facts, issue, rule, holding, reasoning, with *Topic* and *Court* properties). *Build outline from briefs* in a folder's menu makes a note with the rule and holding of each brief under its topic; they are embedded, so the outline follows the briefs. In a study plan a brief is one part, named after the case.

*Make a card* on a quote opens the card maker with the quote as the answer; the card cites the page and counts in your study plan like any other card. Writing an essay counts for nothing by itself. A locked note's quotes are not shown while it is closed.

## Courses, practice exams and study plans

The *Learning hub* in the sidebar (`lib/screens/learning_hub.dart`, `lib/screens/hub/`) is sorted by kind of thing, in tabs: **Today** (the
study session, the cards due, what is weakest), **Cards** (the decks), **Quizzes**, **Exams** (study plans and practice exams) and **Maps**
(the kept graphs). Edits of one course, timetable or practice exam made on two devices are both kept: they are put together part by part, slot by slot and answer by answer when the devices sync (removing the whole course or exam goes by which was done later). The tabs of a tool that is switched off are not there. Once there is a course, a filter above the tabs narrows all of
them to it; courses are made and managed from there too (*Manage courses*: terms, grades, the average by credits; a course whose folder is
gone is only removed by hand). The tabs other than *Today* have a search, and a *New* button where there is something to make.

* **Courses**: a folder can be marked as a course. It keeps the term, credits, who teaches it and where, a grading scale (percent, GPA, Swiss, German or UK), a grade to aim at, and its graded parts (exam, assignment, quiz, lab, other, each with a weight and a grade or points).
  Above the notes of the folder a header shows the next lecture, what is due next, the cards that are due and how the grade stands, with what is needed on the parts not yet graded to end at the grade aimed at. The notes stay where they are. In the details you can also choose per course how the assistant helps (*You do it first*, the default, or *Drafts first*); it is kept for the study workflows to come (problem sheets, essays, exam sheets), and nothing in the app acts on it yet.
  `lib/review/course.dart`, `lib/review/grades.dart`, `lib/review/ai_role.dart`, `lib/screens/course_header.dart`.
* **Quizzes**: write your own, with multiple choice (one or several right), true or false, fill in the blank and written questions
  (Markdown with `$formulas$`), each with an explanation and, if you like, the note and page it is about. With a model (and the graph tool
  on), *Generate a quiz* writes multiple choice and written questions from a note, a deck or a topic of a map; you can edit them like your
  own. A quiz is taken with the answers shown after each question or at the end, all of it or only what you got wrong last time, and its
  earlier results are kept. A written answer is marked by you, or by the AI when a model is ready. Answers to questions that name a note
  count as evidence of what you know, and a wrong one becomes a flashcard (a switch for each quiz). The quizzes made from a note, from the
  graph or in a study session are saved here too, and the quizzes kept with notes by earlier versions are taken over.
  Every quiz is started through one launcher, `pushQuizRunner` in `lib/screens/quiz_launch.dart` (the Quizzes tab, a note's assistant list, the
  graph's study, the guided sessions and the weak-topic quiz of the Today tab), and taken in the one runner screen, so it looks and records the same everywhere.
  `lib/review/quiz.dart`, `lib/screens/quiz_editor.dart`, `lib/screens/quiz_runner.dart`.
* **Practice exams**: a timed exam made of the cards of a course, or of the pages of a past paper (a PDF note of the course), or of questions the assistant writes while a model is ready. The answers are not shown while the clock runs;
  afterwards you mark each one (wrong, partly, right). The cards made for the exam that you got right are taken away again, so only the mistakes stay as cards for the reviews. An exam under way survives a restart.
  An exam can also be made from any decks, without a course, and its questions can be picked from the cards or written by hand. From the **Exams** tab it can be
  renamed, retaken (a new exam; the old result stays), its questions changed (a handed-in exam is left as it was and a new one started) and deleted,
  which also takes away the cards that existed only for it.
  `lib/review/mock_exam.dart`, `lib/review/mock_paper.dart`, `lib/screens/mock_exam_screen.dart`.
* **Oral exam** (hub, *Quizzes* tab, or as a step of a study routine): you choose notes and minutes; questions about the places you know
  least come first. Answer aloud or in writing. With an AI model it asks about the pages, marks your answer against the words of your notes
  (said, half right, missing, with a link to the page) and asks at most two follow-up questions; where the text would leave the device you
  are asked first. Without a model the questions come from headings, definitions and flashcards, and you compare with the page's own
  text and mark yourself. *End* stops at any time and keeps what was done. At the end you can make cards of what was missed. The sound is
  held in memory only and dropped once written down, unless you keep it as a recording of the note. Locked notes are not asked about; a note locked while the exam runs has its questions passed over, and none of its words stay on the screen.
  Where a course says *draft first*, you may look at an example answer first; the answer then counts as helped.
  `lib/review/oral_exam.dart`, `lib/screens/oral_exam_screen.dart`.
* **Practise by hand**: written answers and gaps of a quiz, the answers of a practice exam and flashcards in the review can be written on a
  pad instead of typed (*Type it* / *Write it*; typing is the default, and for flashcards the choice is remembered for each deck on this
  device). The pad is a strip with the pen as on a page (predicted ink, pressure, a resting palm does not write, the eraser end and side
  button rub out) with its own eraser, undo and clear; fingers write on it while no pen has been seen, as the pen settings say, and it
  never scrolls the screen behind it. When the pen rests, the writing is read by the handwriting reader, and a line that is nothing but maths by the formula
  reader as well. What was read stands under the pad and can be corrected; that text is what gets marked, the button waits while a reading
  is under way, and writing that was not read is never marked wrong. Without the handwriting model you compare your writing with the answer
  and mark yourself. A picture of the writing is kept with the answer (in a quiz attempt or a practice exam), and the card of a question you
  got wrong shows it under its answer. Those pictures are synced, backed up and sealed with a locked note like the pictures of cards, are
  removed when nothing shows them any more, and are not given away with a shared deck. An older version of the app ignores them; one
  that changes a practice exam drops the pictures it named.
  `lib/widgets/writing_pad.dart`, `lib/ink/pad_reading.dart`, `lib/screens/written_answer.dart`, `lib/data/picture_refs.dart`.
* **A course's exams and their plans**: *Make a study plan* (in the course header under *Next up*, and in the sheet of a deadline) opens the
  usual setup with the name, the exam day and the course's notes filled in. The plan is linked to the course and to that graded part when it
  is approved; then the action is *Open the study plan* and the header shows its readiness. A plan made by hand for the same day is offered
  instead of a second one. When the exam's day changes, you are asked whether to move the plan; nothing changes unasked.
  In the hub's **Exams** tab a plan of a course shows the course's latest practice exam (or starts one), and a practice exam names the plan
  of the course's next exam.
  `lib/review/course_plans.dart`, `lib/screens/course_plan_actions.dart`.
* **Read a course outline** (in the course details, so also when a folder is made a course): from a note of the course, a PDF or
  pasted text to the term, teacher, room, credits, graded parts (kind, weight, date) and weekly times. A table shows every row with the
  line it came from; each can be corrected, switched off or removed, and nothing is saved before *Save*. It reads by rules in English,
  German, French, Spanish and Italian. A date without a year takes the year of the term; a guessed year, an unclear "03/04" or a range
  says so in its row. With AI on and a model ready, the model reads it instead (after asking, if the text would leave the device); a row
  is kept only if the line it names is in the outline, and if it fails the rules are used and the screen says so. The instruction is
  editable in the AI settings. A part with the same or nearly the same name is offered as a change, so its grade and the study plan
  linked to it stay. Weights that do not add up to 100 % are pointed out. Weekly times go into the timetable without doubling. An exam
  with a date and no plan is offered one, once. A scan has no text to read: paste it instead.
  `lib/review/course_outline.dart`, `lib/screens/course_outline_screen.dart`.
* **Study plans**: for an exam, the sessions from today up to it are planned from the material (in parts), the cards and the hours you give. The plan is shown first and only put on a *Study* calendar and in the to-dos once you approve it. Sessions
  that were missed, clash with a new event or whose to-do was deleted are noticed, and the plan is proposed again. A session has a screen with a checklist and a clock; at its end you say what you did and how it went, which counts towards the plan's pace.
  The plan page shows how ready you are, whether you are on track and what to focus on.
  **How long it takes** is estimated from the pages (their text is read for this when search has not read it yet). A **slide deck** (at
  least five pages with text, half of them with 90 words or fewer) is counted slide by slide: 12 seconds and 0.6 a word (at most 150), 12
  seconds for a slide with next to no words, nothing for title, outline, divider and reference slides. A deck without a table of contents
  is cut at its divider slides and into parts of at most 25 slides or about 15 minutes; very short chapters of a table of contents are put
  together. A part is quizzed in at most one step for every ten minutes of learning it. Each note shows "40 pages · 20 min" (in the setup,
  on the *Parts* tab and in *Study now*); a tap sets another time for all of it, shared over its parts.
  The **parts** can be changed by hand (while setting up the plan and on its *Parts* tab): write a part of your own, rename, set the minutes
  and difficulty, reorder, split, merge, mark as done; reading the note again keeps what you changed. **Sessions** to come can be added,
  changed (day, time, length and what to do, also a line of your own) or removed, which keeps that time free until you free it again. The
  rest is planned around them, and as always nothing is written to the calendar before you approve. The summary of a part can be written
  and changed too. A device with an older version that rewrites a plan loses the record of these changes, and the lines of your own in its
  sessions.
  **Short screens.** In the setup each note is one card (its pages and time, whether all of it is studied and how hard), opened to its
  parts; *When to study*, *Summaries and flashcards*, *Routine and calendar* and *Intro and reference slides* are folds that say what is
  chosen, and the total and *See the plan* stay at the bottom. The proposal and the *Sessions* tab list the sessions by week, one line
  each, with only the current week open; a tap on a session shows its work and what can be done with it. The calendars' events are shown
  on the proposal when asked for.
  It works without AI; the AI only helps to split unstructured material and to write summaries, cards and quizzes.
  `lib/review/study_planner.dart`, `lib/review/study_progress.dart`, `lib/review/study_edits.dart`, `lib/screens/study_plan_screen.dart`, `lib/screens/study_weeks.dart`, `lib/screens/study_session_screen.dart`.
  Led through step by step ([mastery.md](mastery.md)), the slides of a session are read one at a time as one deck, with thumbnails, a grid of
  all slides and zoom (`lib/screens/slide_pager.dart`).

**Focus timer.** Work in stretches with breaks (25 minutes, 5 minutes, and a 15-minute break after every 4th stretch at first; *Lengths of the
focus timer* changes the four numbers). It has a start button and a clock in the Learning hub's *Today* tab (with the minutes of focus today and a strip
for the last days), in a study plan's session and in a guided session, and a stretch started there knows what it is for (the note and page,
the course folder, or the plan, part and session). The minutes are kept per place and are read by study plans as evidence of how long
things really take: they feed the measured pace of the plan, not what you know (they never count in the recall measure of
[docs/mastery.md](mastery.md)). Stretches are synced with the other devices. A running timer is kept on the device and goes on after
the app is closed and opened again; phases that ended in the meantime are counted as they would have been, quietly (a stretch that ran to its
end counts completely). Stopping a stretch keeps the whole minutes it lasted, and a stretch of under a minute is not kept.
`lib/review/focus.dart`, `lib/screens/focus_widgets.dart`.

**Class timetable.** *Timetable* in the header of a course (a folder marked as a course) sets its weekly slots: a weekday, from and to, the
kind (lecture, exercise or lab), the room, the term it runs in (from and until, or the whole year) and the weeks without class (*Skip a
week*). Every course's slots are shown together in *Timetable* of the calendar's menu, and in the calendar view as a read-only **Timetable**
layer: the calendar menu has *Hide the timetable* and *Show the timetable* (a setting of this device). *Add to my calendar* writes a
course's slots as repeating events into one of your own calendars (it asks *Which calendar?* when there are several), so that the layer is
not needed there. On a day with a slot the course header shows *Open today's lecture note*: the note titled with the course and the date
in the course's folder, made the first time (from the saved template set under *New lecture notes start from*, or blank). The note opens with a message,
*Record this lecture?* and a *Start recording* button, so that every line written is tied to the moment of the sound (see *Recording while you write*); nothing
records until you press it. *Remind me before
each slot* (with how many minutes before) is your own: it is kept on your devices only and is not shared with anyone. `lib/review/timetable.dart`,
`lib/screens/timetable_screen.dart`.

**Shared decks and shared course notebooks.** *Share the deck...* in the menu of a deck in the *Cards* tab publishes the deck's cards through the share of a folder
(*Into the shared folder ...*, or *With people...*; see *Sharing with people at the same cloud service*); the people the folder is shared with are given the
cards of the deck as *Shared by <name>*, and *Stop sharing the deck* ends it (they keep the cards they have). A card carries only what it says
(front, back, kind, occluded pictures): your schedule, your answers and your progress are never in what is shared, and theirs never come
to you; the badge says so. A person who receives a deck follows it: new cards come in unanswered, changed cards get the new text with their
own answers kept, cards they deleted stay deleted, and cards the owner removed stay with them. *Make a private copy...* turns it into a deck
of their own, which nobody else can change and which no longer follows the owner (it starts unanswered). When the shared folder is a
course, the course is shared as a notebook: its notes, its timetable (without anyone's reminder), the facts of the course (term, teacher,
room, credits, its graded parts) and its decks. Grades, points, target and exam plans of the owner are not shared, and the receiver's own
stay theirs; the header says *Shared course from <name> · your grades and answers stay yours*. `lib/review/deck_share.dart`,
`lib/nativeshare/shared_extras.dart`.

**Locked notes.** The flashcards of a locked note, the saved quiz questions that name it (with the answers typed to them) and the
questions a practice exam kept of its pages (with the answers to them and to its cards) are locked with it: when the note is put away they go into its encrypted block and out of the
database, and opening it brings them back. Meanwhile they are not listed, reviewed or counted. Your edits of knowledge graphs on the
note and the summary points study plans hold of its parts go with it. Three things do not come back: the note's points are taken out of the
saved graphs and their earlier versions (they return when the lock is taken off and the graph is made again); its parts in study plans are
renamed to *Locked note, part 1* and so on, also in their to-dos and calendar events; and the assistant chat about it is deleted. Three limits: a note that was locked by an
earlier version takes them in the next time it is opened and closed; a device that had them before it received the lock from another one
keeps its copy readable until the note is opened and closed there once; and backups, and copies on a device with an older version, made
before keep what they had.

## Mind maps, diagrams and presenting

* **Mind map or flowchart from a text** (the tree in the insert part of the top bar): an indented list or headings make a mind map, lines like
  `Start -> Check -> Done` (a label after a colon, a text ending in `?` is a decision) make a flowchart, with a preview as you type. The
  assistant can draft an outline from the note. It lands on the page in view as text boxes and lines, selected, in one step to take back.
  `lib/diagram/` (parsing and layout are pure), `lib/screens/diagram_dialog.dart`.
* **Edit diagram** (`edit-diagram` in the toolbar of a selection, command *Edit the selected diagram…*, `lib/diagram/diagram_source.dart`, `lib/screens/editor_diagram.dart`): the
  items of a diagram are one group with a short id `diagram1.<id>`; the text it was made from (kind, text, options, root title, as JSON, no length limit) is kept once in the
  note's store beside what the AI made (`note_ai`, kind `diagram`, key `<id>`, model `hand`, so it is the person's: it is in the note file and the sync carries it, and the *Made by
  the AI* panel lists known kinds only). No new field in the note file or the sync; an older app version sees an opaque group. Notes from the first version of this, with the text
  inside the group id (`diagram1.<id>.<base64 of JSON>`), are still read. *Edit diagram…* opens the same dialog with that text, makes the diagram again where the old one's top left
  was as a new group with its own row, and takes the old items away, as one step to take back (the old row stays so that undo finds its text; rows of deleted diagrams stay too,
  they are small). Hand changes to the old boxes are not kept. Ungrouping drops the link. If the row has not arrived yet from another device, a line says so.
* **Presenting** (*As slides* in the one *Play pages* button; the tool is *Play pages*): the pages one at a time, full screen. Arrow keys, space, a tap on the right or the left third, or a
  swipe turn the page; **L** is a laser pointer (the mouse, or a finger held down), **B** blacks the screen, **Esc** leaves. The note
  stays where it was. `lib/screens/presentation_view.dart`. Not offered for an infinite canvas.
  * **Presenter view** (**P**, the `presentation-presenter-toggle` button, or *Presenter view* in the *Play pages* menu): this page large, the next one small, the speaker notes (typed
    and changed there), the time and the page number, on the one screen. Speaker notes live in the note's written document: a section `## Slide 3` (or `## Slide 3: Title`, which is
    what the PowerPoint import writes; `Folie`, `Page` and `Seite` are read as well) per slide, its lines up to the next heading or page break, a leading `> ` (the AI slides' form)
    ignored (`lib/screens/speaker_notes.dart`). Typing writes the section back into the document (one undo step, saved, synced, searchable). While the notes field has focus the keys
    type; Esc lets go of it. No notes in a note without that document text: the field is empty and typing creates the section.
  * **Second screen, not built.** Real output to a second display needs a window on it that shows only the audience's page, kept in step with the presenter's page. No multi-window
    package is in `pubspec.yaml`, and each platform does it differently: desktop (Linux, Windows, macOS) needs a second Flutter window or engine (for example `desktop_multi_window`)
    that gets the page index and builds the same `pageBuilder` (the page widgets hold keys that only one place may use, so the second window needs its own copy of the note's pages,
    not the editor's), and the notes view stays in the first window; Android needs `Presentation`/`DisplayManager` with a second FlutterEngine; iOS needs a `UIScreen`/`UIWindowScene`
    for the external display; the web has `window.open` with a message channel. Until then, mirror the screen with the system's display settings and use the presenter view on a
    separate device or window.

## Capturing from outside

Quick notes and clipped pages land in an *Inbox* folder, to be sorted later.

* **Home-screen widgets and quick capture** (phones): on Android a 2x1 widget (New note, Quick capture), a 4x2 widget with today's open to-dos, a *New note* quick-settings tile, and the icon shortcuts New note, Quick note and Search; on iOS small and medium widgets (`ios/NotationWidgets`, added to Xcode by hand, see `docs/ios-widget.md`). Taps open `notation://widget/...` links (`lib/navigation/navigation_requests.dart`); `lib/home_widgets/widget_data.dart` hands the to-dos to the platform.
* **Quick note** (the bolt on the dashboard, or the *Quick note* shortcut on the Android icon) and **Keep a web page** (the globe: the article
  of a page, without menus and ads, with its source). It fetches the page HTML directly without browser login cookies or JavaScript execution (so paywalled or JS-rendered pages cannot be clipped) and strips images.
* **Web clipper**: a bookmark in a browser with the bookmarklet shown under *Keep a web page* → *From your browser* sends the page and the text
  you selected to the app (`notation://clip?...`).
* **Share to Notation** on Android: text, web addresses, pictures and PDFs from other apps.
* Anything that comes in through a link is shown first, and kept only when you say so (a web page can send the browser to such a link). A link
  can only name a file the Android share put in the cache folder.
* iOS has the links but no share extension yet (that needs its own target in Xcode). `lib/capture/`.

## Weekly review

The review lives in the Learning hub: the *Your week* card on the *Today* tab (the button *Weekly review*) opens it. The calendar button on the
dashboard and the Sunday reminder open the hub on that review instead of being a place of their own (without the hub the review opens as a dialog
where they are). It makes a note of the week (this one or the last, Monday to Sunday) in a *Reviews* folder: the notes written or
changed, what their facts say (the graph's, definitions first), tasks done, still open and due next week, the events of the week ahead, older
notes that talk about the same things ("worth another look"), and the flashcards due. Notes are linked, so *Outline → Links* shows them
in reverse. With the assistant on, it is given that review and works from it like the agent of a note, but only reading: it opens the
week's notes (and their PDFs, and older notes they build on) with `notes.read`, `notes.search`, `pdf.read` and the like, then writes *The week in
short* (the week as a whole, one bullet per topic or project with what was done, decided and left open, linked to the notes) and suggestions
for the week ahead. It has no tool that changes or sends anything, so nothing is asked. A model that cannot work with tools (or gets lost in
them) writes the short summary from the review alone instead. `lib/ai/reading_agent.dart` is the loop; the note-reading calls are shared
with the editor in `lib/extensions/notes_read_api.dart`.
Making it again for the same week updates the note. *Remind me every Sunday evening* sets a repeating reminder that offers the review.
`lib/review/`, `lib/screens/weekly_review_dialog.dart`, `lib/screens/hub/today_tab.dart`.

## Translating a note

The translate button in a note's top bar (it needs the assistant) replaces the text of the text boxes and the written document with its
translation, in place, one step to take back with Undo, after a named version of the note was kept in the history. Formulas, code, links,
citations and web addresses are hidden from the model and put back, and a passage where the model lost one is left as it was (the
message says how many). Handwriting is not translated.

On an imported PDF (where the PDF editing of document mode works, i.e. the desktop) the text of the PDF is translated too: the lines of
each page go to the model numbered (`3| text`, so a sentence cut across lines is read whole), and each line is set again in the PDF
itself, in its own font where that can show the translation and in a stand-in font otherwise, smaller when the translation is longer.
A line no font can show stays as it was. The PDF is replaced as a whole and Undo brings the earlier PDF back with the text.
`lib/ai/translation.dart`, `lib/screens/editor_translate.dart`.

## Transcripts of audio and video

* **From a file**: *New note from a transcript* on the dashboard takes an audio or video file (MP4, M4A, MOV, MP3, WAV, FLAC, AAC, Matroska, WebM, Ogg, Opus) and writes down what is said with Whisper on the device, with the true time of each paragraph. *Add a transcript...* in a note's menu on the dashboard adds it to the end of that note instead. The sound is decoded in plain Dart by the `pure_audio` package, so the same code runs on every platform, the web included; its formats and what is not supported are in `pure_audio/README.md`.
* **From captions**: paste captions or pick a caption file (SRT, VTT, YouTube's own formats). An extension can also be a *source* that fetches the captions from an address (`transcriptSources` in its manifest); the YouTube extension in `extensions/youtube-transcripts` is one.
* The Opus decoder is a port of libopus; the AAC and MP3 decoders are written after Symphonia and take their tables from it. Their licences (BSD-3-Clause, MPL-2.0) are in `pure_audio/LICENSE`.
  `lib/transcript/`, `lib/screens/transcript_import.dart`, `pure_audio/`.

## Sound kept with a note

* **One Sound button** (`lib/screens/editor_audio.dart`, `Feature.audio`, title *Sound*): a menu with *Record while writing*, *Dictate*, *Read aloud* and *Sounds of this note* (the panel). A mode whose part is missing on the device is greyed with a line that says what it needs (the speech model itself is offered by the dictation dialog). While recording the button is a red stop with the time; while reading aloud it is a stop button; a playing sound shows as a sound-wave icon. The separate `audio-button`, `lecture-button`, `dictate` and `read-aloud` buttons are gone; the shortcuts and palette entries (`note.dictate`, `note.readAloud`) stay. *Play pages* is the same: `present-note`, `flipbook-note` and the draw bar's `onion-skin` button became one menu (As slides, As animation, the onion skin choices). Saved toolbar layouts name sections (not buttons), so they need no change.

* **Recordings**: *Record a meeting* and *Dictate* have a *Keep the sound with the note* choice. The sound is stored small (G.711 mu-law
  WAV at 8 kHz: about 29 MB an hour) and travels in the note's `.notation` file (`media/audio/`); an encrypted note puts it in its sealed block.
* **The note read into a sound file**: in the *Sound* panel (headphones in the top bar). It needs a voice that can write a file: on Linux
  `espeak-ng`; the voices that play straight to the speaker (Windows, macOS, Android, iOS through `flutter_tts`) cannot, and the button says so.
* The panel plays, pauses and moves within each sound, names and deletes it. Playback uses `just_audio` on Android, iOS and macOS, and `ffplay`,
  `paplay` or `aplay` (Linux) or PowerShell (Windows, no pause) on the other systems. `lib/audio/`, `lib/data/audio_repository.dart`.

## Languages

The app comes in English, German, French, Spanish and Italian; all its texts are translated into each. *Settings → Language* picks one, or follows the language of the
device (the default). The words of the app are written in English in the code and looked up in
`lib/l10n/german.dart` (or `french.dart`, `spanish.dart`, `italian.dart`) when the language is one of those: `tr('Some text')` in code, and the `Text` of
`lib/l10n/text.dart` (import it instead of Flutter's, with `hide Text`) translates its text by itself.
Texts that carry values use places — `tr('Page {n}', {'n': 3})`, `trCount(n, '1 note', '{n} notes')` —
and a text missing from the table is shown in English. `test/l10n_test.dart` checks that a translation keeps
the places of its original. To add a language: add its code to `AppLanguage.names` and `AppLanguage.supportedLocales`, and a table like
`german.dart` to `_tables` in `language.dart`.

## Merged tools

To keep the list of tools short, some switches were merged; no ability went away. An older saved list that had any part on has the merged tool on (`Feature.byId`, `FeatureSettings.load`): *Straight lines and shapes* into *Shapes* (a list with Shapes on and Straight lines off leaves straightening off: the setting `straighten_lines` is written `0` once), *Alignment lines* into *Align, distribute and group*, *Handwritten formulas* into *Handwritten maths* (`checkMaths`), *Dictation* and *Read aloud* into *Sound* (`audio`), *Flipbook* into *Play pages* (`present`). The list is saved again without the old ids. In *Settings → Tools* the switches of symmetry drawing, free transform, text on lines, ideas from the assistant and the line stabiliser show only with *Show advanced settings* on; they stay as they are, and a use still switches them on.
