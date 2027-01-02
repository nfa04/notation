import 'dart:async';
import 'dart:convert';
import 'dart:ui';
import '../palette/swatch_formats.dart';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/field_merge.dart';
import '../core/hlc.dart';
import '../core/setting_registry.dart';
import '../util/whole_number.dart';

/// The first text after every text that starts with [prefix], in the order SQLite compares keys (by code point); null: there is none.
String? afterPrefix(String prefix) {
  final runes = prefix.runes.toList();
  while (runes.isNotEmpty) {
    final last = runes.removeLast();
    // (no surrogate is a code point of its own)
    if (last < 0x10FFFF) return String.fromCharCodes([...runes, last == 0xD7FF ? 0xE000 : last + 1]);
  }
  return null;
}

/// A setting with the time it was set and the version the sync compares.
typedef SettingVersion = ({String value, int changedAt, int hlc});

/// Non-secret app settings, as strings. Secrets (passwords) do not belong
/// here: they go into the platform keystore.
class SettingsRepository {
  final Database _db;

  SettingsRepository(this._db);

  /// The member of a merged document that holds its clocks (see `field_merge.dart`): left out of what is given to other people.
  static const clocks = clocksMember;

  /// The table as [readAhead] read it, for every repository of the same database, until [dropReadAhead].
  static final _ahead = Expando<Map<String, String>>();

  /// The documents that are read when they are asked for (see [DocumentKind.large]).
  static final _left = [for (final k in documentKinds) if (k.large) k.prefix];

  static bool _isLeft(String key) => _left.any(key.startsWith);

  /// Reads the table once, but for the large documents, so that the many reads of a start are not a query each: until [dropReadAhead],
  /// [get] and [withPrefix] answer from memory. What is written through a [SettingsRepository] is seen there at once. What is written to the table past it (a
  /// restore, a transaction of another repository) is not: only for a stretch in which nothing of that kind runs.
  Future<void> readAhead() async {
    final where = [for (final _ in _left) 'NOT (key >= ? AND key < ?)'].join(' AND ');
    final rows = await _db.query('settings', where: where, whereArgs: [for (final p in _left) ...[p, afterPrefix(p)]]);
    _ahead[_db] = {for (final r in rows) r['key'] as String: r['value'] as String};
  }

  void dropReadAhead() => _ahead[_db] = null;

  final _fromSync = StreamController<String>.broadcast();

  /// The keys of settings that were replaced by a value from another device (a sync), for what holds a copy of one in memory.
  Stream<String> get changedBySync => _fromSync.stream;

  /// Emits synced or announced changes whose key starts with [prefix].
  Stream<String> watchPrefix(String prefix) => _fromSync.stream.where((k) => k.startsWith(prefix));

  /// Emits synced or announced changes whose key is in [keys].
  Stream<String> watchKeys(Set<String> keys) => _fromSync.stream.where(keys.contains);

  /// Says that [key] was changed by something that is not a sync but that holds a copy of it should look again (the same stream).
  void announceChanged(String key) => _fromSync.add(key);

  Future<String?> get(String key) async {
    final ahead = _ahead[_db];
    if (ahead != null && !_isLeft(key)) return ahead[key];
    final rows = await _db.query('settings', where: 'key = ?', whereArgs: [key]);
    return rows.isEmpty ? null : rows.single['value'] as String;
  }

  /// Every setting whose key starts with [prefix].
  Future<Map<String, String>> withPrefix(String prefix) async {
    final ahead = _ahead[_db];
    if (ahead != null && !_left.any((p) => p.startsWith(prefix) || prefix.startsWith(p))) return {for (final e in ahead.entries) if (e.key.startsWith(prefix)) e.key: e.value};
    return {for (final r in await _under(prefix)) r['key'] as String: r['value'] as String};
  }

  /// The rows whose key starts with [prefix], found by the range of the keys (the others are not read), in the order of the table.
  Future<List<Map<String, Object?>>> _under(String prefix) {
    final end = afterPrefix(prefix);
    return _db.query('settings',
        where: end == null ? 'key >= ?' : 'key >= ? AND key < ?', whereArgs: [prefix, ?end], orderBy: '+rowid'); // (+: the order does not pick the index)
  }

  ///
  /// [since], for a document merged field by field, is what the writer had in front of it: only what differs from it is written (see
  /// [stampDocument]).
  Future<void> set(String key, String value, {String? since}) {
    final shape = documentKindFor(key)?.shape;
    if (shape != null) {
      _ahead[_db]?[key] = value;
      return _rewrite(key, (was, wasHlc, hlc) => was == null ? value : stampDocument(shape, was, wasHlc, value, hlc, basis: since));
    }
    // One statement, so the write is queued at once (a read asked for right after a set, without waiting for it, sees the new value).
    // The sync's version of the value moves on from the one it had, as Hlc.tick does: the later of "the old one plus one" (the old one
    // counted no further than a day ahead of this clock) and "this clock".
    final now = DateTime.now().millisecondsSinceEpoch;
    _ahead[_db]?[key] = value;
    return _db.rawInsert(
      'INSERT INTO settings (key, value, changed_at, hlc) VALUES (?, ?, ?, ?) '
      'ON CONFLICT(key) DO UPDATE SET value = excluded.value, changed_at = excluded.changed_at, '
      'hlc = max(min(COALESCE(settings.hlc, 0), ?) + 1, excluded.hlc)',
      [key, value, now, Hlc.fromMs(now), Hlc.fromMs(now + Hlc.maxSkew.inMilliseconds) + Hlc.counterMax],
    );
  }

