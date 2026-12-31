import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/setting_registry.dart';
import 'app_database.dart';
import 'content_store.dart';
import 'hidden_text.dart';
import 'learning_repository.dart';
import 'lock_repository.dart';
import '../l10n/language.dart';
import '../util/whole_number.dart';

/// A copy of the database as it would be with every locked note put away, for what writes tables out (the whole-library backup): while a
/// locked note is open its cards, quizzes, conversations and the rest are in the database in plain. The rules of what goes with a note are
/// those of putting it away ([LockRepository.purgeContent], `LockedStudy`, [HiddenText]), run on the copy: there is no second list of them.
///
/// The copy holds the plain content for a moment, so it is made in the app's own folder, is overwritten when it is deleted, and one that a
/// crash left is deleted at the next start ([sweep]).
class OpenNotesCopy {
  static const _prefix = 'open-notes-';
  static const _restorePrefix = 'restore-';

  static Directory _dirIn(Directory support) => Directory(p.join(support.path, 'backup_tmp'));

  /// Runs [action] with a copy of [db] without what is there of the notes that are open. [warn] is told what had to be left out. (Of use also
  /// when none is open: one that is opened while [action] runs is not in the copy.)
  static Future<T> use<T>(Database db, Directory support, void Function(String) warn, Future<T> Function(Database copy) action) async {
    final dir = await _dirIn(support).create(recursive: true);
    // (in a browser the copy is in SQLite's own storage, which cannot be listed: it has one name, so that a left-over one can be found)
    final path = p.join(dir.path, kIsWeb ? '${_prefix}web.db' : '$_prefix${DateTime.now().microsecondsSinceEpoch}.db');
    if (kIsWeb) await databaseFactory.deleteDatabase(path);
    Database? copy;
    try {
      await db.execute('VACUUM INTO ?', [path]);
      copy = await databaseFactory.openDatabase(path, options: OpenDatabaseOptions(singleInstance: kIsWeb)); // (a browser allows only the one)
      await AppDatabase.secureDelete(copy);
      await _putAway(copy, {for (final r in await copy.query('note_locks', columns: ['note_id'], where: 'open = 1')) r['note_id'] as String}, warn);
      return await action(copy);
    } finally {
      await copy?.close().catchError((Object _) {});
      await _wipe(path);
    }
  }

  static Future<void> _wipe(String path) async {
    for (final f in [path, '$path-wal', '$path-shm', '$path-journal']) {
      await LockRepository.wipeFile(f);
    }
    if (kIsWeb) await databaseFactory.deleteDatabase(path);
  }

  /// Deletes the copies that were left when the app stopped while one was in use, and decrypted restore archives left by a crash mid-restore.
  static Future<void> sweep(Directory support) async {
    final dir = _dirIn(support);
    if (kIsWeb) await databaseFactory.deleteDatabase(p.join(dir.path, '${_prefix}web.db'));
    if (!await dir.exists()) return;
    await for (final f in dir.list()) {
      if (f is! File) continue;
      final name = p.basename(f.path);
      if (name.startsWith(_prefix) || (name.startsWith(_restorePrefix) && name.endsWith('.zip'))) {
        await LockRepository.wipeFile(f.path);
      }
    }
  }

  static Future<void> _putAway(Database copy, Set<String> ids, void Function(String) warn) async {
    if (ids.isEmpty) return;
    final shared = ContentStore.shared;
    final locks = LockRepository(copy, store: shared == null ? null : _KeptFiles(shared.root));
    final settings = await _settingsOf(copy);
    final graphs = {for (final r in await copy.query('saved_graphs', columns: ['uid', 'payload', 'updated_at', 'hlc'])) r['uid'] as String: r};
    for (final id in ids) {
      // (what the coach kept, and the state of a problem sheet, goes without a trace here: as a removal it would take it away where the backup is restored)
      await copy.delete('learning_items', where: 'grp IN (?, ?)', whereArgs: [LearningRepository.coachGroup(id), LearningRepository.sheetGroup(id)]);
      // (all of it, not only what the block is known to hold, which is what a purge takes)
      await locks.study.takeOut(id, await locks.study.collect(id, lost: (_) => warn(tr('A picture of a flashcard is missing and was left out'))));
      await locks.purgeContent(id);
      await copy.update('note_locks', {'open': 0}, where: 'note_id = ?', whereArgs: [id]);
    }
    if (await HiddenText.deviceKey() == null) {
      // (without a keystore a conversation that draws on a locked note cannot be sealed, and stays as it is: it does not leave the device)
      for (final r in await copy.query('settings', columns: ['key', 'value'], where: 'substr(key, 1, ?) = ?', whereArgs: [HiddenText.chatPrefix.length, HiddenText.chatPrefix])) {
        if (!ids.any((id) => (r['value'] as String).contains('"$id"'))) continue;
        await copy.delete('settings', where: 'key = ?', whereArgs: [r['key']]);
        warn(tr('A conversation with the assistant draws on a locked note that is open and was left out'));
      }
    }
    // What lost a part on the way must not look newer than the whole of it, in a merge or to the sync: it counts as a little older.
    for (final MapEntry(:key, value: now) in (await _settingsOf(copy)).entries) {
      final was = settings[key];
      if (was != null && was['value'] != now['value']) await copy.update('settings', _older(was, 'changed_at'), where: 'key = ?', whereArgs: [key]);
    }
    for (final r in await copy.query('saved_graphs', columns: ['uid', 'payload'])) {
      final was = graphs[r['uid']];
      if (was != null && was['payload'] != r['payload']) await copy.update('saved_graphs', _older(was, 'updated_at'), where: 'uid = ?', whereArgs: [r['uid']]);
    }
  }

  static Map<String, Object?> _older(Map<String, Object?> was, String time) {
    int less(Object? n) => wholeNumber(n) > 0 ? wholeNumber(n) - 1 : 0;
    return {time: less(was[time]), if (was['hlc'] != null) 'hlc': less(was['hlc'])};
  }

  /// The settings that quote notes: conversations, practice exams and study plans.
  static Future<Map<String, Map<String, Object?>>> _settingsOf(Database copy) async => {
        for (final prefix in [HiddenText.chatPrefix, for (final k in documentKinds) if (k.holds is Embeds) k.prefix])
          for (final r in await copy.query('settings', where: 'substr(key, 1, ?) = ?', whereArgs: [prefix.length, prefix])) r['key'] as String: r,
      };
}

/// The files of the library, for a copy of its database: a row that goes there does not take the file with it.
class _KeptFiles extends ContentStore {
  _KeptFiles(super.root);

  @override
  Future<void> delete(String sha) async {}
}
