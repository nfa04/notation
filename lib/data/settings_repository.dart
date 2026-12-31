import 'dart:async';
import 'dart:convert';
import 'dart:ui';
import '../palette/swatch_formats.dart';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/hlc.dart';
import '../util/whole_number.dart';

/// Non-secret app settings, as strings. Secrets (passwords) do not belong
/// here: they go into the platform keystore.
class SettingsRepository {
  final Database _db;

  SettingsRepository(this._db);

  /// The table as [readAhead] read it, for every repository of the same database, until [dropReadAhead].
  static final _ahead = Expando<Map<String, String>>();

  /// Reads the whole table once, so that the many reads of a start are not a query each: until [dropReadAhead], [get] and [withPrefix]
  /// answer from memory. What is written through a [SettingsRepository] is seen there at once. What is written to the table past it (a
  /// restore, a transaction of another repository) is not: only for a stretch in which nothing of that kind runs.
  Future<void> readAhead() async {
    final rows = await _db.query('settings');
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
    if (ahead != null) return ahead[key];
    final rows = await _db.query('settings', where: 'key = ?', whereArgs: [key]);
    return rows.isEmpty ? null : rows.single['value'] as String;
  }

  /// Every setting whose key starts with [prefix].
  Future<Map<String, String>> withPrefix(String prefix) async {
    final ahead = _ahead[_db];
    if (ahead != null) return {for (final e in ahead.entries) if (e.key.startsWith(prefix)) e.key: e.value};
    final rows = await _db.query('settings', where: 'substr(key, 1, ?) = ?', whereArgs: [prefix.length, prefix]);
    return {for (final r in rows) r['key'] as String: r['value'] as String};
  }

  Future<void> set(String key, String value) {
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

  /// A value that came from another device, with the time it was set there ([hlc]: its version there; none: from a device that sends only
  /// the time).
  Future<void> setFromSync(String key, String value, int changedAt, {int? hlc}) async {
    _ahead[_db]?[key] = value;
    await _db.insert('settings', {'key': key, 'value': value, 'changed_at': changedAt, 'hlc': hlc ?? Hlc.fromMs(changedAt)}, conflictAlgorithm: ConflictAlgorithm.replace);
    _fromSync.add(key);
  }

  /// The value of every key with the time it was set and its version, for those that [include] (the settings that sync between devices).
  Future<Map<String, ({String value, int changedAt, int hlc})>> allWhere(bool Function(String key) include) async {
    final rows = await _db.query('settings');
    return {
      for (final r in rows)
        if (include(r['key'] as String))
          r['key'] as String: (
            value: r['value'] as String,
            changedAt: r['changed_at'] == null ? 0 : wholeNumber(r['changed_at']),
            hlc: r['hlc'] != null ? wholeNumber(r['hlc']) : Hlc.fromMs(r['changed_at'] == null ? 0 : wholeNumber(r['changed_at'])),
          ),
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
