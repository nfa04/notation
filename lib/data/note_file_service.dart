import 'package:notation_content/data/safe_zip.dart';
import '../history/current_only.dart';
import '../history/history_archive.dart';
import '../history/note_history.dart';
import 'package:notation_content/util/apart.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../util/backup_zip.dart';
import 'package:notation_content/models/image_item.dart';
import '../models/recording_transcript.dart';
import 'audio_repository.dart';
import 'brush_library.dart';
import 'content_store.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notation_content/search/search_query.dart' show InkText;
import 'note_repository.dart';
import 'text_sources.dart';
import 'note_text_repository.dart' show InkRead;
import '../l10n/language.dart';

/// What opening a note file came to.
class ImportResult {
  final String noteId;
  final String title;
  final List<String> warnings;

  const ImportResult(this.noteId, this.title, this.warnings);
}

/// Notes as `.notation` files ([noteFileExtension]): making one from a note (by hand, or by the
/// automation "Save the note as a file") and a note from one.
class NoteFileService {
  final NoteRepository _notes;
  final Future<Directory> Function() _support;

  /// The sounds kept with notes: written into a note's file and read from one; null: notes have none.
  AudioRepository? audio;

  /// The folder the app keeps its own files in (pictures, PDFs).
  Future<Directory> supportDirectory() => _support();

  NoteFileService(this._notes, {Future<Directory> Function()? supportDirectory, this.audio, this.history})
      : _support = supportDirectory ?? getApplicationSupportDirectory;

  // ---- one note

  static String _truncateUtf16Safe(String s, int maxUnits) {
    if (s.length <= maxUnits) return s;
    var end = maxUnits;
    if (end > 0) {
      final code = s.codeUnitAt(end - 1);
      if (code >= 0xD800 && code <= 0xDBFF) end--;
    }
    return s.substring(0, end);
  }

  static final _windowsReserved = RegExp(r'^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(\..*)?$', caseSensitive: false);

  static String _safePdfFileName(String? raw) {
    final cleaned = (raw ?? 'document.pdf').replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
    final safe = cleaned.isEmpty ? 'document.pdf' : cleaned;
    return _truncateUtf16Safe(safe, 120);
  }

  /// A file name for a note: its title, and the start of its id so that two notes with one title
  /// have two files.
  static String fileNameFor(String title, String id) {
    final cleaned = title
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
        .trim()
        .replaceAll(RegExp(r'^\.+'), '')
        .replaceAll(RegExp(r'[. ]+$'), '');
    var base = cleaned.isEmpty ? 'Untitled' : _truncateUtf16Safe(cleaned, 80).replaceAll(RegExp(r'[. ]+$'), '');
    if (base.isEmpty) base = 'Untitled';
    if (_windowsReserved.hasMatch(base)) base = '_$base';
    final short = id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    return '$base (${short.length > 8 ? short.substring(short.length - 8) : short}).$noteFileExtension';
  }

  /// The pictures of the written document that the app keeps, as the text names them (`image:<file name>`).
  static Set<String> documentImageTargets(String text) => {for (final m in RegExp(r'!\[[^\]\n]*\]\((image:[^)\s]+)\)').allMatches(text)) m.group(1)!};

  static String _extensionOf(String path, [String fallback = 'png']) {
    final e = p.extension(path).replaceFirst('.', '').toLowerCase();
    return e.isEmpty || e.length > 5 ? fallback : e;
  }

  Future<Uint8List?> _read(String? path, [Map<Uint8List, String>? lazy]) async {
    if (path == null) return null;
    try {
      if (lazy != null) {
        // (streaming: the file is read when it is written into the archive; what stands for it until then is an empty list, found by identity)
        if (!await File(path).exists()) return null;
        final stand = Uint8List(0);
        lazy[stand] = path;
        return stand;
      }
      return await File(path).readAsBytes();
    } on FileSystemException {
      return null; // gone: the file is made without it
    }
  }

  /// Whether the note is locked and not open now (what is in it cannot be written out).
  Future<bool> isLocked(String noteId) async => !await _notes.locks.isReadable(noteId);

