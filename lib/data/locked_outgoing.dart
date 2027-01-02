import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/field_merge.dart';
import '../core/setting_registry.dart';
import '../l10n/language.dart';
import 'card_sync.dart';
import 'learning_repository.dart';
import 'learning_sync.dart';
import 'locked_graphs.dart';
import 'locked_study.dart';
import 'package:notation_content/data/note_data.dart';
import 'picture_refs.dart';
import 'settings_repository.dart';

/// Study content of a locked note travels only in its sealed lock. This is the one place that says what that leaves out of everything
/// else that is sent (the live sync, a cloud folder, a share), whether the note is open or put away.
///
/// What belongs to a note is what goes into its block when it is put away (see [LockedStudy]); an item made from several notes, one of
/// them locked, goes the same way. Removals hold nothing and are sent as ever. Leaving something out is never a deletion: decks and
/// groups are merged as unions, and deletions are told on their own.
///
/// An instance says what holds now; make one for each thing that is sent.
class LockedOutgoing {
  final Database _db;

  /// The locked notes, open or not.
  final Set<String> notes;

  LockedOutgoing._(this._db, this.notes);

  static Future<Set<String>> lockedNotes(DatabaseExecutor db) async => {for (final r in await db.query('notes', columns: ['id'], where: 'lock_mode != 0')) r['id'] as String};

  static Future<LockedOutgoing> of(Database db) async => LockedOutgoing._(db, await lockedNotes(db));

  static const _examPrefix = 'mock_exam:';

  // ---- learning rows

  Future<Set<String>>? _items;

  /// The ids of the `learning_items` rows that are not sent.
  Future<Set<String>> items() => _items ??= _findItems();

  Future<Set<String>> _findItems() async {
    if (notes.isEmpty) return const {};
    final live = await _db.query('learning_items', where: 'removed = 0', orderBy: 'grp, id');
    // (also what a block holds of them: a row left behind may no longer say whose it is)
    final held = await LockedStudy.heldIds(_db, notes);
    return {
      ...held,
      for (final r in LockedStudy.itemsOf(live, notes)) r['id'] as String,
      for (final r in live)
        // (what the coach kept is in no block: it stays here, and goes when the note is put away)
        if (((r['grp'] as String).startsWith(LearningRepository.coachPrefix) && notes.contains((r['grp'] as String).substring(LearningRepository.coachPrefix.length))) ||
            (r['kind'] == 'attempt' && LockedStudy.answers(LearningRepository.decodeData(r['data']), held)))
          r['id'] as String,
    };
  }

  /// The rows of [grp] that are sent.
  Future<List<Map<String, Object?>>> learningRows(LearningSync sync, String grp) async {
    final out = await items();
    return [for (final r in await sync.rows(grp)) if (r['removed'] != 0 || !out.contains(r['id'])) r];
  }

  // ---- cards

  /// The deck of [source] as it is sent: nothing for the deck of a locked note, and no place in a locked note among what a card cites.
  Future<List<Map<String, Object?>>> deck(CardSync sync, String source) async {
    if (notes.contains(source)) return const [];
    return [for (final c in await sync.deck(source)) _withoutPlaces(c)];
  }

  Map<String, Object?> _withoutPlaces(Map<String, Object?> card) {
    final places = CitedPlace.listFrom(card['x']);
    if (!places.any((p) => notes.contains(p.noteId))) return card;
    final kept = [for (final p in places) if (!notes.contains(p.noteId)) p.toJson()];
    final out = {...card}..remove('x');
    if (kept.isNotEmpty) out['x'] = kept;
    return out;
  }

  // ---- pictures

  Future<Set<String>?>? _pictures;

  /// The ids of the card pictures that may be sent: those that something that is sent names. Null: all of them (no note is locked).
  Future<Set<String>?> pictures() => _pictures ??= _findPictures();

