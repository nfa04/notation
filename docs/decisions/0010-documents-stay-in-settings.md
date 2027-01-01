# 0010: What a person made stays in the settings table, declared by kind

**Status:** accepted, 2026-12-31.

## Context
Courses, study plans, practice exams, timetables, citations, brushes, saved views, automation rules and conversations are kept as JSON under key prefixes of `settings`, beside the preferences. A table of their own (`documents(kind, id, hlc, json)`) was considered.

## Decision
They stay in `settings`. Every kind is declared in code (`documentKinds` in `lib/core/setting_registry.dart`): its prefix, what it holds of notes, how a removal is written, how two versions are put together. Locking, the sync policy and the clean-up of pictures go by the declarations.

## Alternatives
A `documents` table. Reasons against it:
- Devices of older versions know only settings on the wire, and older builds restore only the tables they know, so the sync and the backup would have to translate between the two for good.
- The documents count in the tens to thousands and are filtered in the app: no index or join is waiting for a table.
- Merging per field does not need one: the clocks are inside the value, where devices of older versions carry them along. A side table with the clocks was considered too: what an older version passes on would reach the next device without them, and the outcome would depend on who synced first.

## Consequences
- A new kind of document is one declaration, which has to say what it holds of notes.
- Values are JSON text: the database checks nothing about them.
- **Look at it again** when something has to be found by content across many documents (an index or a join), when documents of one kind grow to many thousands, or when no version that knows only the settings wire is supported any more.

Sources: `lib/core/setting_registry.dart`, `lib/data/locked_outgoing.dart`, [volume 02](../architecture/02-data-schema-and-storage.md).
