import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../l10n/language.dart';

/// Big blobs (the encrypted copy of a locked note, saved templates, the pictures of cards) kept as files named by the SHA-256 of their
/// bytes, `<root>/<first two letters>/<sha>`, with only that name in the database. A file appears only whole: it is written as
/// `<name>.<random>.part` and renamed, so a crash leaves a stray `.part` (swept later) and never a torn blob.
///
/// Not on the web: the browser's file system is a copy kept in memory and IndexedDB, and [shared] stays null there, which keeps every
/// blob in its SQLite column as before. Every reader and writer takes the store as optional and works inline without one.
class ContentStore {
  /// The store the app uses, set at start-up ([install]); null on the web and in tests that do not ask for one.
  static ContentStore? shared;

  final Directory root;
  Future<void> _tail = Future<void>.value();

  ContentStore(this.root);

  /// Runs [action] serially against other mutations and sweeps on this store.
  Future<T> synchronized<T>(Future<T> Function() action) {
    final run = _tail.then((_) => action());
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }

  /// Makes the store in the app's data directory, sets [shared] and starts [BlobKeeper] a while later (it moves what is still in the
  /// database and sweeps files nothing refers to).
  static Future<void> install(Database db, {Duration keeperDelay = const Duration(seconds: 25)}) async {
    final store = ContentStore(Directory(p.join((await getApplicationSupportDirectory()).path, 'blobs')));
    shared = store;
    Timer(keeperDelay, () => unawaited(BlobKeeper.run(db, store)));
  }

  static final _name = RegExp(r'^[0-9a-f]{64}$');

  static String hashOf(List<int> bytes) => sha256.convert(bytes).toString();

  File fileOf(String sha) {
    if (!_name.hasMatch(sha)) throw ArgumentError('not a SHA-256: $sha');
    return File(p.join(root.path, sha.substring(0, 2), sha));
  }

  /// Keeps [bytes]; the answer is their SHA-256. A file that is there with the right size is taken as the same (a name is the hash,
  /// and files only appear whole); [force] writes it again.
  Future<String> put(Uint8List bytes, {bool force = false}) => synchronized(() async {
        final sha = hashOf(bytes);
        final file = fileOf(sha);
        if (!force) {
          try {
            if (await file.length() == bytes.length) {
              try {
                await file.setLastModified(DateTime.now());
              } on FileSystemException {
                // best-effort touch
              }
              return sha;
            }
          } on FileSystemException {
            // not there yet
          }
        }
        await file.parent.create(recursive: true);
        final part = File('${file.path}.${Random.secure().nextInt(1 << 30).toRadixString(36)}.part');
        try {
          final out = await part.open(mode: FileMode.write);
          try {
            await out.writeFrom(bytes);
            await out.flush();
          } finally {
            await out.close();
          }
          await part.rename(file.path);
        } catch (_) {
          try {
            if (await part.exists()) await part.delete();
          } catch (_) {}
          rethrow;
        }
        return sha;
      });

  /// The bytes named [sha], checked against it; null if there is no such file, a [StateError] if the file is not what its name says.
  Future<Uint8List?> get(String sha) async {
    final Uint8List bytes;
    try {
      bytes = await fileOf(sha).readAsBytes();
    } on FileSystemException {
      return null;
    }
    if (hashOf(bytes) != sha) throw StateError(tr('A stored file is damaged ({name}).', {'name': sha}));
    return bytes;
  }

  Future<void> delete(String sha) => synchronized(() => _deleteUnlocked(sha));

  Future<void> _deleteUnlocked(String sha) async {
    try {
      await fileOf(sha).delete();
    } on FileSystemException {
      // gone already
    }
  }

  /// Every file of the store (names and files), `.part` leftovers included.
  Stream<File> files() async* {
    if (!await root.exists()) return;
    await for (final d in root.list()) {
      if (d is! Directory) continue;
      await for (final f in d.list()) {
        if (f is File) yield f;
      }
    }
  }
}

/// A column that holds a big blob and the column that names its file instead.
class BlobColumn {
  final String table, key, data, sha;

  /// Whether [data] may be NULL (else a blob that moved to a file leaves an empty one there).
  final bool nullable;

  const BlobColumn(this.table, this.key, this.data, this.sha, {this.nullable = false});

  static const lockData = BlobColumn('note_locks', 'note_id', 'data', 'data_sha', nullable: true);
  static const template = BlobColumn('templates', 'id', 'data', 'data_sha');
  static const cardPicture = BlobColumn('card_pictures', 'id', 'png', 'png_sha');
  static const all = [lockData, template, cardPicture];

  static BlobColumn? forTable(String table) {
    for (final c in all) {
      if (c.table == table) return c;
    }
    return null;
  }

  /// The two columns to write for [bytes]: in a file of [store] (written first) with the name in [sha], or, without a store, inline.
  Future<Map<String, Object?>> pack(ContentStore? store, Uint8List? bytes) async {
    if (bytes == null) return {data: null, sha: null};
    if (store == null) return {data: bytes, sha: null};
    return {data: nullable ? null : Uint8List(0), sha: await store.put(bytes)};
  }

  /// The blob of a row (which has [data] and [sha] among its columns); null if it has none, a [StateError] if its file is lost.
  Future<Uint8List?> unpack(ContentStore? store, Map<String, Object?> row) async {
    final name = row[sha] as String?;
    if (name == null) {
      final inline = row[data];
      return inline == null ? null : Uint8List.fromList(inline as List<int>);
    }
    final bytes = await store?.get(name);
    if (bytes == null) throw StateError(tr('A stored file is missing ({name}).', {'name': '$name'}));
    return bytes;
  }

