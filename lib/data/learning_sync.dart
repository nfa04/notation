import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/hlc.dart';
import '../util/whole_number.dart';
import 'learning_repository.dart';
import 'locked_study.dart';
import 'repo_write.dart';

/// The study content (`learning_items` and `card_meta`) between devices, one group at a time (see [LearningRepository]).
///
/// What is compared is a digest of the rows of a group; a group whose digest differs is sent whole, and each row is merged on its own: the
/// later version ([Hlc]) wins, and of two equal versions that differ the one whose text sorts later, so that both devices come to the same
/// result whichever way round they meet. A removal is a row too (`removed`), so it needs no tombstone of its own.
///
/// A device of an older version knows nothing of this: its manifest has no `learn`, and it is sent no rows. A row of a kind this version
/// does not know is left out.
class LearningSync {
  final Database _db;

  LearningSync(this._db);

  static const _maxRows = 100000;

  /// The largest number that is whole in a browser too.
  static const _maxNumber = 9007199254740991;

  /// A digest of the rows of each group: what two devices compare (group -> digest). The rows of [withheld] are left out, unless removed.
  Future<Map<String, String>> digests({Set<String> withheld = const {}}) async {
    final lines = <String, StringBuffer>{};
    // (the content is kept as one text for the same content, see [LearningRepository.encodeData], so it is not decoded here)
    for (final r in await _db.query('learning_items', orderBy: 'grp, id')) {
      if (wholeNumber(r['removed']) == 0 && withheld.contains(r['id'])) continue;
      (lines[r['grp'] as String] ??= StringBuffer()).writeln(jsonEncode([r['id'], r['kind'], wholeNumber(r['hlc']), wholeNumber(r['updated_at']), wholeNumber(r['removed']), r['data']]));
    }
    for (final r in await _db.query('card_meta', orderBy: 'card_id')) {
      (lines[LearningRepository.cardGroup(r['card_id'] as String)] ??= StringBuffer())
          .writeln(jsonEncode([r['card_id'], r['deck_id'], wholeNumber(r['suspended']), wholeNumber(r['hlc']), wholeNumber(r['updated_at'])]));
    }
    return {for (final e in lines.entries) e.key: sha1.convert(utf8.encode(e.value.toString())).toString().substring(0, 20)};
  }

  /// The rows of [grp] as they travel, in a fixed order.
  Future<List<Map<String, Object?>>> rows(String grp) async {
    if (grp.startsWith('cm:')) {
      return [
        for (final r in await _db.query('card_meta', orderBy: 'card_id'))
          if (LearningRepository.cardGroup(r['card_id'] as String) == grp)
            {'card': r['card_id'], 'deck': r['deck_id'], 'suspended': wholeNumber(r['suspended']), 'hlc': wholeNumber(r['hlc']), 'at': wholeNumber(r['updated_at'])},
      ];
    }
    return [
      for (final r in await _db.query('learning_items', where: 'grp = ?', whereArgs: [grp], orderBy: 'id'))
        {'id': r['id'], 'kind': r['kind'], 'data': LearningRepository.decodeData(r['data']), 'hlc': wholeNumber(r['hlc']), 'at': wholeNumber(r['updated_at']), 'removed': wholeNumber(r['removed'])},
    ];
  }

  static bool _number(Object? v, {int min = 0}) => v is int && v >= min && v <= _maxNumber;

  static int? _flag(Object? v) => v == 0 || v == false ? 0 : (v == 1 || v == true ? 1 : null);

