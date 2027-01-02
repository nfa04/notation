import 'dart:convert';
import 'dart:ui';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:notation_content/history/three_way.dart';

import 'package:notation_content/collab/note_delta.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notation_content/data/safe_zip.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/properties/note_property.dart';
import 'merge_pages.dart';

/// What came of merging a note three ways: the note file to put in, and how many things were changed on both devices in different ways (and
/// went the way of the other device's, the newer: the caller keeps what was here as a copy).
class NoteMergeResult {
  final Uint8List bytes;
  final int conflicts;

  /// The result is the other device's note as it is (nothing of what was changed here is in it): it keeps the version it has there, so
  /// that every device that keeps what was here as a copy keeps the same one.
  final bool isTheirs;
  const NoteMergeResult(this.bytes, this.conflicts, {this.isTheirs = false});
}

/// The base of a merge and the merge itself: a note that was changed on two devices since they last agreed is put together from what each
/// changed, by the elements it is made of (strokes, boxes, pictures, highlights and the note's own settings, as `NoteDelta` and `Replica`
/// name them), instead of one device's note replacing the other's.
///
/// What the two last agreed on is kept as a **base**: the note file as it was, without what is big and does not change when the person writes
/// (the PDF and the sounds are left out, and a picture is only a mark that there is one), and a line that says what was left out (a name, a
/// size and a checksum each), so that a change to those is seen. It is the note file of a [SyncLibrary] mark's agreement, stored once under the
/// SHA-256 of its bytes (table `sync_bases`) for every device that agreed on it.
class NoteMerge {
  NoteMerge._();

  /// The entry of a base that says what was left out of it.
  static const restEntry = 'sync-rest.txt';

  /// Where a merge says what it did (a test listens).
  @visibleForTesting
  static void Function(String message)? trace;

  /// Pages are aligned before a merge (see [alignPages]). A test sets it off to play a device that merges by the numbers alone.
  @visibleForTesting
  static bool alignsPages = true;

  static bool _isAttachment(String name) => name == 'source.pdf' || name.startsWith('pdfs/') || name.startsWith('media/');

  /// A picture placed on a page: it stays in a base as a mark (its bytes are not needed to tell it from another).
  static bool _isPicture(String name) => name.startsWith('media/') && !name.startsWith('media/audio/') && !name.startsWith('media/theme.') && !name.startsWith('media/document-');

  /// What a note file has that is not the elements: the PDFs, the sounds and the banner, by name, size and checksum (what the directory of the
  /// zip says, nothing is unpacked).
  static String _restOf(Archive x) {
    final lines = [
      for (final f in x.files)
        if (f.isFile && _isAttachment(f.name) && !_isPicture(f.name)) '${f.name}:${f.size}:${f.crc32 ?? ''}',
    ]..sort();
    return lines.join('\n');
  }

  /// The base of the note file [bytes] (null: it is not a note file).
  static Uint8List? slim(Uint8List bytes) {
    try {
      final x = decodeZipLimited(bytes);
      final entries = <NoteFileEntry>[];
      for (final f in x.files) {
        if (!f.isFile) continue;
        if (!_isAttachment(f.name)) {
          entries.add((f.name, f.content, true));
        } else if (_isPicture(f.name)) {
          entries.add((f.name, Uint8List.fromList(const [0]), false));
        }
      }
      entries.add((restEntry, Uint8List.fromList(utf8.encode(_restOf(x))), true));
      // (made by hand, with no time in it: the same note gives the same bytes, so that its base is stored once)
      final out = Archive();
      for (final (name, content, compress) in entries) {
        final f = ArchiveFile.bytes(name, content)..lastModTime = 0;
        if (!compress) f.compression = CompressionType.none;
        out.add(f);
      }
      return Uint8List.fromList(ZipEncoder().encodeBytes(out));
    } catch (_) {
      return null;
    }
  }

