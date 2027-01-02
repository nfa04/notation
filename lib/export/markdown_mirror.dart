import '../util/user_message.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;

import 'package:notation_content/data/note_data.dart' show NoteSummary;
import '../data/note_repository.dart';
import 'bulk_export.dart';
import 'image_export.dart' show fileNameOf;
import 'note_export_service.dart';
import 'note_markdown.dart' show NoteMarkdown;

/// What one run of the mirror did.
class MirrorResult {
  /// Files written because the note is new or changed (a moved note counts here and in [moved]).
  int written = 0;
  int moved = 0;
  int removed = 0;
  int unchanged = 0;

  /// Locked notes (never written; their earlier files are in [removed]).
  int locked = 0;
  final failed = <String>[];

  int get total => written + unchanged;
}

/// Keeps a folder of `.md` files in step with the text of the notes, one way (notes to folder), for people who want their words in a
/// form that outlives the app. Each note is a file in the folder tree of the notes (named by its title), its pictures and PDFs are
/// copied to `attachments/<note>/` at the top of the folder and linked relatively. A manifest (`.notation-mirror.json`) lists what the
/// mirror wrote, so that a run writes only what changed, renames what was renamed or moved, removes what was deleted - and never
/// touches a file it did not write. Locked notes are never written, and their earlier files are removed. It works on closed notes (see
/// [NoteExportService.markdownOf]) and one note at a time, so it can run in the background while the app is used.
class MarkdownMirror {
  static const manifestName = '.notation-mirror.json';
  static const attachmentsDir = 'attachments';

  final NoteRepository repository;
  final NoteExportService exporter;
  MarkdownMirror(this.repository, this.exporter);

  /// Brings [root] up to date with the notes (those of the folder [folderId] and below it, or all). A run that only looks at the notes'
  /// edit times is cheap; with [verify] every note is written out again and compared with what was written before (a note's
  /// handwriting may have been read since, which is no edit of the note). [cancelled] is asked before each note.
  Future<MirrorResult> run(Directory root, {String? folderId, bool verify = false, bool Function()? cancelled}) async {
    final result = MirrorResult();
    await root.create(recursive: true);
    final manifest = await _load(root);
    final items = await BulkExporter(repository, exporter).itemsOfLibrary(within: folderId);
    final summaries = {for (final n in await repository.listNotes()) n.id: n};

    // what is to be mirrored: notes that are there and not locked
    final wanted = <BulkItem>[];
    for (final item in items) {
      final s = summaries[item.id];
      if (s == null) continue;
      if (s.locked) {
        result.locked++;
        continue;
      }
      wanted.add(item);
    }
    final wantedIds = {for (final w in wanted) w.id};

    // files of notes that are gone, in the trash, locked or out of scope go first (their names may be wanted by others)
    for (final id in manifest.keys.where((id) => !wantedIds.contains(id)).toList()) {
      await _remove(root, manifest[id]!);
      manifest.remove(id);
      result.removed++;
    }

    final owned = {for (final e in manifest.values) e.path.toLowerCase()};
    final plan = _plan(root, wanted, manifest, owned);
    final planned = {for (final path in plan.values) path.toLowerCase()};

    try {
      var done = 0;
      for (final item in wanted) {
        if (cancelled?.call() ?? false) break;
        if (done++ > 0) await Future<void>.delayed(Duration.zero); // (the app is used meanwhile: one note, then a breath)
        final summary = summaries[item.id]!;
        final path = plan[item.id]!;
        final before = manifest[item.id];
        final updated = summary.updatedAt.millisecondsSinceEpoch;
        if (before != null && before.path == path && !verify && before.updated == updated && File(p.join(root.path, path)).existsSync()) {
          result.unchanged++;
          continue;
        }
        try {
          final entry = await _write(root, item, path, before, updated, planned, plan, summaries);
          if (entry == null) {
            // it was locked after all (between the list and now)
            if (before != null) await _remove(root, before);
            manifest.remove(item.id);
            result.locked++;
            continue;
          }
          manifest[item.id] = entry;
          if (before != null && before.path != path) result.moved++;
          if (before != null && before.path == path && before.hash == entry.hash && !entry.rewritten) {
            result.unchanged++;
          } else {
            result.written++;
          }
        } catch (e) {
          debugPrint('[mirror] note ${item.id} could not be written: $e');
          result.failed.add('${summary.title}: ${userMessage(e)}');
          if (before != null) manifest[item.id] = before;
        }
        if (done % 25 == 0) await _save(root, manifest);
      }
    } finally {
      await _save(root, manifest);
    }
    return result;
  }

