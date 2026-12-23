import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../review/mastery_repository.dart';
import '../util/whole_number.dart';

/// The evidence log (`mastery_log`) between devices, the rows of one note at a time.
///
/// Rows are never changed, so two devices agree when they hold the same rows: what is compared is a digest of the ids of a note's rows,
/// and a note whose digest differs is sent whole and merged by union (a row with an id that is there already is left as it is). There is
/// nothing to resolve, and nothing is sent that the other side has not asked for.
///
/// Rows go with their note. The other devices learn of it by the note's own tombstone (see `NoteRepository.deleteNote`), so this has none
/// of its own: a note that has a tombstone here takes in no rows, and is not asked for.
///
/// A device of an older version knows nothing of this: its manifest has no `mastery`, and it is sent no rows.
class MasterySync {
  final Database _db;

  MasterySync(this._db);

  /// A digest of the rows of each note: what two devices compare (note id -> digest of its row ids).
  Future<Map<String, String>> digests() async {
    final out = <String, String>{};
    String? note;
    var ids = StringBuffer();
    void close() {
      if (note != null) out[note] = sha1.convert(utf8.encode(ids.toString())).toString().substring(0, 20);
    }

    for (final r in await _db.query('mastery_log', columns: ['note_id', 'id'], orderBy: 'note_id, id')) {
      final n = r['note_id'] as String;
      if (n != note) {
        close();
        note = n;
        ids = StringBuffer();
      }
      ids
        ..write(r['id'])
        ..write('\n');
    }
    close();
    return out;
  }

  /// The rows of [noteId] as they travel, in a fixed order: `[id, page, at, score, kind, ref]`.
  Future<List<List<Object?>>> rows(String noteId) async => [
        for (final r in await _db.query('mastery_log', where: 'note_id = ?', whereArgs: [noteId], orderBy: 'id'))
          [r['id'], r['page'] == null ? null : wholeNumber(r['page']), wholeNumber(r['at']), realNumber(r['score']), r['kind'], r['ref']],
      ];

  static const _maxRows = 100000;

  /// Takes in the rows of [noteId] from another device; the answer is how many were new. What is sent is not trusted: a row that is not
  /// of the shape is left out, and so is everything for a note that was deleted here.
  Future<int> applyRows(String noteId, List<Object?> theirs) async {
    if (noteId.isEmpty || theirs.length > _maxRows) return 0;
    if ((await _db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['note', noteId])).isNotEmpty) return 0;
    // (of a note that is locked and put away, no words of its questions are kept)
    final closed = (await _db.query('note_locks', columns: ['note_id'], where: 'note_id = ? AND open = 0', whereArgs: [noteId])).isNotEmpty;
    var added = 0;
    await _db.transaction((txn) async {
      for (final t in theirs) {
        if (t is! List || t.length != 6) continue;
        final id = t[0], page = t[1], at = t[2], score = t[3], kind = t[4], ref = t[5];
        if (id is! String || id.isEmpty || id.length > 100) continue;
        if (page != null && (page is! int || page < 0)) continue;
        if (at is! int || score is! num || !score.isFinite) continue;
        if (kind != MasteryEntry.quiz && kind != MasteryEntry.mock) continue;
        if (ref != null && (ref is! String || ref.length > 200)) continue;
        final n = await txn.insert(
          'mastery_log',
          {'id': id, 'note_id': noteId, 'page': page, 'at': at, 'score': score.toDouble().clamp(0.0, 1.0), 'kind': kind, 'ref': closed && kind == MasteryEntry.quiz ? null : ref},
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        if (n > 0) added++;
      }
    });
    if (added > 0) masteryChangedElsewhere();
    return added;
  }
}
