import '../util/user_message.dart';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart' show ZipFileEncoder;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart' show PdfDocument;

import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart' show noteFileExtension;
import '../data/note_file_service.dart';
import '../data/note_repository.dart';
import '../l10n/language.dart';
import '../pdf/pdf_content_editor.dart';
import 'image_export.dart' show fileNameOf;
import 'note_export_service.dart';

/// What a bulk export writes for each note.
enum BulkFormat {
  pdf,
  markdown,

  /// The Notation file (`.notation`), which opens again as a note.
  notation,
}

/// A note to export and the folders (names, outermost first) it goes into below the destination.
class BulkItem {
  final String id;
  final String title;
  final List<String> dirs;
  const BulkItem(this.id, this.title, [this.dirs = const []]);
}

/// Exports many closed notes (a folder with its subfolders, or a selection) as files, one note at a time so that memory stays flat. It
/// opens no editor: it builds on [NoteExportService] and [NoteFileService.exportBytes].
class BulkExporter {
  final NoteRepository repository;
  final NoteExportService exporter;
  final NoteFileService? files;
  BulkExporter(this.repository, this.exporter, {this.files});

  /// The notes of [folderId] and of every folder below it, with the folder tree as [BulkItem.dirs]. The folder itself is the first
  /// directory, so the destination gets one folder named after it.
  Future<List<BulkItem>> itemsOfFolder(String folderId) async {
    final folders = await repository.listFolders();
    final notes = await repository.listNotes();
    final root = folders.where((f) => f.id == folderId).firstOrNull;
    if (root == null) return const [];
    final byParent = <String?, List<FolderEntry>>{};
    for (final f in folders) {
      (byParent[f.parentId] ??= []).add(f);
    }
    final inFolder = <String?, List<NoteSummary>>{};
    for (final n in notes) {
      (inFolder[n.folderId] ??= []).add(n);
    }
    final out = <BulkItem>[];
    final seen = <String>{};
    void walk(FolderEntry f, List<String> dirs) {
      if (!seen.add(f.id)) return; // (a loop in the tree cannot happen, but a bad file must not hang this)
      for (final n in inFolder[f.id] ?? const <NoteSummary>[]) {
        out.add(BulkItem(n.id, n.title, dirs));
      }
      final taken = <String>{};
      for (final sub in byParent[f.id] ?? const <FolderEntry>[]) {
        walk(sub, [...dirs, _unique(fileNameOf(sub.name, 'Folder'), taken)]);
      }
    }

    walk(root, [fileNameOf(root.name, 'Folder')]);
    return out;
  }

  /// Every note of the library: the ones outside any folder at the top, the others in the folder tree (as [BulkItem.dirs]); with
  /// [within] only the notes of that folder and below it, with the tree starting at that folder (its own name is not a directory).
  Future<List<BulkItem>> itemsOfLibrary({String? within}) async {
    if (within != null) {
      final items = await itemsOfFolder(within);
      return [for (final i in items) BulkItem(i.id, i.title, i.dirs.sublist(1))];
    }
    final folders = await repository.listFolders();
    final notes = await repository.listNotes();
    final known = {for (final f in folders) f.id};
    final out = <BulkItem>[
      for (final n in notes)
        if (n.folderId == null || !known.contains(n.folderId)) BulkItem(n.id, n.title),
    ];
    final taken = <String>{};
    for (final root in folders.where((f) => f.parentId == null || !known.contains(f.parentId))) {
      final name = _unique(fileNameOf(root.name, 'Folder'), taken);
      for (final i in await itemsOfFolder(root.id)) {
        out.add(BulkItem(i.id, i.title, [name, ...i.dirs.skip(1)]));
      }
    }
    return out;
  }

  /// The notes [ids], all at the top of the destination.
  Future<List<BulkItem>> itemsOfNotes(List<String> ids) async {
    final out = <BulkItem>[];
    for (final id in ids) {
      final info = await repository.noteInfo(id);
      out.add(BulkItem(id, info?.title ?? '')); // (a note that is gone is reported when its turn comes)
    }
    return out;
  }

  static String _unique(String name, Set<String> taken) {
    var candidate = name;
    for (var n = 2; !taken.add(candidate.toLowerCase()); n++) {
      candidate = '$name ($n)';
    }
    return candidate;
  }