  /// Takes in the rows of [grp] from another device; the answer is how many changed something here. What is sent is not trusted: a row that
  /// is not of the shape, of a kind that does not belong to the group, or over the caps is left out.
  Future<int> applyRows(String grp, List<Object?> theirs) async {
    if (theirs.length > _maxRows) return 0;
    final cards = grp.startsWith('cm:');
    final kinds = LearningRepository.kindsOf(grp);
    if (!cards && kinds.isEmpty) return 0;
    var changed = 0;
    final groups = <String>{};
    await _db.write((txn, changes) async {
      // what is made from a locked note that is put away stays in its encrypted block (a removal is taken: it holds nothing)
      final closed = cards ? const <String>{} : await LockedStudy.closedNotes(txn);
      final held = await LockedStudy.heldIds(txn, closed);
      for (final t in theirs) {
        if (t is! Map) continue;
        final hlc = t['hlc'], at = t['at'];
        if (!_number(hlc, min: 1) || !_number(at)) continue;
        if (cards) {
          final id = t['card'], deck = t['deck'], suspended = _flag(t['suspended']);
          if (id is! String || id.isEmpty || id.length > LearningRepository.maxId || LearningRepository.cardGroup(id) != grp) continue;
          if (deck != null && (deck is! String || deck.isEmpty || deck.length > LearningRepository.maxId)) continue;
          if (suspended == null) continue;
          final old = await txn.query('card_meta', where: 'card_id = ?', whereArgs: [id]);
          String text(Object? deck, Object? suspended, Object? at) => jsonEncode([deck, suspended, at]);
          if (old.isNotEmpty) {
            final o = old.single;
            if (!_wins(hlc as int, text(deck, suspended, at), wholeNumber(o['hlc']), text(o['deck_id'], wholeNumber(o['suspended']), wholeNumber(o['updated_at'])))) continue;
          }
          await txn.insert('card_meta', {'card_id': id, 'deck_id': deck, 'suspended': suspended, 'hlc': hlc, 'updated_at': at}, conflictAlgorithm: ConflictAlgorithm.replace);
          groups.add(grp);
        } else {
          final id = t['id'], kind = t['kind'], removed = _flag(t['removed']);
          if (id is! String || id.isEmpty || id.length > LearningRepository.maxId || kind is! String || !kinds.contains(kind) || removed == null) continue;
          final data = LearningRepository.encodeData(t['data']);
          if (data == null) continue;
          if (removed == 0 && closed.isNotEmpty) {
            final content = t['data'] as Map, answers = content['answers'];
            if (held.contains(id) || closed.contains(content['noteId']) || (grp.startsWith('g:') && LockedStudy.namesNote(content, closed)) || LockedStudy.madeFrom(grp, content, closed) || (answers is List && answers.any((a) => a is Map && held.contains(a['q'])))) continue;
          }
          // (nor what the coach said, or the state of a problem sheet, of a note that is locked or deleted for good)
          if (removed == 0 && (grp.startsWith(LearningRepository.coachPrefix) || grp.startsWith(LearningRepository.sheetPrefix))) {
            final note = grp.substring(grp.indexOf(':') + 1);
            if (closed.contains(note) || (await txn.query('sync_tombstones', columns: ['id'], where: "kind = 'note' AND id = ?", whereArgs: [note])).isNotEmpty) continue;
          }
          // (nor a line of an exam sheet that was taken from a note that is deleted for good)
          if (removed == 0 && grp.startsWith(LearningRepository.examSheetPrefix)) {
            final from = (t['data'] as Map)['noteId'];
            if (from is String && (await txn.query('sync_tombstones', columns: ['id'], where: "kind = 'note' AND id = ?", whereArgs: [from])).isNotEmpty) continue;
          }
          // (what was kept with a note that is deleted for good does not come back)
          if (removed == 0 && grp.startsWith(LearningRepository.noteMadePrefix) && (await txn.query('sync_tombstones', columns: ['id'], where: "kind = 'note' AND id = ?", whereArgs: [grp.substring(LearningRepository.noteMadePrefix.length)])).isNotEmpty) continue;
          final old = await txn.query('learning_items', where: 'id = ?', whereArgs: [id]);
          String text(Object? grp, Object? kind, Object? removed, Object? data, Object? at) => jsonEncode([grp, kind, removed, data, at]);
          if (old.isNotEmpty) {
            final o = old.single;
            if (!_wins(hlc as int, text(grp, kind, removed, data, at), wholeNumber(o['hlc']), text(o['grp'], o['kind'], wholeNumber(o['removed']), o['data'], wholeNumber(o['updated_at'])))) continue;
            groups.add(o['grp'] as String);
          }
          await txn.insert('learning_items', {'id': id, 'grp': grp, 'kind': kind, 'data': data, 'hlc': hlc, 'updated_at': at, 'removed': removed}, conflictAlgorithm: ConflictAlgorithm.replace);
          await LearningRepository.cite(_db, txn, id, grp, kind, LearningRepository.decodeData(data), removed: removed != 0);
          groups.add(grp);
        }
        changed++;
      }
      changes.after(() => LearningRepository.announce(_db, groups));
    });
    return changed;
  }

  /// Whether the row that came (version [hlc], content [text]) takes the place of the one here.
  static bool _wins(int hlc, String text, int mine, String myText) {
    final c = Hlc.compare(hlc, mine);
    return c > 0 || (c == 0 && text.compareTo(myText) > 0);
  }
}
