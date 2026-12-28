import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/new_id.dart';
import '../core/page_moves.dart';
import '../util/whole_number.dart';
import 'cited_places_repository.dart';

/// The changes of the pages of notes (table `page_moves`, see [PageMove]): only added to, gone with their note, and between devices a
/// union by id (see `PageMoveSync`). The repositories of what is kept by page read them to say where it is now.
class PageMoveStore {
  final Database _db;

  PageMoveStore(this._db);

  /// A new id for a move, to be able to take it back before it is written.
  static String newId() => newTimedId();

  static final _feeds = Expando<StreamController<void>>();
  static final _writes = Expando<Future<void>>();

  static StreamController<void> _feedOf(Database db) => _feeds[db] ??= StreamController<void>.broadcast();

  /// Says that moves of [db] changed.
  static void announce(Database db) {
    _feedOf(db).add(null);
    CitedPlacesRepository.announce(db);
  }

  Stream<void> get changes => _feedOf(_db).stream;

  static PageMove? _read(Map<String, Object?> r) {
    Object? data;
    try {
      data = jsonDecode(r['data'] as String);
    } on FormatException {
      return null;
    }
    return PageMove.fromJson(r['id'] as String, r['note_id'] as String, wholeNumber(r['at']), data);
  }

  /// The moves of [noteId].
  Future<PageMoves> of(String noteId, {DatabaseExecutor? within}) async =>
      PageMoves([for (final r in await (within ?? _db).query('page_moves', where: 'note_id = ?', whereArgs: [noteId])) ?_read(r)]);

  /// The moves of every note that has some.
  Future<Map<String, PageMoves>> all({DatabaseExecutor? within}) async {
    final byNote = <String, List<PageMove>>{};
    for (final r in await (within ?? _db).query('page_moves')) {
      final m = _read(r);
      if (m != null) (byNote[m.noteId] ??= []).add(m);
    }
    return {for (final e in byNote.entries) e.key: PageMoves(e.value)};
  }

  /// The time to give something written now about [noteId]: [now], but after every move of the note that is here, so that it is never
  /// taken for older than a change of pages it was made after (the clocks of two devices differ).
  static Future<int> stampIn(DatabaseExecutor db, String noteId, int now) async {
    final last = (await db.rawQuery('SELECT MAX(at) AS at FROM page_moves WHERE note_id = ?', [noteId])).first['at'];
    return last == null ? now : math.max(now, wholeNumber(last) + 1);
  }

  /// After the writes asked for before, so that moves are written in the order they were made. (No transaction: the moves of a device are
  /// written one at a time here, and nothing then waits for this while it holds the database.)
  Future<void> _inTurn(Future<void> Function() write) {
    final before = _writes[_db];
    final next = (before == null ? write() : before.then((_) => write())).catchError((Object e) {
      // (a note closed with its database, say: the pages moved, what is kept by page stays where it was)
      debugPrint('keeping a move of pages failed: $e');
    });
    _writes[_db] = next;
    next.whenComplete(() {
      if (identical(_writes[_db], next)) _writes[_db] = null;
    });
    return next;
  }

  /// Done when what was asked to be written is.
  Future<void> get settled => _writes[_db] ?? Future<void>.value();

  Future<int> _time(String noteId) async {
    var latest = await stampIn(_db, noteId, DateTime.now().millisecondsSinceEpoch);
    // (also after everything here that was written by page: what another device made with a clock that is ahead too)
    for (final (table, column, time) in const [('review_cards', 'source', 'created_at'), ('mastery_log', 'note_id', 'at')]) {
      final last = (await _db.rawQuery('SELECT MAX($time) AS at FROM $table WHERE $column = ?', [noteId])).first['at'];
      if (last != null) latest = math.max(latest, wholeNumber(last) + 1);
    }
    return latest;
  }

  /// Keeps that page `i` of the [count] pages of [noteId] went to `to(i)`; nothing when no page moved. [id]: see [newId].
  Future<void> record(String noteId, int count, int? Function(int page) to, {String? id, bool live = false}) {
    // (read now: the caller's pages change after this)
    final move = PageMove.of(id: id ?? newId(), noteId: noteId, at: 0, count: count, page: to, live: live);
    if (move.isIdentity) return settled;
    return _inTurn(() async {
      await _insert(move, await _time(noteId));
      announce(_db);
    });
  }

  /// Keeps a move somebody made in a live session, as they said it ([data], see [PageMove.dataJson]), under their id: when it is
  /// another of the person's own devices, the same row comes by sync too and is kept once. Nothing for what is not a move.
  Future<void> take(String noteId, String id, Object? data) {
    final move = PageMove.fromJson(id, noteId, 0, data);
    if (move == null || move.voids != null || move.to.length > 100000 || move.isIdentity) return settled;
    return _inTurn(() async {
      await _insert(move, await _time(noteId));
      announce(_db);
    });
  }

  /// Keeps that the move [undoes] was taken back (or, of one that took back, done again), as the move [id]. Nothing when that one was
  /// never kept.
  Future<void> reverse(String noteId, String undoes, {String? id}) {
    final key = id ?? newId();
    return _inTurn(() async {
      if ((await _db.query('page_moves', columns: ['id'], where: 'id = ?', whereArgs: [undoes])).isEmpty) return;
      await _insert(PageMove(id: key, noteId: noteId, at: 0, undoes: undoes), await _time(noteId));
      announce(_db);
    });
  }

  /// Takes back the moves made after [time], for a note that is made what it was then (a version from its history).
  Future<void> reverseSince(String noteId, DateTime time) {
    return _inTurn(() async {
      final moves = (await of(noteId)).inForceSince(time.millisecondsSinceEpoch);
      if (moves.isEmpty) return;
      for (final m in moves.reversed) {
        await _insert(PageMove(id: newId(), noteId: noteId, at: 0, undoes: m.id), await _time(noteId));
      }
      announce(_db);
    });
  }

  /// Says that the moves [moves] of [noteId] never happened, because the pages they gave were replaced by those of the version
  /// [version] of the note. The ids are made of the two, so that two devices that find the same say it once.
  Future<void> voidMoves(String noteId, List<PageMove> moves, int version) {
    if (moves.isEmpty) return settled;
    return _inTurn(() async {
      for (final m in moves) {
        final id = sha1.convert(utf8.encode('${m.id}\n$version')).toString();
        await _insert(PageMove(id: id, noteId: noteId, at: 0, voids: m.id), await _time(noteId));
      }
      announce(_db);
    });
  }

  Future<void> _insert(PageMove m, int at) =>
      _db.insert('page_moves', {'id': m.id, 'note_id': m.noteId, 'at': at, 'data': jsonEncode(m.dataJson())}, conflictAlgorithm: ConflictAlgorithm.ignore);
}
