import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../ai/cloze.dart';
import '../ai/flashcards.dart';
import '../ai/fsrs.dart';
import '../ai/spaced_repetition.dart';
import 'content_store.dart';
import 'learning_repository.dart';
import 'repo_changes.dart';
import 'settings_repository.dart';
import '../review/study_plan.dart';

/// A flashcard kept for review, with its place in the schedule.
class ReviewCard {
  final String id;

  /// The note it came from, or [CardRepository.graphSource].
  final String source;
  final Flashcard card;
  final CardSchedule schedule;

  const ReviewCard({required this.id, required this.source, required this.card, required this.schedule});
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

  CardRepository(this._db, {this.settings}) {
    _changedElsewhere.stream.listen((_) => _changed());
    // (a card suspended or moved, a deck made, also by a sync)
    learning.changes.listen((groups) {
      if (groups.any((g) => g == LearningRepository.decksGroup || g.startsWith('cm:'))) _changed();
    });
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

  /// Of each source, how many cards were answered for the first time on the day of [now].
  Future<Map<String, int>> _startedToday(DateTime now) async {
    final day = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
    final rows = await _db.rawQuery('''
      SELECT c.source AS source, COUNT(DISTINCT l.card_id) AS n
        FROM review_log l JOIN review_cards c ON c.id = l.card_id
       WHERE l.at >= ? AND NOT EXISTS (SELECT 1 FROM review_log o WHERE o.card_id = l.card_id AND o.at < ?)
       GROUP BY c.source
    ''', [day, day]);
    return {for (final r in rows) r['source'] as String: (r['n'] as num).toInt()};
  }

  /// [rows] (in their order) without the new cards beyond what each source may still show today ([newPerDay]); [perDay] in place
  /// of the setting.
  Future<List<Map<String, Object?>>> _withNewLimited(List<Map<String, Object?>> rows, DateTime now, int? perDay) async {
    if (!rows.any(_fresh)) return rows;
    final limit = perDay ?? await newPerDay();
    final started = await _startedToday(now);
    final left = <String, int>{};
    final out = <Map<String, Object?>>[];
    for (final r in rows) {
      if (_fresh(r)) {
        final source = r['source'] as String;
        final n = left[source] ??= limit - (started[source] ?? 0);
        if (n <= 0) continue;
        left[source] = n - 1;
      }
      out.add(r);
    }
    return out;
  }

  final _changes = StreamController<void>.broadcast();

  /// Fires after cards were added, reviewed or removed.
  Stream<void> get changes => _changes.stream;
  void _changed() {
    if (!_changes.isClosed) _changes.add(null);
    RepoChanges.shared.announce(RepoKind.card);
  }

  static String idOf(String source, String front) => sha1.convert('$source\n${front.trim()}'.codeUnits).toString();

  static ReviewCard _card(Map<String, Object?> r) => ReviewCard(
        id: r['id'] as String,
        source: r['source'] as String,
        card: Flashcard(r['front'] as String, r['back'] as String, page: r['page'] as int?, kind: (r['kind'] as String?) ?? CardKind.basic, media: _media(r['media'])),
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
  /// The answer is how many were new.
  Future<int> addAll(String source, Iterable<Flashcard> cards, {DateTime? now}) async {
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
    var added = 0;
    await _db.transaction((txn) async {
      for (final c in cards) {
        final n = await txn.insert(
          'review_cards',
          {..._row(source, c), 'due': at, 'created_at': at},
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        if (n > 0) {
          added++;
          // (made again after it was deleted: no longer deleted for the other devices)
          await txn.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['card', idOf(source, c.identity)]);
        }
      }
    });
    if (added > 0) _changed();
    return added;
  }

  /// Keeps cards that come with a schedule of their own (from another program), as [addAll] does: one of [source] with the same
  /// question is not added again. The answer is how many were new.
  Future<int> addScheduled(String source, Iterable<(Flashcard, CardSchedule)> cards, {DateTime? now}) async {
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
    var added = 0;
    await _db.transaction((txn) async {
      for (final (c, s) in cards) {
        // (a card that was never answered is due now and has the mark of a new card: due = created_at)
        final fresh = s.reps == 0 && s.lapses == 0;
        final n = await txn.insert(
          'review_cards',
          {
            ..._row(source, c),
            'due': fresh ? at : (s.due ?? DateTime.fromMillisecondsSinceEpoch(at)).millisecondsSinceEpoch,
            'interval': s.interval,
            'ease': s.ease,
            'reps': s.reps,
            'lapses': s.lapses,
            'stability': s.stability,
            'difficulty': s.difficulty,
            'last_review': s.lastReview?.millisecondsSinceEpoch,
            'created_at': at,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        if (n > 0) {
          added++;
          // (made again after it was deleted: no longer deleted for the other devices)
          await txn.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['card', idOf(source, c.identity)]);
        }
      }
    });
    if (added > 0) _changed();
    return added;
  }

  /// The cards due at [now], the ones that have waited longest first. [source] limits them to one note's cards. Of the cards never
  /// answered, only as many a source as [newPerDay] still allows today are among them (unless [allNew]; [newLimit] in place of the
  /// setting).
  Future<List<ReviewCard>> due({DateTime? now, String? source, int? limit, bool allNew = false, int? newLimit}) async {
    final at = now ?? DateTime.now();
    final rows = await _db.query(
      'review_cards',
      where: source == null ? 'due <= ? AND $_active' : 'due <= ? AND source = ? AND $_active',
      whereArgs: [at.millisecondsSinceEpoch, ?source],
      orderBy: 'due, created_at',
      limit: allNew ? limit : null,
    );
    final kept = allNew ? rows : await _withNewLimited(rows, at, newLimit);
    return (limit == null ? kept : kept.take(limit)).map(_card).toList();
  }

  /// The cards among [ids] that are due at [now], as [due] orders them (and with the new ones limited as it does).
  Future<List<ReviewCard>> dueIds(Iterable<String> ids, {DateTime? now, bool allNew = false, int? newLimit}) async {
    final at = now ?? DateTime.now();
    final rows = <Map<String, Object?>>[];
    final all = ids.toList();
    for (var i = 0; i < all.length; i += 400) {
      final part = all.sublist(i, i + 400 > all.length ? all.length : i + 400);
      rows.addAll(await _db.query('review_cards', where: 'due <= ? AND $_active AND id IN (${List.filled(part.length, '?').join(',')})', whereArgs: [at.millisecondsSinceEpoch, ...part]));
    }
    rows.sort((a, b) {
      final byDue = (a['due'] as int).compareTo(b['due'] as int);
      return byDue != 0 ? byDue : (a['created_at'] as int).compareTo(b['created_at'] as int);
    });
    return (allNew ? rows : await _withNewLimited(rows, at, newLimit)).map(_card).toList();
  }

  /// How many cards never answered are due at [now] and wait for a later day ([newPerDay] is reached), of [source] or of all.
  Future<int> newWaiting({DateTime? now, String? source, int? newLimit}) async {
    final at = now ?? DateTime.now();
    final all = await dueCount(now: at, source: source, allNew: true);
    return all - await dueCount(now: at, source: source, newLimit: newLimit);
  }

  /// Every card, or those of [source], in the order they were made; the suspended ones only when [suspended] is.
  Future<List<ReviewCard>> all({String? source, bool suspended = true}) async {
    final where = [if (source != null) 'source = ?', if (!suspended) _active].join(' AND ');
    final rows = await _db.query('review_cards', where: where.isEmpty ? null : where, whereArgs: [?source], orderBy: 'created_at, rowid');
    return rows.map(_card).toList();
  }

  /// The cards among [ids] that are here, by id.
  Future<Map<String, ReviewCard>> byIds(Iterable<String> ids) async {
    final out = <String, ReviewCard>{};
    for (final part in _parts(ids.toList())) {
      for (final r in await _db.query('review_cards', where: 'id IN (${List.filled(part.length, '?').join(',')})', whereArgs: part)) {
        out[r['id'] as String] = _card(r);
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
  Future<int> dueCount({DateTime? now, String? source, bool allNew = false, int? newLimit}) async {
    final at = now ?? DateTime.now();
    final rows = await _db.rawQuery(
      'SELECT source, SUM(CASE WHEN due = created_at AND reps = 0 AND lapses = 0 THEN 1 ELSE 0 END) AS fresh, COUNT(*) AS n '
      'FROM review_cards WHERE due <= ? AND $_active${source == null ? '' : ' AND source = ?'} GROUP BY source',
      [at.millisecondsSinceEpoch, ?source],
    );
    var total = 0;
    final limit = allNew || !rows.any((r) => (r['fresh'] as num) > 0) ? 0 : newLimit ?? await newPerDay();
    final started = limit == 0 ? const <String, int>{} : await _startedToday(at);
    for (final r in rows) {
      final n = (r['n'] as num).toInt(), fresh = (r['fresh'] as num).toInt();
      total += allNew || fresh == 0 ? n : n - fresh + math.min(fresh, math.max(0, limit - (started[r['source']] ?? 0)));
    }
    return total;
  }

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
    await _db.transaction((txn) async {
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
    });
    _changed();
    return next;
  }

  /// Keeps the picture [png] ([width] x [height] pixels) of a card; the answer is its id (the same picture is kept once).
  Future<String> putPicture(Uint8List png, {required int width, required int height}) async {
    final id = sha1.convert(png).toString();
    await _db.insert('card_pictures', {'id': id, ...await BlobColumn.cardPicture.pack(ContentStore.shared, png), 'width': width, 'height': height},
        conflictAlgorithm: ConflictAlgorithm.ignore);
    return id;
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

  /// Takes away the pictures no card shows any more.
  Future<void> _prunePictures() async {
    final used = <String>{
      for (final r in await _db.query('review_cards', columns: ['media'], where: 'kind = ?', whereArgs: [CardKind.region]))
        if (_media(r['media'])?['picture'] case final String id) id,
    };
    for (final r in await _db.query('card_pictures', columns: ['id'])) {
      final id = r['id'] as String;
      if (!used.contains(id)) {
        final was = await BlobColumn.cardPicture.shaOf(_db, id);
        await _db.delete('card_pictures', where: 'id = ?', whereArgs: [id]);
        await BlobColumn.release(_db, ContentStore.shared, was);
        _pictures.remove(id);
      }
    }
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
    final gone = <String>[];
    await _db.transaction((txn) async {
      for (final i in existing.keys) {
        if (i >= base.masks.length || RegionCard.isEmptyMask(base.masks[i])) gone.add(existing[i]!.id);
      }
      for (final (i, m) in base.masks.indexed) {
        if (RegionCard.isEmptyMask(m)) continue;
        final card = base.withCovers(base.masks, hideAll: base.hideAll, rev: rev, ask: i).card(answer: i < labels.length ? labels[i].trim() : '');
        final row = _row(source, card);
        if (existing.containsKey(i)) {
          final n = await txn.update('review_cards', {for (final k in ['front', 'back', 'page', 'kind', 'media']) k: row[k]}, where: 'id = ?', whereArgs: [row['id']]);
          if (n > 0) updated++;
        } else {
          await txn.insert('review_cards', {...row, 'due': at, 'created_at': at}, conflictAlgorithm: ConflictAlgorithm.ignore);
          await txn.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['card', row['id']]);
          added++;
        }
      }
      for (final id in gone) {
        await txn.delete('review_cards', where: 'id = ?', whereArgs: [id]);
        await txn.delete('review_log', where: 'card_id = ?', whereArgs: [id]);
        await txn.insert('sync_tombstones', {'kind': 'card', 'id': id, 'deleted_at': at}, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
    if (gone.isNotEmpty) await _prunePictures();
    _changed();
    return (added: added, updated: updated, removed: gone.length);
  }

  // ---- decks, and cards written or changed by hand

  /// The hand-made decks (row id -> name), by name.
  Future<Map<String, String>> handDecks() async {
    final decks = [for (final d in await learning.list(LearningRepository.decksGroup, kind: 'deck')) (d.id, '${d.data['name'] ?? ''}')]
      ..sort((a, b) => a.$2.toLowerCase().compareTo(b.$2.toLowerCase()));
    return {for (final (id, name) in decks) id: name};
  }

  /// The id of the deck called [name] (letters in any case), made when there is none.
  Future<String> handDeck(String name) async {
    final wanted = name.trim();
    for (final MapEntry(:key, :value) in (await handDecks()).entries) {
      if (value.toLowerCase() == wanted.toLowerCase()) return key;
    }
    return (await learning.put(LearningRepository.decksGroup, 'deck', {'name': wanted})).id;
  }

  /// The deck a card is in as a person sees it: `hand:<deck>` when it was moved to a deck that is there, else its source.
  static String groupOf(ReviewCard card, Map<String, CardMeta> meta, Map<String, String> decks) {
    final deck = meta[card.id]?.deckId;
    return deck != null && decks.containsKey(deck) ? '$handPrefix$deck' : card.source;
  }

  /// A card written by hand has a random id: its text may be changed, or the same written twice.
  static String _newCardId() => sha1.convert(utf8.encode(LearningRepository.newId())).toString();

  Future<List<String>> _insert(String source, List<Flashcard> cards, DateTime? now) async {
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final ids = <String>[];
    await _db.transaction((txn) async {
      for (final c in cards) {
        final id = _newCardId();
        await txn.insert('review_cards', {..._row(source, c), 'id': id, 'due': at, 'created_at': at});
        ids.add(id);
      }
    });
    if (ids.isNotEmpty) _changed();
    return ids;
  }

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
    await _db.update('review_cards', {'front': front.trim(), 'back': back.trim(), 'media': jsonEncode(media)}, where: 'id = ?', whereArgs: [id]);
    _changed();
    return true;
  }

  static int _revOf(ReviewCard c) => (c.card.media?['rev'] as num?)?.toInt() ?? 0;

  /// The cards of the text [card] is one of: the cloze cards of its source with the same text. When the same text was written twice
  /// (a number is there twice), only those made together with [card].
  Future<List<ReviewCard>> clozeSiblings(ReviewCard card) async => [for (final r in await _siblingRows(card)) _card(r)];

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
    final siblings = [for (final r in rows) _card(r)];
    if (numbers.isEmpty || siblings.isEmpty) return nothing;
    final byNumber = <int, ReviewCard>{for (final s in siblings) s.card.clozeNumber: s};
    if (front == siblings.first.card.front && back == siblings.first.card.back && numbers.length == siblings.length && numbers.every(byNumber.containsKey)) return nothing;
    // (a new number is made "when the others were", so that they are told from the same text written again)
    final at = rows.where((r) => r['id'] == card.id).firstOrNull?['created_at'] as int? ?? (now ?? DateTime.now()).millisecondsSinceEpoch;
    final rev = siblings.fold<int>(0, (m, c) => math.max(m, _revOf(c))) + 1;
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
          await txn.insert('review_cards', {...row, 'id': id, 'source': card.source, 'page': card.card.page, 'kind': CardKind.cloze, 'due': at, 'created_at': at});
          fresh.add(id);
        }
      }
    });
    final deck = (await learning.cardMeta(card.id))?.deckId;
    if (deck != null) await learning.setDeck(fresh, deck);
    if (gone.isNotEmpty) await removeAll(gone);
    _changed();
    return (added: fresh.length, updated: updated, removed: gone.length);
  }

  /// Suspends the cards [ids] (they are not asked and not counted as due), or takes them back.
  Future<void> setSuspended(Iterable<String> ids, bool suspended) => learning.setSuspended(ids, suspended);

  /// Deletes the cards [ids] with what was answered on them.
  Future<void> removeAll(Iterable<String> ids) async {
    final all = ids.toList();
    if (all.isEmpty) return;
    await _db.transaction((txn) async {
      for (final part in _parts(all)) {
        final marks = List.filled(part.length, '?').join(',');
        await txn.delete('review_cards', where: 'id IN ($marks)', whereArgs: part);
        await txn.delete('review_log', where: 'card_id IN ($marks)', whereArgs: part);
      }
    });
    await _tomb(all);
    await _prunePictures();
    _changed();
  }

  /// Tells the other devices that these cards were deleted (see `CardSync`).
  Future<void> _tomb(List<String> ids) async {
    final at = DateTime.now().millisecondsSinceEpoch;
    final batch = _db.batch();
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

  Future<void> remove(String id) async {
    await _db.delete('review_cards', where: 'id = ?', whereArgs: [id]);
    await _db.delete('review_log', where: 'card_id = ?', whereArgs: [id]);
    await _tomb([id]);
    await _prunePictures();
    _changed();
  }

  /// Forgets every card of [source] (a note that was deleted, say).
  Future<void> removeSource(String source) async {
    final ids = [for (final r in await _db.query('review_cards', columns: ['id'], where: 'source = ?', whereArgs: [source])) r['id'] as String];
    await _tomb(ids);
    await _db.delete('review_log', where: 'card_id IN (SELECT id FROM review_cards WHERE source = ?)', whereArgs: [source]);
    await _db.delete('review_cards', where: 'source = ?', whereArgs: [source]);
    await _prunePictures();
    _changed();
  }
}
