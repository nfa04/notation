import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:notation_content/data/note_data.dart';

import '../core/field_merge.dart';
import '../core/fsrs.dart';
import '../core/hlc.dart';
import '../core/quote_keys.dart';
import '../util/whole_number.dart';
import 'card_repository.dart';
import 'card_sync.dart';
import 'cited_places_repository.dart';
import 'content_store.dart';
import 'learning_repository.dart';
import 'learning_sync.dart';
import 'note_ai_repository.dart';
import 'picture_refs.dart';
import 'repo_changes.dart';
import 'repo_write.dart';
import 'settings_repository.dart';

/// The study content made from one note, which a locked note takes into its encrypted block (as `study.json` of its note file) and out of
/// the database while it is put away: its flashcards (with their history and pictures), the saved quiz questions that name it (with the
/// attempts that hold answers to them; a quiz made only of them goes as a whole), the edits of graphs that name it, the state of its
/// problem sheet, the questions practice exams kept of its pages, the summary points study plans hold of its parts and the words of it
/// that were kept about quotes (see `quoteContentNote`).
///
/// What the block holds is written down in `locked_study` (ids and digests, no content). Only a row that is there exactly as the block
/// has it is ever deleted, so nothing is lost: a row that changed since, or came from elsewhere, stays until the note is put away again.
class LockedStudy {
  final Database _db;
  final ContentStore? _store;

  LockedStudy(this._db, this._store);

  static const _examPrefix = 'mock_exam:', _planPrefix = 'study_plan:';

  late final CardSync _cards = CardSync(_db, scheduler: () async {
    final r = double.tryParse(await SettingsRepository(_db).get(CardRepository.retentionKey) ?? '');
    return Fsrs(retention: (r ?? 0.9).clamp(CardRepository.minRetention, CardRepository.maxRetention).toDouble());
  });

  /// The locked notes that are put away: nothing made from them is taken in.
  static Future<Set<String>> closedNotes(DatabaseExecutor db) async => {for (final r in await db.query('note_locks', columns: ['note_id'], where: 'open = 0')) r['note_id'] as String};

  /// The ids of the rows that are in the blocks of [closed] notes.
  static Future<Set<String>> heldIds(DatabaseExecutor db, Set<String> closed) async => {
        if (closed.isNotEmpty)
          for (final r in await db.query('locked_study', columns: ['note_id', 'id']))
            if (closed.contains(r['note_id'])) r['id'] as String,
      };

  /// Whether the content [data] of a graph edit names one of [notes]: as the note of a node of the person's own, or in what says which
  /// node of a made graph is meant.
  static bool namesNote(Object? data, Set<String> notes) {
    if (data is List) return data.any((v) => namesNote(v, notes));
    if (data is! Map) return false;
    if (notes.contains(data['note']) || ((data['t'] == 'note' || data['t'] == 'fact') && notes.contains(data['n']))) return true;
    return data.values.any((v) => namesNote(v, notes));
  }

  /// Whether the content [data] of a made item lists one of [notes] among what it cites.
  static bool citesNote(Object? data, Set<String> notes) => data is Map && CitedPlace.listFrom(data['cites']).any((c) => notes.contains(c.noteId));

  /// Whether the made item with content [data] in group [grp] belongs to one of [notes]: it cites one, or it is kept with one.
  static bool madeFrom(String grp, Object? data, Set<String> notes) =>
      citesNote(data, notes) || (grp.startsWith(LearningRepository.noteMadePrefix) && notes.contains(grp.substring(LearningRepository.noteMadePrefix.length)));

  /// Whether the item with content [data] in group [grp] was made from, or is kept with, another note than [noteId] too.
  static bool _shared(String grp, Object? data, String noteId) =>
      LearningRepository.isMade(grp) &&
      ((grp.startsWith(LearningRepository.noteMadePrefix) && grp.substring(LearningRepository.noteMadePrefix.length) != noteId) || (data is Map && CitedPlace.listFrom(data['cites']).any((c) => c.noteId != noteId)));

  /// Whether the block of [noteId] holds an item made from several notes that is nowhere in the database: with the block, it would go.
  Future<bool> onlyInBlock(String noteId) async =>
      (await _db.rawQuery("SELECT 1 FROM locked_study WHERE note_id = ? AND kind = 'made' AND id NOT IN (SELECT id FROM learning_items) LIMIT 1", [noteId])).isNotEmpty;

