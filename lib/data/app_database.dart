import 'dart:async' show unawaited;
import 'dart:io' show File, FileSystemException;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier, compute, debugPrint, kIsWeb, visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'database_factory_io.dart' if (dart.library.js_interop) 'database_factory_web.dart';
import 'database_schema.dart';
import 'lock_repository.dart';
import 'migration_runner.dart';
import 'scrub_checkpoint.dart';

/// Opens (and creates / migrates) the notes database.
class AppDatabase {
  /// Call once before [open] on desktop; no-op elsewhere is fine to keep.
  static void initFfi() {
    databaseFactory = makeDatabaseFactories().first;
  }

  /// [path] defaults to `notes.db` in the app's data directory; pass
  /// [inMemoryDatabasePath] in tests.
  ///
  /// The integrity check (`PRAGMA quick_check(1)`) reads the whole database, so it holds up the start only when something may have
  /// happened to the file: the run before did not end properly ([uncleanExit], true when that is not known; a phone that stopped the
  /// app out of sight is no such case, see `ErrorLog.setAway`), an upgrade ran, or the
  /// last check failed. Otherwise it runs at most every [checkEvery], [checkDelay] after opening and off this isolate; [onDamaged] is
  /// then told of a failure, and the next start checks before it opens.
  static Future<Database> open({
    String? path,
    bool uncleanExit = true,
    void Function(String message)? onDamaged,
    Duration checkDelay = const Duration(seconds: 20),
  }) async {
    // (the web has no data directory: the database is named, and the browser keeps it)
    final dbPath = path ?? (kIsWeb ? 'notes.db' : p.join((await getApplicationSupportDirectory()).path, 'notes.db'));
    final options = OpenDatabaseOptions(
        version: schemaVersion,
        // cascades and SET NULL only work with this on, and it is per connection
        onConfigure: (db) async {
          await db.rawQuery('PRAGMA busy_timeout = 5000');
          await db.execute('PRAGMA foreign_keys = ON');
          // what is deleted or replaced is overwritten with zeros, on every connection from the start: what a person removes from a note
          // is not left in the file, whether the note is locked at that time or later (see [secureDelete])
          await secureDelete(db);
          // a write-ahead log makes a small change cost one append instead of several syncs of the
          // whole file; NORMAL still survives a crash of the app (only a power cut can lose the last
          // commit). They are asked as queries: some platforms refuse these as statements.
          await db.rawQuery('PRAGMA journal_mode = WAL');
          await db.rawQuery('PRAGMA synchronous = NORMAL');
        },
        onCreate: (db, _) async {
          for (final sql in createStatements) {
            await db.execute(sql);
          }
        },
        // a newer build made this database: its tables are not what this build knows, and writing this build's number into it (which
        // sqflite does when nothing is said) would make the newer build run its upgrades a second time when it opens it again
        onDowngrade: (db, from, to) async => throw StateError(
            'The notes were last opened by a newer version of the app (database version $from, this version knows $to). Install that version again.'),
        onUpgrade: (db, from, to) async {
          for (var v = from; v < to; v++) {
            for (final sql in migrations[v] ?? const <String>[]) {
              // (a column that is there already is skipped after looking at the table; any other error fails the upgrade)
              if (!await _shouldRunIndexMigration(db, sql)) continue;
              await runMigrationStatement(db, sql);
            }
          }
        },
      );
    final factories = makeDatabaseFactories();
    var upgraded = false;
    if (!kIsWeb && path != inMemoryDatabasePath) {
      databaseFactory = factories.first;
      upgraded = await backUpBeforeUpgrade(dbPath);
    }
    // (on the web the first way of running SQLite may be refused by the browser: the next is tried, and what failed is logged)
    Object? failure;
    for (final factory in factories) {
      try {
        final db = await factory.openDatabase(dbPath, options: options);
        databaseFactory = factory;
        if (!kIsWeb && path != inMemoryDatabasePath) {
          await _dropOldDamagedCopy(dbPath);
          final last = await _lastCheck(dbPath);
          if (uncleanExit || upgraded || last == _checkFailed) {
            final rows = await db.rawQuery('PRAGMA quick_check(1)');
            final verdict = rows.isEmpty ? null : rows.first.values.first?.toString();
            if (verdict != 'ok' && !await repairSearchIndex(db, dbPath)) {
              debugPrint('The database failed quick_check(1) ($dbPath): $rows');
              await db.close().catchError((Object _) {});
              await _noteCheck(dbPath, _checkFailed);
              throw StateError(await _damaged(dbPath, verdict));
            }
            await _noteCheck(dbPath, '${DateTime.now().millisecondsSinceEpoch}');
            await dropOldUpgradeCopy(db, dbPath);
          } else if (_checkDue(last, DateTime.now())) {
            backgroundCheck = Future.delayed(checkDelay, () => checkApart(db, dbPath, onDamaged));
            unawaited(backgroundCheck);
          } else {
            await dropOldUpgradeCopy(db, dbPath);
          }
        }
        return db;
      } catch (e) {
        if (e is StateError) rethrow;
        debugPrint('The database could not be opened that way: $e');
        failure ??= e;
      }
    }
    throw failure!;
  }