  static String? _restOfFile(Uint8List bytes, {required bool isBase}) {
    try {
      final x = decodeZipLimited(bytes);
      if (!isBase) return _restOf(x);
      final f = x.files.where((f) => f.isFile && f.name == restEntry).firstOrNull;
      return f == null ? null : utf8.decode(f.content);
    } catch (_) {
      return null;
    }
  }

  static Map<String, Uint8List> _bytesByPath(ParsedNoteFile f) => {
        for (final list in f.note.images.values)
          for (final m in list)
            if (f.images[m.id] case final picture?) m.path: picture.bytes,
      };

  /// [local] (what is here) and [theirs] (what came) merged, given the [base] they both grew from; all three note files. [theirs] is the
  /// newer: what both devices changed in different ways takes its side. Null when a merge is not possible (the PDF or the sounds were changed
  /// on both sides, or a file cannot be read): the caller does what it did before there were merges.
  static NoteMergeResult? merge({required Uint8List base, required Uint8List local, required Uint8List theirs}) {
    final restBase = _restOfFile(base, isBase: true), restLocal = _restOfFile(local, isBase: false), restTheirs = _restOfFile(theirs, isBase: false);
    if (restBase == null || restLocal == null || restTheirs == null) return null;
    final ParsedNoteFile b, l, t;
    try {
      b = decodeNoteFile(base);
      l = decodeNoteFile(local);
      t = decodeNoteFile(theirs);
    } catch (_) {
      return null;
    }
    // the side that is built on: the other's changes are put into it. Normally the newer note; the one that changed what is not elements
    // (the PDF, the sounds) when only it did
    final localRest = restLocal != restBase, theirsRest = restTheirs != restBase;
    if (localRest && theirsRest && restLocal != restTheirs) return null;
    final onLocal = localRest && !theirsRest;
    final start = onLocal ? l : t, other = onLocal ? t : l;

    // pages that one side put in, took out or moved: all three are brought to the numbers of the merged note first
    final asCame = NoteDelta.digests(start.note);
    final pages = alignsPages ? alignPages(b.note, l.note, t.note) : null;
    final startPage = pages == null ? null : (onLocal ? pages.local : pages.theirs);
    final otherPage = pages == null ? null : (onLocal ? pages.theirs : pages.local);
    final renumbered = pages != null && !mapEquals(asCame, NoteDelta.digests(start.note));

    // The elements are put together as a merge of two branches of the history does it (see [threeWay]), onto [start]; what both changed in
    // different ways goes the way of [theirs].
    // (a look is never deleted, only switched off: one that is missing on a side was left out by a version of the app that does not
    // know looks, and is kept)
    var added = false;
    for (final look in other.note.inkLooks.entries) {
      if (start.note.inkLooks.containsKey(look.key)) continue;
      start.note.inkLooks[look.key] = look.value;
      added = true;
    }
    for (final look in start.note.inkLooks.entries) {
      other.note.inkLooks.putIfAbsent(look.key, () => look.value);
    }
    final pictures = _bytesByPath(other);
    final together = threeWay(b.note, start.note, other.note, numbered: true, otherwise: onLocal ? MergeSide.theirs : MergeSide.ours, readImage: (path) => pictures[path]);
    final ops = together.ops;
    final conflicts = together.changes.where((c) => c.conflict).length;
    trace?.call('merge: onLocal $onLocal, changed ${[for (final o in ops) o.id]}, on both ${[for (final c in together.changes) if (c.conflict) c.key]}');
    final extra = <String, ({Uint8List bytes, String extension})>{};
    // the properties go key by key, the newer version of each wins (what both devices set for the same key is not a conflict)
    final properties = mergeProperties(onLocal ? l.properties : t.properties, onLocal ? t.properties : l.properties);
    final propertiesChanged = !_sameProperties(properties, start.properties);
    // what the AI made goes one by one, the newer of each wins; items added on either side are kept symmetrically
    final startAi = startPage == null ? start.ai : aiOnPages(start.ai, start.note.id, startPage);
    final otherAi = otherPage == null ? other.ai : aiOnPages(other.ai, start.note.id, otherPage);
    final ai = {for (final r in startAi) (r.kind, r.key): r};
    final baseAi = {for (final r in b.ai) (r.kind, r.key): r};
    final otherAiKeys = {for (final r in otherAi) (r.kind, r.key)};
    var aiChanged = false;
    for (final r in otherAi) {
      final key = (r.kind, r.key);
      final there = ai[key];
      if (there != null) {
        if (!r.createdAt.isAfter(there.createdAt)) continue;
      } else {
        final inBase = baseAi[key];
        if (inBase != null && !r.userMade && !r.createdAt.isAfter(inBase.createdAt)) continue;
      }
      ai[key] = r;
      aiChanged = true;
    }
    for (final key in [...ai.keys]) {
      final inStart = ai[key]!;
      final inBase = baseAi[key];
      if (inBase != null && !otherAiKeys.contains(key) && !inStart.userMade && !inStart.createdAt.isAfter(inBase.createdAt)) {
        ai.remove(key);
        aiChanged = true;
      }
    }
    final inkMerged = _mergeInk(startPage == null ? start.ink : inkOnPages(start.ink, startPage), otherPage == null ? other.ink : inkOnPages(other.ink, otherPage));
    if (!renumbered && !added && ops.isEmpty && !propertiesChanged && !aiChanged && !inkMerged.changed) return NoteMergeResult(onLocal ? local : theirs, conflicts, isTheirs: !onLocal);
    final raw = Replica('merge');
    for (final op in ops) {
      raw.apply(start.note, op,
          ownPictures: true,
          makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
          saveImage: (id, bytes, ext) {
            extra[id] = (bytes: bytes, extension: ext);
            return 'merge:$id.$ext';
          },
          onNoteField: (f, d) => Replica.applyNoteField(start.note, f, d));
    }
    final images = <String, Uint8List>{}, extensions = <String, String>{};
    for (final list in start.note.images.values) {
      for (final m in list) {
        final e = extra[m.id], there = start.images[m.id] ?? other.images[m.id];
        if (e != null) {
          images[m.id] = e.bytes;
          extensions[m.id] = e.extension;
        } else if (there != null) {
          images[m.id] = there.bytes;
          extensions[m.id] = there.extension;
        }
      }
    }
    final parts = NoteFileParts(
      start.note,
      createdAt: start.createdAt,
      updatedAt: start.updatedAt,
      pdf: start.pdf,
      morePdfs: start.morePdfs,
      themeImage: start.themeImage,
      themeExtension: start.themeExtension,
      images: images,
      imageExtensions: extensions,
      documentImages: {...other.documentImages, ...start.documentImages},
      ai: [...ai.values],
      ink: inkMerged.ink,
      audio: startPage == null ? start.audio : audioOnPages(start.audio, startPage),
      properties: properties,
    );
    return NoteMergeResult(runEncode(parts), conflicts);
  }

  static ({InkReadingParts ink, bool changed}) _mergeInk(InkReadingParts start, InkReadingParts other) {
    final texts = {for (final t in start.texts) t.key: t};
    final reads = {for (final r in start.reads) r.key: r};
    var changed = false;
    for (final t in other.texts) {
      final have = texts[t.key];
      if (have == null) {
        texts[t.key] = t;
        changed = true;
      } else if (t.corrected && (!have.corrected || t.correctedAt > have.correctedAt)) {
        texts[t.key] = t;
        changed = true;
      }
    }
    for (final r in other.reads) {
      if (!reads.containsKey(r.key)) {
        reads[r.key] = r;
        changed = true;
      }
    }
    return (
      ink: changed ? InkReadingParts(texts: [...texts.values], reads: [...reads.values]) : start,
      changed: changed,
    );
  }

  static bool _sameProperties(List<NoteProperty> a, List<NoteProperty> b) {
    if (a.length != b.length) return false;
    final byKey = {for (final p in b) p.key: p};
    return a.every((p) => byKey[p.key] == p);
  }

  @visibleForTesting
  static Uint8List runEncode(NoteFileParts parts) => encodeNoteFile(parts);
}
