import 'dart:convert';
import 'dart:ui';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';

import '../collab/note_delta.dart';
import '../collab/replica.dart';
import '../collab/text_diff.dart';
import '../data/note_file.dart';
import '../data/safe_zip.dart';
import '../models/canvas_models.dart';
import '../properties/note_property.dart';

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

    final db = NoteDelta.digests(b.note), dl = NoteDelta.digests(l.note), dt = NoteDelta.digests(t.note);
    final eb = Replica.elementsOf(b.note), el = Replica.elementsOf(l.note), et = Replica.elementsOf(t.note);
    final fromOther = <String>{}; // the elements that are taken from [other] as they are
    final merged = <CollabOp>[]; // the boxes (and the document) put together from both
    var conflicts = 0;
    for (final key in {...db.keys, ...dl.keys, ...dt.keys}) {
      final bd = db[key], ld = dl[key], td = dt[key];
      if (ld == td) continue;
      // (a look is never deleted, only switched off: one that is missing on a side was left out by a version of the app that does not
      // know looks, and is kept)
      if (key.startsWith(Replica.keyOf(ElementKind.look, '')) && (ld == null || td == null)) {
        if ((ld == null ? t : l) == other) fromOther.add(key);
        continue;
      }
      final localChanged = ld != bd, theirsChanged = td != bd;
      if (!localChanged || !theirsChanged) {
        // changed on one side only: that one's change is the result
        final change = localChanged ? 'local' : 'theirs';
        if ((change == 'local') != onLocal) fromOther.add(key);
        continue;
      }
      // changed on both, differently
      final op = _putTogether(key, eb[key]?.data, el[key]?.data, et[key]?.data, el[key]?.kind ?? et[key]?.kind, el[key]?.id ?? et[key]?.id);
      if (op != null) {
        trace?.call('put together $key: base ${eb[key]?.data}, local ${el[key]?.data}, theirs ${et[key]?.data} -> ${op.data}');
        merged.add(op);
        continue;
      }
      conflicts++;
      trace?.call('conflict on $key: base ${eb[key]?.data}, local ${el[key]?.data}, theirs ${et[key]?.data}');
      // the newer (theirs) wins
      if (onLocal) fromOther.add(key);
    }

    final extra = <String, ({Uint8List bytes, String extension})>{};
    final startDigests = onLocal ? dl : dt;
    final pictures = _bytesByPath(other);
    final ops = [
      for (final op in NoteDelta.changesSince(other.note, startDigests, readImage: (path) => pictures[path]))
        if (fromOther.contains(Replica.keyOf(op.kind, op.id))) op,
      ...merged,
    ];
    trace?.call('merge: onLocal $onLocal, from other ${fromOther.toList()}, put together ${[for (final o in merged) o.id]}, conflicts $conflicts');
    // the properties go key by key, the newer version of each wins (what both devices set for the same key is not a conflict)
    final properties = mergeProperties(onLocal ? l.properties : t.properties, onLocal ? t.properties : l.properties);
    final propertiesChanged = !_sameProperties(properties, start.properties);
    // what the AI made goes one by one, the newer of each wins
    final ai = {for (final r in start.ai) (r.kind, r.key): r};
    var aiChanged = false;
    for (final r in other.ai) {
      final there = ai[(r.kind, r.key)];
      if (there != null ? !r.createdAt.isAfter(there.createdAt) : !(onLocal || r.userMade)) continue;
      ai[(r.kind, r.key)] = r;
      aiChanged = true;
    }
    if (ops.isEmpty && !propertiesChanged && !aiChanged) return NoteMergeResult(onLocal ? local : theirs, conflicts, isTheirs: !onLocal);
    final raw = Replica('merge');
    for (final op in ops) {
      raw.apply(start.note, op,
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
      ink: start.ink,
      audio: start.audio,
      properties: properties,
    );
    return NoteMergeResult(runEncode(parts), conflicts);
  }

  static bool _sameProperties(List<NoteProperty> a, List<NoteProperty> b) {
    if (a.length != b.length) return false;
    final byKey = {for (final p in b) p.key: p};
    return a.every((p) => byKey[p.key] == p);
  }

  @visibleForTesting
  static Uint8List runEncode(NoteFileParts parts) => encodeNoteFile(parts);

  // ---- boxes and the document

  /// The text box [key] put together from what it was ([base]) and what each device made of it, or null when that cannot be done (one
  /// device removed it, or both changed the same part of it in different ways).
  static CollabOp? _putTogether(String key, Map<String, Object?>? base, Map<String, Object?>? local, Map<String, Object?>? theirs, ElementKind? kind, String? id) {
    // (how handwriting is shown: of two choices the later one wins, and there is nothing to keep a copy for: the strokes are not of it)
    if (kind == ElementKind.look && local != null && theirs != null && id != null) {
      final at = (local['at'] as num? ?? 0).compareTo(theirs['at'] as num? ?? 0);
      return CollabOp(ElementKind.look, id, const Version(1, 'merge'), data: at > 0 ? local : theirs);
    }
    if (base == null || local == null || theirs == null || kind == null || id == null) return null;
    // (the written document is not put together by its text: it holds the whole of a person's writing in one piece, and two devices that
    // changed it separately keep both versions; it merges by characters in a live session only)
    if (kind != ElementKind.box) return null;
    final out = <String, Object?>{...theirs};
    // every part but the text is changed by one device only, or the same on both
    for (final field in {...base.keys, ...local.keys, ...theirs.keys}) {
      if (field == 'text' || field == 'spans') continue;
      final bv = jsonEncode(base[field]), lv = jsonEncode(local[field]), tv = jsonEncode(theirs[field]);
      if (lv == tv || lv == bv) continue; // (theirs is in already)
      if (tv == bv) {
        if (local.containsKey(field)) {
          out[field] = local[field];
        } else {
          out.remove(field);
        }
        continue;
      }
      return null;
    }
    final text = _text(base['text'] as String? ?? '', local['text'] as String? ?? '', theirs['text'] as String? ?? '', base['spans'], local['spans'], theirs['spans']);
    if (text == null) return null;
    out['text'] = text.text;
    out['spans'] = text.spans;
    return CollabOp(kind, id, const Version(1, 'merge'), data: out);
  }

  /// The texts [a] and [b] (made from [base]) put together, with their formatting; null when the same place was changed on both sides.
  static ({String text, List<Map<String, Object?>> spans})? _text(String base, String a, String b, Object? baseSpans, Object? aSpans, Object? bSpans) {
    final ea = diffText(base, a), eb = diffText(base, b);
    final edits = <TextEdit>[];
    var i = 0, j = 0;
    while (i < ea.length || j < eb.length) {
      if (j >= eb.length) {
        edits.add(ea[i++]);
      } else if (i >= ea.length) {
        edits.add(eb[j++]);
      } else {
        final x = ea[i], y = eb[j];
        if (x == y) {
          edits.add(x); // the same change on both sides
          i++;
          j++;
        } else if (x.start + x.removed <= y.start && x.start != y.start) {
          edits.add(x);
          i++;
        } else if (y.start + y.removed <= x.start && x.start != y.start) {
          edits.add(y);
          j++;
        } else {
          return null; // both changed the same place
        }
      }
    }
    var text = base;
    for (final e in edits.reversed) {
      text = text.replaceRange(e.start, e.start + e.removed, e.inserted);
    }
    // the formatting is made for the text of the side that made it: it moves with the other side's edits only while that side did not edit
    final bj = jsonEncode(baseSpans), aj = jsonEncode(aSpans), cj = jsonEncode(bSpans);
    final List<Map<String, Object?>> spans;
    if (aj == bj && cj == bj) {
      spans = _moved(baseSpans, edits);
    } else if (cj == bj && a == base) {
      spans = _moved(aSpans, eb);
    } else if (aj == bj && b == base) {
      spans = _moved(bSpans, ea);
    } else if (aj == cj && a == b) {
      spans = _moved(aSpans, const []);
    } else {
      return null; // formatted on one side and the text changed on the other, or formatted differently on both
    }
    return (text: text, spans: spans);
  }

  /// The spans [json] with their places moved as the [edits] (in the text they were made for) move the text.
  static List<Map<String, Object?>> _moved(Object? json, List<TextEdit> edits) {
    int at(int p) {
      var shift = 0;
      for (final e in edits) {
        if (p <= e.start) break;
        if (p >= e.start + e.removed) {
          shift += e.inserted.length - e.removed;
        } else {
          return e.start + shift + e.inserted.length;
        }
      }
      return p + shift;
    }

    // (what the assistant made does not grow at its start: what was put right before it is the person's)
    int startOf(Map<Object?, Object?> m) {
      final s = (m['s'] as num).toInt();
      return at(s) + (m['t'] != 'origin' ? 0 : edits.where((e) => e.removed == 0 && e.start == s).fold(0, (n, e) => n + e.inserted.length));
    }

    return [
      for (final m in (json is List ? json : const []).whereType<Map>())
        if (startOf(m) < at((m['e'] as num).toInt())) {...m.cast<String, Object?>(), 's': startOf(m), 'e': at((m['e'] as num).toInt())},
    ];
  }
}