  /// Records that note [noteId], made from a file the person was given or opened, is not all their own writing.
  Future<void> markSource(String noteId, TextSource source) => markTextSource(_notes, noteId, source);

  /// The note file of [noteId] as bytes; null if there is no such note. With [recordings] false the lecture recordings (not the sound of a
  /// note read aloud) are left out: that is the note file of a sync between devices that sync the recordings themselves (see `AudioSync`),
  /// which are then not sent twice. Every other note file (a share, an export, a backup) carries them.
  ///
  /// The history of the note is only in the file with [withHistory], which a person chose: it holds what was erased. A copy that is
  /// [shared] without it also leaves out what was read from strokes that are gone and what the AI made of an earlier text.
  Future<Uint8List?> exportBytes(String noteId, {bool locked = false, bool recordings = true, Map<String, Object?> study = const {}, bool withHistory = false, bool shared = false}) async {
    final entries = await _entriesOf(noteId, locked: locked, recordings: recordings, study: study, leaveOutOld: shared && !withHistory);
    if (entries == null) return null;
    final kept = history;
    if (withHistory && kept != null) {
      await kept.writeHistory(noteId, (name, bytes) async => entries.add((name, bytes, name.endsWith('.json'))), <String>{}, as: historyInFile);
    }
    // packing is the slow part: away from the screen
    return runApart(() => zipNoteFile(entries));
  }

  /// Like [exportBytes], but the archive goes to [sink] entry by entry and the PDFs, pictures and the theme image are read from their
  /// files one at a time as they are written: they are never all in memory. The entries are the same ones [exportBytes] packs (the bytes
  /// of the archive differ only in the packer's own details). Returns false if there is no such note (or it is locked and not open).
  Future<bool> exportToSink(String noteId, ZipSink sink, {bool locked = false}) async {
    final write = await prepareExport(noteId, locked: locked);
    if (write == null) return false;
    await write(sink);
    return true;
  }

  /// [exportToSink] in two steps: what the database has of the note is read now, and what is returned writes the note file, reading its
  /// PDFs and pictures as it goes. (Between the two a caller can make sure the note was not written in while it was read, before anything
  /// has gone out.) Null if there is no such note (or it is locked and not open).
  Future<Future<void> Function(ZipSink sink)?> prepareExport(String noteId, {bool locked = false}) async {
    final lazy = Map<Uint8List, String>.identity();
    final entries = await _entriesOf(noteId, locked: locked, lazy: lazy);
    if (entries == null) return null;
    return (sink) async {
      final zip = StreamingZipWriter(sink);
      for (final (name, bytes, compress) in entries) {
        final path = lazy[bytes];
        if (path == null) {
          await zip.add(name, bytes, deflate: compress);
          continue;
        }
        final Uint8List fileBytes;
        try {
          fileBytes = await File(path).readAsBytes();
        } on FileSystemException catch (e) {
          debugPrint('[note_file] skipping missing file during export ($name): $e');
          continue;
        }
        await zip.add(name, fileBytes, deflate: compress);
      }
      await zip.finish();
    };
  }

