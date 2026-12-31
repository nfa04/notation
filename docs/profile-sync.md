# Profile sync: one person, several devices

For full architecture, key hierarchy, hub/parts class diagrams, and the 5-step wire protocol sequence diagram, see [docs/architecture/09-sync-collab-cloud-calendar.md](architecture/09-sync-collab-cloud-calendar.md).

What a person sees: *Settings → Sync profile* (and the first screen of the app). A second device is added with a link; from then on the devices share the id and name, the notes and folders, and the settings that are about the person rather than the device. Code: `lib/devicesync/`, UI in `lib/screens/sync_settings.dart`.

*(Note: newer additions documented in Volume 09 include `SealedLock` v3 strict note-bound AAD, `FolderLayout.shared` v3 under `.notation-sync/`, `CloudSignIn` recovery-key sign-in, and `ServerDeviceDirectory` under `.notation-devices/`.)*

## What is shared

| Shared | Not shared |
|---|---|
| id and name of the profile | servers, accounts, calendars (CalDAV/phone/ICS), passwords, API keys |
| notes (every kind, as note files) with folder, star and trash state | the content of locked notes (they travel as their sealed lock, see below) |
| folders (name, colour, order, nesting, banner picture up to 8 MB; a note's own picture travels in its file) | the choice of AI model, downloaded models |
| the graphs that were made and kept (the tabs of the Graph screen: name, kind, folder, picture; the newer of two copies wins, see [graph-architecture.md](graph-architecture.md)) | the facts the AI wrote of each note (they are made again from the notes when needed) |
| flashcards and what was answered on them; named decks, suspended and moved cards, saved quizzes with their results and the hand edits of graphs | the earlier pictures of graphs |
| settings about looks and behaviour (`syncedSetting` in `sync_library.dart`), and the list of notes and folders shared with other people (`native_shares`, see [native-sharing.md](native-sharing.md)) | tasks (they have their own sync with CalDAV), templates |

**Study content** (`learning_items` and `card_meta`, `learning_sync.dart`) is compared by a digest of each group (the decks, one group for
each quiz and for each graph's edits, and the settings of single cards). A group that differs is sent whole and merged row by row: the later
version of a row wins, and a removal is a row too, so it needs no tombstone. The manifest key is `learn`; a device that does not send it (an
older version) is sent no such rows, so it sees no named decks, suspensions, saved quizzes or graph edits. A cloud folder keeps a file for
each group (`l/...`).

## Secrets and who can do what

* **Profile secret** (32 random bytes): made on the first device that offers a link, carried in the link after the `#`, kept in the system's secure storage. Everything shared is derived from it by HKDF: the *room* on the signalling server, the key that seals messages, and the key of the pairing code. Knowing the secret is **not enough** to be part of the profile.
* **Device secret** (an Ed25519 private key, made on each device and never sent anywhere, kept in the secure storage). Its public key is on the *list of devices* that every device of the profile holds. Whoever is not on the list cannot sync, even with the profile secret.
* **Adding a device** needs a person: the new device comes with the link, both devices show the same six digits (made from the secret, both public keys and a random number from each side, so a device in the middle shows different digits to each side), and the person on the device that made the link says yes. The new device's key is then put on the list, which the other devices learn at their next sync.
* **Every meeting** of two devices starts with a mutual proof: each signs the room, both ids and both fresh random numbers (and its own id, so a signature cannot be reflected) with its device secret; the other checks it against the key on its list. A device that was removed from the list (or whose id is used with another key) is refused.
* **Removing a device** puts a removal on the list; it spreads to the others, and **the profile gets a new secret** (`DeviceSyncService.removeDevice`, `device_trust.dart`). The old secret is kept as the *previous* one (key store) with a note of who is still owed the new one (`sync_rotation` setting). The new secret goes to each remaining device at a meeting over the proven, sealed line (a `rotate` message instead of the library sync; the receiver answers `rotated`). The devices that have the new secret now sit in a different room than those that do not, so they visit the room of the old secret for two minutes every ten (`graceEvery`, `graceFor`) and hand it over there; whoever has it also hands it on. The visits go on until every remaining device has the new secret *and* every removed device was told (the `tell` list in `sync_rotation`, kept across restarts), or until the old secret's 30 days are over: a removed device that shows up only after all the others have the secret is still told. A removed device is also called by the devices that stay when they are in the old room, whichever of the two has the lower id (the lower id calls). A device that was taken out and shows up in the old room is sent the list of devices (its removal on it) over the same proven line and forgets the profile. Files in the cloud folder are named and sealed from the secret, so from the change on the folder is written anew and the removed device cannot read it. The sign-in file of the recovery key holds the old secret and the key is not kept anywhere, so signing in with the recovery key is turned off when the secret changes (turn it on again for a new key). A browser's temporary visit that expires does not rotate (the folder would be written anew and signing in with the recovery key turned off after every visit); such a browser is never given the cloud accounts, so the secret it held opens nothing without a login of its own to the folder. *Leaving the profile* forgets the secret and the list on that device only.
* **A new device on the list needs an approval** (`DeviceApproval`). The yes on the device that offered the link is signed with that device's secret (id, key, time of joining) and travels with the entry (`by`, `ok`). A device that hears of a new entry from a peer (a meeting, or another device's manifest in the cloud folder) takes it in only with a valid approval of a device on its own list; an entry that is merely listed, approved by an unknown device, approved by itself, or approved for another key is dropped, also a later addition of a removed device. Entries that come with a person's yes on this device (the list the device that let this one in hands over, the recovery key's endorsements) are taken as they are. Devices that were paired before approvals existed have none: another device hears of one of them only if it was paired with it too (or it is paired again).
* **A device whose approver was taken out** (`DeviceBook.held`). Someone who holds a stolen device can add another one with it, on a device that has not heard of the removal yet. So the device that takes one out signs anew for the devices that one had approved and that are on its own list (`vouchFor`), and a device that merges the whole list of another one *holds* every device here whose approvals lead to a device that was taken out (or only in a circle), when the other one knows of that removal and does not list the device. A held device is not met, synced with, told to others or given the new secret; the list of devices shows it as waiting, with *Keep* (this device signs an approval, which the others follow) and *Remove*. The mark is kept on this device only.
* **A browser that is connected for a while** is marked on the list (`visit`), and says so itself in the `devices` message. Cloud accounts are neither sent to nor taken from it, by any device of the profile: it may be on somebody else's computer, and a password or token would outlast the visit.

