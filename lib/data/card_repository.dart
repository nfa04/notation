import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/cloze.dart';
import '../models/flashcard.dart';
import '../core/fsrs.dart';
import '../core/spaced_repetition.dart';
import 'cited_places_repository.dart';
import 'content_store.dart';
import 'learning_repository.dart';
import 'page_move_repository.dart';
import 'picture_refs.dart';
import 'repo_changes.dart';
import 'repo_write.dart';
import 'settings_repository.dart';
import '../core/page_moves.dart';
import '../core/card_stats.dart';
import '../util/whole_number.dart';

/// A flashcard kept for review, with its place in the schedule.
class ReviewCard {
  final String id;

  /// The note it came from, or [CardRepository.graphSource].
  final String source;
  final Flashcard card;
  final CardSchedule schedule;

  const ReviewCard({required this.id, required this.source, required this.card, required this.schedule});
}

/// What the `decks` row of a deck says: of a deck made by hand always, of the deck of a note (or another source) only when it was
/// renamed or given a course.
class DeckInfo {
  /// Its name; null: the deck of a source that was not renamed.
  final String? name;

  /// The folder of the course it was given; null: none (the deck of a note then belongs to the note's course).
  final String? course;

  const DeckInfo({this.name, this.course});
}

final _changedElsewhere = StreamController<void>.broadcast();

/// Says that cards were changed by something else than a [CardRepository] (a sync), so that what shows them looks again.
void cardsChangedElsewhere() => _changedElsewhere.add(null);

/// The cards kept for spaced repetition (table `review_cards`). Cards come from the assistant and the graph's study tools; what
/// is kept is the question, the answer and the schedule, so they can be asked again days later.
class CardRepository {
  /// The source of cards made from the facts of all notes.
  static const graphSource = 'graph';

  /// The source of cards made from a picture that is no part of a note (see `OcclusionEditor`).
  static const pictureSource = 'pictures';

  final Database _db;

  /// Where the retention the person chose is kept (synced to their other devices); null: always the default.
  final SettingsRepository? settings;

  /// The database the cards are in, for what shows them with their notes.
  Database get database => _db;

  CardRepository(this._db, {this.settings}) {
    _changedElsewhere.stream.listen((_) => _tellNow());
    // (pages of a note were moved: its cards are on other pages now)
    pageMoves.changes.listen((_) => _tellNow());
    // (a card suspended or moved, a deck made, also by a sync)
    learning.changes.listen((groups) {
      if (groups.any((g) => g == LearningRepository.decksGroup || g.startsWith('cm:'))) _tellNow();
    });
  }

  /// The changes of pages of notes: a row keeps the page its card was made on, [_cards] says where that is now.
  late final PageMoveStore pageMoves = PageMoveStore(_db);

  /// The cards of [rows], each on the page its page is now (null: that page is gone for now, the card is about the note as a whole).
  Future<List<ReviewCard>> _cards(List<Map<String, Object?>> rows) async {
    if (rows.isEmpty) return [];
    final moves = await pageMoves.all();
    return [for (final r in rows) _card(r, moves[r['source']])];
  }

  /// The decks and what is set on single cards (suspended, moved to a deck).
  late final LearningRepository learning = LearningRepository(_db);

  /// The source of a card written by hand into the deck whose row id follows (see [handDeck]).
  static const handPrefix = 'hand:';

  /// What leaves the suspended cards out of a query of `review_cards`.
  static const _active = 'id NOT IN (SELECT card_id FROM card_meta WHERE suspended = 1)';

  /// The setting of the retention, as a number such as "0.9".
  static const retentionKey = 'card_retention';
  static const minRetention = 0.7, maxRetention = 0.97;

  /// The scheduler as last read (see [scheduler]).
  Fsrs fsrs = Fsrs();

  /// The scheduler with the retention as it is set now (it may have come from another device since).
  Future<Fsrs> scheduler() async {
    final r = double.tryParse(await settings?.get(retentionKey) ?? '')?.clamp(minRetention, maxRetention).toDouble() ?? 0.9;
    if (r != fsrs.retention) fsrs = Fsrs(retention: r);
    return fsrs;
  }

  /// Keeps [retention], the chance of remembering a card at which it comes back: higher means more reviews and less forgotten.
  Future<void> setRetention(double retention) async {
    final r = retention.clamp(minRetention, maxRetention).toDouble();
    fsrs = Fsrs(retention: r);
    await settings?.set(retentionKey, r.toStringAsFixed(2));
  }

  /// The setting of how many new cards of a deck are shown a day, as a whole number such as "20".
  static const newPerDayKey = 'card_new_per_day';
  static const defaultNewPerDay = 20, minNewPerDay = 5, maxNewPerDay = 200;

  /// How many cards never answered are shown a day, of each source (a big deck is learnt in pieces, not all at once).
  Future<int> newPerDay() async => int.tryParse(await settings?.get(newPerDayKey) ?? '')?.clamp(minNewPerDay, maxNewPerDay) ?? defaultNewPerDay;

  Future<void> setNewPerDay(int n) async => settings?.set(newPerDayKey, '${n.clamp(minNewPerDay, maxNewPerDay)}');

  /// A card that was never answered (see [stats]).
  static bool _fresh(Map<String, Object?> r) => r['due'] == r['created_at'] && r['reps'] == 0 && r['lapses'] == 0;