  /// A relative path (with `/`) for each note: the one it had when its title and folder are the same, else its title in its folder,
  /// numbered when the name is taken by another note or by a file that is not the mirror's.
  Map<String, String> _plan(Directory root, List<BulkItem> wanted, Map<String, _Entry> manifest, Set<String> owned) {
    final taken = <String>{};
    final out = <String, String>{};
    String dirOf(BulkItem i) {
      final dirs = [...i.dirs];
      // (a folder called "attachments" at the top would mix with the pictures)
      if (dirs.isNotEmpty && dirs.first.toLowerCase() == attachmentsDir) dirs[0] = '${dirs.first} (folder)';
      return dirs.join('/');
    }

    String baseOf(BulkItem i) => fileNameOf(i.title, 'Untitled');
    String join(String dir, String name) => dir.isEmpty ? name : '$dir/$name';

    // notes that keep their name first, so that a name does not change hands from one run to the next
    for (final i in wanted) {
      final before = manifest[i.id];
      if (before == null) continue;
      final dir = dirOf(i), base = baseOf(i);
      final path = before.path;
      final fits = p.posix.dirname(path) == (dir.isEmpty ? '.' : dir) && RegExp('^${RegExp.escape(base)}( \\(\\d+\\))?\\.md\$').hasMatch(p.posix.basename(path));
      if (fits && taken.add(path.toLowerCase())) out[i.id] = path;
    }
    for (final i in wanted) {
      if (out.containsKey(i.id)) continue;
      final dir = dirOf(i), base = baseOf(i);
      var candidate = join(dir, '$base.md');
      for (var n = 2;; n++) {
        final key = candidate.toLowerCase();
        final foreign = !owned.contains(key) && FileSystemEntity.typeSync(p.joinAll([root.path, ...candidate.split('/')])) != FileSystemEntityType.notFound;
        if (!taken.contains(key) && !foreign) break;
        candidate = join(dir, '$base ($n).md');
      }
      taken.add(candidate.toLowerCase());
      out[i.id] = candidate;
    }
    return out;
  }

