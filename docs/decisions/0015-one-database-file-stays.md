# 0015: The index and sync tables stay in the one database file

**Status:** accepted. [0002](0002-one-sqlite-file.md) stays valid; this records a measured look at splitting it.

## Context
Much of `notes.db` is made again from the notes (the full-text index, passages and their embeddings, text read from PDFs), and the sync keeps state of its own. Moving these into an `index.db` or a `sync.db` would make the file that holds the notes smaller and faster to copy and check.

## Measurements
Synthetic libraries, SQLite 3.46.1 on a Linux laptop, cold cache. 1,000 notes of 600 strokes, 20 PDF pages and 55 passages each made 614 MB: strokes 268, passages 228, full-text index 72, PDF text 42, rest 5. That is a PDF-heavy library; a handwritten one has far less to move. The 5,000-note library was built with half that content per note (1,551 MB: strokes 668, passages 559, full-text index 194, PDF text 104, rest 25).

Times as one file, and without the index tables:

| | 1,000 notes | 5,000 notes |
| --- | --- | --- |
| Copy before an upgrade | 5.1 s / 1.0 s | 6.3 s / 2.7 s |
| `VACUUM INTO` (a backup, when a note is locked) | 11.8 s / 1.4 s | 18 s / 4.4 s |
| `quick_check` | 26 s / 13 s | 181 s / 50 s |
| Saving a stroke | 0.05 ms / 0.08 ms | 0.05 ms / 0.07 ms |

The backup file would not get smaller: it never carried the made tables. Saving a written document did get slower with the size of the library (27 to 38 ms at 1,000, 90 to 131 ms at 5,000), because rows of the full-text index were found by reading all of them. That is fixed in the one file by `note_search_rows` (under 1 ms).

## Decision
No `index.db` and no `sync.db`.

## Alternatives
Moving the made tables to an attached `index.db`, or the sync tables to a `sync.db`. Against both:
- With write-ahead logging a commit is not atomic across attached files.
- A lock has to remove a note's content everywhere; a second file is a second place for that to be incomplete.
- Triggers cannot cross files, and the probes of `sqlite_master` would not see an attached file's tables.
- Attaching gains no time on a write.
- The sync's marks and tombstones must roll back together with the data they describe.

## Consequences
The copy before an upgrade and the integrity check grow with the made tables. They are to be dealt with where they arise (the copy, the check), not by splitting the file.

What would change the decision: copies or checks on real devices that are too slow even after such changes; a platform on which one large file fails (the browser's storage, say); or a kind of damage that keeps reaching the notes through the made tables.

## The sync's merge bases
`sync_bases` holds a slim copy of each synced note (strokes and text, no PDF, pictures as marks) to merge three ways. Estimated from synthetic notes of 40 points a stroke (zip of the stroke file and manifest, not a real synced library): 140 to 210 KB for a note of 600 strokes, 71 to 105 KB for 300, 15 to 22 KB for annotated slides, so 140 to 210 MB on the 1,000-note library above. Moving them to files would keep those bytes and add a second lifecycle (lock, clean-up, copies), so they stay. The saving would lie in keeping a digest of each stroke instead of the stroke, as the merge only asks whether a stroke changed (about 20 KB instead of 140 to 210, not measured). That is not built: today the digests are computed at the merge by one version of the app, while stored ones would have to stay the same across versions, or unchanged strokes would count as changed on both sides.