  /// What `quick_check` says when the full-text index is damaged or does not fit the text it was made from, and nothing is said of the
  /// file itself. The words depend on the version of SQLite: older ones have one sentence, newer ones name what they could not read.
  static final _indexDamage = RegExp(r'^(malformed inverted index for FTS5 table main\.note_fts$|unable to validate the inverted index for FTS5 table main\.note_fts\b|fts5: .*\btable "note_fts"$)');

  /// The one damage that is repaired: every finding of a check of the whole database is [_indexDamage], so every table passed and only
  /// the search index, which is made again from the notes, is wrong. The file is first copied to `<name>.damaged`. In one transaction
  /// the index is emptied, marked to be filled again (see `NoteTextRepository.ensureFtsPopulated`) and the whole database checked
  /// once more; unless that check says `ok`, nothing is changed. False: not repaired, and the caller does what it does for any damage.
  @visibleForTesting
  static Future<bool> repairSearchIndex(Database db, String dbPath) async {
    try {
      final found = await db.rawQuery('PRAGMA quick_check(100)');
      if (found.isEmpty || !found.every((r) => _indexDamage.hasMatch('${r.values.first}'))) return false;
      final copy = '$dbPath.damaged';
      await File(dbPath).copy(copy);
      final wal = File('$dbPath-wal');
      if (await wal.exists()) {
        await wal.copy('$copy-wal');
      } else if (await File('$copy-wal').exists()) {
        await File('$copy-wal').delete();
      }
      await scrubLockedCopy(copy); // (no plain content of a locked note in it)
      if (!await File(copy).exists()) return false;
      await File(copy).setLastModified(DateTime.now());
      await db.transaction((txn) async {
        // (the first makes the index readable again, the second leaves no word of what is deleted in it)
        await txn.execute("INSERT INTO note_fts(note_fts) VALUES('rebuild')");
        await txn.delete('note_fts');
        await txn.execute("INSERT INTO note_fts(note_fts) VALUES('rebuild')");
        await txn.delete('note_search_rows');
        await txn.insert('settings', {'key': 'fts_indexed', 'value': '0'}, conflictAlgorithm: ConflictAlgorithm.replace);
        final after = await txn.rawQuery('PRAGMA quick_check(1)');
        if (after.isEmpty || after.first.values.first != 'ok') throw StateError('the database is still damaged: $after');
      });
      debugPrint('The search index was damaged and is made again. The file as it was: $copy');
      return true;
    } catch (e) {
      debugPrint('The search index could not be repaired: $e');
      return false;
    }
  }

  /// The copy [repairSearchIndex] made is kept as long as the one from before an upgrade.
  static Future<void> _dropOldDamagedCopy(String dbPath) async {
    try {
      final copy = File('$dbPath.damaged');
      if (!await copy.exists() || DateTime.now().difference(await copy.lastModified()) < upgradeCopyKept) return;
      await LockRepository.dropDamagedCopy(dbPath);
    } on FileSystemException catch (e) {
      debugPrint('The copy of the damaged database could not be removed: $e');
    }
  }

  /// Set when the check after the start found the database damaged (see `DatabaseBanner`); false again once the person dismissed the note.
  static final damaged = ValueNotifier<bool>(false);

  /// Set while the database is being rewritten (see `DatabaseCleanup`).
  static final tidying = ValueNotifier<bool>(false);

