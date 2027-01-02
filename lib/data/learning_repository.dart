import 'dart:async';
import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/hlc.dart';
import '../core/new_id.dart';
import '../util/whole_number.dart';
import 'cited_places_repository.dart';
import 'package:notation_content/data/note_data.dart';
import 'repo_write.dart';

/// One piece of study content the person made or changed: a deck, a quiz, one of its questions or attempts, or an edit of a graph (table
/// `learning_items`). Each row is merged on its own between devices (see `LearningSync`).
class LearningItem {
  final String id;

  /// What it belongs to: [LearningRepository.decksGroup], a quiz (`q:<quizId>`) or a graph (`g:<graphUid>`).
  final String grp;

  /// What it is: one of the kinds [LearningRepository.kindsOf] allows in its group.
  final String kind;

  /// The content. Keys this version does not know are kept (see [LearningRepository.update]). Empty when [removed].
  final Map<String, Object?> data;
  final int hlc;

  /// When it was last changed, in milliseconds (the time part of [hlc]).
  final int updatedAt;

  /// A tombstone: the row stays so that the removal reaches the other devices.
  final bool removed;

  const LearningItem({required this.id, required this.grp, required this.kind, required this.data, required this.hlc, required this.updatedAt, this.removed = false});

  static LearningItem fromRow(Map<String, Object?> r) => LearningItem(
        id: r['id'] as String,
        grp: r['grp'] as String,
        kind: r['kind'] as String,
        data: LearningRepository.decodeData(r['data']),
        hlc: wholeNumber(r['hlc']),
        updatedAt: wholeNumber(r['updated_at']),
        removed: wholeNumber(r['removed']) != 0,
      );
}

/// What is set on a flashcard besides the card itself (table `card_meta`): the deck it was moved to and whether it is suspended. Kept apart
/// from `review_cards`, so that the digests of the decks stay the same on devices of older versions.
class CardMeta {
  final String cardId;

  /// The deck the card was moved to; null: the deck of its source.
  final String? deckId;
  final bool suspended;
  final int hlc;
  final int updatedAt;

  const CardMeta({required this.cardId, this.deckId, this.suspended = false, required this.hlc, required this.updatedAt});

  static CardMeta fromRow(Map<String, Object?> r) => CardMeta(
        cardId: r['card_id'] as String,
        deckId: r['deck_id'] as String?,
        suspended: wholeNumber(r['suspended']) != 0,
        hlc: wholeNumber(r['hlc']),
        updatedAt: wholeNumber(r['updated_at']),
      );
}

/// The study content of the tables `learning_items` and `card_meta`: read and written by group, with a version (see [Hlc]) on every row.
/// A row is never deleted, only marked removed.
class LearningRepository {
  final Database _db;

  LearningRepository(this._db);

  /// The database the content is in, for the pictures its rows name (see `picture_refs.dart`).
  Database get database => _db;

  /// The group of the decks.
  static const decksGroup = 'decks';

  /// The group of the study routines (see [RoutineRepository]).
  static const routinesGroup = 'routines';
  static String quizGroup(String quizId) => 'q:$quizId';
  static String graphGroup(String graphUid) => 'g:$graphUid';

  /// The group of what the coach said and was asked about a note: `coach:<noteId>` (see `CoachStore`).
  static const coachPrefix = 'coach:';
  static String coachGroup(String noteId) => '$coachPrefix$noteId';

  /// The group of a problem sheet, the state of its problems row by row: `ps:<noteId>` (see `ProblemSheetRepository`). A version of the
  /// app that does not know it takes none of its rows from a sync and leaves the other device's alone.
  static const sheetPrefix = 'ps:';
  static String sheetGroup(String noteId) => '$sheetPrefix$noteId';

  /// The group the [CardMeta] of the card [cardId] travels in: `cm:` and the first hex digit of the id; `cm:_` for an id that does not
  /// start with one.
  static String cardGroup(String cardId) {
    final c = cardId.isEmpty ? '' : cardId[0].toLowerCase();
    return 'cm:${RegExp(r'^[0-9a-f]$').hasMatch(c) ? c : '_'}';
  }

  /// The group of an exam sheet and the lines chosen for it: `xs:<sheetId>` (see `ExamSheetRepository`).
  static const examSheetPrefix = 'xs:';

