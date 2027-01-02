import 'dart:async';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/page_moves.dart';
import '../util/whole_number.dart';
import 'learning_repository.dart';
import 'locked_study.dart';
import 'package:notation_content/data/note_data.dart';
import 'page_move_repository.dart';

/// One row of `cited_places`: the made item ([madeKind], [madeId]) and a place it rests on.
typedef CitedRow = ({String madeKind, String madeId, CitedPlace place});

/// What the made items cite (the table `cited_places`), for the margin mark "Used in" and for listing the sources of an item. The rows are
/// part of their item: they are written with it, travel with it (in the note file, the deck of cards, the backup) and go with it (triggers).
class CitedPlacesRepository {
  final Database _db;

  CitedPlacesRepository(this._db);

  /// The kinds of made items ([course]: what was made from several notes, of a course or kept with a note).
  static const ai = 'ai', card = 'card', quiz = 'quiz', course = 'course';

  /// The id of a `note_ai` row: the note it is kept with, its kind and its key.
  static String aiId(String noteId, String kind, [String key = '']) => '$noteId/$kind/$key';

  static final _feeds = Expando<StreamController<void>>();

  static StreamController<void> _feedOf(Database db) => _feeds[db] ??= StreamController<void>.broadcast();

  /// Says that rows of [db] changed.
  static void announce(Database db) => _feedOf(db).add(null);

  /// Fires also when pages of a note were moved: what is cited there is on another page now (see [citing]).
  Stream<void> get changes => _feedOf(_db).stream;

  static CitedRow _read(Map<String, Object?> r) => (
        madeKind: r['made_kind'] as String,
        madeId: r['made_id'] as String,
        place: CitedPlace(r['note_id'] as String, page: (r['page'] as int) < 0 ? null : r['page'] as int, anchor: r['anchor'] as String),
      );

  /// Writes [places] as what the item cites. With [replace] they take the place of what was there, else they are added to it. A place in a
  /// locked note that is put away is left out: nothing of such a note is kept in the open.
  Future<void> put(String madeKind, String madeId, Iterable<CitedPlace> places, {bool replace = true, DatabaseExecutor? within}) async {
    final batch = (within ?? _db).batch();
    if (replace) batch.delete('cited_places', where: 'made_kind = ? AND made_id = ?', whereArgs: [madeKind, madeId]);
    for (final p in places) {
      add(batch, madeKind, madeId, p);
    }
    await batch.commit(noResult: true);
    announce(_db);
  }

  /// Adds to [batch] the writing of one place; it writes nothing when the note of the place is locked and put away (see [LockedStudy.closedNotes]).
  static void add(Batch batch, String madeKind, String madeId, CitedPlace p) => batch.rawInsert(
      'INSERT OR IGNORE INTO cited_places (made_kind, made_id, note_id, page, anchor) SELECT ?, ?, ?, ?, ? WHERE NOT EXISTS (SELECT 1 FROM note_locks WHERE note_id = ? AND open = 0)',
      [madeKind, madeId, p.noteId, p.page ?? -1, p.anchor, p.noteId]);

  /// What one item cites.
  Future<List<CitedPlace>> of(String madeKind, String madeId, {DatabaseExecutor? within}) async => [
        for (final r in await (within ?? _db).query('cited_places', where: 'made_kind = ? AND made_id = ?', whereArgs: [madeKind, madeId], orderBy: 'note_id, page, anchor')) _read(r).place,
      ];

  /// What the items of one kind whose ids begin with [prefix] cite, by id.
  Future<Map<String, List<CitedPlace>>> ofPrefix(String madeKind, String prefix) async {
    final out = <String, List<CitedPlace>>{};
    for (final r in await _db.query('cited_places', where: 'made_kind = ? AND substr(made_id, 1, ?) = ?', whereArgs: [madeKind, prefix.length, prefix], orderBy: 'made_id, note_id, page, anchor')) {
      final row = _read(r);
      (out[row.madeId] ??= []).add(row.place);
    }
    return out;
  }

  /// What the flashcards of the deck of [source] cite, by card id.
  Future<Map<String, List<CitedPlace>>> ofSource(String source) async {
    final out = <String, List<CitedPlace>>{};
    // (a deck is also read to purge the copy made before an upgrade, which may be of a schema without the table)
    if ((await _db.rawQuery("SELECT 1 FROM sqlite_master WHERE name = 'cited_places'")).isEmpty) return out;
    for (final r in await _db.rawQuery('SELECT p.* FROM cited_places p JOIN review_cards c ON c.id = p.made_id WHERE p.made_kind = ? AND c.source = ? ORDER BY p.made_id, p.note_id, p.page, p.anchor', [card, source])) {
      final row = _read(r);
      (out[row.madeId] ??= []).add(row.place);
    }
    return out;
  }

  /// Everything that cites note [noteId], on the pages as they are now. ([of] and the others give the places as they are kept, which is
  /// what travels with their items.)
  Future<List<CitedRow>> citing(String noteId) async {
    final rows = [for (final r in await _db.query('cited_places', where: 'note_id = ?', whereArgs: [noteId], orderBy: 'made_kind, made_id, page, anchor')) _read(r)];
    final moves = await PageMoveStore(_db).of(noteId);
    if (moves.isEmpty) return rows;
    final out = <CitedRow>[];
    for (final row in rows) {
      final p = row.place;
      out.add((madeKind: row.madeKind, madeId: row.madeId, place: CitedPlace(p.noteId, page: await _now(moves, row.madeKind, row.madeId, p.page), anchor: p.anchor)));
    }
    return out;
  }

  /// Where [page], as the item ([madeKind], [madeId]) says it, is now: it says it as of when it was made.
  Future<int?> _now(PageMoves moves, String madeKind, String madeId, int? page) async {
    if (page == null) return null;
    int? since;
    if (madeKind == card) {
      final rows = await _db.query('review_cards', columns: ['created_at'], where: 'id = ?', whereArgs: [madeId]);
      if (rows.isNotEmpty) since = wholeNumber(rows.single['created_at']);
    } else if (madeKind == ai) {
      final rows = await _db.query('note_ai', columns: ['created_at'], where: "note_id || '/' || kind || '/' || key = ?", whereArgs: [madeId]);
      if (rows.isNotEmpty) since = wholeNumber(rows.single['created_at']);
    } else {
      final rows = await _db.query('learning_items', columns: ['data', 'updated_at'], where: 'id = ?', whereArgs: [madeId]);
      if (rows.isNotEmpty) since = LearningRepository.pagesSince(LearningRepository.decodeData(rows.single['data']), wholeNumber(rows.single['updated_at']));
    }
    return since == null ? page : moves.current(page, since);
  }
}