  /// `PRAGMA secure_delete = ON` for [db], a connection that writes notes: deleted content is zeroed, also in pages that are freed
  /// (`FAST` would leave those as they are). It costs deletes of large rows a write of their size.
  static Future<void> secureDelete(Database db) => db.rawQuery('PRAGMA secure_delete = ON');

  /// How often the database is checked when nothing calls for it sooner.
  static const checkEvery = Duration(days: 7);

  /// The check that runs after the last [open], if one was due (tests wait for it).
  @visibleForTesting
  static Future<void>? backgroundCheck;

  /// What the file beside the database says when the last check did not pass (else it holds the time of the last one that did).
  static const _checkFailed = 'failed';

  static Future<String?> _lastCheck(String dbPath) async {
    try {
      final f = File('$dbPath.checked');
      return await f.exists() ? (await f.readAsString()).trim() : null;
    } on FileSystemException {
      return null;
    }
  }

  static Future<void> _noteCheck(String dbPath, String value) async {
    try {
      await File('$dbPath.checked').writeAsString(value, flush: true);
    } on FileSystemException catch (e) {
      debugPrint('The result of the database check could not be kept: $e');
    }
  }

  /// Whether a check is due at [now] after the one [last] tells of (a time ahead of the clock counts as due).
  static bool _checkDue(String? last, DateTime now) {
    final at = int.tryParse(last ?? '');
    if (at == null) return true;
    final age = now.millisecondsSinceEpoch - at;
    return age < 0 || age >= checkEvery.inMilliseconds;
  }

  static Future<String> _damaged(String dbPath, String? verdict) async {
    final backup = '$dbPath.before-upgrade';
    final hasBackup = await File(backup).exists();
    return 'The notes database ($dbPath) appears to be corrupted (quick_check: ${verdict ?? 'no result'}). '
        '${hasBackup ? 'A pre-upgrade copy exists at $backup.' : 'No pre-upgrade copy was found at $backup.'}';
  }

  /// The weekly check of the open database [db] at [dbPath], on a connection of its own on another isolate (queries of [db] go on).
  /// A check that could not run (the file is busy, say) changes nothing and is tried again at the next start. So does one that does not
  /// start because a locked note is open or being put away, or that stops because one needs the log cut off (see [ScrubCheckpoint]).
  @visibleForTesting
  static Future<void> checkApart(Database db, String dbPath, void Function(String message)? onDamaged) async {
    try {
      if ((await db.rawQuery('SELECT 1 FROM note_locks WHERE open = 1 LIMIT 1')).isNotEmpty) return;
      final giveWay = File(ScrubCheckpoint.giveWayFile(db.path));
      if (await giveWay.exists()) await giveWay.delete();
      final String verdict;
      ScrubCheckpoint.checking = db.path;
      try {
        verdict = await compute(_quickCheck, db.path);
      } finally {
        ScrubCheckpoint.checking = null;
        if (await giveWay.exists()) await giveWay.delete();
      }
      if (verdict == _stopped) return;
      if (verdict == 'ok') {
        await _noteCheck(dbPath, '${DateTime.now().millisecondsSinceEpoch}');
        await dropOldUpgradeCopy(db, dbPath);
        return;
      }
      await _noteCheck(dbPath, _checkFailed);
      onDamaged?.call(await _damaged(dbPath, verdict));
    } catch (e) {
      debugPrint('The database could not be checked: $e');
    }
  }

  /// What [checkTables] gives back when it was asked to stop.
  static const _stopped = 'stopped';