  /// The kinds of rows a group of `learning_items` holds; empty: not a group of that table.
  static Set<String> kindsOf(String grp) {
    if (grp == decksGroup) return const {'deck'};
    if (grp == routinesGroup) return const {'routine', 'choice'};
    if (grp.length <= 2 || grp.length > 102) return const {};
    if (grp.startsWith(coachPrefix)) return const {'page', 'place'};
    if (grp.startsWith(sheetPrefix)) return const {'sheet', 'problem'};
    if (grp.startsWith(examSheetPrefix)) return const {'sheet', 'line'};
    if (grp.startsWith('q:')) return const {'quiz', 'question', 'attempt'};
    if (grp.startsWith('g:')) return const {'gnode', 'gpatch', 'gedge', 'gtopic'};
    if (isMade(grp)) return const {'made'};
    return const {};
  }

  /// The group of what was made from several notes of the course of a folder: `mc:<folderId>`.
  static const courseMadePrefix = 'mc:';

  /// The group of what was made from several notes and is kept with one note: `mn:<noteId>`. It is not a `note_ai` row, because it has to
  /// go into the encrypted block of any of its notes that is locked, not only of the note it is kept with (see `LockedStudy`).
  static const noteMadePrefix = 'mn:';

  /// Whether [grp] is a group of what was made from several notes.
  static bool isMade(String grp) => grp.startsWith(courseMadePrefix) || grp.startsWith(noteMadePrefix);

  /// Writes down what the row [id] cites, as its content [data] says it: a question has its note, page and strokes (`anchor`); a made item
  /// of a course lists them under `cites`. Called for every row written, also one that came from another device.
  static Future<void> cite(Database db, DatabaseExecutor on, String id, String grp, String kind, Object? data, {bool removed = false}) async {
    final madeKind = _madeKind(grp, kind);
    if (madeKind != null) await CitedPlacesRepository(db).put(madeKind, id, removed ? const [] : _placesOf(kind, data), within: on);
  }

  /// The kind of made item a row of [kind] in [grp] is in `cited_places`; null: it cites nothing.
  static String? _madeKind(String grp, String kind) {
    if (kind == 'question' && grp.startsWith('q:')) return CitedPlacesRepository.quiz;
    return kind == 'made' && isMade(grp) ? CitedPlacesRepository.course : null;
  }

  static List<CitedPlace> _placesOf(String kind, Object? data) {
    if (data is! Map) return const [];
    if (kind != 'question') return CitedPlace.listFrom(data['cites']);
    final note = data['noteId'], page = data['page'], anchor = data['anchor'];
    return note is String && note.isNotEmpty ? [CitedPlace(note, page: page is num && page >= 0 ? page.toInt() : null, anchor: anchor is String ? anchor : '')] : const [];
  }

  /// The longest id, deck id and content (in bytes of the text it is kept as) a row may have.
  static const maxId = 200;
  static const maxData = 64 * 1024;

  static const _maxDepth = 32;

  /// As of when the pages named in the content [data] of a row, last written at [updatedAt], are meant (see `PageMoves`): `pt` where
  /// the row keeps it, else when it was written.
  static int pagesSince(Map<String, Object?> data, int updatedAt) => data['pt'] is int ? data['pt'] as int : updatedAt;

  /// A random id for a new row.
  static String newId() => newTimedId();

  static final _feeds = Expando<StreamController<Set<String>>>();

  static StreamController<Set<String>> _feedOf(Database db) => _feeds[db] ??= StreamController<Set<String>>.broadcast();

  /// Says that rows of [groups] of [db] changed (card meta: the `cm:` groups), also when it was not through a repository (a sync, a restore).
  static void announce(Database db, Set<String> groups) {
    if (groups.isNotEmpty) _feedOf(db).add(groups);
  }

  /// The groups that changed, after every write to this database.
  Stream<Set<String>> get changes => _feedOf(_db).stream;

