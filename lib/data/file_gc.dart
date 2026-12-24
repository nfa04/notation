import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// What a run of [FileGc] did.
class FileGcResult {
  /// Files in `images/` and `pdfs/` that no row refers to and that were old enough, deleted now.
  final int deleted;
  final int bytes;

  /// Files looked at, and files that were left for the next run (more than [FileGc.maxPerRun] that nothing known refers to).
  final int looked;
  final int postponed;

  /// Why nothing was deleted (a question to the database failed, or there is no such folder), or null.
  final String? skipped;

  const FileGcResult({this.deleted = 0, this.bytes = 0, this.looked = 0, this.postponed = 0, this.skipped});
}

/// Deletes the files in `images/` and `pdfs/` (in the app's folder) that nothing refers to any more: a note that was deleted whose file
/// stayed, a picture that was replaced, a sync that was cut after it wrote a file and before it wrote the row.
///
/// The rule is deliberately cautious. A file goes only when
/// * it is older than [minAge] (the later of its time of change and of its status, so a file that was only renamed into place counts as
///   new): a file that is being written, or that a row is about to point to, is safe;
/// * no row has its file name in one of the columns that name files: `images.path`, `notes.pdf_path`, `notes.pdf_files` (JSON),
///   `notes.theme_image`, `folders.theme_image` and the `image:` pictures in the written text of a note ([_known]), and then the columns
///   of [_extraTextColumns], which are searched for the name. These are LISTS: a table added later that holds the path of a file in one
///   of [folders] has to be added to them, or its files are deleted;
/// * every question to the database worked: if one fails, nothing is deleted at all;
/// * it is a plain file, not a link (a link is never followed and never deleted).
///
/// A locked note keeps no files here while it is locked (they are in its sealed lock) and an open one has its rows, so it is not collected.
class FileGc {
  static const folders = ['images', 'pdfs', 'note_images', 'folder_images'];
  static const minAge = Duration(hours: 1);

  /// The most files one run decides about; the rest wait for the next run (a day later).
  static const maxPerRun = 2000;

  static const _chunk = 20;

  /// Explicit allowlist of extra text columns checked after [_known].
  static const _extraTextColumns = [
    ('notes', 'document_text'),
    ('text_boxes', 'text'),
    ('note_versions', 'file'),
    ('note_audio', 'file'),
    ('settings', 'value'),
  ];

  /// Optional provider of file paths/names currently held by open editors or undo stacks, protected from collection.
  static Set<String> Function()? activePaths;

  /// How many times the search of extra columns was needed (for tests: when every candidate is a known reference it is never reached).
  static int broadPasses = 0;

  /// Looks at the folders under [support] and deletes what [FileGc] describes. Not on the web (the browser's file system is a copy kept
  /// in memory and in IndexedDB, not worth the risk).
  static Future<FileGcResult> run(Database db, Directory support, {DateTime? now, Duration age = minAge, bool? web, Set<String>? activePaths}) async {
    if (web ?? kIsWeb) return const FileGcResult(skipped: 'web');
    try {
      final limit = (now ?? DateTime.now()).subtract(age);
      final old = <File>[];
      var looked = 0;
      for (final name in folders) {
        final dir = Directory(p.join(support.path, name));
        if (!await dir.exists()) continue;
        await for (final e in dir.list(followLinks: false)) {
          if (e is! File) continue; // (a link or a folder: not touched)
          looked++;
          final stat = await e.stat();
          if (stat.type != FileSystemEntityType.file) continue;
          final newest = stat.changed.isAfter(stat.modified) ? stat.changed : stat.modified;
          if (newest.isAfter(limit)) continue;
          old.add(e);
        }
      }
      if (old.isEmpty) return FileGcResult(looked: looked);
      final protected = <String>{
        for (final path in FileGc.activePaths?.call() ?? const <String>{})
          if (path.isNotEmpty) path.split(RegExp(r'[\\/]')).last,
        for (final path in activePaths ?? const <String>{})
          if (path.isNotEmpty) path.split(RegExp(r'[\\/]')).last,
      };
      // (what is in use is left out before the files of a run are counted: a library with thousands of pictures would else never get to
      // the unused ones behind them)
      final known = {...await _known(db), ...protected};
      final unknown = [for (final f in old) if (!known.contains(p.basename(f.path))) f];
      final candidates = unknown.length > maxPerRun ? unknown.sublist(0, maxPerRun) : unknown;
      final inUse = await _referenced(db, [for (final f in candidates) p.basename(f.path)]);
      var deleted = 0, bytes = 0;
      for (final f in candidates) {
        if (inUse.contains(p.basename(f.path))) continue;
        try {
          final size = await f.length();
          await f.delete();
          deleted++;
          bytes += size;
        } on FileSystemException catch (e) {
          debugPrint('[file-gc] ${f.path}: $e');
        }
      }
      if (deleted > 0) debugPrint('[file-gc] deleted $deleted files ($bytes bytes) that no note refers to');
      return FileGcResult(deleted: deleted, bytes: bytes, looked: looked, postponed: unknown.length - candidates.length);
    } catch (e) {
      debugPrint('[file-gc] skipped: $e');
      return FileGcResult(skipped: '$e');
    }
  }