  /// Deletes the items [held] back, as a removal that the other devices and the other blocks that have them take too.
  Future<void> discard(Map<String, List<Object?>> held) async {
    await _db.write((txn, changes) async {
      for (final MapEntry(key: grp, value: rows) in held.entries) {
        for (final r in rows) {
          final m = r as Map;
          final hlc = Hlc.tick(wholeNumber(m['hlc']));
          await txn.insert('learning_items', {'id': m['id'], 'grp': grp, 'kind': m['kind'], 'data': '{}', 'hlc': hlc, 'updated_at': Hlc.ms(hlc), 'removed': 1}, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
      changes.after(() => LearningRepository.announce(_db, held.keys.toSet()));
    });
  }

  static String _hash(Object? o) => sha1.convert(utf8.encode(jsonEncode(o))).toString();

  /// The digest of a part of an exam or a plan, whatever the order of its fields: a merge with another device writes them in its own.
  static String _partHash(Object? o) => sha1.convert(utf8.encode(canonicalJson(o))).toString();

  /// Whether [listed] is the digest of the part [o], also as it was written before the order stopped counting.
  static bool _isPart(String? listed, Object? o) => listed != null && (listed == _partHash(o) || listed == _hash(o));

  /// A card without what it cites: those rows are purged before the card is compared (see [purge]).
  static String _cardHash(Map card) => _hash({...card}..remove('x'));

  static String _itemHash(Map<String, Object?> r) => _hash([r['grp'], r['kind'], r['removed'], r['data'], r['hlc']]);

  static String _bookmarkHash(Map r) => _hash([r['page_index'], r['label'], r['created_at']]);

  static String _reminderHash(Map r) => _hash([
        r['id'],
        r['kind'],
        r['ref_id'],
        r['title'],
        r['at'],
        r['repeat'],
        r['auto'],
        r['fired_to'],
        r['created_at'],
        r['trashed_at'],
      ]);

  Future<bool> _hasTable(String name) async =>
      (await _db.rawQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [name])).isNotEmpty;

  /// The `learning_items` rows that go with [noteId].
  Future<List<Map<String, Object?>>> _items(String noteId) async => itemsOf(await _db.query('learning_items', where: 'removed = 0', orderBy: 'grp, id'), {noteId});

  /// Of the rows [live] (those of `learning_items` that are not removed, by group and id), the ones that belong to [notes].
  static List<Map<String, Object?>> itemsOf(List<Map<String, Object?>> live, Set<String> notes) {
    Iterable<Map<String, Object?>> under(String prefix) => live.where((r) => (r['grp'] as String).startsWith(prefix));
    final quizzes = <String, List<Map<String, Object?>>>{};
    for (final r in under('q:')) {
      (quizzes[r['grp'] as String] ??= []).add(r);
    }
    final out = <Map<String, Object?>>[];
    for (final rows in quizzes.values) {
      final questions = [for (final r in rows) if (r['kind'] == 'question') r];
      final mine = {for (final r in questions) if (notes.contains(LearningRepository.decodeData(r['data'])['noteId'])) r['id'] as String};
      if (mine.isEmpty) continue;
      if (mine.length == questions.length) {
        out.addAll(rows);
        continue;
      }
      for (final r in rows) {
        if (mine.contains(r['id']) || (r['kind'] == 'attempt' && answers(LearningRepository.decodeData(r['data']), mine))) out.add(r);
      }
    }
    for (final r in under('g:')) {
      if (namesNote(LearningRepository.decodeData(r['data']), notes)) out.add(r);
    }
    // (the lines of an exam sheet taken from such a note)
    for (final r in under('xs:')) {
      if (notes.contains(LearningRepository.decodeData(r['data'])['noteId'])) out.add(r);
    }
    for (final r in [...under('mc:'), ...under('mn:')]) {
      if (madeFrom(r['grp'] as String, LearningRepository.decodeData(r['data']), notes)) out.add(r);
    }
    final sheets = {for (final id in notes) LearningRepository.sheetGroup(id)};
    out.addAll(live.where((r) => sheets.contains(r['grp'])));
    return out;
  }

  /// Whether the attempt [data] holds an answer to one of [questions].
  static bool answers(Object? data, Set<String> questions) {
    final answers = data is Map ? data['answers'] : null;
    return answers is List && answers.any((a) => a is Map && questions.contains(a['q']));
  }

  /// Whether the database holds study content of [noteId] that its block does not have, or has in another form. (What was taken away
  /// since does not count: deletions are told on their own, and the block loses it when it is next written.)
  Future<bool> stale(String noteId) async {
    final study = await collect(noteId);
    final rows = _rowsOf(noteId, study);
    final old = {for (final r in await _db.query('locked_study', where: 'note_id = ?', whereArgs: [noteId])) (r['kind'] as String, r['id'] as String): r['hash'] as String};
    return _differs(old, rows, study);
  }

  /// The exams that keep something of [noteId]: id -> card id -> the question it keeps (`q`), the answer typed to it (`a`) and the
  /// picture of the answer written to it (`p`). Of [cards], the note's cards, an answer (typed or written) goes with the note also
  /// where the exam keeps no question for it.
  Future<Map<String, Map<String, Object?>>> _exams(String noteId, Set<String> cards) async {
    final out = <String, Map<String, Object?>>{};
    final rows = await SettingsRepository(_db).under(_examPrefix);
    for (final MapEntry(:key, :value) in rows.entries) {
      final exam = _json(value.value);
      if (exam == null) continue;
      final questions = exam['q'] is Map ? exam['q'] as Map : const {};
      final answers = exam['answers'] is Map ? exam['answers'] as Map : const {};
      final pics = exam['pics'] is Map ? exam['pics'] as Map : const {};
      final mine = <String, Object?>{
        for (final e in questions.entries)
          if (e.value is Map && (e.value as Map)['src'] == noteId) e.key as String: {'q': e.value, if (answers[e.key] != null) 'a': answers[e.key], if (pics[e.key] != null) 'p': pics[e.key]},
        for (final id in {...pics.keys, ...answers.keys})
          if (cards.contains(id) && !questions.containsKey(id)) id as String: {if (pics.containsKey(id)) 'p': pics[id], if (answers[id] != null) 'a': answers[id]},
      };
      if (mine.isNotEmpty) out[key.substring(_examPrefix.length)] = mine;
    }
    return out;
  }

  /// The study plans that hold summary points of parts of [noteId]: plan id -> part id -> them.
  Future<Map<String, Map<String, Object?>>> _plans(String noteId) async {
    final out = <String, Map<String, Object?>>{};
    final rows = await SettingsRepository(_db).under(_planPrefix);
    for (final MapEntry(:key, :value) in rows.entries) {
      final plan = _json(value.value);
      final units = plan?['units'], material = plan?['material'];
      if (units is! List || material is! Map) continue;
      final mine = <String, Object?>{
        for (final u in units)
          if (u is Map && u['note'] == noteId && material[u['id']] != null) u['id'] as String: material[u['id']],
      };
      if (mine.isNotEmpty) out[key.substring(_planPrefix.length)] = mine;
    }
    return out;
  }

  /// The settings that hold words of [noteId] said about quotes: key -> value.
  Future<Map<String, String>> _quotes(String noteId) async => {
        for (final prefix in const [quoteHeadingsPrefix, quoteTextPrefix])
          for (final e in (await SettingsRepository(_db).under('$prefix$noteId')).entries)
            if (quoteContentNote(e.key) == noteId) e.key: e.value.value,
      };

  static Map<String, Object?>? _json(String text) {
    try {
      final j = jsonDecode(text);
      return j is Map ? j.cast<String, Object?>() : null;
    } on FormatException {
      return null;
    }
  }

  /// The pictures the cards [cards], the exam entries [exams] (see [_exams]) and the learning rows [items] name.
  static Set<String> _pictures(List<Map<String, Object?>> cards, Map<String, Map<String, Object?>> exams, Iterable<Map<String, Object?>> items) => {
        ...CardSync.picturesOf(cards),
        for (final e in exams.values)
          for (final kept in e.values.whereType<Map>()) ...[
            if (kept['q'] case final Map q) ...mediaPictures(q['m']),
            if (kept['p'] case final String p) p,
          ],
        for (final r in items) ...answerPictures(r['data']),
      };

  /// An answer kept with another note that cites [noteId], as an earlier version wrote it there (a row of what the AI made of that note),
  /// becomes an item made from several notes, which goes into the block of any of them. (One whose places were purged by a lock of an
  /// earlier version cannot be told apart any more.)
  Future<void> _moveKept(String noteId) async {
    // (`saved` is the kind of a kept answer, `keptKind` of the screens)
    final rows = await _db.rawQuery(
        "SELECT DISTINCT a.note_id, a.key, a.content, a.created_at, a.model FROM cited_places p JOIN note_ai a ON p.made_id = a.note_id || '/' || a.kind || '/' || a.key "
        "WHERE p.made_kind = ? AND p.note_id = ? AND a.note_id != ? AND a.kind = 'saved'",
        [CitedPlacesRepository.ai, noteId, noteId]);
    for (final r in rows) {
      final kept = r['note_id'] as String, key = r['key'] as String;
      final cites = await CitedPlacesRepository(_db).of(CitedPlacesRepository.ai, CitedPlacesRepository.aiId(kept, 'saved', key));
      await LearningRepository(_db).put('${LearningRepository.noteMadePrefix}$kept', 'made', {
        'kind': 'saved',
        'content': r['content'],
        'model': r['model'],
        'at': r['created_at'],
        'cites': [for (final c in cites) c.toJson(), if (!cites.any((c) => c.noteId == kept)) CitedPlace(kept).toJson()],
      }, id: 'kept-$kept-$key');
      await NoteAiRepository(_db).delete(kept, 'saved', key);
      // (a change of that note, for the other devices)
      await _db.rawUpdate('UPDATE notes SET updated_at = max(?, updated_at + 1) WHERE id = ?', [DateTime.now().millisecondsSinceEpoch, kept]);
    }
  }

  /// Everything made from [noteId] that is in the database now; empty when there is nothing. A picture whose file is gone is left out ([lost]
  /// is told its id): it would else keep the note from ever being put away.
  Future<Map<String, Object?>> collect(String noteId, {void Function(String picture)? lost}) async {
    await _moveKept(noteId);
    final cards = await _cards.deck(noteId);
    final items = await _items(noteId);
    final exams = await _exams(noteId, {for (final c in cards) c['id'] as String});
    final plans = await _plans(noteId);
    final quotes = await _quotes(noteId);
    final tags = await _hasTable('note_tags')
        ? [for (final r in await _db.query('note_tags', columns: ['tag'], where: 'note_id = ?', whereArgs: [noteId], orderBy: 'tag')) r['tag'] as String]
        : const <String>[];
    final bookmarks = await _hasTable('page_bookmarks')
        ? [
            for (final r in await _db.query('page_bookmarks', columns: ['page_index', 'label', 'created_at'], where: 'note_id = ?', whereArgs: [noteId], orderBy: 'page_index'))
              {'page_index': r['page_index'], 'label': r['label'], 'created_at': r['created_at']},
          ]
        : const <Map<String, Object?>>[];
    final reminders = await _hasTable('reminders')
        ? [
            for (final r in await _db.query('reminders', where: "kind = 'note' AND ref_id = ?", whereArgs: [noteId], orderBy: 'id'))
              {...r},
          ]
        : const <Map<String, Object?>>[];
    final pictures = <String, Object?>{};
    for (final id in _pictures(cards, exams, items)) {
      final ({Uint8List png, int width, int height})? p;
      try {
        p = await _cards.picture(id);
      } on StateError {
        lost?.call(id);
        continue;
      }
      if (p != null) pictures[id] = {'w': p.width, 'h': p.height, 'png': base64.encode(p.png)};
    }
    final learn = <String, List<Map<String, Object?>>>{};
    for (final r in items) {
      (learn[r['grp'] as String] ??= []).add({'id': r['id'], 'kind': r['kind'], 'data': LearningRepository.decodeData(r['data']), 'hlc': r['hlc'], 'at': r['updated_at'], 'removed': r['removed']});
    }
    return {
      if (cards.isNotEmpty) 'cards': cards,
      if (pictures.isNotEmpty) 'pictures': pictures,
      if (learn.isNotEmpty) 'learn': learn,
      if (exams.isNotEmpty) 'exams': exams,
      if (plans.isNotEmpty) 'plans': plans,
      if (quotes.isNotEmpty) 'quotes': quotes,
      if (tags.isNotEmpty) 'tags': tags,
      if (bookmarks.isNotEmpty) 'bookmarks': bookmarks,
      if (reminders.isNotEmpty) 'reminders': reminders,
    };
  }

  /// The made items in [study] (the block of a note) that are not in the database and cannot be put there now, because another of their
  /// notes is locked and put away (group -> rows, as [collect] gives them). Who holds the block keeps them in it (see [NoteLockService]).
  Future<Map<String, List<Object?>>> heldBack(Map<String, Object?> study) async {
    final closed = await closedNotes(_db);
    final out = <String, List<Object?>>{};
    for (final MapEntry(key: grp, value: rows) in ((study['learn'] as Map?) ?? const {}).entries) {
      if (grp is! String || !LearningRepository.isMade(grp) || rows is! List) continue;
      for (final r in rows) {
        if (r is! Map || r['removed'] != 0 || !madeFrom(grp, r['data'], closed)) continue;
        if ((await _db.query('learning_items', columns: ['id'], where: 'id = ?', whereArgs: [r['id']])).isEmpty) (out[grp] ??= []).add(r);
      }
    }
    return out;
  }

  /// Adds to [study] (from [collect]) the rows [held] by the block before, so that the block written next still has them. A row that is
  /// in the database again, also as removed, is left to [collect].
  Future<void> keepHeld(Map<String, Object?> study, Map<String, List<Object?>> held) async {
    if (held.isEmpty) return;
    final learn = {...?(study['learn'] as Map?)?.cast<String, Object?>()};
    for (final MapEntry(key: grp, value: rows) in held.entries) {
      final keep = [
        for (final r in rows)
          if ((await _db.query('learning_items', columns: ['id'], where: 'id = ?', whereArgs: [(r as Map)['id']])).isEmpty) r,
      ];
      if (keep.isNotEmpty) learn[grp] = [...?(learn[grp] as List?), ...keep];
    }
    if (learn.isNotEmpty) study['learn'] = learn;
  }

  /// Puts in the database what was [held] back and no longer has a note that is put away: the others stay where they are.
  Future<void> putBack(Map<String, List<Object?>> held) async {
    final sync = LearningSync(_db);
    for (final MapEntry(key: grp, value: rows) in held.entries) {
      await sync.applyRows(grp, rows);
    }
  }

  /// What says which rows [study] (from [collect]) of [noteId] holds: (kind, id) -> digest.
  static Map<(String, String), String> _rowsOf(String noteId, Map<String, Object?> study) {
    final rows = <(String, String), String>{};
    for (final c in (study['cards'] as List?) ?? const []) {
      rows[('card', (c as Map)['id'] as String)] = _cardHash(c);
    }
    for (final MapEntry(key: grp, value: items) in ((study['learn'] as Map?) ?? const {}).entries) {
      for (final i in items as List) {
        final m = i as Map;
        // (as the row is kept, see [_itemHash])
        final hash = _itemHash({'grp': grp, 'kind': m['kind'], 'removed': m['removed'], 'data': LearningRepository.encodeData(m['data']), 'hlc': m['hlc']});
        rows[(_shared(grp as String, m['data'], noteId) ? 'made' : 'item', m['id'] as String)] = hash;
      }
    }
    for (final MapEntry(key: exam, value: kept) in ((study['exams'] as Map?) ?? const {}).entries) {
      for (final MapEntry(key: card, value: v) in (kept as Map).entries) {
        rows[('exam', '$exam/$card')] = _partHash(v);
      }
    }
    for (final MapEntry(key: plan, value: kept) in ((study['plans'] as Map?) ?? const {}).entries) {
      for (final MapEntry(key: unit, value: v) in (kept as Map).entries) {
        rows[('plan', '$plan/$unit')] = _partHash(v);
      }
    }
    for (final MapEntry(key: key, value: v) in ((study['quotes'] as Map?) ?? const {}).entries) {
      rows[('quote', key as String)] = _hash(v);
    }
    for (final t in (study['tags'] as List?) ?? const []) {
      rows[('tag', t as String)] = _hash(t);
    }
    for (final b in (study['bookmarks'] as List?) ?? const []) {
      final m = b as Map;
      rows[('bookmark', '${m['page_index']}')] = _bookmarkHash(m);
    }
    for (final r in (study['reminders'] as List?) ?? const []) {
      final m = r as Map;
      rows[('reminder', m['id'] as String)] = _reminderHash(m);
    }
    return rows;
  }

  /// Whether [rows] (from [_rowsOf], of [study]) has a row that is not in [old], or is there with another content.
  static bool _differs(Map<(String, String), String> old, Map<(String, String), String> rows, Map<String, Object?> study) => rows.entries.any((e) {
        if (old[e.key] == e.value) return false;
        final (kind, id) = e.key;
        if (kind != 'exam' && kind != 'plan') return true;
        for (final MapEntry(key: whole, value: kept) in ((study['${kind}s'] as Map?) ?? const {}).entries) {
          for (final MapEntry(key: part, value: v) in (kept as Map).entries) {
            if ('$whole/$part' == id) return !_isPart(old[e.key], v);
          }
        }
        return true;
      });

  /// Writes down what the block of [noteId] now holds ([study], from [collect]); true when that is not what it held before.
  Future<bool> record(String noteId, Map<String, Object?> study) async {
    final rows = _rowsOf(noteId, study);
    var changed = false;
    await _db.transaction((txn) async {
      final old = {for (final r in await txn.query('locked_study', where: 'note_id = ?', whereArgs: [noteId])) (r['kind'] as String, r['id'] as String): r['hash'] as String};
      changed = old.length != rows.length || _differs(old, rows, study);
      if (!changed) return;
      await txn.delete('locked_study', where: 'note_id = ?', whereArgs: [noteId]);
      for (final MapEntry(key: (kind, id), value: hash) in rows.entries) {
        await txn.insert('locked_study', {'note_id': noteId, 'kind': kind, 'id': id, 'hash': hash});
      }
    });
    return changed;
  }

  /// Forgets what the block of [noteId] holds: the lock was taken off, or replaced by one made elsewhere.
  Future<void> forget(String noteId) => _db.delete('locked_study', where: 'note_id = ?', whereArgs: [noteId]);

  /// Takes out of the database what [record] wrote down for [noteId] and is still as it was then.
  Future<void> purge(String noteId) async {
    // (the copy made before an upgrade is purged too, and may be of a schema without the table)
    if ((await _db.rawQuery("SELECT 1 FROM sqlite_master WHERE name = 'locked_study'")).isEmpty) return;
    await _takeOut(noteId, {for (final r in await _db.query('locked_study', where: 'note_id = ?', whereArgs: [noteId])) (r['kind'] as String, r['id'] as String): r['hash'] as String});
  }

  /// Takes [study] (from [collect]) out of the database, leaving what [record] wrote down as it is (see `HiddenText.putAwayStudy`).
  Future<void> takeOut(String noteId, Map<String, Object?> study) => _takeOut(noteId, _rowsOf(noteId, study));

  Future<void> _takeOut(String noteId, Map<(String, String), String> listed) async {
    if (listed.isEmpty) return;
    final deck = await _cards.deck(noteId);
    final cards = [for (final c in deck) if (listed[('card', c['id'] as String)] == _cardHash(c)) c];
    final exams = await _exams(noteId, {for (final c in deck) c['id'] as String});
    final gone = <String, Map<String, Object?>>{};
    for (final MapEntry(key: exam, value: kept) in exams.entries) {
      for (final MapEntry(key: card, value: v) in kept.entries) {
        if (_isPart(listed[('exam', '$exam/$card')], v)) (gone[exam] ??= {})[card] = v;
      }
    }
    for (final MapEntry(key: plan, value: kept) in (await _plans(noteId)).entries) {
      final units = [for (final MapEntry(key: unit, value: v) in kept.entries) if (_isPart(listed[('plan', '$plan/$unit')], v)) unit];
      if (units.isNotEmpty) await _changePlan(plan, (material) => units.forEach(material.remove));
    }
    final settings = SettingsRepository(_db);
    for (final MapEntry(key: key, value: v) in (await _quotes(noteId)).entries) {
      if (listed[('quote', key)] == _hash(v)) await settings.remove(key);
    }
    final hasTags = await _hasTable('note_tags');
    final hasBookmarks = await _hasTable('page_bookmarks');
    final hasReminders = await _hasTable('reminders');
    final groups = <String>{};
    final items = <Map<String, Object?>>[];
    var removedTags = false, removedBookmarks = false, removedReminders = false;
    await _db.write((txn, changes) async {
      for (final c in cards) {
        await txn.delete('review_cards', where: 'id = ?', whereArgs: [c['id']]);
        await txn.delete('review_log', where: 'card_id = ?', whereArgs: [c['id']]);
      }
      for (final MapEntry(key: (kind, id), value: hash) in listed.entries) {
        if (kind == 'tag' && hasTags) {
          if (_hash(id) != hash) continue;
          if (await txn.delete('note_tags', where: 'note_id = ? AND tag = ?', whereArgs: [noteId, id]) > 0) removedTags = true;
          continue;
        }
        if (kind == 'bookmark' && hasBookmarks) {
          final page = int.tryParse(id);
          if (page == null) continue;
          final rows = await txn.query('page_bookmarks', columns: ['page_index', 'label', 'created_at'], where: 'note_id = ? AND page_index = ?', whereArgs: [noteId, page]);
          if (rows.isEmpty || _bookmarkHash(rows.single) != hash) continue;
          if (await txn.delete('page_bookmarks', where: 'note_id = ? AND page_index = ?', whereArgs: [noteId, page]) > 0) removedBookmarks = true;
          continue;
        }
        if (kind == 'reminder' && hasReminders) {
          final rows = await txn.query('reminders', where: "id = ? AND kind = 'note' AND ref_id = ?", whereArgs: [id, noteId]);
          if (rows.isEmpty || _reminderHash(rows.single) != hash) continue;
          if (await txn.delete('reminders', where: "id = ? AND kind = 'note' AND ref_id = ?", whereArgs: [id, noteId]) > 0) removedReminders = true;
          continue;
        }
        if (kind != 'item' && kind != 'made') continue;
        final rows = await txn.query('learning_items', where: 'id = ?', whereArgs: [id]);
        if (rows.isEmpty || _itemHash(rows.single) != hash) continue;
        await txn.delete('learning_items', where: 'id = ?', whereArgs: [id]);
        groups.add(rows.single['grp'] as String);
        items.add(rows.single);
      }
      if (removedTags) changes.add(RepoKind.tag);
      if (removedBookmarks) changes.add(RepoKind.bookmark);
      if (removedReminders) changes.add(RepoKind.reminder);
    });
    for (final MapEntry(key: exam, value: kept) in gone.entries) {
      await _changeExam(exam, (questions, answers, pics) {
        for (final card in kept.keys) {
          questions.remove(card);
          answers.remove(card);
          pics.remove(card);
        }
      });
    }
    // the pictures nothing else names
    final used = await referencedPictures(_db);
    for (final id in _pictures(cards, gone, items).difference(used)) {
      final was = await BlobColumn.cardPicture.shaOf(_db, id);
      await _db.delete('card_pictures', where: 'id = ?', whereArgs: [id]);
      await BlobColumn.release(_db, _store, was);
    }
    _announce(groups, cards.isNotEmpty);
  }

  /// Puts back what a block held. Cards and quiz rows are merged as the sync merges them, so what changed or was deleted meanwhile counts.
  Future<void> restore(String noteId, Map<String, Object?> study) async {
    for (final MapEntry(key: id, value: p) in ((study['pictures'] as Map?) ?? const {}).entries) {
      if (p case {'w': final int w, 'h': final int h, 'png': final String png}) await _cards.applyPicture(id as String, base64.decode(png), w, h);
    }
    final cards = study['cards'];
    if (cards is List) await _cards.applyDeck(noteId, cards);
    final learn = study['learn'];
    if (learn is Map) {
      final sync = LearningSync(_db);
      for (final MapEntry(key: grp, value: rows) in learn.entries) {
        if (grp is String && rows is List) await sync.applyRows(grp, rows);
      }
    }
    final quotes = study['quotes'];
    if (quotes is Map) {
      final settings = SettingsRepository(_db);
      for (final MapEntry(key: key, value: v) in quotes.entries) {
        // (only what is of this note, and what was not said anew meanwhile)
        if (key is String && v is String && quoteContentNote(key) == noteId && await settings.get(key) == null) await settings.set(key, v);
      }
    }
    final plans = study['plans'];
    if (plans is Map) {
      for (final MapEntry(key: plan, value: kept) in plans.entries) {
        if (plan is! String || kept is! Map) continue;
        await _changePlan(plan, (material) {
          for (final MapEntry(key: unit, value: v) in kept.entries) {
            material.putIfAbsent(unit as String, () => v);
          }
        });
      }
    }
    final tags = study['tags'];
    if (tags is List && tags.isNotEmpty && await _hasTable('note_tags')) {
      await _db.write((txn, changes) async {
        for (final t in tags) {
          if (t is String) await txn.insert('note_tags', {'note_id': noteId, 'tag': t}, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
        changes.add(RepoKind.tag);
      });
    }
    final bookmarks = study['bookmarks'];
    if (bookmarks is List && bookmarks.isNotEmpty && await _hasTable('page_bookmarks')) {
      await _db.write((txn, changes) async {
        for (final b in bookmarks) {
          if (b is Map && b['page_index'] is int) {
            await txn.insert(
              'page_bookmarks',
              {
                'note_id': noteId,
                'page_index': b['page_index'] as int,
                'label': (b['label'] as String?) ?? '',
                'created_at': (b['created_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
              },
              conflictAlgorithm: ConflictAlgorithm.ignore,
            );
          }
        }
        changes.add(RepoKind.bookmark);
      });
    }
    final reminders = study['reminders'];
    if (reminders is List && reminders.isNotEmpty && await _hasTable('reminders')) {
      final columns = {for (final r in await _db.rawQuery('PRAGMA table_info(reminders)')) r['name'] as String};
      await _db.write((txn, changes) async {
        for (final r in reminders) {
          if (r is Map && r['id'] is String && r['title'] is String && r['at'] is int) {
            final row = <String, Object?>{
              'id': r['id'] as String,
              'kind': 'note',
              'ref_id': noteId,
              'title': r['title'] as String,
              'at': r['at'] as int,
              'repeat': (r['repeat'] as String?) ?? 'none',
              'auto': r['auto'] == 1 ? 1 : 0,
              'fired_to': r['fired_to'],
              'created_at': (r['created_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
              if (columns.contains('trashed_at')) 'trashed_at': r['trashed_at'],
            };
            await txn.insert('reminders', row, conflictAlgorithm: ConflictAlgorithm.ignore);
          }
        }
        changes.add(RepoKind.reminder);
      });
    }
    final exams = study['exams'];
    if (exams is! Map) return;
    for (final MapEntry(key: exam, value: kept) in exams.entries) {
      if (exam is! String || kept is! Map) continue;
      await _changeExam(exam, (questions, answers, pics) {
        for (final MapEntry(key: card, value: v) in kept.entries) {
          if (v is! Map) continue;
          if (v['q'] is Map) questions.putIfAbsent(card, () => v['q']);
          if (v['a'] != null) answers.putIfAbsent(card, () => v['a']);
          if (v['p'] != null) pics.putIfAbsent(card, () => v['p']);
        }
      });
    }
  }

  /// Changes the questions, answers and pictures of written answers kept in the exam [id], if it is there and not deleted.
  Future<void> _changeExam(String id, void Function(Map<String, Object?> questions, Map<String, Object?> answers, Map<String, Object?> pics) change) async {
    final settings = SettingsRepository(_db);
    final text = await settings.get('$_examPrefix$id');
    final exam = text == null ? null : _json(text);
    if (exam == null || exam['removed'] == true) return;
    Map<String, Object?> part(String key) => {...?(exam[key] as Map?)?.cast<String, Object?>()};
    final questions = part('q'), answers = part('answers'), pics = part('pics');
    final before = jsonEncode([questions, answers, pics]);
    change(questions, answers, pics);
    if (jsonEncode([questions, answers, pics]) == before) return;
    for (final (key, value) in [('q', questions), ('answers', answers), ('pics', pics)]) {
      if (value.isEmpty) {
        exam.remove(key);
      } else {
        exam[key] = value;
      }
    }
    // (taking a locked note's part out, or putting it back, is no edit of the exam)
    await settings.setWithoutStamp('$_examPrefix$id', exam);
  }

  /// Changes the summary points kept in the study plan [id], if it is there and not deleted.
  Future<void> _changePlan(String id, void Function(Map<String, Object?> material) change) async {
    final settings = SettingsRepository(_db);
    final text = await settings.get('$_planPrefix$id');
    final plan = text == null ? null : _json(text);
    if (plan == null || plan['deleted'] == true) return;
    final material = {...?(plan['material'] as Map?)?.cast<String, Object?>()};
    change(material);
    if (material.isEmpty) {
      plan.remove('material');
    } else {
      plan['material'] = material;
    }
    final next = jsonEncode(plan);
    if (next != text) await settings.set('$_planPrefix$id', next);
  }

  void _announce(Set<String> groups, bool cards) {
    if (cards) cardsChangedElsewhere();
    LearningRepository.announce(_db, groups);
  }
}