  /// Writes the note at [path] (and its attachments); null when it is locked. Removes what the note had before and has no more.
  Future<_Entry?> _write(
    Directory root,
    BulkItem item,
    String path,
    _Entry? before,
    int updated,
    Set<String> planned,
    Map<String, String> plan,
    Map<String, NoteSummary> summaries,
  ) async {
    final NoteMarkdown made;
    try {
      made = (await exporter.markdownOf(
        item.id,
        linkOf: (targetId, fragment, label) {
          final targetPath = plan[targetId];
          if (targetPath != null) {
            final rel = p.posix.relative(targetPath, from: p.posix.dirname(path));
            return '[$label](${_link(rel)}${fragment ?? ''})';
          }
          final known = summaries[targetId]?.title;
          final display = known != null && known.trim().isNotEmpty ? known : label;
          final clean = display.replaceAll(RegExp(r'[\[\]\n]'), ' ').trim();
          return clean.isEmpty ? '(deleted note)' : '[[$clean]]';
        },
      )).$2;
    } on ExportException {
      if (await repository.locks.lockModeOf(item.id) != 0) return null;
      rethrow;
    }
    final depth = p.posix.dirname(path) == '.' ? 0 : p.posix.dirname(path).split('/').length;
    final up = '../' * depth;
    final home = '$attachmentsDir/${fileNameOf(item.id, 'note')}';
    final attachments = <String, List<int>>{}; // relative path -> bytes (pictures)
    final copies = <String, String>{}; // relative path -> file to copy (PDFs)
    var markdown = made.markdown;
    for (final e in made.files.entries) {
      final name = p.posix.basename(e.key);
      attachments['$home/$name'] = e.value;
      markdown = markdown.replaceAll('](${e.key})', ']($up${_link('$home/$name')})');
    }
    final pdfs = await repository.pdfFilesOf(item.id);
    final links = StringBuffer();
    final used = {for (final k in attachments.keys) p.posix.basename(k).toLowerCase()};
    for (final pdf in pdfs) {
      if (!File(pdf.path).existsSync()) continue;
      var name = fileNameOf(p.basenameWithoutExtension(pdf.name), 'document');
      var candidate = '$name.pdf';
      for (var n = 2; !used.add(candidate.toLowerCase()); n++) {
        candidate = '$name ($n).pdf';
      }
      copies['$home/$candidate'] = pdf.path;
      links.writeln('[${candidate.replaceAll(RegExp(r'[\[\]]'), '')}]($up${_link('$home/$candidate')})');
    }
    if (links.isNotEmpty) markdown = '${markdown.trimRight()}\n\n$links';

    final bytes = utf8.encode(markdown);
    final digest = sha256.convert([
      ...bytes,
      for (final e in attachments.entries) ...sha256.convert(e.value).bytes,
      for (final e in copies.entries) ...utf8.encode('${e.key}:${File(e.value).lengthSync()}'),
    ]).toString();
    final names = [...attachments.keys, ...copies.keys];
    final file = File(p.joinAll([root.path, ...path.split('/')]));
    var rewritten = false;
    final same = before != null && before.path == path && before.hash == digest && file.existsSync() && names.every((n) => File(p.joinAll([root.path, ...n.split('/')])).existsSync());
    if (!same) {
      rewritten = true;
      for (final e in attachments.entries) {
        final f = File(p.joinAll([root.path, ...e.key.split('/')]));
        await f.parent.create(recursive: true);
        await f.writeAsBytes(e.value);
      }
      for (final e in copies.entries) {
        final f = File(p.joinAll([root.path, ...e.key.split('/')]));
        await f.parent.create(recursive: true);
        if (!f.existsSync() || f.lengthSync() != File(e.value).lengthSync()) await File(e.value).copy(f.path);
      }
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes);
    }
    // what the note had and has no more (an old name, a picture taken out)
    if (before != null) {
      final gone = [
        if (before.path != path && !planned.contains(before.path.toLowerCase())) before.path,
        for (final a in before.attachments) if (!names.contains(a)) a,
      ];
      await _delete(root, gone);
    }
    return _Entry(path, digest, updated, names, rewritten: rewritten || before == null || before.path != path);
  }

  /// A path for a link: each name percent-encoded.
  static String _link(String path) => path.split('/').map(Uri.encodeComponent).join('/');

  Future<void> _remove(Directory root, _Entry e) => _delete(root, [e.path, ...e.attachments]);

  /// Deletes files the mirror wrote (only inside [root]) and the folders that are empty then.
  Future<void> _delete(Directory root, List<String> paths) async {
    for (final rel in paths) {
      final full = _inside(root, rel);
      if (full == null) continue;
      try {
        final f = File(full);
        if (f.existsSync()) await f.delete();
        var dir = f.parent;
        while (p.isWithin(root.path, dir.path) && dir.existsSync() && dir.listSync().isEmpty) {
          await dir.delete();
          dir = dir.parent;
        }
      } catch (e) {
        debugPrint('[mirror] $rel could not be removed: $e');
      }
    }
  }

  /// The absolute path of [rel] when it lies inside [root] (a manifest that was edited by hand must not lead out of the folder).
  static String? _inside(Directory root, String rel) {
    if (rel.isEmpty || p.isAbsolute(rel) || rel.split('/').contains('..')) return null;
    final full = p.normalize(p.joinAll([root.path, ...rel.split('/')]));
    return p.isWithin(root.path, full) ? full : null;
  }

  Future<Map<String, _Entry>> _load(Directory root) async {
    try {
      final file = File(p.join(root.path, manifestName));
      if (!file.existsSync()) return {};
      final json = jsonDecode(await file.readAsString());
      final notes = (json as Map)['notes'] as Map;
      final out = <String, _Entry>{};
      for (final e in notes.entries) {
        final v = (e.value as Map).cast<String, Object?>();
        final path = v['path'] as String;
        if (_inside(root, path) == null) continue;
        out['${e.key}'] = _Entry(path, '${v['hash']}', (v['updated'] as num).toInt(), [for (final a in (v['attachments'] as List?) ?? const []) '$a']);
      }
      return out;
    } catch (e) {
      debugPrint('[mirror] the manifest could not be read, starting over: $e'); // (nothing is deleted from what is not known)
      return {};
    }
  }

  Future<void> _save(Directory root, Map<String, _Entry> manifest) async {
    final text = const JsonEncoder.withIndent(' ').convert({
      'about': 'Written by Notation: a one-way copy of the notes (notes to this folder). Files listed here are the app\'s to rewrite and remove; no other file is touched.',
      'version': 1,
      'notes': {for (final e in manifest.entries) e.key: e.value.toJson()},
    });
    final file = File(p.join(root.path, manifestName));
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(text);
    await tmp.rename(file.path);
  }
}

class _Entry {
  final String path;
  final String hash;
  final int updated;
  final List<String> attachments;

  /// Whether this run wrote the files (not kept in the manifest).
  final bool rewritten;
  const _Entry(this.path, this.hash, this.updated, this.attachments, {this.rewritten = false});

  Map<String, Object?> toJson() => {'path': path, 'hash': hash, 'updated': updated, if (attachments.isNotEmpty) 'attachments': attachments};
}
