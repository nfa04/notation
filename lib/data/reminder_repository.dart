import 'dart:async';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../reminders/reminder.dart';
import 'note_repository.dart';
import 'repo_changes.dart';
import 'repo_write.dart';

/// The reminders (table `reminders`).
class ReminderRepository {
  final Database _db;

  ReminderRepository(this._db);

  final _changes = StreamController<void>.broadcast();

  /// Fires after a reminder was made, changed or removed.
  Stream<void> get changes => _changes.stream;
  void _changed(Changes changes) {
    changes.after(() {
      if (!_changes.isClosed) _changes.add(null);
    });
    changes.add(RepoKind.reminder);
  }

  static DateTime _time(Object? ms) => DateTime.fromMillisecondsSinceEpoch(ms as int);

  static Reminder _reminder(Map<String, Object?> r) => Reminder(
        id: r['id'] as String,
        kind: ReminderKind.values.where((k) => k.name == r['kind']).firstOrNull ?? ReminderKind.custom,
        refId: r['ref_id'] as String?,
        title: r['title'] as String,
        at: _time(r['at']),
        repeat: Repeat.byName(r['repeat'] as String?),
        auto: r['auto'] == 1,
        firedTo: r['fired_to'] == null ? null : _time(r['fired_to']),
      );

  /// Every reminder (excluding reminders for locked notes), the one that goes off first first.
  Future<List<Reminder>> all() async {
    final rows = await _db.rawQuery(
      "SELECT * FROM reminders WHERE trashed_at IS NULL AND NOT (kind = 'note' AND ref_id IN (SELECT id FROM notes WHERE lock_mode != 0))",
    );
    final list = rows.map(_reminder).toList();
    list.sort((a, b) {
      final x = a.pending, y = b.pending;
      if (x == null || y == null) return x == null && y == null ? a.at.compareTo(b.at) : (x == null ? 1 : -1);
      return x.compareTo(y);
    });
    return list;
  }

  /// Makes a reminder and answers its id.
  Future<String> add({required ReminderKind kind, String? refId, required String title, required DateTime at, Repeat repeat = Repeat.none, bool auto = false}) async {
    final id = NoteRepository.newId();
    await _db.writeRow((db, changes) async {
      await db.insert('reminders', {
        'id': id,
        'kind': kind.name,
        'ref_id': refId,
        'title': title,
        'at': at.millisecondsSinceEpoch,
        'repeat': repeat.name,
        'auto': auto ? 1 : 0,
        'created_at': DateTime.now().millisecondsSinceEpoch,
      });
      _changed(changes);
    });
    return id;
  }

  /// Changes when, how often and what it says; a reminder that moved in time is announced again.
  Future<void> update(String id, {String? title, DateTime? at, Repeat? repeat}) async {
    await _db.writeRow((db, changes) async {
      await db.update(
        'reminders',
        {
          'title': ?title,
          if (at != null) 'at': at.millisecondsSinceEpoch,
          if (at != null || repeat != null) 'fired_to': null,
          if (repeat != null) 'repeat': repeat.name,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      _changed(changes);
    });
  }

  /// Records that the occurrence [occurrence] was announced.
  Future<void> markFired(String id, DateTime occurrence) async {
    await _db.writeRow((db, changes) async {
      await db.update('reminders', {'fired_to': occurrence.millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [id]);
      _changed(changes);
    });
  }

  Future<void> remove(String id) async {
    await _db.writeRow((db, changes) async {
      await db.delete('reminders', where: 'id = ?', whereArgs: [id]);
      _changed(changes);
    });
  }

  /// Puts a reminder in the trash: it is hidden (and never announced), and [restore] brings it back until [purgeTrashed] removes it.
  Future<void> trash(String id, {DateTime? now}) async {
    await _db.writeRow((db, changes) async {
      await db.update('reminders', {'trashed_at': (now ?? DateTime.now()).millisecondsSinceEpoch}, where: 'id = ? AND trashed_at IS NULL', whereArgs: [id]);
      _changed(changes);
    });
  }

  Future<void> restore(String id) async {
    await _db.writeRow((db, changes) async {
      await db.update('reminders', {'trashed_at': null}, where: 'id = ?', whereArgs: [id]);
      _changed(changes);
    });
  }

  /// The reminders in the trash, the last one put there first.
  Future<List<Reminder>> trashed() async => (await _db.query('reminders', where: 'trashed_at IS NOT NULL', orderBy: 'trashed_at DESC')).map(_reminder).toList();

  /// Removes what has been in the trash for 30 days; answers how many.
  Future<int> purgeTrashed({DateTime? now}) async {
    final cutoff = (now ?? DateTime.now()).subtract(const Duration(days: 30)).millisecondsSinceEpoch;
    return _db.delete('reminders', where: 'trashed_at IS NOT NULL AND trashed_at < ?', whereArgs: [cutoff]);
  }

  /// Takes away the reminders about a note or task (it was deleted).
  Future<void> removeFor(ReminderKind kind, String refId, {bool? auto}) async {
    await _db.writeRow((db, changes) async {
      await db.delete(
        'reminders',
        where: 'kind = ? AND ref_id = ?${auto == null ? '' : ' AND auto = ?'}',
        whereArgs: [kind.name, refId, if (auto != null) auto ? 1 : 0],
      );
      _changed(changes);
    });
  }
}
