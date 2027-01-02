import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../data/settings_repository.dart';
import '../devicesync/device_trust.dart';
import '../devicesync/sync_library.dart';
import 'package:notation_content/util/apart.dart';
import 'cloud_folder.dart';
import 'outside_changes.dart';
import 'readable_paths.dart';

Future<String> _sha(Uint8List bytes) => bytes.length > 64 * 1024 ? runApart(() => sha256.convert(bytes).toString()) : Future.value(sha256.convert(bytes).toString());

/// What one scan of [OutsideIntake] found.
class IntakeResult {
  /// How many changes were taken in.
  final int taken;

  /// The ids of the notes whose file was changed outside the app and not taken in yet: their files must not be written (or moved) now.
  final Set<String> deferred;

  /// The files of the readable tree as the service had them in this scan: path -> etag (null where the service gave none).
  final Map<String, String?> etags;

  const IntakeResult(this.taken, this.deferred, this.etags);
}

/// How many runs in a row a note is held back for a change made outside that is not confirmed.
const deferLimit = 3;

/// Taking in what was changed in the readable tree of the cloud folder outside the app (a web page, a file manager): a note file dropped in
/// becomes a note, an edited one an edit of its note, a renamed or moved one a rename or move, a removed one a note in the trash.
///
/// Only for the plain shared layout and only when the person switched it on ([takesOutsideChanges]); the caller finds out what the manifests
/// of the devices claim, this works out what is in the folder ([detectOutsideChanges]) and does what the changes ask for here. The notes it
/// changes are published by the run that follows like any other change (so the file is written back the way the app writes it).
///
/// Nothing is done on the first sight of a change: a device that publishes moves or writes the file a moment before its manifest says so,
/// and that is no outside change. A change counts when the next scan finds the same thing, and is done once.
class OutsideIntake {
  final CloudFolder folder;
  final SyncLibrary library;
  final SettingsRepository settings;

  /// Where this scan keeps what it knows between runs (a settings key), and the folder it is for: what was seen elsewhere is dropped.
  final String stateKey, place;

  /// Asked before more than [bulkDeleteLimit] notes are taken out; [from] is who is named in the question.
  final Future<bool> Function(int count, String from)? confirmBulkDelete;
  final String from;

  OutsideIntake({required this.folder, required this.library, required this.settings, required this.stateKey, required this.place, this.confirmBulkDelete, required this.from});

  /// The files of the readable tree and the directories as the service has them now: path -> etag (a file) and path -> stamp (a directory).
  /// What sits in a directory whose stamp has not changed since [dirs] is taken from [files] without asking. Null when the service cannot say
  /// what is in the folder (no stamps: nothing is guessed), or a request failed.
  Future<({Map<String, String?> files, Map<String, String> dirs})?> _list(Map<String, String?> files, Map<String, String> dirs) async {
    final nowFiles = <String, String?>{}, nowDirs = <String, String>{};
    Future<bool> walk(String dir) async {
      final stamps = await folder.stamps(dir);
      if (stamps == null) return false;
      for (final e in stamps.entries) {
        if (e.key.isEmpty || e.key.startsWith('.')) continue; // (the directory itself, and the sync's own: .notation-sync)
        final path = dir.isEmpty ? e.key : '$dir/${e.key}';
        if (isNoteFilePath(path)) {
          nowFiles[path] = e.value;
          continue;
        }
        nowDirs[path] = e.value;
        if (dirs[path] == e.value) {
          // (nothing changed below it: what it held last time is what it holds)
          for (final f in files.entries) {
            if (f.key.startsWith('$path/')) nowFiles[f.key] = f.value;
          }
          for (final d in dirs.entries) {
            if (d.key.startsWith('$path/')) nowDirs[d.key] = d.value;
          }
          continue;
        }
        if (!await walk(path)) return false;
      }
      return true;
    }

    try {
      if (!await walk('')) return null;
    } on CloudAccountMissing {
      rethrow;
    } catch (e) {
      debugPrint('[cloud] the folder could not be listed for outside changes: $e');
      return null;
    }
    return (files: nowFiles, dirs: nowDirs);
  }

  Map<String, Object?> _load(String text) {
    try {
      final j = jsonDecode(text) as Map;
      return j['place'] == place ? j.cast<String, Object?>() : {};
    } catch (_) {
      return {};
    }
  }