  /// The names of the files rows of this column point to ([db] may lack the table or the column: then none).
  Future<Set<String>> references(DatabaseExecutor db) async {
    final columns = {for (final r in await db.rawQuery('PRAGMA table_info($table)')) r['name'] as String};
    if (!columns.contains(sha)) return {};
    return {for (final r in await db.rawQuery('SELECT $sha AS s FROM $table WHERE $sha IS NOT NULL')) r['s'] as String};
  }

  /// Deletes the file [name] if no row of any column points to it any more (and does nothing if that cannot be found out).
  static Future<void> release(DatabaseExecutor db, ContentStore? store, String? name) async {
    if (store == null || name == null) return;
    try {
      Future<bool> isReferenced(DatabaseExecutor exec) async {
        for (final c in all) {
          if ((await c.references(exec)).contains(name)) return true;
        }
        return false;
      }

      if (db is Database) {
        await db.transaction((txn) async {
          if (await isReferenced(txn)) return;
          await store.delete(name);
        });
      } else {
        if (await isReferenced(db)) return;
        await store.delete(name);
      }
    } catch (e) {
      debugPrint('A stored file could not be released: $e');
    }
  }

  /// The name of the file of row [id], read before the row changes (null: none).
  Future<String?> shaOf(DatabaseExecutor db, String id) async {
    try {
      final rows = await db.query(table, columns: [sha], where: '$key = ?', whereArgs: [id]);
      return rows.isEmpty ? null : rows.first[sha] as String?;
    } on DatabaseException {
      return null;
    }
  }
}

/// Moves blobs that are still in the database into the store, row by row and in no hurry, and removes files no row points to.
/// Safe to stop at any moment: a row points to a file only after the file is whole and was read back and checked; until then the
/// row's own bytes are what is read. Run again, it goes on.
class BlobKeeper {
  /// Moves what is inline. Returns how many blobs moved. [shouldStop] is asked between rows.
  static Future<int> moveAll(Database db, ContentStore store, {bool Function()? shouldStop}) async {
    var moved = 0;
    for (final c in BlobColumn.all) {
      try {
        final columns = {for (final r in await db.rawQuery('PRAGMA table_info(${c.table})')) r['name'] as String};
        if (!columns.contains(c.sha) || !columns.contains(c.data)) continue;
        final skip = <String>{};
        while (shouldStop?.call() != true) {
          final rows = await db.rawQuery(
              'SELECT ${c.key} AS k, ${c.data} AS d FROM ${c.table} WHERE ${c.sha} IS NULL AND ${c.data} IS NOT NULL AND length(${c.data}) > 0 '
              '${skip.isEmpty ? '' : 'AND ${c.key} NOT IN (${List.filled(skip.length, '?').join(',')}) '}LIMIT 1',
              skip.toList());
          if (rows.isEmpty) break;
          final id = rows.single['k'] as String;
          final bytes = Uint8List.fromList(rows.single['d'] as List<int>);
          try {
            var sha = await store.put(bytes);
            Uint8List? back;
            try {
              back = await store.get(sha);
            } on StateError {
              back = null;
            }
            if (back == null || !_sameBytes(back, bytes)) {
              sha = await store.put(bytes, force: true);
              back = await store.get(sha);
            }
            if (back == null || !_sameBytes(back, bytes)) {
              skip.add(id);
              continue;
            }
            final updated = await db.transaction((txn) async {
              final current = await txn.query(c.table, columns: [c.data, c.sha], where: '${c.key} = ?', whereArgs: [id]);
              if (current.isEmpty) return false;
              final row = current.single;
              if (row[c.sha] != null) return false;
              final raw = row[c.data];
              if (raw is! List<int>) return false;
              final currentBytes = raw is Uint8List ? raw : Uint8List.fromList(raw);
              if (!_sameBytes(currentBytes, bytes)) return false;
              final n = await txn.update(
                c.table,
                {c.data: c.nullable ? null : Uint8List(0), c.sha: sha},
                where: '${c.key} = ? AND ${c.sha} IS NULL',
                whereArgs: [id],
              );
              return n > 0;
            });
            if (updated) moved++;
            if (!updated) skip.add(id); // (changed meanwhile: the next run looks again)
          } catch (e) {
            debugPrint('A blob of ${c.table} could not be moved: $e');
            skip.add(id);
          }
        }
      } catch (e) {
        debugPrint('Moving the blobs of ${c.table} failed: $e');
      }
    }
    return moved;
  }

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Deletes the files (and stray `.part` files) nothing points to that are older than [age] (a file is written before the row that
  /// points to it). Deletes nothing if any table cannot be read. Returns how many files went.
  static Future<int> sweep(Database db, ContentStore store, {Duration age = const Duration(minutes: 10), DateTime? now}) async {
    final Set<String> used;
    try {
      used = await db.transaction((txn) async => {for (final c in BlobColumn.all) ...await c.references(txn)});
    } catch (e) {
      debugPrint('The stored files were not swept: $e');
      return 0;
    }
    final limit = (now ?? DateTime.now()).subtract(age);
    return store.synchronized(() async {
      var deleted = 0;
      await for (final f in store.files()) {
        try {
          final name = p.basename(f.path);
          if (used.contains(name)) continue;
          if ((await f.lastModified()).isAfter(limit)) continue;
          await f.delete();
          deleted++;
        } on FileSystemException {
          // gone, or busy: next time
        }
      }
      return deleted;
    });
  }

  static Future<void> run(Database db, ContentStore store) async {
    try {
      await moveAll(db, store);
      await sweep(db, store);
    } catch (e) {
      debugPrint('The blob keeper stopped: $e');
    }
  }
}
