import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../data/page_move_repository.dart';
import '../core/page_moves.dart';
import '../util/whole_number.dart';

/// The changes of the pages of notes (`page_moves`) between devices, the rows of one note at a time, as the evidence log travels (see
/// `MasterySync`): never changed, so a note whose digest of ids differs is sent whole and merged by union, and gone with their note. A
/// device of an older version has no `moves` in its manifest and is sent none: it shows what is kept by page where it was.
class PageMoveSync {
  final Database _db;

  PageMoveSync(this._db);

  /// A digest of the moves of each note: what two devices compare (note id -> digest of its row ids).
  Future<Map<String, String>> digests() async {
    final ids = <String, StringBuffer>{};
    for (final r in await _db.query('page_moves', columns: ['note_id', 'id'], orderBy: 'note_id, id')) {
      (ids[r['note_id'] as String] ??= StringBuffer()).write('${r['id']}\n');
    }
    return {for (final e in ids.entries) e.key: sha1.convert(utf8.encode(e.value.toString())).toString().substring(0, 20)};
  }

  /// The moves of [noteId] as they travel: `[id, at, data]`.
  Future<List<List<Object?>>> rows(String noteId) async => [
        for (final r in await _db.query('page_moves', where: 'note_id = ?', whereArgs: [noteId], orderBy: 'id')) [r['id'], wholeNumber(r['at']), r['data']],
      ];

  static const _maxRows = 100000, _maxData = 1 << 20;

  /// Takes in the moves of [noteId] from another device; the answer is how many were new. What is sent is not trusted.
  Future<int> applyRows(String noteId, List<Object?> theirs) async {
    if (noteId.isEmpty || theirs.length > _maxRows) return 0;
    if ((await _db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['note', noteId])).isNotEmpty) return 0;
    var added = 0;
    await _db.transaction((txn) async {
      for (final t in theirs) {
        if (t is! List || t.length < 3) continue;
        final id = t[0], at = t[1], data = t[2];
        if (id is! String || id.isEmpty || id.length > 100 || at is! int || data is! String || data.length > _maxData) continue;
        Object? json;
        try {
          json = jsonDecode(data);
        } on FormatException {
          continue;
        }
        if (PageMove.fromJson(id, noteId, at, json) == null) continue;
        if ((await txn.query('page_moves', columns: ['id'], where: 'id = ?', whereArgs: [id])).isNotEmpty) continue;
        await txn.insert('page_moves', {'id': id, 'note_id': noteId, 'at': at, 'data': data}, conflictAlgorithm: ConflictAlgorithm.ignore);
        added++;
      }
    });
    if (added > 0) PageMoveStore.announce(_db);
    return added;
  }
}
