# 0017: An open locked note stays in the database

**Status:** accepted. It adds to [0003](0003-locked-note-unpacked-while-open.md).

## Context
A locked note could be opened into memory, or into a database of its own, instead of into the tables of `notes.db`.

## Decision
Opening unpacks the note into the normal tables, and putting it away takes it out again.

- The editor, the saving, the study tools and the export read and write through the one database. A second store for one kind of note would need every such path twice, and a path that is missed would write to the wrong one or lose what was typed.
- The removal of a note's content from every table is needed in any case: a note is an ordinary one before it is locked and after the lock is taken off.
- A temporary table would stand in front of the real one for the whole connection, and an attached database would need its name in every query.
- What survives a stop of the app is the encrypted copy, which is written again as the note is edited.

## Alternatives
An in-memory database with the same schema for each open locked note; an attached in-memory database; temporary tables.

## Consequences
Every table that holds content of a note belongs in the purge, which `test/security/lock_purge_guard_test.dart` checks. The question can be taken up again once the editor writes through one interface of its own.