A device that signed in through a cloud folder (see below) was never linked, so it has no signalling server of its own: the sign-in file carries the one the profile's first device uses (inside the sealed part), and a device without one falls back to the server in its live collaboration settings. If the two devices use different servers they never meet in a room, and a live session on a note cannot start; set the same one on both.

## On the signalling server

The server keeps the room `/sync/<room>` where `<room>` is the hash of a public key made from the profile secret. A device has to answer a fresh challenge with a signature of the matching private key before it is let in (and before it can hear or be heard), so nobody without the secret can squat the room, flood it or even see who is in it. The server learns only that *a device that has the secret* is connected, and when. That is why the automatic sync is **opt-in** ("Keep my devices in sync automatically"): while it is on, the device stays in its room; while it is off, the device only connects while a link is on offer, while one is being used, or for two minutes after pressing "Sync now". Protocol and limits: `tool/signaling/README.md`. All three servers (Cloudflare Worker, Node, Dart) implement it and pass the same conformance tests (`test/collab/signaling_test.dart`). An idle room costs nothing on Cloudflare (hibernating object; the keep-alive `ping` is answered by the runtime).

Devices in a room say `here` every 45 s (and when they arrive), with whether they sync their notes now (a device that is only there for a note it works on live, with the automatic sync off, does not, and is not synced with: it turns such a meeting away); the one with the **lower id** opens a WebRTC connection to the other (`peer_linker.dart`, offer/answer/ICE as sealed messages in the room); a device with the higher id that has something new sends a `poke` so that the other connects. Each connection has an id of its own, so two devices can have several at once (a sync while a note is worked on live) and making one never closes another. The data then goes directly between the devices (or through a TURN server if one is configured, which only sees sealed bytes), and the server is not used for it.

## What happens in a meeting (`sync_session.dart`)

1. Hello, proof (above), and pairing if the other device is new.
2. The lists of devices are merged.
3. Each side sends a *manifest* (a line per folder, note, graph, synced setting and deletion; no content; only the lines that changed since the other device acknowledged, see below) and works out what it wants from the other (`SyncLibrary.plan`): the later version replaces the older (versions are hybrid logical clocks, see below); a note whose place changed (folder, star, trash) is compared on its own so that moving a note does not look like editing it; of two versions that are equal and differ, the device with the lower id wins on both sides.
4. Each side asks for what it wants and is sent it (notes as note files, which carry everything in a note, including what the AI made of it). A note that was **edited on both devices** since they last agreed (`sync_marks`) is **put together** from what each changed (see "Merging a note changed on both devices"); only when the same thing was changed on both in different ways, or there is nothing to merge from, is the older one kept as "Title (from before the sync)" and the newer one taken, so nothing is lost. A note that is **open in an editor** is skipped until the next sync.
   The automation rules are one setting each (`automation:<id>`, empty once deleted). The list `automations`, which versions up to 0.3 use, is still sent, and one that comes from such a device is read into the rules instead of replacing them: what it added or changed is taken, what it deleted is deleted unless it was changed here since, and where that cannot be told the rule is kept (see volume 10 of the architecture docs).
5. Deletions travel as tombstones (`sync_tombstones`, written when a note or folder is deleted for good); a note edited after the deletion on another device is kept and comes back. A tombstone is kept until every known device acknowledged it, and 180 days at most (see "What the sync keeps and what it sends").


## Big files go apart from the notes (`blob_exchange.dart`, step 3.4)

A note file carries its PDFs, pictures and sounds, so the same 20 MB PDF in two notes, or in a note that was only drawn on again, used to cross the line each time. Now a note of 256 KB or more is cut like a note in a cloud folder (`splitNoteFile`, the same format: files of 64 KB or more in `source.pdf`, `pdfs/` and `media/` are taken out and named by their SHA-256) and the files cross **by hash, once, and only when the other device lacks them**.

* **Capability.** `devices` has `blob: 1` when this device can do it (not when it syncs lazily or `splitFiles` is off). The split is used only when **both** said it: a device of an older version never sees the words `offer`, `need`, `blob`, or a note with `blobs`, and is sent whole notes as before.
* **Wire (after `want`, before anything is given).** Each side, for the notes it is about to give, sends `{t: offer, l: [[hash, length], ...], last: bool}` (a file once, whichever notes hold it; 500 to a message, so a library of thousands of files is a few messages; at most 200 000 files and 2 GB a file are accepted). The other answers `{t: need, l: [hash, ...], last: bool}` with the files it does **not** have (a hash it has is the "have": it is not named). Then the files that were asked for come as `{t: blob, h: hash, d: base64}` pieces of 256 KB, in order, and `{t: blob, h, gone: true}` if the note changed meanwhile and the file is no longer in it (the note is left for the next meeting). Then the notes: `{t: note, bytes: <note file without the big files>, blobs: {name in the note file: {h, n}}}`.
* **What "have" means.** The file is in `images/` or `pdfs/` (looked at only when its length is one that was offered; hashed once per run of the app, kept by path, length and time), or already waits from a cut meeting.
* **A cut connection.** A file arrives as `sync_blobs/<hash>.part` and is checked against its hash when the last piece is in, then renamed to `<hash>`; a file that does not match is deleted and the meeting fails. Notes are applied only after the files they need, put together from the slim note and the files (checked again against hash and length when read), so a cut leaves **no half note**, and `.part` files are removed. Checked files stay until the meeting ends well, so the next one finds them as "have" and goes on from there. Files left for more than a day are removed at start-up (`BlobStore.sweep`).
* The phase is not part of the manifest or the protocol numbers: a device that does not say `blob` is simply not asked.