  static String _stem(String path) {
    final name = path.split('/').last;
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  static String _dirOf(String path) {
    final i = path.lastIndexOf('/');
    return i < 0 ? '' : path.substring(0, i);
  }

  /// One scan. [claims] is what the manifests say per note (only notes whose file is in the readable tree); [ignoreIds] are notes whose
  /// files in the tree are not looked at (locked, in the trash, or a copy a device no longer claims there); [published] is the version this
  /// device last published for a note (an outside edit of a note that was changed here since is kept as a copy, never written over it);
  /// [folders] is folder id -> its path in the tree and [titlePath] is note id -> its path there, as the library says they are now.
  ///
  /// Returns how many changes were taken in, the notes whose file was changed outside but not taken in yet ([IntakeResult.deferred]: the
  /// caller must not write their files this run, or the outside change would be written over before the next scan can take it in), and the
  /// etag each file of the tree had in this scan ([IntakeResult.etags], for a write that must not replace a newer file).
  Future<IntakeResult> run({
    required Map<String, NoteClaim> claims,
    required Set<String> ignoreIds,
    required Map<String, int> published,
    required Map<String, String> folders,
    required Map<String, String> titlePath,
  }) async {
    final text = await settings.get(stateKey);
    final state = text == null || text.isEmpty ? <String, Object?>{} : _load(text);
    Map<String, String?> stored(Object? o) => o is Map ? {for (final e in o.entries) if (e.key is String) e.key as String: e.value as String?} : {};
    final listed = await _list(stored(state['files']), {for (final e in stored(state['dirs']).entries) e.key: e.value ?? ''});
    if (listed == null) return const IntakeResult(0, {}, {});
    final seenBefore = <String, SeenFile>{
      if (state['seen'] is Map)
        for (final e in (state['seen'] as Map).entries)
          if (e.value is List && (e.value as List).length == 3) e.key as String: SeenFile(etag: (e.value as List)[0] as String?, hash: (e.value as List)[1] as String, noteId: (e.value as List)[2] as String?),
    };

    Uint8List? last;
    String? lastPath;
    Future<Uint8List?> read(String path) async {
      if (lastPath == path) return last;
      final bytes = await folder.read(path);
      lastPath = path;
      last = bytes;
      return bytes;
    }

    final scan = await detectOutsideChanges(
      tree: listed.files,
      claims: claims,
      previous: seenBefore,
      hashOf: (path) async {
        final b = await read(path);
        return b == null ? null : _sha(b);
      },
      noteIdOf: (path) async {
        final b = await read(path);
        final id = b == null ? null : noteIdOfFileBytes(b);
        return id != null && ignoreIds.contains(id) ? null : id;
      },
    );
    last = null;
    lastPath = null; // (the file just read is not kept: what is read after the scan is read again)

    // (nothing is deleted on a listing that came back empty: it is more likely a mistake than a person who removed every note)
    final changes = [for (final c in scan.changes) if (c is! Missing || listed.files.isNotEmpty) c];
    String hashAt(String path) => scan.seen[path]?.hash ?? '';
    String keyOf(OutsideChange c) => switch (c) {
          NewFile() => 'n|${c.path}|${c.noteId}|${c.copyOf}|${hashAt(c.path)}',
          Edited() => 'e|${c.noteId}|${c.path}|${hashAt(c.path)}',
          Moved() => 'v|${c.noteId}|${c.from}|${c.to}',
          Missing() => 'm|${c.noteId}|${c.path}',
        };
    final before = {for (final k in state['pending'] as List? ?? const []) k as String};
    final done = {for (final k in state['done'] as List? ?? const []) k as String};
    final keys = {for (final c in changes) keyOf(c)};
    final nextDone = <String>{for (final k in done) if (keys.contains(k)) k};
    final retry = <String>{}; // (paths that could not be taken in now: looked at again)

    // Notes with a change seen but not taken in: their files are not written this run. A note is held back for at most [deferLimit] runs in
    // a row (a file that changes again before every scan is never confirmed): then the file as it is now comes in as a note of its own and
    // the note is written as usual.
    final deferCounts = <String, int>{
      if (state['deferred'] is Map)
        for (final e in (state['deferred'] as Map).entries)
          if (e.key is String && e.value is int) e.key as String: e.value as int,
    };
    final deferred = <String>{};

    final inverse = {for (final e in folders.entries) e.value.toLowerCase(): e.key};
    Future<String?> folderOf(String dir) async {
      if (dir.isEmpty) return null;
      String? parent;
      var path = '';
      for (final part in dir.split('/')) {
        path = path.isEmpty ? part : '$path/$part';
        var id = inverse[path.toLowerCase()];
        if (id == null) {
          id = await library.notes.createFolder(part, parentId: parent);
          inverse[path.toLowerCase()] = id;
        }
        parent = id;
      }
      return parent;
    }

    Future<bool> takeEdit(String id, String path) async {
      final bytes = await read(path);
      if (bytes == null || await _sha(bytes) != hashAt(path)) return false; // (changed again meanwhile: the next scan)
      final info = await library.noteInfo(id);
      if (info == null) return false;
      if (published[id] != null && published[id] == info.version) {
        return library.takeOutsideEdit(id, bytes);
      }
      // changed here since it was last published: nothing of either is lost, the file comes in as a note of its own
      return await library.importOutsideNote(bytes, folderId: await folderOf(_dirOf(path)), stem: _stem(path)) != null;
    }

    var taken = 0;
    final missing = <Missing>[];

    /// Holds the note of a change back, or - when it was held back [deferLimit] times already - keeps the file as a note of its own.
    Future<void> hold(OutsideChange c, String key) async {
      final id = switch (c) { NewFile() => c.copyOf == null ? c.noteId : null, Edited() => c.noteId, Moved() => c.noteId, Missing() => null };
      if (id == null) return;
      if ((deferCounts[id] ?? 0) < deferLimit) {
        deferred.add(id);
        return;
      }
      final path = switch (c) { NewFile() => c.path, Edited() => c.path, Moved() => c.to, Missing() => c.path };
      if (c is Moved) return;
      try {
        final bytes = await read(path);
        if (bytes == null || await library.importOutsideNote(bytes, folderId: await folderOf(_dirOf(path)), stem: _stem(path)) == null) return;
        nextDone.add(key);
        taken++;
      } on CloudAccountMissing {
        rethrow;
      } catch (e) {
        debugPrint('[cloud] a file changed outside could not be kept as a note ($key): $e');
      }
    }

    for (final c in changes) {
      final key = keyOf(c);
      if (done.contains(key)) continue;
      if (!before.contains(key)) {
        await hold(c, key); // (first sight: see above)
        continue;
      }
      try {
        switch (c) {
          case NewFile():
            final bytes = await read(c.path);
            if (bytes == null || await _sha(bytes) != hashAt(c.path)) {
              retry.add(c.path);
              await hold(c, key);
              continue;
            }
            if (c.copyOf == null && await library.noteInfo(c.noteId) != null) {
              if (!await takeEdit(c.noteId, c.path)) {
                retry.add(c.path);
                await hold(c, key);
                continue;
              }
            } else if (await library.importOutsideNote(bytes, id: c.copyOf == null ? c.noteId : null, folderId: await folderOf(_dirOf(c.path)), stem: _stem(c.path)) == null && c.copyOf == null) {
              // (a note that was deleted here stays deleted)
              nextDone.add(key);
              continue;
            }
          case Edited():
            if (!await takeEdit(c.noteId, c.path)) {
              retry.add(c.path);
              await hold(c, key);
              continue;
            }
          case Moved():
            await _applyMove(c, titlePath[c.noteId], folderOf);
          case Missing():
            missing.add(c);
            continue;
        }
        nextDone.add(key);
        taken++;
      } on CloudAccountMissing {
        rethrow;
      } catch (e, st) {
        debugPrint('[cloud] an outside change was not taken in ($key): $e\n$st');
        retry.add(switch (c) { NewFile() => c.path, Edited() => c.path, Moved() => c.to, Missing() => c.path });
        await hold(c, key);
      }
    }

    if (missing.isNotEmpty) {
      final ok = confirmBulkDelete == null || missing.length <= bulkDeleteLimit || await confirmBulkDelete!(missing.length, from);
      if (ok) {
        for (final m in missing) {
          final info = await library.noteInfo(m.noteId);
          if (info != null && info.deletedAt == null) await library.notes.trashNote(m.noteId);
          nextDone.add(keyOf(m));
          taken++;
        }
      }
    }

    final seen = {for (final e in scan.seen.entries) if (!retry.contains(e.key)) e.key: e.value};
    await settings.set(
      stateKey,
      jsonEncode({
        'place': place,
        'files': listed.files,
        'dirs': listed.dirs,
        'seen': {for (final e in seen.entries) e.key: [e.value.etag, e.value.hash, e.value.noteId]},
        'pending': keys.toList(),
        'done': nextDone.toList(),
        'deferred': {for (final id in deferred) id: (deferCounts[id] ?? 0) + 1},
      }),
    );
    return IntakeResult(taken, deferred, listed.files);
  }

  /// A file that was moved or renamed outside: the note gets the name of the file for its title (unless the name is what its title makes
  /// anyway, with or without the number the app adds to tell two titles apart) and the folder the file is in. A note that is in the trash
  /// is left alone.
  Future<void> _applyMove(Moved c, String? computed, Future<String?> Function(String dir) folderOf) async {
    final info = await library.noteInfo(c.noteId);
    if (info == null || info.deletedAt != null) return;
    final stem = _stem(c.to);
    final title = await library.noteTitle(c.noteId) ?? '';
    final own = ReadablePaths.cleanName(title, fallback: 'Untitled', dropExtension: 'notation');
    final plain = stem.replaceFirst(RegExp(r' \(\d+\)$'), '');
    if (stem != own && plain != own && (computed == null || _stem(computed) != stem)) await library.notes.renameNote(c.noteId, stem);
    final folderId = await folderOf(_dirOf(c.to));
    if (folderId != info.folderId) await library.notes.moveNote(c.noteId, folderId);
  }
}