  /// The cards with what is set on them and the row of the deck made by hand they were moved to (for [_deckOf]).
  static const _joined = "review_cards c LEFT JOIN card_meta m ON m.card_id = c.id LEFT JOIN learning_items d ON d.id = m.deck_id AND d.grp = 'decks' AND d.removed = 0";

  /// The effective deck of a card of [_joined], as [groupOf] says it: the deck it was moved to, else that of its source (also when the
  /// deck made by hand it was moved to is not there any more).
  static const _deckOf = "CASE WHEN m.deck_id IS NULL THEN c.source WHEN substr(m.deck_id, 1, 4) = 'src:' THEN substr(m.deck_id, 5) WHEN d.id IS NOT NULL THEN 'hand:' || m.deck_id ELSE c.source END";

  static const _unsuspended = 'COALESCE(m.suspended, 0) = 0';

  /// Of each deck, how many cards were answered for the first time on the day of [now].
  Future<Map<String, int>> _startedToday(DateTime now) async {
    final day = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
    final rows = await _db.rawQuery('''
      SELECT $_deckOf AS deck, COUNT(DISTINCT l.card_id) AS n
        FROM $_joined JOIN review_log l ON l.card_id = c.id
       WHERE l.at >= ? AND NOT EXISTS (SELECT 1 FROM review_log o WHERE o.card_id = l.card_id AND o.at < ?)
       GROUP BY 1
    ''', [day, day]);
    return {for (final r in rows) r['deck'] as String: (r['n'] as num).toInt()};
  }

  /// [rows] (in their order, with their `deck`) without the new cards beyond what each deck may still show today ([newPerDay]);
  /// [perDay] in place of the setting.
  Future<List<Map<String, Object?>>> _withNewLimited(List<Map<String, Object?>> rows, DateTime now, int? perDay) async {
    if (!rows.any(_fresh)) return rows;
    final limit = perDay ?? await newPerDay();
    final started = await _startedToday(now);
    final left = <String, int>{};
    final out = <Map<String, Object?>>[];
    for (final r in rows) {
      if (_fresh(r)) {
        final deck = r['deck'] as String;
        final n = left[deck] ??= limit - (started[deck] ?? 0);
        if (n <= 0) continue;
        left[deck] = n - 1;
      }
      out.add(r);
    }
    return out;
  }

  final _changes = StreamController<void>.broadcast();

  /// Fires after cards were added, reviewed or removed.
  Stream<void> get changes => _changes.stream;
  void _changed(Changes changes) {
    changes.after(() {
      if (!_changes.isClosed) _changes.add(null);
    });
    changes.add(RepoKind.card);
  }

  /// [_changed] for what was done in several steps (rows, then the pictures nothing names any more), and for news from elsewhere.
  void _tellNow() => _db.tellWritten(_changed);

  static String idOf(String source, String front) => sha1.convert('$source\n${front.trim()}'.codeUnits).toString();

  static ReviewCard _card(Map<String, Object?> r, [PageMoves? moves]) => ReviewCard(
        id: r['id'] as String,
        source: r['source'] as String,
        card: Flashcard(r['front'] as String, r['back'] as String, page: (moves ?? PageMoves.empty).current(r['page'] as int?, wholeNumber(r['created_at'])), kind: (r['kind'] as String?) ?? CardKind.basic, media: _media(r['media'])),
        schedule: CardSchedule(
          interval: (r['interval'] as num).toDouble(),
          ease: (r['ease'] as num).toDouble(),
          reps: r['reps'] as int,
          lapses: r['lapses'] as int,
          due: DateTime.fromMillisecondsSinceEpoch(r['due'] as int),
          stability: (r['stability'] as num?)?.toDouble(),
          difficulty: (r['difficulty'] as num?)?.toDouble(),
          lastReview: r['last_review'] == null ? null : DateTime.fromMillisecondsSinceEpoch(r['last_review'] as int),
        ),
      );

  static Map<String, Object?>? _media(Object? json) {
    if (json is! String || json.isEmpty) return null;
    try {
      final m = jsonDecode(json);
      return m is Map ? m.cast<String, Object?>() : null;
    } on FormatException {
      return null;
    }
  }

  /// The columns of [c] that say what the card is (its texts, kind and media), for a row of [source].
  static Map<String, Object?> _row(String source, Flashcard c) => {
        'id': idOf(source, c.identity),
        'source': source,
        'front': c.front.trim(),
        'back': c.back.trim(),
        'page': c.page,
        'kind': c.kind,
        'media': c.media == null ? null : jsonEncode(c.media),
      };

  /// Keeps [cards] for review, due now. A card of [source] with the same question is not added again (its schedule is kept).
  /// The answer is how many were new. A new card of a note cites the page it is from, with the strokes [anchor] when it was made from some.
  Future<int> addAll(String source, Iterable<Flashcard> cards, {DateTime? now, String anchor = ''}) async {
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
    var added = 0;
    await _db.write((txn, changes) async {
      final made = await PageMoveStore.stampIn(txn, source, at);
      for (final c in cards) {
        final n = await txn.insert(
          'review_cards',
          {..._row(source, c), 'due': made, 'created_at': made},
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        if (n > 0) {
          added++;
          // (a source that is not a note - the graph, an imported deck - cites nothing)
          await txn.rawInsert('INSERT OR IGNORE INTO cited_places (made_kind, made_id, note_id, page, anchor) SELECT ?, ?, id, ?, ? FROM notes WHERE id = ? AND lock_mode = 0',
              [CitedPlacesRepository.card, idOf(source, c.identity), c.page ?? -1, anchor, source]);
          // (made again after it was deleted: no longer deleted for the other devices)
          await txn.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['card', idOf(source, c.identity)]);
        }
      }
      if (added > 0) {
        changes.after(() => CitedPlacesRepository.announce(_db));
        _changed(changes);
      }
    });
    return added;
  }