## Files nothing refers to (`lib/data/file_gc.dart`)

`FileGc` runs two minutes after start-up (after the first frame) and then every day, not on the web. It deletes a file in `images/`, `pdfs/`, `note_images/` or `folder_images/` only if **all** of these hold: it is a plain file (links are never followed or touched); it is older than one hour by the later of its modification and status time (so a file just renamed into place is new); it is not held in `FileGc.activePaths` (files kept by open editors or undo stacks); and its **file name is absent from both the known-reference query (`_known`: `images.path`, `notes.pdf_path`, `notes.pdf_files`, `notes.theme_image`, `folders.theme_image` and `image:` links in written text) and an explicit allowlist of extra text columns (`_extraTextColumns`: `notes.document_text`, `text_boxes.text`, `note_versions.file`, `note_audio.file`, `settings.value`)**. It does not scan every table automatically, so any new table storing paths in those folders must be added to `FileGc`. If any question to the database fails, nothing is deleted. At most 2000 files are decided per run. A run that deleted something logs `[file-gc] deleted N files (B bytes)`. Locked notes keep no files there while locked (they are in the sealed lock) and have rows while open; history versions live in `versions/`, not in these folders.
## What the sync keeps and what it sends (`sync_peers.dart`)

**Peers and acknowledgements.** `sync_peers` has a row for every device (or folder reader) this one met: when (`seen_at`), when it last acknowledged a *full* manifest (`full_at`), the watermark of the last manifest of this device it acknowledged (`acked_hlc`) and of the last manifest of its own this device took in (`got_hlc`). A watermark is a hybrid logical clock made for each manifest sent. `sync_told` holds, for each peer, the key and a short digest of every line (`f:` folder, `n:` note, `l:` locked note, `g:` graph, `s:` setting, `t:<kind>:<id>` tombstone) it acknowledged. A peer acknowledges in the `accounts` message, the last each side sends (`ack: {w, skip}`, older devices ignore it): *w* is the watermark of the manifest it took in, *skip* the lines it left alone (a note open in an editor), which are not marked as told and are sent again. A meeting that is cut acknowledges nothing. (Lines were not told by "the highest HLC since" because a note taken from a third device keeps its old version: filtering by version would never send it on.)