  /// The file names the known reference columns hold, read once and cheaply: `images.path`, `notes.pdf_path`, `notes.pdf_files` (JSON),
  /// `notes.theme_image`, `folders.theme_image` and the `image:` pictures in the written text of notes. Throws when the database cannot be asked.
  static Future<Set<String>> _known(Database db) async {
    final names = <String>{};
    void add(Object? path) {
      if (path is String && path.isNotEmpty) names.add(path.split(RegExp(r'[\\/]')).last);
    }

    for (final r in await db.query('images', columns: ['path'])) {
      add(r['path']);
    }
    final pathInJson = RegExp(r'"path"\s*:\s*"((?:[^"\\]|\\.)*)"');
    for (final r in await db.query('notes', columns: ['pdf_path', 'theme_image', 'pdf_files'])) {
      add(r['pdf_path']);
      add(r['theme_image']);
      final json = r['pdf_files'];
      if (json is String && json.isNotEmpty) {
        // (a path anywhere in the JSON counts, whatever its shape)
        for (final m in pathInJson.allMatches(json)) {
          add(m.group(1)!.replaceAll(r'\\', '/'));
        }
      }
    }
    for (final r in await db.query('folders', columns: ['theme_image'])) {
      add(r['theme_image']);
    }
    final image = RegExp(r'\(image:([^)\s]+)\)');
    for (final r in await db.rawQuery("SELECT document_text FROM notes WHERE instr(document_text, 'image:') > 0")) {
      for (final m in image.allMatches('${r['document_text']}')) {
        add(m.group(1));
      }
    }
    return names;
  }

  /// Which of the file [names], which the known columns do not hold ([_known]), are referenced all the same: by checking [_extraTextColumns]. A search that runs over [budget] stops, and what it did not get to counts as referenced (the next
  /// run goes on). Throws when the database cannot be asked.
  static Future<Set<String>> _referenced(Database db, List<String> names, {Duration budget = const Duration(seconds: 2)}) async {
    final found = <String>{};
    var left = names;
    if (left.isEmpty) return found;
    broadPasses++;
    final clock = Stopwatch()..start();
    final tables = {
      for (final r in await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'")) r['name'] as String,
    };
    for (final (table, column) in _extraTextColumns) {
      if (!tables.contains(table)) continue;
      final q = '"${column.replaceAll('"', '""')}"';
      final t = '"${table.replaceAll('"', '""')}"';
      for (var i = 0; i < left.length; i += _chunk) {
        if (clock.elapsed > budget) {
          // out of time: what is not decided counts as referenced, and the next run looks again
          found.addAll(left);
          return found;
        }
        await Future<void>.delayed(Duration.zero); // (other work, saves above all, gets in between the queries)
        final rest = [for (final n in left.sublist(i, i + _chunk > left.length ? left.length : i + _chunk)) if (!found.contains(n)) n];
        if (rest.isEmpty) continue;
        final any = await db.rawQuery('SELECT 1 FROM $t WHERE ${[for (final _ in rest) 'instr($q, ?) > 0'].join(' OR ')} LIMIT 1', rest);
        if (any.isEmpty) continue;
        for (final n in rest) {
          if ((await db.rawQuery('SELECT 1 FROM $t WHERE instr($q, ?) > 0 LIMIT 1', [n])).isNotEmpty) found.add(n);
        }
      }
      left = [for (final n in left) if (!found.contains(n)) n];
      if (left.isEmpty) return found;
    }
    return found;
  }

  static Timer? _timer;

  /// Runs once a little after start-up (not before the first frame) and then every day. Does nothing on the web.
  static void schedule(Database db, Future<Directory> Function() support, {Duration first = const Duration(minutes: 2), Duration every = const Duration(days: 1)}) {
    if (kIsWeb || _timer != null) return;
    Future<void> go() async {
      try {
        await run(db, await support());
      } catch (e) {
        debugPrint('[file-gc] $e');
      }
    }

    Timer(first, () => unawaited(go()));
    _timer = Timer.periodic(every, (_) => unawaited(go()));
  }
}
