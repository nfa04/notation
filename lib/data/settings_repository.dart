import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../devicesync/hlc.dart';
import '../util/whole_number.dart';

/// Non-secret app settings, as strings. Secrets (passwords) do not belong
/// here: they go into the platform keystore.
class SettingsRepository {
  final Database _db;

  SettingsRepository(this._db);

  final _fromSync = StreamController<String>.broadcast();

  /// The keys of settings that were replaced by a value from another device (a sync), for what holds a copy of one in memory.
  Stream<String> get changedBySync => _fromSync.stream;

  Future<String?> get(String key) async {
    final rows = await _db.query('settings', where: 'key = ?', whereArgs: [key]);
    return rows.isEmpty ? null : rows.single['value'] as String;
  }

  Future<void> set(String key, String value) async {
    // (the sync's version of the value moves on from the one it had, see Hlc: the row is replaced, so a trigger cannot see the old one)
    final was = await _db.query('settings', columns: ['hlc'], where: 'key = ?', whereArgs: [key]);
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.insert(
      'settings',
      {'key': key, 'value': value, 'changed_at': now, 'hlc': Hlc.tick(was.isEmpty || was.single['hlc'] == null ? null : wholeNumber(was.single['hlc']), now: now)},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// A value that came from another device, with the time it was set there ([hlc]: its version there; none: from a device that sends only
  /// the time).
  Future<void> setFromSync(String key, String value, int changedAt, {int? hlc}) async {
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

  Future<void> remove(String key) => _db.delete('settings', where: 'key = ?', whereArgs: [key]);

  /// Pen colours the user added to the palette (most recent last).
  Future<List<Color>> penColors() async {
    final rows = await _db.query('settings', where: 'key = ?', whereArgs: ['pen_colors']);
    if (rows.isEmpty) return [];
    return [for (final v in jsonDecode(rows.single['value'] as String) as List) Color(v as int)];
  }

  Future<void> setPenColors(List<Color> colors) => set('pen_colors', jsonEncode([for (final c in colors) c.toARGB32()]));
}