  Future<List<NoteFileEntry>?> _entriesOf(String noteId, {bool locked = false, Map<Uint8List, String>? lazy, bool recordings = true, Map<String, Object?> study = const {}, bool leaveOutOld = false}) async {
    // a locked note is not written out (until it is unlocked): there is nothing in it to write, or it is not for others
    if (!locked && !await _notes.locks.isReadable(noteId)) return null;
    final note = await _notes.loadNote(noteId);
    if (note == null) return null;
    final times = await _notes.noteTimes(noteId);
    final images = <String, Uint8List>{};
    final extensions = <String, String>{};
    for (final list in note.images.values) {
      for (final ImageItem m in list) {
        final bytes = await _read(m.path, lazy);
        if (bytes != null) {
          images[m.id] = bytes;
          extensions[m.id] = _extensionOf(m.path);
        }
      }
    }
    // the pictures in the written document, kept by the app
    final documentImages = <String, Uint8List>{};
    for (final target in documentImageTargets(note.documentText)) {
      final bytes = await _read(p.join((await _support()).path, 'images', p.basename(target.substring(6))), lazy);
      if (bytes != null) documentImages[target] = bytes;
    }
    if (leaveOutOld) {
      // (what stood for writing that is gone says what it said)
      final here = {for (final page in note.strokes.values) for (final s in page) s.id};
      note.inkLooks.removeWhere((_, look) => !look.ids.every(here.contains));
    }
    final parts = NoteFileParts(
      note,
      documentImages: documentImages,
      createdAt: times?.created,
      updatedAt: times?.edited,
      pdf: await _read(note.pdfPath, lazy),
      morePdfs: [
        for (final f in note.pdfs?.files.skip(1) ?? const <NotePdf>[]) (await _read(f.path, lazy)) ?? Uint8List(0),
      ],
      themeImage: await _read(note.themeImage, lazy),
      themeExtension: _extensionOf(note.themeImage ?? ''),
      images: images,
      imageExtensions: extensions,
      ai: leaveOutOld ? await currentAi(_notes, noteId) : await _notes.ai.of(noteId),
      ink: leaveOutOld ? await currentInk(_notes, note) : InkReadingParts(texts: await _notes.text.inkTexts(noteId), reads: await _notes.text.inkReads(noteId)),
      audio: await _audioParts(noteId, recordings),
      properties: await _notes.properties.forNote(noteId, includeRemoved: true),
      study: study,
    );
    return noteFileEntries(parts);
  }

  Future<List<AudioPart>> _audioParts(String noteId, bool recordings) async {
    final repo = audio;
    if (repo == null) return const [];
    final parts = <AudioPart>[];
    final sounds = await repo.list(noteId);
    final transcripts = await repo.transcriptsOf(noteId, sounds: sounds);
    for (final a in sounds) {
      if (!recordings && a.kind == AudioKind.recording) continue;
      final bytes = await repo.bytesOf(a);
      final recording = a.kind == AudioKind.recording;
      if (bytes != null) parts.add(AudioPart(id: a.id, kind: a.kind.name, title: a.title, bytes: bytes, durationMs: a.duration.inMilliseconds, createdAt: a.createdAt, marks: recording ? await repo.marksOfRecording(noteId, a.id) : const [], transcript: transcripts[a.id]?.forTravel()?.encode()));
    }
    return parts;
  }

  /// Writes the note file of [noteId] into [dir] under the name its title gives it, and removes
  /// the file the note was given under an earlier title (the start of the id is in every name).
  /// Returns the path, or null if there is no such note.
  Future<String?> exportInto(String noteId, String dir) async {
    final info = await _notes.noteInfo(noteId);
    if (info == null) return null;
    final name = fileNameFor(info.title, noteId);
    final path = p.join(dir, name);
    if (!await exportTo(noteId, path)) return null;
    final tail = name.substring(name.lastIndexOf(' ('));
    try {
      await for (final f in Directory(dir).list()) {
        final other = p.basename(f.path);
        if (f is File && other != name && other.endsWith(tail)) await f.delete();
      }
    } on FileSystemException {
      // the folder cannot be listed: the new file is there all the same
    }
    return path;
  }

  /// The file name for [noteId] from its current title, or null if there is no such note.
  Future<String?> fileNameForNote(String noteId) async {
    final info = await _notes.noteInfo(noteId);
    return info == null ? null : fileNameFor(info.title, noteId);
  }

  /// Writes the note file of [noteId] to [path] (all of it or nothing). Returns false if there is no such note.
  Future<bool> exportTo(String noteId, String path) async {
    final temp = File('$path.part');
    await temp.parent.create(recursive: true);
    final out = temp.openWrite();
    try {
      final ok = await exportToSink(noteId, FileZipSink(out));
      await out.flush();
      await out.close();
      if (!ok) {
        await temp.delete();
        return false;
      }
      await temp.rename(path);
      return true;
    } catch (_) {
      try {
        await out.close();
        if (await temp.exists()) await temp.delete();
      } catch (_) {}
      rethrow;
    }
  }


