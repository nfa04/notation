import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb, visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart' show ShareResultStatus;

import '../data/lock_repository.dart' show LockRepository;

/// The files made to hand something to another app or to the printer. They are made in a folder of the app's own in its cache, one
/// folder in it for each note, and go when they have been used: after the share sheet on a phone, else at a later start, and those of a
/// locked note when it is put away. Nothing outside these folders is ever deleted.
class SharedFiles {
  static const folder = 'shared_out';

  /// The folder in which the sharing plugin keeps its own copy of what was shared, on Android. It empties it at the next share only.
  static const pluginFolder = 'share_plus';

  /// How long a file stays when nothing tells that it was read: the other app may still be reading it.
  static const keptFor = Duration(hours: 1);

  @visibleForTesting
  static Future<Directory> Function() cache = getApplicationCacheDirectory;

  /// Whether the plugin makes a copy of its own.
  @visibleForTesting
  static bool pluginCopies = !kIsWeb && Platform.isAndroid;

  static String _folderOf(String? noteId) => noteId == null ? 'app' : sha256.convert(utf8.encode(noteId)).toString().substring(0, 16);

  /// Where to write a file called [name] that is made from note [noteId] (null: from no note).
  static Future<File> file(String name, {String? noteId}) async {
    final dir = await Directory(p.join((await cache()).path, folder, _folderOf(noteId))).create(recursive: true);
    return File(p.join(dir.path, name));
  }

  /// To be called when the share sheet that was given [file] is done with [status]. On a phone the other app has it then (on Android it
  /// reads the plugin's copy). A computer does not tell, so the file stays until [sweep].
  static Future<void> shared(File file, ShareResultStatus status) async {
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS) || status == ShareResultStatus.unavailable) return;
    await _delete(file);
  }

  /// Takes away what was made from note [noteId], for when it is put away, however new it is.
  static Future<void> forgetNote(String noteId) async {
    if (kIsWeb) return;
    try {
      final root = (await cache()).path;
      final dir = Directory(p.join(root, folder, _folderOf(noteId)));
      if (!await dir.exists()) return;
      await _empty(dir, LockRepository.wipeFile);
      // (the plugin's copies do not say which note they are of: all of them go)
      if (pluginCopies) await _empty(Directory(p.join(root, pluginFolder)), LockRepository.wipeFile);
      await dir.delete();
    } catch (e) {
      debugPrint('The shared files of a note could not be removed: $e');
    }
  }

  /// At the start: takes away the files older than [keptFor].
  static Future<void> sweep({DateTime? now}) async {
    if (kIsWeb) return;
    try {
      final root = (await cache()).path;
      final before = (now ?? DateTime.now()).subtract(keptFor);
      Future<void> old(String path) async {
        if ((await File(path).stat()).modified.isBefore(before)) await _delete(File(path));
      }

      final ours = Directory(p.join(root, folder));
      // (the folders of the notes stay: [forgetNote] knows by them that a note was shared)
      if (await ours.exists()) await _empty(ours, old);
      if (pluginCopies) await _empty(Directory(p.join(root, pluginFolder)), old);
    } catch (e) {
      debugPrint('Old shared files could not be removed: $e');
    }
  }

  /// (not overwritten first, unlike what is of a locked note: an app that still has the file open keeps what it reads)
  static Future<void> _delete(File file) async {
    try {
      await file.delete();
    } on FileSystemException catch (e) {
      debugPrint('A shared file could not be removed: $e');
    }
  }

  static Future<void> _empty(Directory dir, Future<void> Function(String path) remove) async {
    if (!await dir.exists()) return;
    await for (final f in dir.list(recursive: true, followLinks: false)) {
      if (f is File) await remove(f.path);
    }
  }
}
