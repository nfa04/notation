import 'dart:async';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../data/learning_repository.dart';
import '../data/page_move_repository.dart';
import '../data/repo_changes.dart';
import '../util/whole_number.dart';
import '../core/new_id.dart';
import '../core/page_moves.dart';

export '../data/repo_changes.dart' show masteryChangedElsewhere;

/// One piece of evidence that something is known: a graded quiz answer or a marked exam question, at a place in a note.
class MasteryEntry {
  final String id;
  final String noteId;

  /// The page (zero-based) it is about; null: the note as a whole.
  final int? page;
  final DateTime at;

  /// How well it went, 0 (not at all) to 1 (fully).
  final double score;

  /// Where it came from: [quiz] or [mock].
  final String kind;

  /// What it came from (a mock exam's id), if that is worth keeping.
  final String? ref;

  const MasteryEntry({required this.id, required this.noteId, this.page, required this.at, required this.score, required this.kind, this.ref});

  static const quiz = 'quiz', mock = 'mock';

  /// A new random id (see [newTimedId]).
  static String newId() => newTimedId();

  /// A new entry with a random id.
  factory MasteryEntry.now(String noteId, double score, {int? page, String kind = quiz, String? ref, DateTime? at}) =>
      MasteryEntry(id: newId(), noteId: noteId, page: page, at: at ?? DateTime.now(), score: score.clamp(0.0, 1.0).toDouble(), kind: kind, ref: ref);

  /// This entry on the page [page] is now (see `PageMoves`).
  MasteryEntry movedBy(PageMoves? moves) {
    final now = moves == null ? page : moves.current(page, at.millisecondsSinceEpoch);
    return now == page ? this : MasteryEntry(id: id, noteId: noteId, page: now, at: at, score: score, kind: kind, ref: ref);
  }

  Map<String, Object?> toRow() => {'id': id, 'note_id': noteId, 'page': page, 'at': at.millisecondsSinceEpoch, 'score': score, 'kind': kind, 'ref': ref};

  static MasteryEntry fromRow(Map<String, Object?> r) => MasteryEntry(
        id: r['id'] as String,
        noteId: r['note_id'] as String,
        page: r['page'] == null ? null : wholeNumber(r['page']),
        at: DateTime.fromMillisecondsSinceEpoch(wholeNumber(r['at'])),
        score: realNumber(r['score']),
        kind: r['kind'] as String,
        ref: r['ref'] as String?,
      );
}

/// The evidence log (table `mastery_log`): what quizzes and mock exams showed of what is known, as rows with a place and a score. Only
/// added to, never changed; it goes with its note (see `NoteRepository.deleteNote`) and travels between devices as a union (see `MasterySync`).
class MasteryRepository {
  final Database _db;

  MasteryRepository(this._db) {
    masteryChangedElsewhereStream.listen((_) => _changed());
    PageMoveStore(_db).changes.listen((_) => _changed());
    // (where a problem of a sheet is about decides where its rows count)
    LearningRepository(_db).changes.where((g) => g.any((x) => x.startsWith(LearningRepository.sheetPrefix))).listen((_) => _changed());
  }

  /// [rows], each on the page its page is now.
  Future<List<MasteryEntry>> _moved(Iterable<Map<String, Object?>> rows) async {
    final entries = [for (final r in rows) MasteryEntry.fromRow(r)];
    if (entries.isEmpty) return entries;
    final moves = await PageMoveStore(_db).all();
    final places = await _problemPlaces({for (final e in entries) if (_ofProblem(e.ref)) e.ref!}, moves);
    return [
      for (final e in entries)
        if (places[e.ref] case final at?)
          for (final (i, place) in at.indexed)
            MasteryEntry(id: i == 0 ? e.id : '${e.id}~$i', noteId: place.noteId, page: place.page, at: e.at, score: e.score, kind: e.kind, ref: e.ref)
        else
          e.movedBy(moves[e.noteId]),
    ];
  }

  /// Whether [ref] names a problem of a sheet or a question of a past paper (see `ProblemSheetRepository`).
  static bool _ofProblem(String? ref) => ref != null && ref.startsWith('ps.');

  /// Where each of the problems [ids] is about now; one that is about no place (or is gone) is left out, and its rows count where
  /// they were written.
  Future<Map<String, List<({String noteId, int? page})>>> _problemPlaces(Set<String> ids, Map<String, PageMoves> moves) async {
    final out = <String, List<({String noteId, int? page})>>{};
    final all = ids.toList();
    for (var i = 0; i < all.length; i += 400) {
      final part = all.sublist(i, i + 400 > all.length ? all.length : i + 400);
      for (final r in await _db.query('learning_items', columns: ['id', 'data'], where: 'removed = 0 AND id IN (${List.filled(part.length, '?').join(',')})', whereArgs: part)) {
        final at = LearningRepository.decodeData(r['data'])['at'];
        final places = [
          for (final p in at is List ? at : const [])
            if (p is Map && p['n'] is String)
              (noteId: p['n'] as String, page: p['p'] is int ? (moves[p['n']] ?? PageMoves.empty).current(p['p'] as int, p['pt'] is int ? p['pt'] as int : 0) : null),
        ];
        if (places.isNotEmpty) out[r['id'] as String] = places;
      }
    }
    return out;
  }

  final _changes = StreamController<void>.broadcast();

  /// Fires after rows were added or removed.
  Stream<void> get changes => _changes.stream;
  void _changed() {
    if (!_changes.isClosed) _changes.add(null);
  }

  /// Keeps one entry.
  Future<void> add(MasteryEntry e) => addAll([e]);

  /// Keeps [entries] (one with an id that is there already is left as it is). Nothing is kept for an empty note id.
  Future<void> addAll(Iterable<MasteryEntry> entries) async {
    final list = [for (final e in entries) if (e.noteId.isNotEmpty) e];
    if (list.isEmpty) return;
    await _db.transaction((txn) async {
      for (final e in list) {
        final at = e.at.millisecondsSinceEpoch;
        await txn.insert('mastery_log', {...e.toRow(), 'at': await PageMoveStore.stampIn(txn, e.noteId, at)}, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
    _changed();
  }

  /// Every entry, oldest first.
  Future<List<MasteryEntry>> all() async => _moved(await _db.query('mastery_log', orderBy: 'at, id'));

  /// The entries of [noteIds], oldest first.
  Future<List<MasteryEntry>> inNotes(Set<String> noteIds) async {
    final ids = noteIds.toList();
    final found = <Map<String, Object?>>[];
    for (var i = 0; i < ids.length; i += 400) {
      final part = ids.sublist(i, i + 400 > ids.length ? ids.length : i + 400);
      final rows = await _db.query('mastery_log', where: "note_id IN (${List.filled(part.length, '?').join(',')}) AND (ref IS NULL OR ref NOT LIKE 'ps.%')", whereArgs: part);
      found.addAll(rows);
    }
    // (the rows of problems count elsewhere than where they are kept)
    found.addAll(await _db.query('mastery_log', where: "ref LIKE 'ps.%'"));
    final out = [for (final e in await _moved(found)) if (noteIds.contains(e.noteId)) e];
    out.sort((a, b) {
      final c = a.at.compareTo(b.at);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
    return out;
  }

  /// Forgets what was kept of [noteId] (the note is gone; see also `NoteRepository.deleteNote`, which does it in its own transaction).
  Future<void> removeNote(String noteId) async {
    final n = await _db.delete('mastery_log', where: 'note_id = ?', whereArgs: [noteId]);
    if (n > 0) _changed();
  }
}