  // ---- opening a file

  /// Makes a new note from a note file (the file stays as it is). The note is put in [folderId]; [id] is its id, a new one if not given.
  ///
  /// With [deliberate] (the default: a person opens a file) the recordings in the file count as put in on purpose: one that was removed
  /// here before comes back and stays (see `AudioRepository.stage`). The sync makes copies of notes with it off.
  Future<ImportResult> importBytes(Uint8List bytes, {String? folderId, String? id, bool deliberate = true}) async {
    final parsed = decodeNoteFile(bytes);
    id = await _notes.createNote(title: parsed.note.title, folderId: folderId, id: id);
    final List<String> warnings;
    try {
      warnings = await _materialise(id, parsed, deliberate: deliberate);
    } catch (_) {
      await _notes.database.delete('notes', where: 'id = ?', whereArgs: [id]);
      rethrow;
    }
    await history?.markArrived(id); // (a long history takes a while: no version is made of the note meanwhile)
    await _takeHistory(id, bytes, warnings);
    return ImportResult(id, parsed.note.title, warnings);
  }

  /// Whether giving this note away raises the question of its history: it has one that may leave the device and fits in a file, and
  /// the person works with histories.
  Future<bool> hasHistoryToOffer(String noteId) async {
    final kept = history;
    return kept != null && await kept.showsAdvanced() && await kept.mayLeaveDevice(noteId) && await kept.fitsInFile(noteId);
  }

  /// The app's history of notes, for note files that carry one (null: a history in a file is left out).
  NoteHistory? history;

  /// Takes in the history a note file carries, checked like any that comes from elsewhere.
  Future<void> _takeHistory(String noteId, Uint8List bytes, List<String> warnings) async {
    final kept = history;
    if (kept == null) return;
    final archive = decodeZipLimited(bytes);
    if (archive.find('history/$historyInFile/state.json') == null) return;
    if (!await kept.readHistory(noteId, (name) => archive.find(name)?.content, from: tr('Shared file'), as: historyInFile)) {
      warnings.add(tr('not all of its earlier versions could be read'));
    }
  }

  /// Puts the content of a note file into the note [noteId], which is there but empty (a locked note being opened again).
  /// The note keeps its id, its folder and its dates. The recordings in the file are not taken for put in on purpose: one that was removed
  /// here is removed again by the clean-up after a sync (see [restoreDeliberately]).
  Future<ImportResult> restoreInto(String noteId, Uint8List bytes) => _restore(noteId, bytes, deliberate: false);

  /// Like [restoreInto], for a note file a person put back on purpose (a backup restored): the recordings in it count as put in by hand, as for
  /// [importBytes].
  Future<ImportResult> restoreDeliberately(String noteId, Uint8List bytes) => _restore(noteId, bytes, deliberate: true);

  Future<ImportResult> _restore(String noteId, Uint8List bytes, {required bool deliberate}) async {
    final parsed = decodeNoteFile(bytes);
    final times = await _notes.noteTimes(noteId);
    final version = await _notes.noteHlc(noteId);
    final warnings = await _materialise(noteId, parsed, deliberate: deliberate);
    if (times != null) await _notes.setTimes(noteId, created: times.created, edited: times.edited, hlc: version);
    if (!deliberate && parsed.study.isNotEmpty) await _notes.locks.study.restore(noteId, parsed.study);
    return ImportResult(noteId, parsed.note.title, warnings);
  }

  /// Runs while a note file is being put in, once its files are written and all its rows are in the transaction, just before it commits
  /// (a test makes it fail to see that nothing of the note is half there).
  @visibleForTesting
  Future<void> Function()? beforeRestoreCommit;