  /// [put] for what belongs to the work on one note (a problem sheet): nothing once the note is gone, or locked and put away. With
  /// [version] the row is only made where there is none, also not a removed one, with that version (see [insertAll]).
  Future<void> putWithNote(String noteId, String grp, String kind, Map<String, Object?> data, {required String id, int? version}) async {
    final text = encodeData(data);
    if (text == null || !kindsOf(grp).contains(kind) || id.length > maxId) return;
    var wrote = false;
    await _db.write((txn, changes) async {
      if ((await txn.query('notes', columns: ['id'], where: 'id = ?', whereArgs: [noteId])).isEmpty) return;
      if ((await txn.query('note_locks', columns: ['note_id'], where: 'note_id = ? AND open = 0', whereArgs: [noteId])).isNotEmpty) return;
      final old = await txn.query('learning_items', columns: ['hlc'], where: 'id = ?', whereArgs: [id]);
      if (version != null) {
        if (old.isNotEmpty) return;
        await txn.insert('learning_items', {'id': id, 'grp': grp, 'kind': kind, 'data': text, 'hlc': version, 'updated_at': Hlc.ms(version), 'removed': 0});
      } else {
        await _write(txn, id, grp, kind, text, old.isEmpty ? null : wholeNumber(old.single['hlc']), false);
      }
      wrote = true;
      if (wrote) changes.after(() => announce(_db, {grp}));
    });
  }

