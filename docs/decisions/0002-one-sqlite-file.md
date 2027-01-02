# 0002: One SQLite database file

**Status:** accepted.

## Context
Notes, study data, sync state, the search index and settings all have to be stored on every platform, the browser included.

## Decision
One database, `notes.db`. Large files (PDFs, pictures, sound, encrypted copies) lie on disk beside it and are named by rows.

Reason not recorded.

## Alternatives
None recorded.

## Consequences
- Foreign keys, cascades and triggers work across all tables, and one transaction can change them together.
- The backup copies the whole database with `VACUUM INTO` and then takes out what must not be in it.
- One schema version and one migration list cover everything.
- The integrity check at start-up covers the whole file.

Sources: `lib/data/app_database.dart`, `lib/data/database_schema.dart`, [volume 02](../architecture/02-data-schema-and-storage.md).