  /// Writes the files of [parsed] to disk and its content into the note [id]. The files come first, under names of their own (a file
  /// that is left behind by a crash is only waste); then every row of the note is written in one transaction, so the note is either as
  /// it was or all of the new one; and only after the commit are the files of the old rows, that the new rows no longer use, deleted.
  Future<List<String>> _materialise(String id, ParsedNoteFile parsed, {required bool deliberate}) async {
    final written = <File>[];
    try {
      return await _materialiseFiles(id, parsed, written, deliberate: deliberate);
    } catch (_) {
      // nothing was committed: the files of this attempt are of no use to anyone
      for (final f in written) {
        try {
          await f.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<List<String>> _materialiseFiles(String id, ParsedNoteFile parsed, List<File> written, {required bool deliberate}) async {
    final warnings = [...parsed.warnings];
    final support = (await _support()).path;
    final note = parsed.note;
    // a copy of the note under its new id; its files are put on disk
    final stamp = DateTime.now().microsecondsSinceEpoch;
    // (the PDFs the note has here already, by checksum: a file that came again, as when only the order of pages changed, is not written again)
    final had = <String, String>{};
    final previous = await _notes.loadNote(id);
    if (previous != null) {
      for (final f in previous.pdfs?.files ?? [if (previous.pdfPath != null) NotePdf(name: '', path: previous.pdfPath!, sha256: previous.pdfSha256 ?? '', pages: 0)]) {
        if (f.sha256.isNotEmpty && File(f.path).existsSync()) had[f.sha256] = f.path;
      }
    }
    final copy = NoteData(
      id: id,
      title: note.title,
      background: note.background,
      pageFormat: note.pageFormat,
      landscape: note.landscape,
      nativePages: Set.of(note.nativePages),
      documentPage: note.documentPage,
      formValues: note.formValues,
      // (a look is never taken out of a note, only switched off: one that is here and not in a file the sync puts in was dropped by an
      // app too old to know looks, and stays)
      inkLooks: {if (!deliberate) ...?previous?.inkLooks, ...note.inkLooks},
      layers: note.layers,
      marginLeft: note.marginLeft,
      marginRight: note.marginRight,
      marginTop: note.marginTop,
      marginBottom: note.marginBottom,
      documentText: note.documentText,
      documentSpans: note.documentSpans,
      strokes: note.strokes,
      textBoxes: note.textBoxes,
      highlights: note.highlights,
    );
    if (parsed.pdf != null) {
      final ok = note.pdfSha256 == null || sha256.convert(parsed.pdf!).toString() == note.pdfSha256;
      if (ok) {
        final dir = await Directory(p.join(support, 'pdfs')).create(recursive: true);
        var path = had[sha256.convert(parsed.pdf!).toString()] ?? '';
        if (path.isEmpty) {
          path = p.join(dir.path, '${stamp}_${_safePdfFileName(note.pdfName)}');
          written.add(File(path));
          await File(path).writeAsBytes(parsed.pdf!, flush: true);
        }
        copy
          ..pdfName = note.pdfName
          ..pdfPath = path
          ..pdfSha256 = note.pdfSha256
          ..pdfPageCount = note.pdfPageCount;
        // a note with several PDFs: each is put in a file of its own, and the table is given their places
        final table = note.pdfs;
        if (table != null && parsed.morePdfs.length == table.files.length - 1) {
          final files = <NotePdf>[table.files.first.copyWith(path: path)];
          var ok2 = true;
          for (var i = 1; i < table.files.length; i++) {
            final bytes = parsed.morePdfs[i - 1];
            final name = table.files[i].name;
            if (table.files[i].sha256.isNotEmpty && sha256.convert(bytes).toString() != table.files[i].sha256) {
              ok2 = false;
              break;
            }
            var more = had[sha256.convert(bytes).toString()] ?? '';
            if (more.isEmpty) {
              more = p.join(dir.path, '${stamp}_$i ${_safePdfFileName(name.isEmpty ? 'document.pdf' : name)}');
              written.add(File(more));
              await File(more).writeAsBytes(bytes, flush: true);
            }
            files.add(table.files[i].copyWith(path: more));
          }
          if (ok2) {
            copy.pdfs = NotePdfs(files, table.layout);
          } else {
            warnings.add(tr('A PDF in the file does not match its checksum and was left out'));
            copy.pdfName = null;
            copy.pdfPath = null;
            copy.pdfSha256 = null;
            copy.pdfPageCount = null;
          }
        }
      } else {
        warnings.add(tr('The PDF in the file does not match its checksum and was left out'));
      }
    }
    // the pictures of the written document go where its text says they are
    for (final e in parsed.documentImages.entries) {
      if (!e.key.startsWith('image:')) continue;
      final dir = await Directory(p.join(support, 'images')).create(recursive: true);
      final target = File(p.join(dir.path, p.basename(e.key.substring(6))));
      // (a picture the device has under that name is never replaced by one from a file: another note may be showing it)
      final there = await target.exists();
      if (there && !ContentStore.sameBytes(await target.readAsBytes(), e.value)) {
        warnings.add(tr('A picture in the file has the name of another picture on this device and was left out'));
        continue;
      }
      if (there) continue; // (the same bytes are there already)
      written.add(target);
      await target.writeAsBytes(e.value, flush: true);
    }
    var n = 0;
    for (final e in note.images.entries) {
      final placed = <ImageItem>[];
      for (final m in e.value) {
        final image = parsed.images[m.id]!;
        final dir = await Directory(p.join(support, 'images')).create(recursive: true);
        final path = p.join(dir.path, '${stamp}_${n++}.${image.extension}');
        written.add(File(path));
        await File(path).writeAsBytes(image.bytes, flush: true);
        placed.add(ImageItem(id: m.id, path: path, position: m.position, size: m.size, author: m.author, layer: m.layer, group: m.group));
      }
      copy.images[e.key] = placed;
    }
    // the brushes the lines were drawn with: kept (not in the brush menu), so that the lines look as they were made to. Before the note
    // is saved, which tells the screens (and makes the picture of the note on the dashboard) that it is there
    if (parsed.brushes.isNotEmpty) await BrushLibrary(_notes.settings).adopt(parsed.brushes);
    if (parsed.extensionBrushes.isNotEmpty) await BrushLibrary(_notes.settings).adoptExtensionBrushes(parsed.extensionBrushes);
    // the sounds, the theme picture: their files, before any row
    final sounds = audio;
    final staged = <StagedAudio>[];
    // the marks of the recordings (the elements the note has: strokes and text boxes; a mark of one that is gone is dropped)
    final elements = {for (final l in copy.strokes.values) for (final x in l) x.id, for (final l in copy.textBoxes.values) for (final x in l) x.id};
    final marksFor = {for (final a in parsed.audio) a.id: [for (final m in a.marks) if (elements.contains(m.elementId)) m]};
    try {
      for (final a in parsed.audio) {
        if (sounds == null) break;
        try {
          staged.add(await sounds.stage(id, a.bytes,
              kind: AudioKind.values.where((k) => k.name == a.kind).firstOrNull ?? AudioKind.recording,
              title: a.title,
              duration: Duration(milliseconds: a.durationMs),
              id: a.id,
              createdAt: a.createdAt,
              deliberate: deliberate,
              keepLocal: !deliberate));
        } on ArgumentError {
          warnings.add(tr('A sound with an unusable name was left out'));
        }
      }
      String? themePath;
      if (parsed.themeImage != null) {
        final dir = await Directory(p.join(support, 'note_images')).create(recursive: true);
        themePath = p.join(dir.path, '$stamp.${parsed.themeExtension}');
        written.add(File(themePath));
        await File(themePath).writeAsBytes(parsed.themeImage!, flush: true);
      }
      // what the handwriting reader made of the strokes (the keys are the same here, so nothing is read twice); a failure here loses
      // only that
      List<InkText>? inkTexts;
      Set<String>? inkAlive;
      List<InkRead>? inkReads;
      if (!parsed.ink.isEmpty) {
        try {
          // (a note that is there already keeps the readings it has: the file's are added to them; what no longer fits its strokes is
          // dropped when the editor keeps its readings)
          final known = {for (final t in await _notes.text.inkTexts(id)) t.key};
          if (parsed.ink.texts.isNotEmpty) {
            inkTexts = parsed.ink.texts;
            inkAlive = {...known, for (final t in parsed.ink.texts) t.key};
          }
          if (parsed.ink.reads.isNotEmpty) {
            final mine = await _notes.text.inkReads(id);
            final fromFile = {for (final r in parsed.ink.reads) r.key};
            inkReads = [...mine.where((r) => !fromFile.contains(r.key)), ...parsed.ink.reads];
          }
        } catch (e) {
          warnings.add(tr('The readings of the handwriting in the file were left out'));
        }
      }
      // the files the note's rows point to now: when the new rows are in, those of them the new rows do not use are no longer wanted
      final oldFiles = await _notes.filesOf(id);
      late void Function() saved;
      var readingsLost = false;
      await _notes.inTransaction((txn, changes) async {
        saved = await _notes.saveNoteIn(txn, copy);
        changes.after(() => saved()); // (committed: the screens are told)
        for (final a in staged) {
          await sounds!.insertStaged(txn, a, forget: deliberate);
          final marks = marksFor[a.audio.id];
          if (marks != null && marks.isNotEmpty) await sounds.putFileMarks(txn, a, marks, deliberate: deliberate);
        }
        // (the sync never puts an older copy over a newer one: what was written here after it stays; a person who opens a file or restores a
        // backup gets what is in it)
        final newer = deliberate
            ? const <(String, String), int>{}
            : {for (final r in await txn.query('note_ai', columns: ['kind', 'key', 'created_at'], where: 'note_id = ?', whereArgs: [id])) (r['kind'] as String, r['key'] as String): r['created_at'] as int};
        for (final a in parsed.ai) {
          if ((newer[(a.kind, a.key)] ?? 0) > a.createdAt.millisecondsSinceEpoch) continue;
          // (a note that comes in under another id than it left with cites itself under the new one)
          final cites = [for (final c in a.cites) c.noteId == parsed.note.id ? CitedPlace(id, page: c.page, anchor: c.anchor) : c];
          await _notes.ai.put(NoteAiRow(noteId: id, kind: a.kind, key: a.key, content: a.content, sourceHash: a.sourceHash, model: a.model, createdAt: a.createdAt, cites: cites), txn);
        }
        if (inkTexts != null || inkReads != null) {
          try {
            if (inkTexts != null) await _notes.text.saveInkTextIn(txn, id, inkTexts, inkAlive!);
            if (inkReads != null) await _notes.text.saveInkReadsIn(txn, id, inkReads);
          } catch (e) {
            readingsLost = true;
          }
        }
        if (parsed.properties.isNotEmpty) await _notes.properties.mergeIn(id, parsed.properties); // (joins this transaction)
        if (themePath != null) await _notes.setNoteThemeImage(id, themePath, txn);
        await beforeRestoreCommit?.call();
      });
      if (readingsLost) warnings.add(tr('The readings of the handwriting in the file were left out'));
      // the old files that nothing points to any more are deleted
      for (final a in staged) {
        sounds!.announce(a, fromFile: true);
      }
      // what was said in the recordings (merged with what is here); a failure loses only that
      for (final a in parsed.audio) {
        final bytes = a.transcript;
        final theirs = bytes == null ? null : RecordingTranscript.decode(bytes);
        if (theirs == null || !staged.any((s) => s.audio.id == a.id)) continue;
        try {
          await sounds!.takeTranscript(id, a.id, theirs);
        } catch (e) {
          debugPrint('a transcript of a note file was not kept: $e');
        }
      }
      if (inkTexts != null) _notes.text.indexVersion++;
      for (final path in oldFiles) {
        try {
          if (written.any((f) => f.path == path) || await _notes.fileInUse(path)) continue;
          final file = File(path);
          if (await file.exists()) await file.delete();
        } catch (_) {
          // (a file that cannot be deleted is waste, nothing more)
        }
      }
    } catch (_) {
      // the sound files that were not there before are of this attempt too
      for (final a in staged) {
        if (!a.existed) written.add(a.file);
      }
      rethrow;
    }
    return warnings;
  }

  Future<ImportResult> importFile(String path, {String? folderId}) async =>
      importBytes(await File(path).readAsBytes(), folderId: folderId);

}
