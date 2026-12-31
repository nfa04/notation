import 'dart:async';
import 'dart:io' show File, FileSystemException;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Folds the write-ahead log into the database file and cuts it off, after content was taken out: until then both files still hold the
/// pages as they were. SQLite does not do it while another connection reads, and says so only in the row it answers with (`busy`), so
/// every such place goes through here. One that did not get through is remembered in the database ([pendingKey]), tried again every
/// [retryEvery], and at the next start ([finishPending]), until it did.
class ScrubCheckpoint {
  /// The setting that says a checkpoint is still owed. It is of this file alone: not synced, not in a backup.
  static const pendingKey = 'db_checkpoint_pending';

  static const retryEvery = Duration(seconds: 10);

  /// The database a check of its own connection is reading right now (set by `AppDatabase.checkApart`).
  static String? checking;

  /// The file that asks that check to stop reading.
  static String giveWayFile(String dbPath) => '$dbPath.give-way';

  static Timer? _timer;

  /// Says that a checkpoint is owed, for a change that is about to be made: an app that stops before [run] does it at the next start.
  static Future<void> markPending(DatabaseExecutor db) async {
    try {
      await db.insert('settings', {'key': pendingKey, 'value': '1'}, conflictAlgorithm: ConflictAlgorithm.ignore);
    } on DatabaseException catch (e) {
      debugPrint('The owed checkpoint could not be noted: $e'); // (a copy without settings, say)
    }
  }

  /// One checkpoint of [db], asking a check that reads it to stop first. False when it did not get through.
  static Future<bool> cut(Database db) async {
    if (checking == db.path) {
      try {
        await File(giveWayFile(db.path)).writeAsString('', flush: true);
      } on FileSystemException catch (e) {
        debugPrint('The database check could not be asked to stop: $e');
      }
    }
    // (with `busy_timeout` set, SQLite itself waits that long for a reader before it gives up)
    for (var attempt = 0; attempt < 2; attempt++) {
      if (attempt > 0) await Future<void>.delayed(const Duration(milliseconds: 200));
      try {
        final rows = await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
        if (rows.isEmpty || rows.first['busy'] == 0) return true;
      } on DatabaseException catch (e) {
        debugPrint('The log could not be cut off: $e');
      }
    }
    return false;
  }

  /// [cut], remembered and repeated until it gets through. Gives back whether it did at once.
  static Future<bool> run(Database db) async {
    await markPending(db);
    if (await cut(db)) {
      await _done(db);
      return true;
    }
    await markPending(db); // (another one that got through meanwhile must not take this one off the list)
    _timer?.cancel();
    _timer = Timer.periodic(retryEvery, (_) async {
      try {
        if (!db.isOpen) {
          _stop();
        } else if (await cut(db)) {
          await _done(db);
        }
      } catch (e) {
        debugPrint('The log could not be cut off: $e');
        _stop(); // (the next start takes it up)
      }
    });
    return false;
  }

  /// Does a checkpoint that is still owed (at the start of the app). False when it stays owed.
  static Future<bool> finishPending(Database db) async {
    final owed = await db.query('settings', where: 'key = ?', whereArgs: [pendingKey]);
    return owed.isEmpty || await run(db);
  }

  static Future<void> _done(Database db) async {
    _stop();
    try {
      await db.delete('settings', where: 'key = ?', whereArgs: [pendingKey]);
    } on DatabaseException catch (e) {
      debugPrint('The owed checkpoint could not be taken off: $e');
    }
  }

  static void _stop() {
    _timer?.cancel();
    _timer = null;
  }
}