  /// [run] into one ZIP file at [zipPath]: the notes are written into a folder of their own below the temporary folder and zipped with the
  /// same folder tree, which is removed again, so that only the ZIP is left. A cancelled export writes no ZIP.
  Future<BulkExportResult> runIntoZip(
    List<BulkItem> items,
    BulkFormat format,
    String zipPath, {
    bool combined = false,
    String combinedName = 'Notes',
    void Function(int done, int total)? progress,
    bool Function()? cancelled,
  }) async {
    final temp = await Directory.systemTemp.createTemp('notation_export_');
    try {
      final result = await run(items, format, temp, combined: combined, combinedName: combinedName, progress: progress, cancelled: cancelled);
      if (result.cancelled) return result;
      final zip = ZipFileEncoder()..create(zipPath);
      try {
        for (final entity in temp.listSync(recursive: true, followLinks: false)) {
          if (entity is File) await zip.addFile(entity, p.relative(entity.path, from: temp.path).replaceAll('\\', '/'));
        }
      } finally {
        await zip.close();
      }
      return result;
    } finally {
      try {
        await temp.delete(recursive: true);
      } catch (e) {
        debugPrint('The temporary export folder could not be removed: $e');
      }
    }
  }

  /// Writes [items] into [dir]. Locked notes are skipped and listed; a note that fails is listed and the rest go on. With [combined]
  /// (PDF only) the notes are one PDF named [combinedName], in the order of [items]; a cancelled combined export writes nothing.
  /// [progress] is told how many are done; [cancelled] is asked before each note.
  Future<BulkExportResult> run(
    List<BulkItem> items,
    BulkFormat format,
    Directory dir, {
    bool combined = false,
    String combinedName = 'Notes',
    void Function(int done, int total)? progress,
    bool Function()? cancelled,
  }) async {
    final doCombine = combined && format == BulkFormat.pdf;
    await dir.create(recursive: true);
    final written = <String>[], failed = <String>[], lockedTitles = <String>[];
    final taken = <String, Set<String>>{};
    var done = 0, stopped = false;
    PdfContentEditor? merged;
    var mergedPages = 0;
    progress?.call(0, items.length);
    try {
      for (final item in items) {
        if (cancelled?.call() ?? false) {
          stopped = true;
          break;
        }
        final shown = isUntitled(item.title) ? tr('Untitled') : item.title;
        try {
          if (await repository.noteInfo(item.id) == null) throw ExportException(tr('The note does not exist'));
          if (await repository.locks.lockModeOf(item.id) != 0) {
            lockedTitles.add(shown);
          } else if (doCombine) {
            final bytes = (await exporter.exportPdf(item.id)).bytes;
            if (merged == null) {
              final doc = await PdfDocument.openData(bytes);
              try {
                mergedPages = doc.pages.length;
              } finally {
                await doc.dispose();
              }
              merged = await PdfContentEditor.open(bytes);
            } else {
              mergedPages += await merged.insertPdf(bytes, mergedPages);
            }
          } else {
            final out = await _bytesOf(item.id, format);
            final sub = Directory(p.joinAll([dir.path, ...item.dirs]));
            await sub.create(recursive: true);
            final name = NoteExportService.freeName(sub, fileNameOf(item.title), out.extension, taken.putIfAbsent(sub.path, () => <String>{}));
            final path = p.join(sub.path, name);
            await File(path).writeAsBytes(out.bytes);
            written.add(path);
          }
        } catch (e) {
          debugPrint('[export] note ${item.id} could not be exported: $e');
          failed.add('$shown: ${userMessage(e)}');
        }
        done++;
        progress?.call(done, items.length);
      }
      if (merged != null && !stopped) {
        final name = NoteExportService.freeName(dir, fileNameOf(combinedName), 'pdf', {});
        final path = p.join(dir.path, name);
        await File(path).writeAsBytes(await merged.save());
        written.add(path);
      }
    } finally {
      await merged?.close().catchError((Object _) {});
    }
    return BulkExportResult(written: written, skippedLocked: lockedTitles.length, lockedTitles: lockedTitles, failed: failed, cancelled: stopped);
  }

  Future<({Uint8List bytes, String extension})> _bytesOf(String id, BulkFormat format) async {
    switch (format) {
      case BulkFormat.pdf:
        return (bytes: (await exporter.exportPdf(id)).bytes, extension: 'pdf');
      case BulkFormat.markdown:
        final out = await exporter.exportMarkdown(id);
        return (bytes: out.bytes, extension: out.extension);
      case BulkFormat.notation:
        final bytes = await files?.exportBytes(id);
        if (bytes == null) throw ExportException(tr('The note could not be saved as a file'));
        return (bytes: bytes, extension: noteFileExtension);
    }
  }
}