  Future<Set<String>?> _findPictures() async {
    if (notes.isEmpty) return null;
    final out = await items();
    final used = <String>{};
    for (final r in await _db.query('review_cards', columns: ['source', 'media'], where: 'media IS NOT NULL')) {
      if (!notes.contains(r['source'])) used.addAll(mediaPictures(r['media']));
    }
    for (final r in await _db.query('learning_items', columns: ['id', 'data'], where: "kind = 'attempt' AND removed = 0")) {
      if (!out.contains(r['id'])) used.addAll(answerPictures(r['data']));
    }
    final exams = await SettingsRepository(_db).under(_examPrefix);
    for (final MapEntry(:key, :value) in exams.entries) {
      used.addAll(examPictures(await setting(key, value.value)));
    }
    return used;
  }

  // ---- evidence

  /// The rows of the evidence log of [noteId] as they are sent: of a locked note, without the start of the question asked.
  List<List<Object?>> evidence(String noteId, List<List<Object?>> rows) => !notes.contains(noteId) ? rows : [for (final r in rows) [...r.take(5), null]];

  /// What says that the evidence of [noteId] with [digest] is up in a folder as it is sent now.
  String evidenceStamp(String noteId, String digest) => notes.contains(noteId) ? '$digest-l' : digest;

  // ---- graphs

  /// The picture of a graph as it is sent.
  String graph(String payload) => graphWithout(payload, notes) ?? payload;

  /// What says that the graph made [at] with [payload] is up in a folder as it is sent now.
  Object graphStamp(int at, String payload) {
    final sent = graphWithout(payload, notes);
    return sent == null ? at : '$at-${sha1.convert(utf8.encode(sent)).toString().substring(0, 12)}';
  }

  // ---- settings

  late final Future<Set<String>> _cards = () async {
    final rows = await _db.query('review_cards', columns: ['id', 'source']);
    return {for (final r in rows) if (notes.contains(r['source'])) r['id'] as String};
  }();

  static Map<String, Object?>? _json(String text) {
    try {
      final j = jsonDecode(text);
      return j is Map ? j.cast<String, Object?>() : null;
    } on FormatException {
      return null;
    }
  }

  static Map<String, Object?> _map(Object? v) => v is Map ? v.cast<String, Object?>() : <String, Object?>{};

  /// The ids of the questions the exam [exam] keeps of locked notes (as [LockedStudy] takes them).
  Future<Set<String>> _examEntries(Map<String, Object?> exam) async {
    final questions = _map(exam['q']), answers = _map(exam['answers']), pics = _map(exam['pics']);
    final cards = await _cards;
    return {
      for (final e in questions.entries)
        if (e.value case final Map q when notes.contains(q['src'])) e.key,
      for (final id in {...pics.keys, ...answers.keys})
        if (cards.contains(id) && !questions.containsKey(id)) id,
    };
  }

  Set<String> _planParts(Map<String, Object?> plan) => {
        if (plan['units'] case final List units)
          for (final u in units)
            if (u is Map && u['id'] is String && notes.contains(u['note'])) u['id'] as String,
      };

  /// The value of the setting [key] as it is sent; null: the setting is not sent at all.
  Future<String?> setting(String key, String value) async {
    if (notes.isEmpty) return value;
    return switch (documentKindFor(key)?.holds) {
      KeyedByNote(:final ofNotes) => ofNotes(key, notes) ? null : value,
      Embeds(what: Embedded.exam) => _exam(value),
      Embeds(what: Embedded.plan) => _plan(value),
      // (what stays on its device is never asked for here)
      HoldsNothing() || SealedOnDevice() || null => value,
    };
  }

  Future<String> _exam(String value) async {
    final exam = _json(value);
    if (exam == null) return value;
    final gone = await _examEntries(exam);
    if (gone.isEmpty) return value;
    for (final part in const ['q', 'answers', 'pics']) {
      final kept = _map(exam[part])..removeWhere((k, _) => gone.contains(k));
      kept.isEmpty ? exam.remove(part) : exam[part] = kept;
    }
    // (the clocks of what is left out go with it)
    if (hasClocks(value)) return rewriteDocument(documentKindFor(_examPrefix)!.shape!, value, 0, exam);
    exam.remove(clocksMember);
    return jsonEncode(exam);
  }