  /// What `quick_check(1)` says of [db], table by table, so that the connection lets go of the database between them: `ok`, what is
  /// wrong, or `stopped` when [stop] says so.
  @visibleForTesting
  static Future<String> checkTables(Database db, bool Function() stop) async {
    final tables = [
      'sqlite_schema',
      for (final r in await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND sql NOT LIKE 'CREATE VIRTUAL%'")) r['name'] as String,
    ];
    for (final table in tables) {
      if (stop()) return _stopped;
      final rows = await db.rawQuery("PRAGMA quick_check('${table.replaceAll("'", "''")}')");
      final verdict = rows.isEmpty ? 'no result' : '${rows.first.values.first}';
      if (verdict != 'ok') return verdict;
    }
    return 'ok';
  }

  /// [checkTables] of the database at [path] on a connection of its own. Throws when it could not be looked at.
  static Future<String> _quickCheck(String path) async {
    Database? db;
    try {
      db = await databaseFactoryFfiNoIsolate.openDatabase(path, options: OpenDatabaseOptions(readOnly: true, singleInstance: false));
      await db.rawQuery('PRAGMA busy_timeout = 5000');
      final giveWay = File(ScrubCheckpoint.giveWayFile(path));
      return await checkTables(db, giveWay.existsSync);
    } on DatabaseException catch (e) {
      // (damage that stops the check itself; any other failure says nothing about the file)
      final text = '$e';
      if (text.contains('malformed') || text.contains('not a database')) return text;
      rethrow;
    } finally {
      await db?.close().catchError((Object _) {});
    }
  }

  static final _createIndex = RegExp(
    r'^\s*CREATE\s+(?:UNIQUE\s+)?INDEX\s+IF\s+NOT\s+EXISTS\s+\S+\s+ON\s+(\w+)\s*\((.+)\)(?:\s+WHERE\s+(.+))?\s*;?\s*$',
    caseSensitive: false,
  );
  static const _sqlKeywords = {'AND', 'OR', 'NOT', 'IS', 'NULL', 'IN', 'LOWER', 'UPPER', 'COALESCE', 'ASC', 'DESC', 'COLLATE', 'NOCASE'};

  /// Skips `CREATE INDEX IF NOT EXISTS` during an upgrade when a partial test database lacks the target table or column.
  static Future<bool> _shouldRunIndexMigration(DatabaseExecutor db, String sql) async {
    final m = _createIndex.firstMatch(sql);
    if (m == null) return true;
    final table = m.group(1)!;
    final cols = {for (final r in await db.rawQuery('PRAGMA table_info($table)')) (r['name'] as String).toLowerCase()};
    if (cols.isEmpty) return false;
    final expr = '${m.group(2)} ${m.group(3) ?? ''}';
    for (final id in RegExp(r'[A-Za-z_]\w*').allMatches(expr)) {
      final token = id.group(0)!;
      if (_sqlKeywords.contains(token.toUpperCase())) continue;
      if (!cols.contains(token.toLowerCase())) return false;
    }
    return true;
  }

  /// The version of the schema a database file says it has (its `user_version`, read from the header without opening it — or via
  /// `PRAGMA user_version` when a `-wal` file is present so uncheckpointed WAL version bumps are seen), or null if there is no such
  /// file or it is not a database.
  static Future<int?> fileVersion(String path) async {
    try {
      final f = await File(path).open();
      final int headerVersion;
      try {
        final header = await f.read(100);
        if (header.length < 100 || String.fromCharCodes(header.sublist(0, 15)) != 'SQLite format 3') return null;
        headerVersion = ByteData.sublistView(header).getUint32(60); // (big-endian, as SQLite writes it)
      } finally {
        await f.close();
      }
      if (!kIsWeb && await File('$path-wal').exists()) {
        Database? db;
        try {
          final factory = makeDatabaseFactories().first;
          db = await factory.openDatabase(path, options: OpenDatabaseOptions(readOnly: true, singleInstance: false));
          await db.rawQuery('PRAGMA busy_timeout = 5000');
          final rows = await db.rawQuery('PRAGMA user_version');
          if (rows.isNotEmpty && rows.first.values.first is int) {
            return rows.first.values.first as int;
          }
        } catch (_) {
          // Fall back to the main header version if the WAL cannot be opened read-only.
        } finally {
          await db?.close().catchError((Object _) {});
        }
      }
      return headerVersion;
    } on FileSystemException {
      return null;
    }
  }

  /// Before an upgrade of the schema, the database (and its write-ahead log, which may hold the last commits) is copied beside it as
  /// `<name>.before-upgrade`: an upgrade that goes wrong half way, or a build with a broken step, leaves a copy to go back to. One copy
  /// is kept, the one from before the last upgrade, and [dropOldUpgradeCopy] deletes it once the upgraded app has run for a week.
  /// Nothing is copied when the database is new or up to date. The copy holds no plain content of a locked note that was open (see
  /// [scrubLockedCopy]).
  /// Gives back whether an upgrade is about to run.
  static Future<bool> backUpBeforeUpgrade(String path) async {
    final version = await fileVersion(path);
    if (version == null || version == 0 || version >= schemaVersion) return false;
    final copy = '$path.before-upgrade';
    try {
      await File(path).copy(copy);
      final wal = File('$path-wal');
      if (await wal.exists()) {
        await wal.copy('$copy-wal');
      } else {
        await File('$copy-wal').delete().catchError((Object _) => File('$copy-wal'));
      }
      await scrubLockedCopy(copy);
      debugPrint('The database (version $version) was copied to $copy before its upgrade to version $schemaVersion');
    } on FileSystemException catch (e) {
      // (no room for the copy: the upgrade goes ahead, as it did before there were copies)
      debugPrint('The database could not be copied before its upgrade: $e');
    }
    return true;
  }

  /// Takes the content of every locked note that is marked open out of the copy at [copy] (and its pictures' rows, text and the rest,
  /// zeroed as they are deleted): a note is open when the app stopped, so its plain content is in the file that was copied. Each such
  /// note is still in the copy as its encrypted block, as of the last time it was put away. The notes of the database itself are not
  /// touched (the app puts them away when it starts, see `NoteLockService.startup`).
  static Future<void> scrubLockedCopy(String copy) async {
    Database? db;
    try {
      db = await databaseFactory.openDatabase(copy, options: OpenDatabaseOptions(singleInstance: false));
      await db.rawQuery('PRAGMA busy_timeout = 5000');
      await secureDelete(db);
      final hasLocks = (await db.rawQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'note_locks'")).isNotEmpty;
      if (hasLocks) {
        final repo = LockRepository(db);
        final open = await db.query('note_locks', columns: ['note_id'], where: 'open = 1');
        for (final r in open) {
          await repo.purgeContent(r['note_id'] as String);
          await db.update('note_locks', {'open': 0}, where: 'note_id = ?', whereArgs: [r['note_id']]);
        }
        if (open.isNotEmpty) {
          await db.execute('VACUUM');
        }
      }
      if (!await ScrubCheckpoint.cut(db)) throw StateError('its log could not be cut off');
    } catch (e) {
      // (a copy that cannot be cleaned is not kept: better none than one with a locked note in plain)
      debugPrint('The copy before the upgrade could not be cleaned of open locked notes, it is removed: $e');
      await db?.close().catchError((Object _) {});
      db = null;
      for (final f in [copy, '$copy-wal', '$copy-shm']) {
        await File(f).delete().catchError((Object _) => File(f));
      }
    } finally {
      await db?.close().catchError((Object _) {});
    }
  }

  /// How long the copy from before an upgrade is kept once the upgraded app runs.
  static const upgradeCopyKept = Duration(days: 7);

  /// Deletes the copy made before the last upgrade (`<name>.before-upgrade`) when the upgraded app has been running for
  /// [upgradeCopyKept]: it is a database with notes in it that nobody should have to remember to remove. The time of the first run
  /// with this copy is kept in the settings (with the copy's own time, so that a newer copy starts again).
  static Future<void> dropOldUpgradeCopy(Database db, String path, {DateTime? now}) async {
    const key = 'upgrade_copy_first_run';
    try {
      final copy = File('$path.before-upgrade');
      final rows = await db.query('settings', where: 'key = ?', whereArgs: [key]);
      if (!await copy.exists()) {
        if (rows.isNotEmpty) await db.delete('settings', where: 'key = ?', whereArgs: [key]);
        return;
      }
      final stamp = (await copy.lastModified()).millisecondsSinceEpoch;
      final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
      final kept = rows.isEmpty ? null : (rows.single['value'] as String).split(':');
      final first = kept != null && kept.length == 2 && kept[0] == '$stamp' ? int.tryParse(kept[1]) : null;
      if (first == null) {
        await db.insert('settings', {'key': key, 'value': '$stamp:$nowMs', 'changed_at': nowMs}, conflictAlgorithm: ConflictAlgorithm.replace);
        return;
      }
      if (nowMs - first < upgradeCopyKept.inMilliseconds) return;
      for (final f in ['$path.before-upgrade', '$path.before-upgrade-wal', '$path.before-upgrade-shm']) {
        await File(f).delete().catchError((Object _) => File(f));
      }
      await db.delete('settings', where: 'key = ?', whereArgs: [key]);
    } catch (e) {
      debugPrint('The copy before the upgrade could not be checked: $e');
    }
  }
}