  /// Lets go of what is kept with [noteId] alone, what the coach kept and the state of its problem sheet (the note is deleted, or taken
  /// out of a copy because it is locked), as a removal that the other devices take too.
  static Future<void> forgetCoach(DatabaseExecutor on, String noteId) async {
    for (final r in await on.query('learning_items', columns: ['id', 'grp', 'kind', 'hlc'], where: 'grp IN (?, ?) AND removed = 0', whereArgs: [coachGroup(noteId), sheetGroup(noteId)])) {
      final hlc = Hlc.tick(wholeNumber(r['hlc']));
      await on.insert('learning_items', {'id': r['id'], 'grp': r['grp'], 'kind': r['kind'], 'data': '{}', 'hlc': hlc, 'updated_at': Hlc.ms(hlc), 'removed': 1}, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  // ---- the text a row's content is kept as

  /// [value] with the keys of every map in order and whole numbers written as such, so that every platform makes the same text of the same
  /// content. Throws for what JSON cannot hold, and for content that is too deep.
  static Object? _canonical(Object? value, int depth) {
    if (depth > _maxDepth) throw const FormatException('too deep');
    if (value == null || value is bool || value is String) return value;
    if (value is num) {
      if (!value.isFinite) throw const FormatException('not a number');
      return value == value.truncateToDouble() && value.abs() < 9007199254740992 ? value.toInt() : value;
    }
    if (value is List) return [for (final v in value) _canonical(v, depth + 1)];
    if (value is Map) {
      final keys = [for (final k in value.keys) k is String ? k : throw const FormatException('not a key')]..sort();
      return {for (final k in keys) k: _canonical(value[k], depth + 1)};
    }
    throw const FormatException('not JSON');
  }

  /// The text [data] is kept as; null: it is not content a row can have (not JSON, too deep, or over [maxData]).
  static String? encodeData(Object? data) {
    if (data is! Map) return null;
    try {
      final text = jsonEncode(_canonical(data, 0));
      return text.length > maxData || utf8.encode(text).length > maxData ? null : text;
    } on FormatException {
      return null;
    }
  }

  static Map<String, Object?> decodeData(Object? text) {
    try {
      final j = jsonDecode(text as String);
      return j is Map ? j.cast<String, Object?>() : <String, Object?>{};
    } catch (_) {
      return <String, Object?>{};
    }
  }

  // ---- items

  /// The row [id]; null: there is none, or it is removed and [includeRemoved] is not set.
  Future<LearningItem?> get(String id, {bool includeRemoved = false}) async {
    final rows = await _db.query('learning_items', where: includeRemoved ? 'id = ?' : 'id = ? AND removed = 0', whereArgs: [id]);
    return rows.isEmpty ? null : LearningItem.fromRow(rows.single);
  }

  /// The rows of [grp] (of one [kind]), by id. Removed ones only with [includeRemoved].
  Future<List<LearningItem>> list(String grp, {String? kind, bool includeRemoved = false}) async => [
        for (final r in await _db.query('learning_items',
            where: 'grp = ?${kind == null ? '' : ' AND kind = ?'}${includeRemoved ? '' : ' AND removed = 0'}', whereArgs: [grp, ?kind], orderBy: 'id'))
          LearningItem.fromRow(r),
      ];

  /// The groups that have a row that is not removed and start with [prefix] (`q:`: the quizzes).
  Future<List<String>> groups({String prefix = ''}) async => [
        for (final r in await _db.query('learning_items', distinct: true, columns: ['grp'], where: 'removed = 0 AND substr(grp, 1, ?) = ?', whereArgs: [prefix.length, prefix], orderBy: 'grp'))
          r['grp'] as String,
      ];

  /// [put] for what coach mode keeps of a note: nothing once the note is locked or gone, which it can become while its coach is open and a
  /// lesson is still being written.
  Future<void> putCoach(String noteId, String kind, Map<String, Object?> data, {required String id}) async {
    final grp = coachGroup(noteId);
    final text = encodeData(data);
    if (text == null) return;
    var wrote = false;
    await _db.write((txn, changes) async {
      final note = await txn.query('notes', columns: ['lock_mode'], where: 'id = ?', whereArgs: [noteId]);
      if (note.isEmpty || note.single['lock_mode'] != 0) return;
      final old = await txn.query('learning_items', columns: ['hlc'], where: 'id = ?', whereArgs: [id]);
      await _write(txn, id, grp, kind, text, old.isEmpty ? null : wholeNumber(old.single['hlc']), false);
      wrote = true;
      if (wrote) changes.after(() => announce(_db, {grp}));
    });
  }

  /// Writes a row (a new one without [id]), replacing its content as a whole; a removed one is back. Throws [ArgumentError] for a kind that
  /// does not belong to the group, or content over the caps.
  Future<LearningItem> put(String grp, String kind, Map<String, Object?> data, {String? id}) async {
    final key = id ?? newId();
    if (!kindsOf(grp).contains(kind)) throw ArgumentError('$kind does not belong to $grp');
    if (key.isEmpty || key.length > maxId) throw ArgumentError.value(key, 'id');
    final text = encodeData(data);
    if (text == null) throw ArgumentError('the content cannot be kept');
    late LearningItem out;
    await _db.write((txn, changes) async {
      final old = await txn.query('learning_items', columns: ['grp', 'hlc'], where: 'id = ?', whereArgs: [key]);
      if (old.isNotEmpty && old.single['grp'] != grp) throw ArgumentError.value(key, 'id', 'is a row of another group');
      out = await _write(txn, key, grp, kind, text, old.isEmpty ? null : wholeNumber(old.single['hlc']), false);
      changes.after(() => announce(_db, {grp}));
    });
    return out;
  }

  /// Writes several rows of [grp] in one transaction and one batch, so that a quiz is never there in part and costs the same few steps of the database however many questions it has.
  /// Without [hlc] the ids must be new ones. With it the rows have the version the caller chose and one that is there already, also removed, is left as it is: for rows made from content that
  /// other devices have too (an import), with ids and versions derived from it, so that every device makes the same row and a later edit or removal wins over it. Throws as [put] does.
  Future<void> insertAll(String grp, List<({String id, String kind, Map<String, Object?> data})> rows, {int? hlc}) async {
    final texts = <String>[];
    for (final r in rows) {
      if (!kindsOf(grp).contains(r.kind)) throw ArgumentError('${r.kind} does not belong to $grp');
      if (r.id.isEmpty || r.id.length > maxId) throw ArgumentError.value(r.id, 'id');
      texts.add(encodeData(r.data) ?? (throw ArgumentError('the content cannot be kept')));
    }
    if (rows.isEmpty) return;
    var written = false, cited = false;
    await _db.write((txn, changes) async {
      final there = hlc == null
          ? const <Object?>{}
          : {for (final r in await txn.query('learning_items', columns: ['id'], where: 'id IN (${List.filled(rows.length, '?').join(', ')})', whereArgs: [for (final r in rows) r.id])) r['id']};
      final batch = txn.batch();
      for (final (i, r) in rows.indexed) {
        if (there.contains(r.id)) continue;
        final version = hlc ?? Hlc.tick(null);
        batch.insert('learning_items', {'id': r.id, 'grp': grp, 'kind': r.kind, 'data': texts[i], 'hlc': version, 'updated_at': Hlc.ms(version), 'removed': 0});
        written = true;
        final madeKind = _madeKind(grp, r.kind);
        if (madeKind == null) continue;
        for (final p in _placesOf(r.kind, r.data)) {
          CitedPlacesRepository.add(batch, madeKind, r.id, p);
          cited = true;
        }
      }
      await batch.commit(noResult: true);
      if (written) changes.after(() => announce(_db, {grp}));
      if (cited) changes.after(() => CitedPlacesRepository.announce(_db));
    });
  }

  /// Changes some keys of the content of the row [id] (a null value removes the key); the keys that are not named stay, also the ones this
  /// version does not know. Null: there is no such row that is not removed.
  Future<LearningItem?> update(String id, Map<String, Object?> changed) async {
    LearningItem? out;
    await _db.write((txn, changes) async {
      final rows = await txn.query('learning_items', where: 'id = ? AND removed = 0', whereArgs: [id]);
      if (rows.isEmpty) return;
      final old = LearningItem.fromRow(rows.single);
      final data = {...old.data, ...changed}..removeWhere((k, v) => v == null && changed.containsKey(k));
      final text = encodeData(data);
      if (text == null) throw ArgumentError('the content cannot be kept');
      out = await _write(txn, id, old.grp, old.kind, text, old.hlc, false);
      if (out != null) changes.after(() => announce(_db, {out!.grp}));
    });
    return out;
  }

  /// Marks the row [id] removed (its content is let go).
  Future<void> remove(String id) => _remove('id = ?', [id]);

  /// Marks every row of [grp] removed (a quiz that is deleted).
  Future<void> removeGroup(String grp) => _remove('grp = ?', [grp]);

  Future<void> _remove(String where, List<Object?> args) async {
    final groups = <String>{};
    var cited = false;
    await _db.write((txn, changes) async {
      final batch = txn.batch();
      for (final r in await txn.query('learning_items', columns: ['id', 'grp', 'kind', 'hlc'], where: '$where AND removed = 0', whereArgs: args)) {
        final id = r['id'] as String, grp = r['grp'] as String, kind = r['kind'] as String;
        final hlc = Hlc.tick(wholeNumber(r['hlc']));
        // (an update, not a row written over another: the trigger takes away what it cited)
        batch.update('learning_items', {'data': '{}', 'hlc': hlc, 'updated_at': Hlc.ms(hlc), 'removed': 1}, where: 'id = ?', whereArgs: [id]);
        if (_madeKind(grp, kind) != null) cited = true;
        groups.add(grp);
      }
      await batch.commit(noResult: true);
      changes.after(() => announce(_db, groups));
      if (cited) changes.after(() => CitedPlacesRepository.announce(_db));
    });
  }

  Future<LearningItem> _write(Transaction txn, String id, String grp, String kind, String text, int? previous, bool removed) async {
    final hlc = Hlc.tick(previous);
    final row = <String, Object?>{'id': id, 'grp': grp, 'kind': kind, 'data': text, 'hlc': hlc, 'updated_at': Hlc.ms(hlc), 'removed': removed ? 1 : 0};
    await txn.insert('learning_items', row, conflictAlgorithm: ConflictAlgorithm.replace);
    await cite(_db, txn, id, grp, kind, decodeData(text), removed: removed);
    return LearningItem.fromRow(row);
  }

  // ---- card meta

  Future<CardMeta?> cardMeta(String cardId) async {
    final rows = await _db.query('card_meta', where: 'card_id = ?', whereArgs: [cardId]);
    return rows.isEmpty ? null : CardMeta.fromRow(rows.single);
  }

  /// Every card that has something set (card id -> what).
  Future<Map<String, CardMeta>> allCardMeta() async => {for (final r in await _db.query('card_meta')) r['card_id'] as String: CardMeta.fromRow(r)};

  /// Moves the cards [cardIds] to the deck [deckId] (null: back to the deck of their source).
  Future<void> setDeck(Iterable<String> cardIds, String? deckId) {
    if (deckId != null && (deckId.isEmpty || deckId.length > maxId)) throw ArgumentError.value(deckId, 'deckId');
    return _setMeta(cardIds, {'deck_id': deckId});
  }

  /// Suspends the cards [cardIds], or takes them back.
  Future<void> setSuspended(Iterable<String> cardIds, bool suspended) => _setMeta(cardIds, {'suspended': suspended ? 1 : 0});

  Future<void> _setMeta(Iterable<String> cardIds, Map<String, Object?> set) async {
    final ids = [for (final id in cardIds) if (id.isNotEmpty && id.length <= maxId) id];
    if (ids.isEmpty) return;
    await _db.write((txn, changes) async {
      for (final id in ids) {
        final old = await txn.query('card_meta', where: 'card_id = ?', whereArgs: [id]);
        final hlc = Hlc.tick(old.isEmpty ? null : wholeNumber(old.single['hlc']));
        await txn.insert('card_meta', {'card_id': id, 'deck_id': null, 'suspended': 0, if (old.isNotEmpty) ...old.single, ...set, 'hlc': hlc, 'updated_at': Hlc.ms(hlc)},
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
      changes.after(() => announce(_db, {for (final id in ids) cardGroup(id)}));
    });
  }
}