  /// Writes [key] as [make] says from what is there. The transaction is queued at once, so a read asked for after it sees the value.
  Future<void> _rewrite(String key, String Function(String? was, int wasHlc, int hlc) make) => _db.transaction((txn) async {
        final rows = await txn.query('settings', where: 'key = ?', whereArgs: [key]);
        final was = rows.isEmpty ? null : _version(rows.single);
        final now = DateTime.now().millisecondsSinceEpoch;
        final hlc = Hlc.tick(was?.hlc, now: now);
        final value = make(was?.value, was?.hlc ?? 0, hlc);
        _ahead[_db]?[key] = value;
        await txn.insert('settings', {'key': key, 'value': value, 'changed_at': now, 'hlc': hlc}, conflictAlgorithm: ConflictAlgorithm.replace);
      });

  /// Writes a document with things left out of it or brought back to it that nobody edited (a lock does that): see [rewriteDocument].
  Future<void> setWithoutStamp(String key, Map<String, Object?> content) {
    final shape = documentKindFor(key)?.shape;
    if (shape == null) return set(key, jsonEncode(content));
    return _rewrite(key, (was, wasHlc, hlc) => was == null ? jsonEncode(content) : rewriteDocument(shape, was, wasHlc, content));
  }

  /// A value that came from another device, with the time it was set there ([hlc]: its version there; none: from a device that sends only
  /// the time).
  Future<void> setFromSync(String key, String value, int changedAt, {int? hlc}) async {
    _ahead[_db]?[key] = value;
    await _db.insert('settings', {'key': key, 'value': value, 'changed_at': changedAt, 'hlc': hlc ?? Hlc.fromMs(changedAt)}, conflictAlgorithm: ConflictAlgorithm.replace);
    _fromSync.add(key);
  }

  /// [setFromSync] if [key] is still as [expected] has it (null: there is none). False, and nothing is written, when it was saved
  /// meanwhile: what was made from [expected] has to be made again.
  Future<bool> setFromSyncOver(String key, SettingVersion? expected, String value, int changedAt, {int? hlc}) async {
    final ahead = _ahead[_db], was = ahead?[key];
    final written = await _db.transaction((txn) async {
      final rows = await txn.query('settings', where: 'key = ?', whereArgs: [key]);
      final now = rows.isEmpty ? null : _version(rows.single);
      if (now?.value != expected?.value || now?.hlc != expected?.hlc) return false;
      await txn.insert('settings', {'key': key, 'value': value, 'changed_at': changedAt, 'hlc': hlc ?? Hlc.fromMs(changedAt)}, conflictAlgorithm: ConflictAlgorithm.replace);
      return true;
    });
    if (!written) return false;
    // (a [set] asked for while this ran has put its value there already, and is written after this one)
    if (ahead != null && ahead[key] == was) ahead[key] = value;
    _fromSync.add(key);
    return true;
  }

  static SettingVersion _version(Map<String, Object?> r) => (
        value: r['value'] as String,
        changedAt: r['changed_at'] == null ? 0 : wholeNumber(r['changed_at']),
        hlc: r['hlc'] != null ? wholeNumber(r['hlc']) : Hlc.fromMs(r['changed_at'] == null ? 0 : wholeNumber(r['changed_at'])),
      );

  /// [key] with its version, or null.
  Future<SettingVersion?> versioned(String key) async {
    final rows = await _db.query('settings', where: 'key = ?', whereArgs: [key]);
    return rows.isEmpty ? null : _version(rows.single);
  }

  /// The keys that start with [prefix], with their versions. Only those rows are read.
  Future<Map<String, SettingVersion>> under(String prefix) async => {for (final r in await _under(prefix)) r['key'] as String: _version(r)};

  /// Every key that [include]s, with its version. It reads the whole table: for what goes through all of it (the sync); what is under
  /// one prefix is asked for with [under].
  Future<Map<String, SettingVersion>> allWhere(bool Function(String key) include) async {
    final rows = await _db.query('settings');
    return {
      for (final r in rows)
        if (include(r['key'] as String)) r['key'] as String: _version(r),
    };
  }

  Future<void> remove(String key) {
    _ahead[_db]?.remove(key);
    return _db.delete('settings', where: 'key = ?', whereArgs: [key]);
  }

  /// Pen colours the user added to the palette (most recent last).
  Future<List<Color>> penColors() async {
    final rows = await _db.query('settings', where: 'key = ?', whereArgs: ['pen_colors']);
    if (rows.isEmpty) return [];
    return [for (final v in jsonDecode(rows.single['value'] as String) as List) Color(v as int)];
  }

  Future<void> setPenColors(List<Color> colors) => set('pen_colors', jsonEncode([for (final c in colors) c.toARGB32()]));

  /// The named palettes the user imported (from .ase and .gpl files), in the order they came.
  Future<List<SwatchPalette>> palettes() async {
    final rows = await _db.query('settings', where: 'key = ?', whereArgs: ['palettes']);
    if (rows.isEmpty) return [];
    try {
      return [
        for (final p in jsonDecode(rows.single['value'] as String) as List)
          SwatchPalette(
            (p as Map)['name'] as String,
            [for (final s in p['swatches'] as List) Swatch((s as List)[0] as String, (s[1] as num).toInt())],
          ),
      ];
    } catch (_) {
      return [];
    }
  }

  Future<void> setPalettes(List<SwatchPalette> palettes) => set(
        'palettes',
        jsonEncode([
          for (final p in palettes) {'name': p.name, 'swatches': [for (final s in p.swatches) [s.name, s.argb]]},
        ]),
      );
}