  /// Keeps cards that come with a schedule of their own (from another program), as [addAll] does: one of [source] with the same
  /// question is not added again. The answer is how many were new.
  Future<int> addScheduled(String source, Iterable<(Flashcard, CardSchedule)> cards, {DateTime? now}) async {
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
    var added = 0;
    await _db.write((txn, changes) async {
      final made = await PageMoveStore.stampIn(txn, source, at);
      for (final (c, s) in cards) {
        // (a card that was never answered is due now and has the mark of a new card: due = created_at)
        final fresh = s.reps == 0 && s.lapses == 0;
        final n = await txn.insert(
          'review_cards',
          {
            ..._row(source, c),
            'due': fresh ? made : (s.due ?? DateTime.fromMillisecondsSinceEpoch(at)).millisecondsSinceEpoch,
            'interval': s.interval,
            'ease': s.ease,
            'reps': s.reps,
            'lapses': s.lapses,
            'stability': s.stability,
            'difficulty': s.difficulty,
            'last_review': s.lastReview?.millisecondsSinceEpoch,
            'created_at': made,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        if (n > 0) {
          added++;
          // (made again after it was deleted: no longer deleted for the other devices)
          await txn.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['card', idOf(source, c.identity)]);
        }
      }
      if (added > 0) _changed(changes);
    });
    return added;
  }

  /// The cards due at [now], the ones that have waited longest first. [source] (or [sources]) limits them to the cards made from
  /// there, [decks] to the cards that are in these decks now (see [groupOf]). Of the cards never answered, only as many a deck as
  /// [newPerDay] still allows today are among them (unless [allNew]; [newLimit] in place of the setting).
  Future<List<ReviewCard>> due({DateTime? now, String? source, Set<String>? sources, Set<String>? decks, int? limit, bool allNew = false, int? newLimit}) async {
    final at = now ?? DateTime.now();
    var rows = await _db.rawQuery(
      'SELECT c.*, $_deckOf AS deck FROM $_joined WHERE c.due <= ? AND $_unsuspended${source == null ? '' : ' AND c.source = ?'} ORDER BY c.due, c.created_at',
      [at.millisecondsSinceEpoch, ?source],
    );
    if (sources != null || decks != null) rows = [for (final r in rows) if ((sources?.contains(r['source']) ?? true) && (decks?.contains(r['deck']) ?? true)) r];
    final kept = allNew ? rows : await _withNewLimited(rows, at, newLimit);
    return _cards(limit == null ? kept : kept.take(limit).toList());
  }

  /// The cards among [ids] that are due at [now], as [due] orders them (and with the new ones limited as it does).
  Future<List<ReviewCard>> dueIds(Iterable<String> ids, {DateTime? now, bool allNew = false, int? newLimit}) async {
    final at = now ?? DateTime.now();
    final rows = <Map<String, Object?>>[];
    for (final part in _parts(ids.toList())) {
      rows.addAll(await _db.rawQuery('SELECT c.*, $_deckOf AS deck FROM $_joined WHERE c.due <= ? AND $_unsuspended AND c.id IN (${List.filled(part.length, '?').join(',')})', [at.millisecondsSinceEpoch, ...part]));
    }
    rows.sort((a, b) {
      final byDue = (a['due'] as int).compareTo(b['due'] as int);
      return byDue != 0 ? byDue : (a['created_at'] as int).compareTo(b['created_at'] as int);
    });
    return _cards(allNew ? rows : await _withNewLimited(rows, at, newLimit));
  }

  /// How many cards never answered are due at [now] and wait for a later day ([newPerDay] is reached), of what [due] would be asked.
  Future<int> newWaiting({DateTime? now, String? source, Set<String>? sources, Set<String>? decks, int? newLimit}) async {
    final at = now ?? DateTime.now();
    final all = await dueCount(now: at, source: source, sources: sources, decks: decks, allNew: true);
    return all - await dueCount(now: at, source: source, sources: sources, decks: decks, newLimit: newLimit);
  }

  /// Every card, or those of [source], in the order they were made; the suspended ones only when [suspended] is.
  Future<List<ReviewCard>> all({String? source, bool suspended = true}) async {
    final where = [if (source != null) 'source = ?', if (!suspended) _active].join(' AND ');
    final rows = await _db.query('review_cards', where: where.isEmpty ? null : where, whereArgs: [?source], orderBy: 'created_at, rowid');
    return _cards(rows);
  }

  /// The cards among [ids] that are here, by id.
  Future<Map<String, ReviewCard>> byIds(Iterable<String> ids) async {
    final out = <String, ReviewCard>{};
    for (final part in _parts(ids.toList())) {
      for (final c in await _cards(await _db.query('review_cards', where: 'id IN (${List.filled(part.length, '?').join(',')})', whereArgs: part))) {
        out[c.id] = c;
      }
    }
    return out;
  }

  static Iterable<List<String>> _parts(List<String> ids) sync* {
    for (var i = 0; i < ids.length; i += 400) {
      yield ids.sublist(i, math.min(i + 400, ids.length));
    }
  }

  /// How many cards [due] gives.
  Future<int> dueCount({DateTime? now, String? source, Set<String>? sources, Set<String>? decks, bool allNew = false, int? newLimit}) async =>
      (await dueByDeck(now: now, source: source, sources: sources, decks: decks, allNew: allNew, newLimit: newLimit)).values.fold<int>(0, (a, b) => a + b);

  /// How many cards [due] gives of each deck.
  Future<Map<String, int>> dueByDeck({DateTime? now, String? source, Set<String>? sources, Set<String>? decks, bool allNew = false, int? newLimit}) async {
    final at = now ?? DateTime.now();
    final rows = await _db.rawQuery(
      'SELECT $_deckOf AS deck, c.source AS source, SUM(CASE WHEN c.due = c.created_at AND c.reps = 0 AND c.lapses = 0 THEN 1 ELSE 0 END) AS fresh, COUNT(*) AS n '
      'FROM $_joined WHERE c.due <= ? AND $_unsuspended${source == null ? '' : ' AND c.source = ?'} GROUP BY 1, 2',
      [at.millisecondsSinceEpoch, ?source],
    );
    final due = <String, ({int n, int fresh})>{};
    for (final r in rows) {
      final deck = r['deck'] as String;
      if (!(sources?.contains(r['source']) ?? true) || !(decks?.contains(deck) ?? true)) continue;
      final old = due[deck] ?? (n: 0, fresh: 0);
      due[deck] = (n: old.n + (r['n'] as num).toInt(), fresh: old.fresh + (r['fresh'] as num).toInt());
    }
    final limit = allNew || !due.values.any((d) => d.fresh > 0) ? 0 : newLimit ?? await newPerDay();
    final started = limit == 0 ? const <String, int>{} : await _startedToday(at);
    return {
      for (final MapEntry(:key, value: d) in due.entries) key: allNew || d.fresh == 0 ? d.n : d.n - d.fresh + math.min(d.fresh, math.max(0, limit - (started[key] ?? 0))),
    };
  }

  /// How many cards are in each deck now (the suspended ones with them).
  Future<Map<String, int>> deckCounts() async {
    final rows = await _db.rawQuery('SELECT $_deckOf AS deck, COUNT(*) AS n FROM $_joined GROUP BY 1 ORDER BY n DESC');
    return {for (final r in rows) r['deck'] as String: (r['n'] as num).toInt()};
  }

  /// What says what the cards of the deck [group] are (never how well they are known), as [CardRepository] sees the deck, for [db].
  static Future<List<Map<String, Object?>>> contentIn(Database db, String group) => db.rawQuery(
      'SELECT c.id AS id, c.source AS source, c.created_at AS created_at, c.front AS front, c.back AS back, c.page AS page, c.kind AS kind, c.media AS media FROM $_joined WHERE $_deckOf = ? ORDER BY c.created_at, c.rowid', [group]);

  /// The ids of the cards that are in the deck [group] now.
  Future<List<String>> cardIdsIn(String group) async =>
      [for (final r in await _db.rawQuery('SELECT c.id AS id FROM $_joined WHERE $_deckOf = ? ORDER BY c.created_at, c.rowid', [group])) r['id'] as String];

  Future<int> count({String? source}) async {
    final rows = await _db.rawQuery(
      'SELECT COUNT(*) AS n FROM review_cards${source == null ? '' : ' WHERE source = ?'}',
      [?source],
    );
    return rows.first['n'] as int;
  }

  /// How the cards of [source] (all of them: null) stand: those never answered, those answered, those due, and the weak ones (forgotten
  /// more than once, or hard to remember).
  Future<CardStats> stats({String? source, DateTime? now}) async {
    final rows = await _db.rawQuery('''
      SELECT SUM(CASE WHEN due = created_at AND reps = 0 AND lapses = 0 THEN 1 ELSE 0 END) AS unseen,
             SUM(CASE WHEN due = created_at AND reps = 0 AND lapses = 0 THEN 0 ELSE 1 END) AS seen,
             SUM(CASE WHEN due <= ? THEN 1 ELSE 0 END) AS due,
             SUM(CASE WHEN NOT (due = created_at AND reps = 0 AND lapses = 0) AND (lapses >= 2 OR (difficulty IS NOT NULL AND difficulty >= 7) OR (difficulty IS NULL AND ease <= 1.9)) THEN 1 ELSE 0 END) AS weak
        FROM review_cards WHERE $_active${source == null ? '' : ' AND source = ?'}
    ''', [(now ?? DateTime.now()).millisecondsSinceEpoch, ?source]);
    final r = rows.first;
    int n(String k) => (r[k] as num?)?.toInt() ?? 0;
    return CardStats(unseen: n('unseen'), seen: n('seen'), due: n('due'), weak: n('weak'));
  }

  /// How many cards each source has, the sources with the most first; the suspended ones are left out when [suspended] is not.
  Future<Map<String, int>> sourceCounts({bool suspended = true}) async {
    final rows = await _db.rawQuery('SELECT source, COUNT(*) AS n FROM review_cards${suspended ? '' : ' WHERE $_active'} GROUP BY source ORDER BY n DESC');
    return {for (final r in rows) r['source'] as String: r['n'] as int};
  }

  /// Books the answer to [card] (and keeps it in the log of answers); the answer is its new schedule.
  Future<CardSchedule> review(ReviewCard card, Recall recall, {DateTime? now}) async {
    final at = now ?? DateTime.now();
    final next = card.schedule.review(recall, at, fsrs: await scheduler());
    await _db.write((txn, changes) async {
      // (the first answer that is logged keeps where the card stood before it: its history starts there)
      final logged = (await txn.query('review_log', columns: ['at'], where: 'card_id = ?', whereArgs: [card.id], limit: 1)).isNotEmpty;
      await txn.update(
        'review_cards',
        {
          if (!logged) 'base': jsonEncode(card.schedule.toJson()),
          'due': next.due!.millisecondsSinceEpoch,
          'interval': next.interval,
          'ease': next.ease,
          'reps': next.reps,
          'lapses': next.lapses,
          'stability': next.stability,
          'difficulty': next.difficulty,
          'last_review': at.millisecondsSinceEpoch,
        },
        where: 'id = ?',
        whereArgs: [card.id],
      );
      await txn.insert('review_log', {'card_id': card.id, 'at': at.millisecondsSinceEpoch, 'recall': recall.grade}, conflictAlgorithm: ConflictAlgorithm.replace);
      _changed(changes);
    });
    return next;
  }

  /// Keeps the picture [png] ([width] x [height] pixels) of a card; the answer is its id (the same picture is kept once).
  Future<String> putPicture(Uint8List png, {required int width, required int height}) => putPictureIn(_db, png, width: width, height: height);

  /// [putPicture] into [db], for what has no repository of the cards.
  static Future<String> putPictureIn(DatabaseExecutor db, Uint8List png, {required int width, required int height}) async {
    final id = pictureId(png);
    await db.insert('card_pictures', {'id': id, ...await BlobColumn.cardPicture.pack(ContentStore.shared, png), 'width': width, 'height': height},
        conflictAlgorithm: ConflictAlgorithm.ignore);
    return id;
  }

  /// The id the picture [png] is kept under.
  static String pictureId(Uint8List png) => sha1.convert(png).toString();

  /// Says that the card [id] was last got wrong with the writing in the picture [picture]; nothing when there is no such card.
  Future<void> setInkPicture(String id, String picture) async {
    final card = (await byIds([id]))[id];
    if (card == null || card.card.media?[inkMediaKey] == picture) return;
    final before = card.card.media;
    // (`rev` goes up so that the card with the writing wins on the other devices, as with [editCard])
    final media = {...?before, inkMediaKey: picture, 'rev': _revOf(card) + 1};
    await _db.writeRow((db, changes) async {
      await db.update('review_cards', {'media': jsonEncode(media)}, where: 'id = ?', whereArgs: [id]);
      _changed(changes);
    });
  }

  final _pictures = <String, Uint8List?>{};

  /// The picture [id] (null when it is not here: one that has not come from another device yet).
  Future<Uint8List?> picture(String id) async {
    if (_pictures.containsKey(id)) return _pictures[id];
    final rows = await _db.query('card_pictures', columns: ['png', 'png_sha'], where: 'id = ?', whereArgs: [id]);
    final png = rows.isEmpty ? null : await BlobColumn.cardPicture.unpack(ContentStore.shared, rows.single);
    if (png != null) {
      if (_pictures.length > 40) _pictures.remove(_pictures.keys.first);
      _pictures[id] = png;
    }
    return png;
  }

  /// Takes away the pictures nothing shows any more (see [_prunePictures]).
  Future<void> prunePictures() => _prunePictures();

  /// Takes away the pictures nothing names any more (see `picture_refs.dart`).
  Future<void> _prunePictures() async {
    for (final id in await prunePicturesIn(_db)) {
      _pictures.remove(id);
    }
  }

  /// [prunePictures] of [db], for what has no repository of the cards; the answer is the ids of those taken away.
  static Future<List<String>> prunePicturesIn(Database db) async {
    final pruned = await _prunePicturesRows(db);
    for (final sha in pruned.shas) {
      await BlobColumn.release(db, ContentStore.shared, sha);
    }
    return pruned.pictures;
  }

  static Future<({List<String> shas, List<String> pictures})> _prunePicturesRows(DatabaseExecutor db) async {
    final used = await referencedPictures(db);
    final shas = <String>[];
    final pictures = <String>[];
    for (final r in await db.query('card_pictures', columns: ['id'])) {
      final id = r['id'] as String;
      if (!used.contains(id)) {
        final was = await BlobColumn.cardPicture.shaOf(db, id);
        await db.delete('card_pictures', where: 'id = ?', whereArgs: [id]);
        if (was != null) shas.add(was);
        pictures.add(id);
      }
    }
    return (shas: shas, pictures: pictures);
  }

  /// The cards of [source] that cover parts of [picture], by the cover each asks for (the picture cards with no cover are left out).
  Future<Map<int, ReviewCard>> occlusionCards(String source, String picture) async {
    final out = <int, ReviewCard>{};
    for (final c in await all(source: source)) {
      final r = RegionCard.of(c.card);
      if (r != null && r.picture == picture && r.ask >= 0 && !r.reverse) out[r.ask] = c;
    }
    return out;
  }

  /// Makes, updates and removes the cards of the covers [base] holds ([RegionCard.masks], empty slots for covers that were taken away)
  /// on its picture, for [source]. A cover keeps its card (and the card its history) as long as it keeps its place in the list; the card
  /// of a cover that is gone is removed. [labels] are what is under each cover, the answers. The answer is how many cards were
  /// (added, updated, removed).
  Future<({int added, int updated, int removed})> saveOcclusion(String source, RegionCard base, {List<String> labels = const [], DateTime? now}) async {
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final existing = await occlusionCards(source, base.picture);
    final rev = existing.values.fold<int>(0, (m, c) => RegionCard.of(c.card)!.rev > m ? RegionCard.of(c.card)!.rev : m) + 1;
    var added = 0, updated = 0;
    final gone = <String>[], fresh = <String>[];
    // (new covers go to the deck the others were moved to)
    String? deck;
    for (final c in existing.values) {
      deck ??= (await learning.cardMeta(c.id))?.deckId;
    }
    await _db.transaction((txn) async {
      // (a card there is keeps the page it has; a new one is of the page its picture's cards are on now)
      final made = await PageMoveStore.stampIn(txn, source, at);
      final here = existing.values.firstOrNull;
      for (final i in existing.keys) {
        if (i >= base.masks.length || RegionCard.isEmptyMask(base.masks[i])) gone.add(existing[i]!.id);
      }
      for (final (i, m) in base.masks.indexed) {
        if (RegionCard.isEmptyMask(m)) continue;
        final card = base.withCovers(base.masks, hideAll: base.hideAll, rev: rev, ask: i).card(answer: i < labels.length ? labels[i].trim() : '');
        final row = _row(source, card);
        if (existing.containsKey(i)) {
          final n = await txn.update('review_cards', {for (final k in ['front', 'back', 'kind', 'media']) k: row[k]}, where: 'id = ?', whereArgs: [row['id']]);
          if (n > 0) updated++;
        } else {
          await txn.insert('review_cards', {...row, if (here != null) 'page': here.card.page, 'due': made, 'created_at': made}, conflictAlgorithm: ConflictAlgorithm.ignore);
          await txn.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['card', row['id']]);
          added++;
          fresh.add(row['id'] as String);
        }
      }
      for (final id in gone) {
        await txn.delete('review_cards', where: 'id = ?', whereArgs: [id]);
        await txn.delete('review_log', where: 'card_id = ?', whereArgs: [id]);
        await txn.insert('sync_tombstones', {'kind': 'card', 'id': id, 'deleted_at': at}, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
    if (deck != null) await learning.setDeck(fresh, deck);
    if (gone.isNotEmpty) await _prunePictures();
    _tellNow();
    return (added: added, updated: updated, removed: gone.length);
  }

  // ---- decks, and cards written or changed by hand

  /// The decks that have a row, by group (see [groupOf]).
  Future<Map<String, DeckInfo>> decks() async {
    final out = <String, DeckInfo>{};
    for (final d in await learning.list(LearningRepository.decksGroup, kind: 'deck')) {
      String? text(Object? v) => v is String && v.isNotEmpty ? v : null;
      final source = d.id.startsWith(_sourcePrefix) ? d.id.substring(_sourcePrefix.length) : null;
      out[source ?? '$handPrefix${d.id}'] = DeckInfo(name: text(d.data['name']) ?? (source == null ? '' : null), course: text(d.data['course']));
    }
    return out;
  }

  /// The hand-made decks (row id -> name), by name.
  Future<Map<String, String>> handDecks() async {
    final all = [
      for (final MapEntry(:key, :value) in (await decks()).entries)
        if (key.startsWith(handPrefix)) (key.substring(handPrefix.length), value.name ?? ''),
    ]..sort((a, b) => a.$2.toLowerCase().compareTo(b.$2.toLowerCase()));
    return {for (final (id, name) in all) id: name};
  }

  /// The id of the deck made by hand called [name] (letters in any case), made (for [course]) when there is none.
  Future<String> handDeck(String name, {String? course}) async {
    final wanted = name.trim();
    for (final MapEntry(:key, :value) in (await handDecks()).entries) {
      if (value.toLowerCase() == wanted.toLowerCase()) return key;
    }
    return (await learning.put(LearningRepository.decksGroup, 'deck', {'name': wanted, 'course': ?course})).id;
  }

  /// What leads the row id (and `card_meta.deck_id`) of the deck of a source.
  static const _sourcePrefix = 'src:';

  /// The id of the row of the deck [group]; null: its source has too long a name to have one (it cannot be renamed or moved into).
  static String? deckRowId(String group) {
    if (group.startsWith(handPrefix)) return group.substring(handPrefix.length);
    final id = '$_sourcePrefix$group';
    return id.length <= LearningRepository.maxId ? id : null;
  }

  /// The deck a card is in as a person sees it: the deck it was moved to (`hand:<deck>`, or the source whose deck it is; a deck made
  /// by hand only while it is there), else the deck of its source. [handDecks]: see [CardRepository.handDecks].
  static String groupOf(ReviewCard card, Map<String, CardMeta> meta, Map<String, Object?> handDecks) {
    final deck = meta[card.id]?.deckId;
    if (deck == null) return card.source;
    if (deck.startsWith(_sourcePrefix)) return deck.substring(_sourcePrefix.length);
    return handDecks.containsKey(deck) ? '$handPrefix$deck' : card.source;
  }

  /// Moves the cards [ids] into the deck [group]. Their ids and sources stay, so what is known of a note does not change.
  Future<void> moveCards(Iterable<String> ids, String group) async {
    final row = deckRowId(group);
    if (row == null) throw ArgumentError.value(group, 'group');
    final home = <String>[], away = <String>[];
    for (final c in (await byIds(ids)).values) {
      (c.source == group ? home : away).add(c.id);
    }
    await learning.setDeck(home, null);
    await learning.setDeck(away, row);
  }

  /// Names the deck [group] (the deck of a note too: the note keeps its title).
  Future<void> renameDeck(String group, String name) => _writeDeck(group, {'name': name.trim()});

  /// Gives the deck [group] to the course of the folder [course]; null: to none.
  Future<void> setDeckCourse(String group, String? course) => _writeDeck(group, {'course': course});

  Future<void> _writeDeck(String group, Map<String, Object?> changed) async {
    final id = deckRowId(group);
    if (id == null) return;
    if (await learning.update(id, changed) == null) {
      await learning.put(LearningRepository.decksGroup, 'deck', {...changed}..removeWhere((_, v) => v == null), id: id);
    }
  }

  /// Puts every card of the deck [from] into the deck [into]; [from] is then gone.
  Future<void> mergeDecks(String from, String into) async {
    if (from == into) return;
    await moveCards(await cardIdsIn(from), into);
    await _removeDeckRow(from);
  }

  /// Deletes the deck [group] and the cards that are in it now, with what was answered on them (also those moved there; not those
  /// moved away).
  Future<void> deleteDeck(String group) async {
    await removeAll(await cardIdsIn(group));
    await _removeDeckRow(group);
  }

  Future<void> _removeDeckRow(String group) async {
    final id = deckRowId(group);
    if (id != null) await learning.remove(id);
  }

  /// A card written by hand has a random id: its text may be changed, or the same written twice.
  static String _newCardId() => sha1.convert(utf8.encode(LearningRepository.newId())).toString();

  Future<List<String>> _insert(String source, List<Flashcard> cards, DateTime? now) async {
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final ids = <String>[];
    await _db.write((txn, changes) async {
      final made = await PageMoveStore.stampIn(txn, source, at);
      for (final c in cards) {
        final id = _newCardId();
        await txn.insert('review_cards', {..._row(source, c), 'id': id, 'due': made, 'created_at': made});
        ids.add(id);
      }
      if (ids.isNotEmpty) _changed(changes);
    });
    return ids;
  }

  /// Writes [cards] into [source] as new cards with random ids (also ones whose text there was before); the answer is their ids.
  Future<List<String>> insertNew(String source, List<Flashcard> cards, {DateTime? now}) => _insert(source, cards, now);

  /// Writes a new question and answer into [source] (a note, or `hand:<deck>`); the answer is the card's id.
  Future<String> createCard(String source, String front, String back, {int? page, DateTime? now}) async =>
      (await _insert(source, [Flashcard(front, back, page: page)], now)).single;

  /// Writes the cloze cards of [text] into [source], one for each part it hides (none when it hides nothing).
  Future<List<String>> createCloze(String source, String text, {String extra = '', int? page, DateTime? now}) =>
      _insert(source, clozeCards(text.trim(), extra: extra.trim(), page: page), now);

  /// Changes the texts of the basic card [id]. The card keeps its id, so its history; `media['rev']` goes up, so that the change wins
  /// over the old text on the other devices (see `CardSync`). False when nothing was changed.
  Future<bool> editCard(String id, String front, String back) async {
    final card = (await byIds([id]))[id];
    if (card == null || card.card.kind != CardKind.basic || (card.card.front == front.trim() && card.card.back == back.trim())) return false;
    final media = {...?card.card.media, 'rev': _revOf(card) + 1};
    await _db.writeRow((db, changes) async {
      await db.update('review_cards', {'front': front.trim(), 'back': back.trim(), 'media': jsonEncode(media)}, where: 'id = ?', whereArgs: [id]);
      _changed(changes);
    });
    return true;
  }

  static int _revOf(ReviewCard c) => (c.card.media?['rev'] as num?)?.toInt() ?? 0;

  /// The cards of the text [card] is one of: the cloze cards of its source with the same text. When the same text was written twice
  /// (a number is there twice), only those made together with [card].
  Future<List<ReviewCard>> clozeSiblings(ReviewCard card) async => _cards(await _siblingRows(card));

  Future<List<Map<String, Object?>>> _siblingRows(ReviewCard card) async {
    final rows = await _db.query('review_cards', where: 'source = ? AND kind = ? AND front = ?', whereArgs: [card.source, CardKind.cloze, card.card.front], orderBy: 'created_at, rowid');
    if ({for (final r in rows) _card(r).card.clozeNumber}.length == rows.length) return rows;
    final made = rows.where((r) => r['id'] == card.id).firstOrNull?['created_at'];
    return [for (final r in rows) if (r['created_at'] == made) r];
  }

  /// Changes the text of a cloze card and of its siblings: each number that stays keeps its card (and history), a number that is new
  /// gets a card (in the deck of [card]), and the card of a number that is gone is removed. Nothing happens when [text] hides nothing.
  Future<({int added, int updated, int removed})> editCloze(ReviewCard card, String text, {String extra = '', DateTime? now}) async {
    const nothing = (added: 0, updated: 0, removed: 0);
    final front = text.trim(), back = extra.trim();
    final numbers = clozeNumbers(front);
    final rows = await _siblingRows(card);
    final siblings = await _cards(rows);
    if (numbers.isEmpty || siblings.isEmpty) return nothing;
    final byNumber = <int, ReviewCard>{for (final s in siblings) s.card.clozeNumber: s};
    if (front == siblings.first.card.front && back == siblings.first.card.back && numbers.length == siblings.length && numbers.every(byNumber.containsKey)) return nothing;
    // (a new number is made "when the others were", so that they are told from the same text written again)
    final at = rows.where((r) => r['id'] == card.id).firstOrNull?['created_at'] as int? ?? (now ?? DateTime.now()).millisecondsSinceEpoch;
    final rev = siblings.fold<int>(0, (m, c) => math.max(m, _revOf(c))) + 1;
    // (the page as the rows have it, of the time they were made: the new card is made "then" too)
    final stored = (rows.where((r) => r['id'] == card.id).firstOrNull ?? rows.first)['page'];
    final gone = [for (final s in siblings) if (!numbers.contains(s.card.clozeNumber) || byNumber[s.card.clozeNumber]!.id != s.id) s.id];
    final fresh = <String>[];
    var updated = 0;
    await _db.transaction((txn) async {
      for (final n in numbers) {
        final old = byNumber[n];
        final row = {'front': front, 'back': back, 'media': jsonEncode({...?old?.card.media, 'n': n, 'rev': rev})};
        if (old != null) {
          updated += await txn.update('review_cards', row, where: 'id = ?', whereArgs: [old.id]);
        } else {
          // (a random id: one made of the text could be the id of a number that was taken away before, which stays deleted)
          final id = _newCardId();
          await txn.insert('review_cards', {...row, 'id': id, 'source': card.source, 'page': stored, 'kind': CardKind.cloze, 'due': at, 'created_at': at});
          fresh.add(id);
        }
      }
    });
    final deck = (await learning.cardMeta(card.id))?.deckId;
    if (deck != null) await learning.setDeck(fresh, deck);
    if (gone.isNotEmpty) await removeAll(gone);
    _tellNow();
    return (added: fresh.length, updated: updated, removed: gone.length);
  }

  /// Suspends the cards [ids] (they are not asked and not counted as due), or takes them back.
  Future<void> setSuspended(Iterable<String> ids, bool suspended) => learning.setSuspended(ids, suspended);

  Future<T> _inTxn<T>(DatabaseExecutor? within, Future<T> Function(DatabaseExecutor txn) action) =>
      within != null ? action(within) : _db.transaction((txn) => action(txn));

  Future<void> _finishRemove(DatabaseExecutor? within, ({List<String> shas, List<String> pictures}) pruned, List<String>? pendingBlobReleases) async {
    for (final id in pruned.pictures) {
      _pictures.remove(id);
    }
    if (within == null) {
      for (final sha in pruned.shas) {
        await BlobColumn.release(_db, ContentStore.shared, sha);
      }
      _tellNow();
    } else if (pendingBlobReleases != null) {
      pendingBlobReleases.addAll(pruned.shas);
    } else {
      for (final sha in pruned.shas) {
        await BlobColumn.release(within, ContentStore.shared, sha);
      }
    }
  }

  /// Deletes the cards [ids] with what was answered on them. When [within] is given, runs inside the caller's transaction (adding
  /// any unreferenced picture blob SHAs to [pendingBlobReleases] for post-commit release, and leaving [_changed] to the caller).
  Future<void> removeAll(Iterable<String> ids, {DatabaseExecutor? within, List<String>? pendingBlobReleases}) async {
    final all = ids.toList();
    if (all.isEmpty) return;
    final pruned = await _inTxn(within, (txn) async {
      for (final part in _parts(all)) {
        final marks = List.filled(part.length, '?').join(',');
        await txn.delete('review_cards', where: 'id IN ($marks)', whereArgs: part);
        await txn.delete('review_log', where: 'card_id IN ($marks)', whereArgs: part);
      }
      await _tomb(txn, all);
      return _prunePicturesRows(txn);
    });
    await _finishRemove(within, pruned, pendingBlobReleases);
  }

  /// Tells the other devices that these cards were deleted (see `CardSync`).
  Future<void> _tomb(DatabaseExecutor db, List<String> ids) async {
    if (ids.isEmpty) return;
    final at = DateTime.now().millisecondsSinceEpoch;
    final batch = db.batch();
    for (final id in ids) {
      batch.insert('sync_tombstones', {'kind': 'card', 'id': id, 'deleted_at': at}, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  /// The answers given to card [id], oldest first.
  Future<List<(DateTime, Recall)>> log(String id) async {
    final rows = await _db.query('review_log', where: 'card_id = ?', whereArgs: [id], orderBy: 'at');
    return [for (final r in rows) (DateTime.fromMillisecondsSinceEpoch(r['at'] as int), Recall.values[(r['recall'] as int) - 1])];
  }

  Future<void> remove(String id, {DatabaseExecutor? within, List<String>? pendingBlobReleases}) =>
      removeAll([id], within: within, pendingBlobReleases: pendingBlobReleases);

  /// Forgets every card of [source] (a note that was deleted, say).
  Future<void> removeSource(String source, {DatabaseExecutor? within, List<String>? pendingBlobReleases}) async {
    final pruned = await _inTxn(within, (txn) async {
      final ids = [for (final r in await txn.query('review_cards', columns: ['id'], where: 'source = ?', whereArgs: [source])) r['id'] as String];
      await _tomb(txn, ids);
      await txn.delete('review_log', where: 'card_id IN (SELECT id FROM review_cards WHERE source = ?)', whereArgs: [source]);
      await txn.delete('review_cards', where: 'source = ?', whereArgs: [source]);
      return _prunePicturesRows(txn);
    });
    await _finishRemove(within, pruned, pendingBlobReleases);
  }
}