  /// A plan without the summary points of parts of locked notes, and with names that say nothing of them (the planner renames them for
  /// good, see `StudyPlanner.hideLocked`; this holds for a plan it has not got to yet).
  String _plan(String value) {
    final plan = _json(value);
    if (plan == null) return value;
    final parts = _planParts(plan);
    if (parts.isEmpty) return value;
    var changed = false;
    final material = _map(plan['material']);
    final before = material.length;
    material.removeWhere((k, _) => parts.contains(k));
    if (material.length != before) {
      changed = true;
      material.isEmpty ? plan.remove('material') : plan['material'] = material;
    }
    final units = [for (final u in plan['units'] as List) u is Map ? {...u.cast<String, Object?>()} : u];
    var n = units.where((u) => u is Map && u['hid'] == true).length;
    final names = <String, String>{}, renamedParts = <String, String>{};
    for (final u in units) {
      if (u is! Map<String, Object?> || !parts.contains(u['id']) || u['hid'] == true) continue;
      final name = tr('Locked note, part {n}', {'n': ++n}), old = u['title'];
      if (old is String && old.isNotEmpty) names[old] = name;
      renamedParts[u['id'] as String] = name;
      u
        ..['title'] = name
        ..['hid'] = true
        ..remove('sec');
      changed = true;
    }
    if (!changed) return value;
    plan['units'] = units;
    // (the longest first: a title may be part of another)
    final old = names.keys.toList()..sort((a, b) => b.length.compareTo(a.length));
    String renamed(String text) => old.fold(text, (t, name) => t.replaceAll(name, names[name]!));
    for (final part in const ['sessions', 'edits']) {
      if (plan[part] case final List list) {
        plan[part] = [
          for (final e in list)
            if (e is! Map)
              e
            else if (part == 'sessions')
              {...e, if (e['title'] case final String t) 'title': renamed(t)}
            else if (e['d'] case final Map d)
              {
                ...e,
                'd': {
                  ...d,
                  if (d['title'] case final String t) 'title': renamedParts[e['u']] ?? renamed(t),
                }..removeWhere((k, _) => k == 'sec' && parts.contains(e['u'])),
              }
            else
              e,
        ];
      }
    }
    return jsonEncode(plan);
  }

  /// [incoming], a value of the setting [key] taken from another device, with what [local], the value here, holds of locked notes: the
  /// other device was not sent it, so its value saying nothing of it does not take it away.
  Future<String> keepLocal(String key, String incoming, String? local) async {
    if (notes.isEmpty || local == null || local == incoming) return incoming;
    final holds = documentKindFor(key)?.holds;
    if (holds is! Embeds) return incoming;
    final exam = switch (holds.what) { Embedded.exam => true, Embedded.plan => false };
    final mine = _json(local), theirs = _json(incoming);
    if (mine == null || theirs == null || theirs['removed'] == true || theirs['deleted'] == true) return incoming;
    final ids = exam ? await _examEntries(mine) : _planParts(mine);
    var changed = false;
    final shape = documentKindFor(key)!.shape;
    // (what the incoming value says was removed is not brought back: that is an edit it was told of)
    final removed = shape == null ? const <String>{} : removedFields(shape, incoming);
    for (final part in exam ? const ['q', 'answers', 'pics'] : const ['material']) {
      final from = _map(mine[part]), to = _map(theirs[part]);
      for (final id in ids) {
        if (from[id] == null || to.containsKey(id) || removed.contains('$part/$id')) continue;
        to[id] = from[id];
        changed = true;
      }
      if (to.isNotEmpty) theirs[part] = to;
    }
    if (!changed) return incoming;
    return shape != null && hasClocks(incoming) ? rewriteDocument(shape, incoming, 0, theirs, from: local) : jsonEncode(theirs..remove(clocksMember));
  }
}
