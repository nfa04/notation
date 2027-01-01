import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// The tables that every database of the app has and that the later steps of an upgrade change (a test that makes an old database
/// by hand makes them with the columns the steps read, and its own tables on top).
/// [savedGraphs]: false for a database from before the graphs were kept (the upgrade makes that table).
Future<void> createCommonOldTables(DatabaseExecutor d, {bool savedGraphs = true}) async {
  if (savedGraphs) await d.execute('CREATE TABLE saved_graphs (id INTEGER PRIMARY KEY AUTOINCREMENT, updated_at INTEGER NOT NULL DEFAULT 0)');
  await d.execute('CREATE TABLE notes (id TEXT PRIMARY KEY, updated_at INTEGER NOT NULL DEFAULT 0)');
  await d.execute('CREATE TABLE folders (id TEXT PRIMARY KEY, updated_at INTEGER NOT NULL DEFAULT 0)');
  await d.execute('CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT, changed_at INTEGER NOT NULL DEFAULT 0)');
  await d.execute('CREATE TABLE sync_marks (peer TEXT NOT NULL, kind TEXT NOT NULL, id TEXT NOT NULL, version INTEGER NOT NULL, meta TEXT NOT NULL DEFAULT \'\', PRIMARY KEY (peer, kind, id))');
  await d.execute('CREATE TABLE sync_digest (id TEXT NOT NULL, version INTEGER NOT NULL, digest TEXT NOT NULL, PRIMARY KEY (id, version))');
  await d.execute('CREATE TABLE sync_lineage (id TEXT PRIMARY KEY, cur INTEGER NOT NULL DEFAULT 0)');
}

/// The tables with what is said in a note and the passages made of it, as every database since version 40 has them (the step to version
/// 94 adds columns and triggers to them).
Future<void> createOldTextTables(DatabaseExecutor d) async {
  await d.execute('CREATE TABLE pdf_text (note_id TEXT NOT NULL, page_index INTEGER NOT NULL, text TEXT NOT NULL, PRIMARY KEY (note_id, page_index))');
  await d.execute('CREATE TABLE ink_text (note_id TEXT NOT NULL, key TEXT NOT NULL, page_index INTEGER NOT NULL, text TEXT NOT NULL, "left" REAL NOT NULL, top REAL NOT NULL, PRIMARY KEY (note_id, key))');
  await d.execute('CREATE TABLE note_audio (id TEXT PRIMARY KEY, note_id TEXT NOT NULL, kind TEXT NOT NULL, title TEXT NOT NULL, created_at INTEGER NOT NULL)');
  await d.execute('CREATE TABLE note_chunks (note_id TEXT NOT NULL, idx INTEGER NOT NULL, page INTEGER, label TEXT NOT NULL, text TEXT NOT NULL, vector BLOB, PRIMARY KEY (note_id, idx))');
  await d.execute('CREATE TABLE note_chunk_state (note_id TEXT PRIMARY KEY, model TEXT NOT NULL, text_hash INTEGER NOT NULL)');
}