**Incremental manifests (direct meetings).** Both sides say in the `devices` message that they read and acknowledge incremental manifests (`inc`) and which watermark they last took in from the other (`got`). A device sends only the lines whose digest differs from what the peer acknowledged (`inc: 1`, `w`), and the decks of cards always whole. A full manifest goes out on first contact, when `got` is not what the peer acknowledged (a lost acknowledgement, a restored or emptied database), when the last full one is older than a day (this also carries the marks, which are left out of the digest so that a meeting's agreements do not send every line again), and to any device that does not say `inc` (an older version, a browser that is here for a while, a share). Absence from a manifest never means deletion (that is a tombstone only), so an older device reading an incremental one would lose nothing, but it is never sent one. A manifest of 60 notes with one changed note is a tenth of the size or less.

**Cloud folders keep full manifests.** A manifest in a folder is a file every other device reads whenever it likes, each with its own idea of what it has: an incremental one would be right for none of them, and a reader cannot acknowledge to the writer (one writer per file). So the folder carries the full manifest as before; the readers are peers in `sync_peers` (met when read) that never acknowledge, which means tombstones are kept for them for 180 days (below).

**Pruning (`SyncLibrary.pruneSyncData`, after every successful meeting and folder run, at most hourly).**
* A **tombstone** is deleted when every known peer acknowledged it (a row in `sync_told`), or when it is older than 180 days. With no peer known, or a device of the profile that was never met, only age counts.
* **Lineage** (`sync_lineage`, what each note's version grew from): the ancestors of a note are dropped once every known peer has the note's current version (its mark says so), or the note was not changed for 180 days; the entries of notes that are gone are deleted. A device that comes back with an older version than that is taken for one that changed the note on its own (a copy "from before the sync" is kept; nothing is lost).
* A peer not met for **180 days** is forgotten: its row, what it was told and its marks (and the bases they hold) go, so it is sent a full manifest and every note is compared without a base when it returns. What happens to a note **deleted meanwhile**: its tombstone is gone, so the returning device's copy is taken in as a new note (it comes back; nothing is silently lost, and the person can delete it again). The same holds for a device whose database was restored from before a deletion, or a browser visit that never acknowledged (its row holds tombstones for 180 days).
* Step 68 of the schema creates `sync_peers` and `sync_told` and fills `sync_peers` from the devices that have marks, so an upgrade prunes nothing for want of a row.

## Versions: a hybrid logical clock (`hlc.dart`)

Notes, folders, kept graphs and synced settings each have a version (`notes.hlc`, `folders.hlc`, `saved_graphs.hlc`, `settings.hlc`; a row without one is its `updated_at` as a version). It is one integer: **the time in milliseconds times 2048, plus a counter (0-2047)**; so it sorts as a number, stays below 2^53 (whole in a JavaScript web build) until 2109, and for a device with a right clock it is the time of the edit. `updated_at` stays what it was, the wall-clock time of the edit, for showing.

* **A change made here** (every write of `updated_at`: a trigger on `notes`, `folders` and `saved_graphs` does it for every writer; `SettingsRepository.set` does it in Dart) gives the row the later of "the version it had, plus one" and "the clock of this device". So a change is always later than what it was made on, also when the clock was set back, and a device whose clock is an hour fast cannot make a note that was changed afterwards on another device look older: the later change *grew from* the version of the fast one (its lineage says so, `SyncNote.knows`), and what grew from a version is taken whatever the times say.
* **A version taken from another device** is stored as it came (so that the two agree on what the version is); the next change made here is later than it.
* **Skew clamp**: a version more than 24 hours ahead of this device's clock is not built on: a change made here counts from 24 hours ahead at most (and it is logged: `Hlc.log`). When versions are compared (`Hlc.compare`) both are cut at that place, so a stray clock does not win by the amount it is out.
* The tie of two equal versions that differ is the device id, where the two are compared (not part of the number). Settings, graphs and folders use the same rule (the lower device id only as that last tiebreak).
* **Notes have a random part** (0 to 1023, `Hlc.tickApart` and the trigger `notes_hlc_tick`, since schema 89): the lines of two notes say nothing of what is in them, so two notes of the same version count as the same note, and two devices that changed one in the same millisecond each kept their own. Folders, graphs and settings do not need it: they are told apart by what they hold.
* **On the wire**: a line has `h` (the version) beside `v` (the same as milliseconds: what devices of an older version read), and the marks and ancestors have `hb` and `ha` beside `b` and `a`. A line without `h` comes from a device of an older version: its times are taken as versions of those times (`Hlc.fromMs`, never 0), it is compared by time as before, and it is never merged three ways (its note is replaced and the older kept as a copy, as before). Nothing is deleted on its account (deletions are tombstones only). The manifest and the session protocol numbers did not change: older devices ignore the new keys.

## Merging a note changed on both devices

When this device takes in a note that it changed too since the two last agreed, and the other device sends clocks (`SyncNote.legacy` is false) and there is a **base** (below), the note is merged three ways (`note_merge.dart`, using `NoteDelta` and `Replica` as the history branches and the copies of shared notes do):

* The elements - strokes, text boxes, pictures, highlights, and the note's own title, setup (paper, layers) and written document - are told apart by id and compared by digest with the base. What only one device changed (a new, changed or deleted element) is the result. A text box changed on both (`ElementKind.box`) is put together by the parts of the box (where it is, its size, its look: each from the device that changed it) and its **text** by the edits of each, as long as they are in different places (`diffText`); its formatting follows when only one side formatted and the other side's text did not move it. The **written document** is not merged offline (it merges character by character only in a live session); if two devices edit it separately offline, both versions are kept as a conflict copy.
* Only what both changed **in different ways** (one deleted what the other changed, the same stroke or box part changed in two ways, the same words edited in two ways) is a conflict: the newer device's side is taken for that thing, and what was here is kept as one copy "from before the sync", as before (the copy has the same id on every device and travels).
* If the PDF or the sounds were changed on both devices, there is no merge (the whole note of the newer one is taken and the older kept as a copy). A change to them on one device only is kept: the merge is built on that device's note.
* The result is a version of its own, later than both (`Hlc.tick` of the later), whose ancestors are both: the other device takes it as plainly newer, with no conflict.
* Where the base is missing (the first sync of a note after an update, a base that was collected, a note too odd to read), or the other device is of an older version: what was done before - the newer note replaces, the older is kept as a copy.

**The base** is the note as it was when the two devices last agreed on it, kept without what is big (the PDF and the sounds are left out; a picture is only a mark that there is one; a line says what was left out, by name, size and checksum, so a change to those is seen): `NoteMerge.slim`, stored once under its SHA-256 in `sync_bases`, one per note-and-version. Concurrent text-box edits merge field-by-field (`mergeBoxData`), and disjoint `documentText` edits merge line-by-line via `mergeDocumentData` (overlapping line edits fall back to a conflict copy). `sync_marks.base` points to it for each device it was agreed with; `sync_digest.base` holds the newest version of each note passed through a sync (so that a mark made later - when the other device shows it has the version - finds it without reading the note again). A base is deleted when no mark and no remembered version points to it (`SyncLibrary.collectBases`: when a mark moves or is forgotten, and for notes that are gone). A note that was worked on live with other devices counts as agreed with them when the session ends (`markNoteAgreed`), and its content then is the base.

Syncs are run: when a device appears in the room, when something was saved (after 20 s), every five minutes, and on "Sync now".

## What the signalling server (and Cloudflare in front of it) can see

| Visible | Why it has to be | What was done to say as little as possible |
|---|---|---|
| That a connection to `/sync/<room>` exists, when it opens and closes, how many are in the room | It relays between them | The room is named after a key that **changes every day** (made from the secret and the date, UTC), so it cannot tell that the same profile came back tomorrow or learn its usual hours from the name; the devices move to the next day's room at midnight |
| The IP address of each device | Any server sees it | Not avoidable without a VPN or a server of your own (`Settings → Live collaboration → My own server`) |
| The public key of the room and a signature | To check that the device knows the secret | Both are one-way: the key says nothing of the secret, and the signature is made for one challenge only |
| The size and timing of the frames | It relays them | Every message is **padded to a multiple of 4096 bytes** before it is sealed, so a greeting, an offer and a connection candidate look alike; keep-alives are a bare `ping` |
| Nothing else: device ids, names, notes, settings, even the kind of message | - | Everything is sealed with XChaCha20-Poly1305 under a key made from the profile secret, which the server never gets. The notes do not pass the server at all (they go over the direct connection, which is encrypted again by WebRTC) |

Also seen by others: the STUN servers used to find a way through a router (`defaultIceServers`) learn the public address of a device when it sets up a direct connection; they see nothing else. A TURN server, if one is added, relays bytes that are sealed twice.

## Someone who tries to get their own device in: what was checked

Assume the attacker may have the link (the profile secret leaked), may sit on the path to the signalling server, or may run the server.

| Attack | What stops it |
|---|---|
| Connects to the room without the secret | The server asks for a signature that only the secret can make; the room is named after the matching public key. Nothing is relayed to or from a device that has not proven it. |
| Has the secret, connects as a new device | Not on the list of devices: refused, unless a link is on offer; then the person on the device that made the link must say yes after comparing six digits. The link works for ten minutes, for one device (it stops being offered after a device joined), and at most three requests wait for an answer at once. |
| Has the secret, uses the id of a device on the list | Its key is not the one on the list: refused. With the right key it would still have to sign a challenge it cannot know. |
| Replays what it recorded | Each meeting signs fresh random numbers of *both* sides, the room, and who signs, so nothing can be replayed or reflected. |
| Has the secret and **sits in the middle of the connection** (the signalling carries the WebRTC offer and answer, so it could put in certificates of its own and relay everything) | The proofs and the six digits include the certificate fingerprints of both ends as each end sees them (`PeerChannel.binding`). With a device in the middle the two ends see different ones, so the proofs fail and the digits differ. |
| Same, while a new device is paired, choosing its random number and key to make the six digits come out the same on both screens | Each side first sends only a hash of its number and key, and reveals them after it has the other's hash: nothing can be chosen after seeing the other side's. Guessing is left: one in a million. |
| A device that answers the link and is not the person's (the new device joins the wrong one) | The new device shows the digits and asks "is it the same?"; until the person says yes nothing is taken over, no note imported and no profile adopted. |
| Pretends to be many devices, or keeps connecting | Attempts per device are spaced out after failures (5 s doubling to 5 min); at most 64 devices are remembered per room. |
| Has been removed | Taken off the list and refused by every device, and the profile has a new secret, so it cannot read the cloud folder or the room from then on. In the old room it is told it was removed and forgets the profile. |
| Adds itself back by sending an old device list | A removal later than the addition wins in the merge, and a known id never takes another key. |
| Reads the secrets off this device | The profile secret and the device secret are in the system's secure storage (Keystore / Keychain / libsecret), not in the database. |

What is **not** protected: a device that is on the list is trusted (it may change or delete any note, and add other devices); if the person says yes to the wrong device after not comparing the digits, it is in; and the signalling server (or Cloudflare) sees that a device with the secret is online when it is.

## Looking for the other devices

Three levels, the person's choice: *nothing* (only "Sync now"), *from time to time* (the device joins the room for a minute when the app starts, comes to the front, and every ten minutes, and syncs if another device is there; the server learns only of these visits), and *always connected* ("Keep my devices in sync automatically"). Two devices that only look from time to time meet when their visits overlap; one that stays connected is always found. While the sync settings are open the status is asked again every 30 seconds. The sync through a cloud folder runs beside this, for devices that are not online at the same time; it does not take the device out of the room. What needs the signalling server: joining the profile, handing over an account, the automatic sync, and working on one note on two devices at the same time (see "Live sessions between the devices"). The folder sync itself never uses it. The settings say so next to each switch. Switching the folder off, renaming it or changing the service takes effect at once: the run that tells the other devices in the old place goes on in the background, after the run under way.

## Locked notes

A locked note (see `NoteLockService`) travels as its **sealed lock** and nothing else, so a note locked after it was synced does not stay readable on the other devices.

* **What is sent**: the lock row (mode, salt, iterations, nonce, `data` = the whole note encrypted under its random data key, `wrapped_key` = that key wrapped under the secret), in `SealedLock` (`sealed_lock.dart`): the bytes `UNILOCK`, a version byte (1 to 3, see below), then JSON with base64 fields. Never the plain note, the secret, the keystore's copy of the data key or the title. A lock made before data keys (no `wrapped_key`) is not sealed in this sense and is left out as before.
* **In the manifest**: the line of a locked note is in its own list (key `locked`), not in `notes`, so a device of an older version does not see it as a note at all (it does not ask for it, and its absence from `notes` is no deletion: deletions are `tombs` only). The sync protocol number is not changed for the same reason; the new key is simply ignored by older devices, which leave locked notes out as they always did. The cloud folder carries the same manifest and a sealed-lock file per locked note (never split into big files); a share (`ScopedSyncLibrary`, plain files) never gets one, not even the id.
* **Version**: locking, a new secret and taking the lock off count as an edit (`LockRepository.touch`), and every save of an open locked note already moves the version, so the usual rule applies: the newer version wins, an edit on both sides keeps the older one as a copy. Before an open note's lock is read for sending, its encrypted copy is brought up to its last save.
* **Devices that cannot read the lock**: locks are made with Argon2id since 0.3.0 (format 2 of `SealedLock`), and versions up to 0.2.2 leave such a note out without a word: what they had of it stays readable there. So a device says which format it reads (`locks`, in the `devices` message and in the manifest in a cloud folder; 0.3.0 does not say it, but is known by `inkPics` in a direct meeting), `SyncLibrary.peerLocks` keeps it, and the list of devices and the dialog that locks a note say which device has to be updated first. When the device is updated, migration 88 sets `got_hlc` to 0, so that every other device sends it everything once. Format 3 binds a lock to its note (AES-GCM associated data): it is read since schema 93 but **not written yet** (`LockRow.writtenAad`), because 0.3.0 to 0.3.2 leave it out in the same silent way, and a lock would change to it by being opened once. It is turned on in a later release, when what people still use reads it; until then `locks` says 3 and the other devices only have to read 2. **A new format for anything that is synced needs the same two things**: a word that says who reads it, and a migration that asks for everything again.
* **Receiving**: a device that has the note in plain replaces it by the lock: the row is stored (marked open until the content is gone, so a stop half way is finished at the next start), then the content is purged (`secure_delete`, the log folded in, the files of pictures and PDFs zeroed), and the history and sound are dropped. Unlocking is always local and needs the secret; the sync never sends plain content for an unlocked note, only the refreshed sealed copy.
* **Flashcards and quizzes** of a locked note travel inside its block (`study.json` of the note file, see `LockedStudy`), not in the deck or study-content messages while it is put away. `locked_study` (ids and digests, no content) says what the block holds: only a row that is there exactly as the block has it is removed, and incoming cards and quiz rows of a note that is put away are refused (removals are taken). Putting a note away with changed cards or quizzes counts as an edit of the note. A device that receives a lock keeps the plain cards it already had until the note is opened and closed there; the note's points leave its saved graphs at once (also from a graph that arrives later, see `scrubGraphs`), and its parts in the study plans are renamed there too (`StudyPlanner.hideLocked`).
* **A note that is open (unlocked) here** is not touched: the session goes on. When it is closed it is sealed, and at the next sync the newer of the two sealed copies wins (the older is kept as a locked copy). The same holds for a plain note taken from a device that took the lock off: it waits until the note is closed here.
* **Taking the lock off** sends the plain note as a normal, newer version; devices that had the lock drop it and keep the content.
* **A conflict** (both devices changed it since they last agreed) keeps the loser's sealed copy as a locked copy: the same lock row under a new id (`SyncLibrary.copyId`, the same on every device), with no title in the lists until it is opened. If the losing side was a plain note (it was edited in plain while the other device locked it) that content cannot be put under the lock, so it is kept as a plain copy. An edit made in plain on a device that had not heard of the lock never undoes it: a plain version takes a lock off only when it grew from the locked version (the device had the lock and took it off); otherwise the lock stays on the note and the plain edit becomes that plain copy, "(from before the sync)", the same on both devices.
* **Not covered**: the "unlock with this device" key of a note is per device; if the lock was replaced by a new secret on another device the old key no longer opens it and the secret is asked for.

## Rolling back the cloud folder

Each device remembers, for every other device, the newest version found in that device's manifest in the folder (`ManifestWatermarks`, setting `sync_manifest_marks`, local). A sealed manifest whose newest version is more than an hour older than that is refused with a warning naming the device (versions count at most a day ahead of the clock, as everywhere); nothing of it is taken. To accept such a folder anyway, take the device out of the profile and add it again. Plain (unsealed) manifests are not trusted and not checked.

## Limits of this version

* A note edited on two devices is merged by its elements; two changes to the same thing in different ways (and a text box edited in the same place) still end up as two notes. Concurrent offline edits to the written document, audio, PDF and banner picture of a note are not merged: changed on both devices they make a copy.
* A device that was offline for more than 30 days when another was taken out is not given the new secret any more and has to be added again. A device taken out is told only in the room of the secret it holds: a second removal before it was told moves the visits to the newer old room, so the first one is then no longer reached. A second removal before everyone has the first new secret leaves devices that still hold the oldest one the same way. Removing a device rotates the profile secret, but does not delete what it already holds and **does not revoke cloud storage credentials** (Nextcloud password, S3 keys, Dropbox/OneDrive/Google Drive refresh tokens) that were already copied to it via cloud-account sync; revoke those at the storage provider.
* **Deletions from another device**: more than 50 notes, folders and graphs to delete in one sync (direct or through the folder) are asked about first (`BulkDeleteGuard`; a card in the device list of the sync settings: "Delete them" / "Keep them"). The question comes at the end of a direct meeting. With no sync screen open, or no answer within five minutes, nothing is deleted and the screen says how many were held back; the next sync asks again. A person who really wants more than 50 notes gone is asked once. Fewer than 50 are applied as before.
* Tasks, templates and styles are not synced.
* Where direct connections are blocked, a TURN server is needed (as for live sessions).

## Working on one note live on two devices

With "Keep my devices in sync automatically" on, each device tells the others (in the sealed room messages, `here`) which notes are
open on its screen. When a note is open on two devices of the profile, the one with the lower id hosts a live session on it
(`CollabService.startOwnHosting`) and the other joins (`joinOwn`) - the same live sessions as for sharing with others, so
wet ink, the page markers and merging work as they do there. What is different is how the devices find each other and who is let in:

* The line is the direct connection between the two devices. `SyncSession` runs its usual first steps on it (each device proves
  its device key over the connection's fingerprints), and only a device that is on the list of the profile is served. The host then
  sends the secret of its session over that proven line, and the line is handed to the live session (`LiveLink`), which seals its
  traffic with that secret on top. Nothing about the session goes through the signalling server, and nobody has to say yes.
* The guest's note and the host's note are merged as for a copy that is opened again after a break: what was drawn or typed on
  either since they last synced stays.
* Closing the note on a device ends its part; if the line is lost the guest connects again (a proven line each time).
* The server learns nothing more than before: which notes are open is only said inside the sealed room messages.

## When the connection drops

A sync over a direct connection can be cut at any point. What keeps it consistent:

* Nothing is half-taken: a note is taken in as a whole, and each note counts as agreed with the other device **as soon as it is taken**
  (not only at the end), so the next meeting does not mistake it for a change made here and does not keep a "from before the sync" copy.
  At the end, only the notes that are the same on both count as agreed: one that was not exchanged (it was open in an editor) does not,
  so that a change made on top of it later is still told from a change made on the other device.
* Taking in a note is one at a time for each note: a sync through the folder and a direct one that bring the same note at once each see
  what the other left.
* Both sides work from the lists (manifests) again at the next meeting, so what was missed is asked for again and nothing is taken twice.
* A device that is silent for 90 seconds in the middle of an exchange is given up on; a failed sync is tried again by itself after a
  growing pause (5, 10, 20, 40 s ..., four times), and when the connection to the signalling server comes back the devices look for each
  other again.
* A live session over a lost connection is joined again by the guest, with a proven line each time.

(`test/devicesync/sync_session_test.dart` cuts the line after every third message and checks that the next meeting finishes the job.)

## Cloud accounts

The cloud accounts of the app (Nextcloud, S3, Dropbox, OneDrive, Google Drive) are handed from one device to the other at the end of a direct sync
(`SyncedAccounts`, `AppAccounts`): the newer change of each account wins, and removing an account removes it on the other devices. They
travel only over the proven, sealed line between two devices of the profile - never through the signalling server and never into a cloud
folder. For Dropbox, OneDrive and Google Drive the refresh token goes (and the app registration if you entered your own); each device asks for its own
short-lived token. Microsoft may replace a refresh token each time it is used; if two devices fall out of step, sign in again on one.
Dropbox now also asks for the permission to read files and list the folder: sign in again once after the update.

## Sync through a cloud folder

For devices that are never online together. *Settings → Sync profile → Sync through a cloud folder* (the choices - on, service, folder
name, encrypted or not - are settings of the profile and reach the other devices like the rest). Code: `lib/cloudsync/`.

* **One writer per file.** Each device writes only its own directory in the folder and reads those of the others, so two devices never
  write the same file. A directory holds the **manifest** (the same lines as for a direct sync), the note files (`n/<id>.<version>`;
  named by version, so a manifest always points to complete files) and the folder pictures.
* **A run** takes in what the others published (the same plan as for a direct sync: newer replaces older, changes on both sides keep
  both, deletions travel, open notes are left alone), then publishes: new files first, the manifest last, old files after that. A run
  that is cut leaves the old manifest and the files it points to in place; the next run finishes. A single note that will not upload (or
  will not be taken in) is reported and left out of the manifest for that run; it does not hold the others back. Runs happen when the app
  starts or comes to the front, every three minutes, half a minute after a change (and again soon after a run during which something
  changed), and on "Sync through the folder now".
* **Encrypted** (default): every file is sealed with a key from the secret of the profile (XChaCha20-Poly1305) and the names are
  keyed hashes, so the cloud holds files nobody can read and learns only how many and how large. **Not encrypted**: the manifest is
  JSON and the notes are `.uninote` files (the cloud folder keeps that name so older versions find them), readable by anyone who can see the folder (but also openable by you). A run reads either kind;
  switching rewrites the files and removes the old kind. In the directory of a device that seals, a file that does not open with the key
  of the profile is refused: whoever can write to the folder cannot put notes (or devices) there. Each sealed file is also tied to the place it is stored at, so the storage provider cannot put one file under another's name (files from before this open without the tie and are tied when they are next written). Not covered: it can still give back an older complete state of the folder.
* **Tries again.** A service that answers "slow down" (429, 503...) or a connection that drops for a moment does not end a run: each request
  is tried again after 1, 4 and 10 seconds (`RetryingFolder`); a "no" (login, storage full) is not.
* **Moving the sync.** The service and the folder name are settings of the profile, so the other devices learn of a change from the
  folder they are using. Before the change takes effect, one more run is made in the old place (with the new choice written), and the
  other devices follow when they read it. What was published somewhere else does not count as published in the new place: it all goes up
  again. Switching the sync off is announced the same way. A device that gets the sync switched on (or moved) by another device makes a
  run soon after, and so does the app after it starts.
* **Services**: Nextcloud (WebDAV), S3-compatible storage, Dropbox, OneDrive, Google Drive (`CloudFolder`; each is an implementation in its
  storage's file). The Dropbox, OneDrive and Google Drive ones are tested against stand-ins of their APIs, not the real services. Dropbox's headers carry
  the path as ASCII escapes, so a folder called "Notizen für Uni" works.

## Signing in with the cloud folder (opt-in)

For a new device, or a browser, where nobody can scan a code or press "yes" on another device: *Settings → Sync profile → Sync through a
cloud folder → Let me sign in with this folder*. Off by default; the link pairing above stays as it was and stays the careful way. Code:
`lib/cloudsync/cloud_sign_in.dart`, UI in `lib/screens/cloud_sign_in_ui.dart`.

**What the person does.** On a device that is in: switch it on (it explains the trade-off first), and keep the **recovery key** that is
shown once (25 characters, `ABCDE-FGHJK-MNPQR-STUVW-XY234`; the app does not keep it). On the new device (first screen, or the sync
settings): *Sign in with your cloud folder* - choose the service, connect the account if it is not connected, check the folder name, type
the key. The notes come over the usual folder sync; the profile id and name are taken over.

**What is in the folder** (a directory `_profile` next to the directories of the devices):

| File | Holds | Who can read it |
|---|---|---|
| `b` (bootstrap) | the secret of the profile, with the id and name of the profile, sealed (XChaCha20-Poly1305) with a key HKDF'd from the recovery key; next to it, in the clear, the *verifier* (a public Ed25519 key made from the recovery key), which is also what the sealed part is tied to | only someone with the recovery key can open the secret |
| `j-<hash>` (one per device) | an **endorsement**: "this id, this public key, this name, added at this time", signed with the private key the recovery key makes; sealed with the key of the profile | devices of the profile; the service sees a name that says nothing |

There is no slow key stretching: the key has about 123 random bits, so there is nothing to guess offline. A wrong or mistyped key does not open the
file (the person is told so, and nothing on the device changes).

**How a device gets in.**

1. The new device opens `b` with the key and takes over the secret, the profile id and name. It starts a list of devices with itself on it, writes its own
   endorsement and reads the others' (a device accepts an endorsement only if the signature checks against the verifier from `b`).
2. It learns who else is in, and who was taken out, from the lists the endorsed devices published in their manifests; a device that another one lists as removed is not asked
   about who else is in. Only then the first run of the folder sync reads the other devices.
3. The devices that were in already look for new endorsements at the start of every run of the folder sync (one listing; files already looked at are skipped by name). The verifier is a
   setting of the profile (`sync_signin_verifier`), so it reaches them sealed through the usual sync and not from the folder: whoever runs the folder cannot swap it. An endorsement that checks
   adds the device to the list, and the devices list it as *signed in with the recovery key*. Removing it works as for any device (it also gives the profile a new secret, which turns signing in off: see above).
   **It is pending for seven days** (as this device saw it come): the list of devices shows it as "waiting for your approval" with *Keep* (a device of the profile signs an approval, the same as for a paired device, and it is not pending any more) and *Revoke* (taking it out, with the new secret). After the week it is a device like any other. The pending flag (`rec`) travels with the entry on the list; the other devices that are not told by the folder only take the device in with an approval.
4. Turning it off writes an empty verifier (it reaches the other devices like any setting) and takes `b` and the endorsements out of the folder. A new key (*Make a new recovery key*) rewrites `b`
   and the endorsements and changes the verifier: the old key stops opening `b` and stops being able to endorse a device.

**What was checked** (`test/cloudsync/cloud_sign_in_test.dart`, `cloud_sign_in_ui_test.dart`):

| Attack | What stops it |
|---|---|
| Reads the folder (the service, or anyone with its files) | `b` is sealed with a key from the recovery key; the endorsements are sealed with the key of the profile. It sees that a Notation sign-in exists and how many devices there are |
| Swaps the verifier in `b` for its own | The sealed part is tied to the verifier (authenticated data): it no longer opens |
| Has the profile secret (a device that was removed) and wants back in | It cannot make an endorsement that checks: that needs the private key of the recovery key. A removal stays: the endorsement it made earlier is not newer than the removal |
| Has the recovery key, but not the folder | Nothing to open |
| Has the recovery key **and** the cloud account | Gets in. That is the trade: this replaces the person's yes on another device. The devices show it and it can be removed |
| A device signs in again after it was taken out | Its new endorsement is later than the removal: it is let back in. (It has the key; the person who removed it knows it is there again from the list.) |

**What it does not do (yet).**

* **Making a new recovery key does not change the profile's secret** (removing a device does: see "Secrets and who can do what" above; it makes a new secret, rewrites the folder under it and turns recovery-key sign-in off until a new key is made).
* A new key reaches a device that had not yet looked at an endorsement made with the old key only through the list of another device that had; otherwise that device signs in again.
* The folder is found by name: the new device uses the name the person types (default `Notation Sync`).
* The Nextcloud account is connected with *Log in with the browser* (Nextcloud's Login Flow v2: the app gets an app password of its own, `lib/sync/nextcloud_login_flow.dart`); entering an app password by hand still works.
* On the web, the service must allow cross-origin requests: Dropbox and OneDrive do; a Nextcloud needs the headers in [nextcloud-on-the-web.md](nextcloud-on-the-web.md); S3 needs a CORS rule on the bucket.

## Live sessions between the devices

The meeting room on the signalling server is the one place where the devices of a profile learn which of them are online and which notes
they have open; the cloud folder only carries the library.

* **Who is in the room.** A device is in the room while the automatic sync is on, and also while a note is open and "Work on a note on two
  devices at the same time" (`sync_live`, on by default) is on. With the automatic sync off, a device that is there only for an open note
  does not sync the library; closing the last note takes it out of the room.
* **What it says.** Every 45 seconds, and at once when the open notes change, a device says it is there and which notes it has open (at
  most 12). With `sync_live` off it does not say which notes are open.
* **What the server learns.** Every message in the room is sealed with a key from the secret of the profile (XChaCha20-Poly1305) with a
  random nonce of its own, and padded to 4096 bytes. The server sees neither the ids of the notes nor of the devices, cannot tell that the
  same note is opened again (the same message never looks the same twice), nor how many notes are open. The name of the room changes every
  day. What it does see: that devices of one profile are connected, from which addresses, and when they send something (a note opened or
  closed makes a message at once).
* **Who hosts.** A note that is open on two devices that are online is worked on live: the device with the lower id hosts, the other
  connects to it directly (WebRTC, set up through the sealed room), proves who it is as in a sync, and is handed the key of the session over
  that line. The session never shows up at the server as a room of its own.
* **The host changes.** The host is always the device with the lowest id among those that have the note open, as the room sees them.
  When that changes - the host closed the note or went away (its session ends on the guests, quietly), or a device with a lower id
  opened it - every device works it out again: the new host starts a session, and a device that hosts or follows another one leaves
  that session and joins the new host. So there is one session per note, also after leaving and opening the note again. The same is
  worked out again when a session ends, when a device that went without a word is taken for gone, and when the connection to the server
  is back.
* **A device that goes without a word** (its app was killed, its network vanished) is noticed within seconds, not after it misses its
  signs of life (about two minutes): the server tells the room that *a* connection closed - not whose - and closes one that was silent
  for 70 seconds the same way. Every device then asks who is still here, and one that does not answer within five seconds is taken for
  gone. A guest that cannot reach its host asks the same.
* **When nobody else is left.** The host saves the note and, with the cloud folder on, runs a sync through it. Every device counts the note
  as agreed with the devices that were in the session when it ended (`SyncLibrary.markNoteAgreed`), so that the copies that follow are
  not taken for a change made on both sides. A device that was not in it, or left before the end, may have changed the note meanwhile:
  it does not count as agreed with it.

