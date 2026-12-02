import 'dart:async';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../devicesync/hlc.dart';
import '../properties/note_property.dart';
import '../util/whole_number.dart';
import 'repo_changes.dart';

/// The typed properties of notes (table `note_properties`): `key: value` pairs a person puts on a note, like the frontmatter of a text note.
/// Every property has its own version ([NoteProperty.hlc]) so that two devices that changed different properties of one note keep both,
/// and two that changed the same one keep the newer. They travel inside the note's file (see `note_file.dart`), so sync, export and backup
/// carry them with the note.
///
/// A property that is taken away stays as a row that says [NoteProperty.removed] (so that the removal reaches the other devices); readers
/// that show properties never see it.
class PropertyRepository {
  final Database _db;

  PropertyRepository(this._db);

  final _changes = StreamController<void>.broadcast();

  /// Fires after a property was set, removed or taken in from another device.
  Stream<void> get changes => _changes.stream;

  void _changed(Iterable<String> noteIds) {
    if (!_changes.isClosed) _changes.add(null);
    RepoChanges.shared.announce(RepoKind.property, noteIds);
  }

  static NoteProperty? _row(Map<String, Object?> r) {
    final type = PropertyType.byName(r['type'] as String?);
    if (type == null) return null;
    return NoteProperty(r['key'] as String, type, (r['value'] as String?) ?? '', hlc: wholeNumber(r['hlc']), removed: wholeNumber(r['removed'] ?? 0) != 0);
  }

  /// The properties of a note, by key (the ones taken away only with [includeRemoved]: what travels with the note).
  Future<List<NoteProperty>> forNote(String noteId, {bool includeRemoved = false, DatabaseExecutor? within}) async {
    final rows = await (within ?? _db).query('note_properties', where: includeRemoved ? 'note_id = ?' : 'note_id = ? AND removed = 0', whereArgs: [noteId], orderBy: 'key COLLATE NOCASE');
    return [for (final r in rows) ?_row(r)];
  }

  /// The properties of every note that has any (note id -> key -> property); what is taken away is left out.
  Future<Map<String, Map<String, NoteProperty>>> all() async {
    final out = <String, Map<String, NoteProperty>>{};
    for (final r in await _db.query('note_properties', where: 'removed = 0')) {
      final p = _row(r);
      if (p != null) (out[r['note_id'] as String] ??= {})[p.key] = p;
    }
    return out;
  }

  /// Sets a property of a note: the value is cleaned for the type; false when it cannot be that type (nothing is written). A key that
  /// differs from one the note has only by case is that one.
  Future<bool> set(String noteId, String key, PropertyType type, String value) async {
    final k = normalizePropertyKey(key);
    final v = cleanPropertyValue(type, value);
    if (k == null || v == null) return false;
    final ok = await _db.transaction((txn) async {
      final rows = await txn.query('note_properties', where: 'note_id = ? AND key = ? COLLATE NOCASE', whereArgs: [noteId, k]);
      final existing = rows.isEmpty ? null : _row(rows.first);
      if (existing == null) {
        final count = await txn.rawQuery('SELECT COUNT(*) AS n FROM note_properties WHERE note_id = ? AND removed = 0', [noteId]);
        if (wholeNumber(count.single['n']) >= maxPropertiesPerNote) return false;
      }
      final name = existing?.key ?? k;
      await txn.insert(
        'note_properties',
        {'note_id': noteId, 'key': name, 'type': type.name, 'value': v, 'hlc': Hlc.tick(existing?.hlc), 'removed': 0},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await _touch(txn, noteId);
      return true;
    });
    if (ok) _changed([noteId]);
    return ok;
  }

  /// Takes a property away from a note.
  Future<void> remove(String noteId, String key) async {
    var done = false;
    await _db.transaction((txn) async {
      final rows = await txn.query('note_properties', where: 'note_id = ? AND key = ? COLLATE NOCASE AND removed = 0', whereArgs: [noteId, key]);
      final existing = rows.isEmpty ? null : _row(rows.first);
      if (existing == null) return;
      await txn.update('note_properties', {'value': '', 'removed': 1, 'hlc': Hlc.tick(existing.hlc)}, where: 'note_id = ? AND key = ?', whereArgs: [noteId, existing.key]);
      await _touch(txn, noteId);
      done = true;
    });
    if (done) _changed([noteId]);
  }

  /// A change of a property is a change of the note: its time (and with it its sync version) moves on.
  Future<void> _touch(DatabaseExecutor txn, String noteId) async {
    await txn.update('notes', {'updated_at': DateTime.now().millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [noteId]);
  }

  /// Takes in [theirs] (the properties a note file or another device has) next to what the note has: per key the newer version wins. Nothing
  /// is touched that is the same; the note's own time is not moved (this is what came, not an edit made here). Announces the change.
  Future<void> mergeIn(String noteId, Iterable<NoteProperty> theirs, {DatabaseExecutor? within}) async {
    final changed = await _mergeIn(within ?? _db, noteId, theirs);
    if (changed) _changed([noteId]);
  }

  Future<bool> _mergeIn(DatabaseExecutor db, String noteId, Iterable<NoteProperty> theirs) async {
    final mine = {for (final p in await forNote(noteId, includeRemoved: true, within: db)) p.key.toLowerCase(): p};
    var changed = false;
    for (final p in theirs.take(maxPropertiesPerNote * 2)) {
      final m = mine[p.key.toLowerCase()];
      if (m != null && m.hlc >= p.hlc) continue;
      if (m == null && mine.length >= maxPropertiesPerNote) continue;
      if (m != null && m.key != p.key) await db.delete('note_properties', where: 'note_id = ? AND key = ?', whereArgs: [noteId, m.key]);
      await db.insert(
        'note_properties',
        {'note_id': noteId, 'key': p.key, 'type': p.type.name, 'value': p.removed ? '' : p.value, 'hlc': p.hlc, 'removed': p.removed ? 1 : 0},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      mine[p.key.toLowerCase()] = p;
      changed = true;
    }
    return changed;
  }

  /// Like [mergeIn] inside a transaction the caller runs; the caller announces with [announceMerged] after it commits.
  Future<bool> mergeInTxn(DatabaseExecutor txn, String noteId, Iterable<NoteProperty> theirs) => _mergeIn(txn, noteId, theirs);

  void announceMerged(String noteId) => _changed([noteId]);

  /// Every key in use, with the type most notes give it (most used key first).
  Future<Map<String, PropertyType>> keys() async {
    final rows = await _db.rawQuery('SELECT key, type, COUNT(*) AS n FROM note_properties WHERE removed = 0 GROUP BY key COLLATE NOCASE, type ORDER BY n DESC, key COLLATE NOCASE');
    final out = <String, PropertyType>{};
    for (final r in rows) {
      final t = PropertyType.byName(r['type'] as String?);
      if (t != null) out.putIfAbsent(r['key'] as String, () => t);
    }
    return out;
  }

  /// The words used as values of [key] over all notes (for a select or multi-select to offer), most used first.
  Future<List<String>> valuesOf(String key) async {
    final rows = await _db.query('note_properties', where: 'key = ? COLLATE NOCASE AND removed = 0', whereArgs: [key]);
    final counts = <String, int>{};
    for (final r in rows) {
      final p = _row(r);
      if (p == null) continue;
      for (final w in p.items) {
        counts[w] = (counts[w] ?? 0) + 1;
      }
    }
    return (counts.keys.toList()..sort((a, b) => counts[b]!.compareTo(counts[a]!) != 0 ? counts[b]!.compareTo(counts[a]!) : a.compareTo(b)));
  }
}
