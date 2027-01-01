import 'dart:io' show File;

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb, visibleForTesting;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'app_database.dart';
import 'scrub_checkpoint.dart';

/// What became of a [DatabaseCleanup.run].
enum CleanupResult {
  /// Nothing to do: it ran before, or no note is or was locked.
  notDue,

  /// Too little free space: tried again at a later start.
  noRoom,

  /// A part of it did not run (the file was in use, say): tried again at a later start.
  failed,

  done,
}

/// Rewrites the database file of a library once (and the copy from before an upgrade beside it), so that it holds nothing but what is
/// in its tables: the search index is rebuilt, the file is written anew (`VACUUM`) and the log is cut off. From then on deleted content
/// is zeroed as it goes ([AppDatabase.secureDelete]), so it is needed only for a file that has content deleted without that.
///
/// It is due when a note is locked, or from the first lock on ([markDue]). That it ran is kept in the database itself, written only
/// after all of it did: a run that is stopped half way (each step is one SQLite carries out completely or not at all) is done again.
class DatabaseCleanup {
  /// The setting that says where it stands: `due`, or `done`. It is of this file alone: not synced, not in a backup.
  static const stateKey = 'db_cleanup';

  /// Free space asked for beyond twice the size of the file (the new file and the log each take up to its size).
  static const margin = 64 * 1024 * 1024;

  /// Says that the clean-up is due, unless it ran. Called where a note is locked.
  static Future<void> markDue(DatabaseExecutor db) =>
      db.insert('settings', {'key': stateKey, 'value': 'due'}, conflictAlgorithm: ConflictAlgorithm.ignore);

  static Future<bool> due(DatabaseExecutor db) async {
    final state = await db.query('settings', columns: ['value'], where: 'key = ?', whereArgs: [stateKey]);
    if (state.isNotEmpty) return state.single['value'] != 'done';
    return (await db.rawQuery('SELECT 1 FROM note_locks WHERE mode != 0 LIMIT 1')).isNotEmpty;
  }

  /// Stands for the app being stopped just before the result is kept (tests).
  @visibleForTesting
  static void Function()? beforeDone;

  /// Cleans [db] if it is due. [hasRoom] tells whether so many bytes can be written beside the file at a path. Other use of [db] waits
  /// while this runs, so the caller picks a quiet moment.
  static Future<CleanupResult> run(Database db, {required Future<bool> Function(String path, int bytes) hasRoom}) async {
    try {
      if (!await due(db)) return CleanupResult.notDue;
      await markDue(db); // (it stays due when the lock that made it so is gone by the next try)
      final path = db.path;
      // (the copy of a damaged file, see `AppDatabase.repairSearchIndex`, cannot be rewritten: it goes)
      if (!kIsWeb && path != inMemoryDatabasePath) {
        for (final f in ['$path.damaged', '$path.damaged-wal', '$path.damaged-shm']) {
          if (await File(f).exists()) await File(f).delete();
        }
      }
      final copy = !kIsWeb && path != inMemoryDatabasePath ? File('$path.before-upgrade') : null;
      final hasCopy = copy != null && await copy.exists();
      var size = await _size(db);
      if (hasCopy && await copy.length() > size) size = await copy.length();
      if (!await hasRoom(path, 2 * size + margin)) return CleanupResult.noRoom;
      await _rewrite(db);
      if (!await ScrubCheckpoint.run(db)) return CleanupResult.failed;
      if (hasCopy && !await _rewriteCopy(copy)) return CleanupResult.failed;
      beforeDone?.call();
      await db.insert('settings', {'key': stateKey, 'value': 'done'}, conflictAlgorithm: ConflictAlgorithm.replace);
      return CleanupResult.done;
    } catch (e) {
      debugPrint('The database could not be tidied: $e');
      return CleanupResult.failed;
    }
  }

  static Future<int> _size(Database db) async {
    Future<int> pragma(String name) async => (await db.rawQuery('PRAGMA $name')).first.values.first as int;
    return await pragma('page_count') * await pragma('page_size');
  }

  static Future<void> _rewrite(Database db) async {
    if ((await db.rawQuery("SELECT 1 FROM sqlite_master WHERE name = 'note_fts'")).isNotEmpty) {
      try {
        await db.execute("INSERT INTO note_fts(note_fts) VALUES('rebuild')");
      } on DatabaseException catch (e) {
        if (!'$e'.contains('no such module')) rethrow; // FTS5 unavailable in this environment.
      }
    }
    await db.execute('VACUUM');
  }

  /// The copy from before an upgrade, kept for a week (see [AppDatabase.dropOldUpgradeCopy]), which counts from the time of the file:
  /// that time is left as it was.
  static Future<bool> _rewriteCopy(File file) async {
    final changed = await file.lastModified();
    final copy = await databaseFactory.openDatabase(file.path, options: OpenDatabaseOptions(singleInstance: false));
    final bool cut;
    try {
      await copy.rawQuery('PRAGMA busy_timeout = 5000');
      await AppDatabase.secureDelete(copy);
      await _rewrite(copy);
      cut = await ScrubCheckpoint.cut(copy);
    } finally {
      await copy.close();
    }
    await file.setLastModified(changed);
    return cut;
  }
}
