# 0003: A locked note is unpacked into the database while it is open

**Status:** accepted.

## Context
A locked note is kept encrypted. While it is open, the editor, search within it, study tools and saving have to work on it.

## Decision
Opening puts the note's content back into the normal tables, "like any note". Every save writes the encrypted copy again, so that the copy is current whenever the app stops. Closing takes the content out of the database again, and start-up does the same for what an earlier run left open.

Why it is unpacked, instead of being served from memory: reason not recorded beyond that.

## Alternatives
None recorded.

## Consequences
- The rest of the app needs no second path for locked notes.
- Every table that holds note content must be covered by the purge (`LockRepository.purgeContent`, `LockedStudy`, `HiddenText`).
- The whole-library backup works on a copy with the open notes put away (`OpenNotesCopy`).
- Closing does real work: purging, rebuilding the search index and wiping files.

Sources: `NoteLockService` in `lib/lock/note_lock_service.dart`, [volume 03](../architecture/03-security-and-locking.md).
