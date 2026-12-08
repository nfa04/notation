import 'dart:convert';
import 'dart:typed_data';

import '../data/safe_zip.dart';
import '../data/settings_repository.dart';

/// Taking in changes made in the cloud folder outside the app (a file dropped in, renamed, edited or deleted in the Nextcloud web page).
///
/// The switch is the setting [kTakeOutsideChanges] ('1' on, '0' or missing off). It is a profile-wide setting (it is in the list of
/// settings that travel between the devices, `syncedSetting`), like 'sync_cloud_mode': if one device took outside changes in and another
/// did not, the second would overwrite what the first had just taken in, so all the devices of the profile behave the same.
const kTakeOutsideChanges = 'sync_cloud_outside';

Future<bool> takesOutsideChanges(SettingsRepository settings) async => await settings.get(kTakeOutsideChanges) == '1';

Future<void> setTakesOutsideChanges(SettingsRepository settings, bool on) => settings.set(kTakeOutsideChanges, on ? '1' : '0');

/// The folder the sync keeps its own files in; nothing below it is a note of the person's.
const bookkeepingFolder = '.notation-sync';

/// The file endings of a note file, without the dot: the readable tree uses `notation`; `uninote` is the older name and is read too.
/// (Compared without case.)
const outsideNoteExtensions = ['notation', 'uninote'];

bool isNoteFilePath(String path) {
  final p = path.toLowerCase();
  if (p == bookkeepingFolder || p.startsWith('$bookkeepingFolder/')) return false;
  return !p.endsWith('/') && outsideNoteExtensions.any((e) => p.endsWith('.$e'));
}

/// The id of the note inside the bytes of a note file (`manifest.json`, `note.id`), or null when the bytes are not a note file (also a file
/// that is cut off because it is still being uploaded). Only the manifest is unpacked.
String? noteIdOfFileBytes(Uint8List bytes) {
  try {
    final archive = decodeZipLimited(bytes);
    final manifest = archive.find('manifest.json');
    if (manifest == null) return null;
    final m = jsonDecode(utf8.decode(manifest.content));
    if (m is! Map || m['format'] != 'uninote') return null;
    final note = m['note'];
    final id = note is Map ? note['id'] : null;
    return id is String && id.isNotEmpty ? id : null;
  } catch (_) {
    return null;
  }
}

/// What the manifests of all the devices say about one note.
class NoteClaim {
  /// Where the newest claim says the file is (relative to the folder's root).
  final String path;

  /// The hashes of the bytes the devices wrote for it: the newest claim's and the ones of other devices' claims that are still current or
  /// recent. A file that matches any of them is something a device of the profile wrote, never an outside edit (a device may have
  /// overwritten the file before its manifest reached us).
  final Set<String> hashes;

  /// Other places a device of the profile recently put the note at (a move that the manifest we have does not show yet).
  final Set<String> otherPaths;

  const NoteClaim(this.path, this.hashes, {this.otherPaths = const {}});
}

/// What the last scan found for one file: so that a file whose etag has not changed is not fetched and read again.
class SeenFile {
  final String? etag;
  final String hash;
  final String? noteId;

  const SeenFile({required this.etag, required this.hash, required this.noteId});
}

sealed class OutsideChange {
  const OutsideChange();
}

/// A note file that no manifest knows, or whose id the manifests do not know. [noteId] is the id inside the file (the caller decides: a note
/// with that id here is taken in as an edit, otherwise it is imported as a new note). When [copyOf] is set another file in the tree has the
/// same id and is the note itself (it is where the manifest says, or it is the first of them): import this one as a copy with a new id.
class NewFile extends OutsideChange {
  final String path;
  final String noteId;
  final String? copyOf;

  const NewFile(this.path, this.noteId, {this.copyOf});

  @override
  bool operator ==(Object other) => other is NewFile && other.path == path && other.noteId == noteId && other.copyOf == copyOf;

  @override
  int get hashCode => Object.hash(path, noteId, copyOf);

  @override
  String toString() => 'NewFile($path, $noteId${copyOf == null ? '' : ', copy of $copyOf'})';
}

/// A known note whose file has bytes no device wrote.
class Edited extends OutsideChange {
  final String noteId;
  final String path;

  const Edited(this.noteId, this.path);

  @override
  bool operator ==(Object other) => other is Edited && other.noteId == noteId && other.path == path;

  @override
  int get hashCode => Object.hash(noteId, path);

  @override
  String toString() => 'Edited($noteId, $path)';
}

/// A known note that is not at its claimed path but at another one (a rename or a move). A moved file that was also edited gives [Moved]
/// and [Edited] (at the new path).
class Moved extends OutsideChange {
  final String noteId;
  final String from;
  final String to;

  const Moved(this.noteId, this.from, this.to);

  @override
  bool operator ==(Object other) => other is Moved && other.noteId == noteId && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(noteId, from, to);

  @override
  String toString() => 'Moved($noteId, $from -> $to)';
}

/// A known note whose file is gone from its place and is nowhere else: deleted outside. The caller treats it as a deletion that goes through
/// the confirmation of many deletions at once (`confirmBulkDelete`).
class Missing extends OutsideChange {
  final String noteId;
  final String path;

  const Missing(this.noteId, this.path);

  @override
  bool operator ==(Object other) => other is Missing && other.noteId == noteId && other.path == path;

  @override
  int get hashCode => Object.hash(noteId, path);

  @override
  String toString() => 'Missing($noteId, $path)';
}

/// The result of one scan: the [changes] and what to hand back next time as `previous` ([seen]; a file that could not be read is not in it, so
/// it is looked at again).
class OutsideScan {
  final List<OutsideChange> changes;
  final Map<String, SeenFile> seen;

  /// Note files that could not be read this time (cut off, not a note): left alone and looked at again at the next scan.
  final List<String> unreadable;

  const OutsideScan(this.changes, this.seen, this.unreadable);
}

String _key(String path) => path.toLowerCase();

/// Finds what was changed in the folder outside the app.
///
/// [tree] is every file of the folder as the caller listed it: path relative to the root -> its etag (or a size/modified stamp; null when the
/// provider gives none). Files that are not note files and everything below `.notation-sync/` are left out here. [claims] is, per note id,
/// what the manifests of the devices say (only notes that exist: a deleted note has no claim). [previous] is the [OutsideScan.seen] of the
/// last scan.
///
/// Nothing is fetched for a file that has the etag it had last time. For any other file [hashOf] (the sha256 of its bytes) and [noteIdOf]
/// (see [noteIdOfFileBytes]) are asked, each at most once per file; either may return null for a file that cannot be read now (it is then
/// left out and named in [OutsideScan.unreadable], and a note that claims its place is not called missing).
///
/// Paths are compared without case, so a name that only changed its case (some providers do that) is the same place. A claimed note that
/// is in no file of the tree is [Missing]; the caller must not use that when the listing of the folder failed or came back empty by mistake.
Future<OutsideScan> detectOutsideChanges({
  required Map<String, String?> tree,
  required Map<String, NoteClaim> claims,
  required Future<String?> Function(String path) hashOf,
  required Future<String?> Function(String path) noteIdOf,
  Map<String, SeenFile> previous = const {},
}) async {
  final candidates = [for (final p in tree.keys) if (isNoteFilePath(p)) p]..sort();
  final previousByKey = {for (final e in previous.entries) _key(e.key): e.value};
  final seen = <String, SeenFile>{};
  final unreadable = <String>[];

  final info = <String, SeenFile>{};
  for (final path in candidates) {
    final etag = tree[path];
    final before = previousByKey[_key(path)];
    SeenFile? found;
    if (before != null && etag != null && before.etag == etag) {
      found = before; // (the same file as last time: nothing to fetch)
    } else {
      final hash = await hashOf(path);
      final id = hash == null ? null : await noteIdOf(path);
      if (hash != null && id != null) found = SeenFile(etag: etag, hash: hash, noteId: id);
    }
    if (found == null) {
      unreadable.add(path);
    } else {
      info[path] = found;
      seen[path] = found;
    }
  }
  final unreadableKeys = {for (final p in unreadable) _key(p)};

  final filesOfId = <String, List<String>>{};
  for (final p in candidates) {
    final i = info[p];
    if (i != null) (filesOfId[i.noteId!] ??= []).add(p);
  }

  final changes = <OutsideChange>[];
  final handled = <String>{};

  for (final id in claims.keys.toList()..sort()) {
    final claim = claims[id]!;
    final files = [for (final p in filesOfId[id] ?? const <String>[]) if (!handled.contains(p)) p];
    final claimedKey = _key(claim.path);
    final tolerated = {for (final p in claim.otherPaths) _key(p)};

    // the note is the file at its claimed place, or else one at a place a device recently put it at (a move not in the manifests yet)
    String? note;
    for (final p in files) {
      if (_key(p) == claimedKey) note = p;
    }
    if (note == null) {
      for (final p in files) {
        if (tolerated.contains(_key(p))) {
          note = p;
          break;
        }
      }
    }
    if (note != null) {
      handled.add(note);
      if (!claim.hashes.contains(info[note]!.hash)) changes.add(Edited(id, note));
      for (final p in files) {
        if (p == note) continue;
        handled.add(p);
        // a leftover at a place a device recently used, with bytes a device wrote, is no change; any other file of the id is a copy
        if (tolerated.contains(_key(p)) && claim.hashes.contains(info[p]!.hash)) continue;
        changes.add(NewFile(p, id, copyOf: note));
      }
      continue;
    }
    if (files.isEmpty) {
      // (a file at the place that could not be read is the note being uploaded, not a note that is gone)
      final waiting = unreadableKeys.contains(claimedKey) || claim.otherPaths.any((p) => unreadableKeys.contains(_key(p)));
      if (!waiting) changes.add(Missing(id, claim.path));
      continue;
    }
    // elsewhere: the file with bytes a device wrote is the note itself, otherwise the first by path
    files.sort((a, b) {
      final ma = claim.hashes.contains(info[a]!.hash) ? 0 : 1;
      final mb = claim.hashes.contains(info[b]!.hash) ? 0 : 1;
      return ma != mb ? ma - mb : a.compareTo(b);
    });
    final to = files.first;
    handled.addAll(files);
    changes.add(Moved(id, claim.path, to));
    if (!claim.hashes.contains(info[to]!.hash)) changes.add(Edited(id, to));
    for (final p in files.skip(1)) {
      changes.add(NewFile(p, id, copyOf: to));
    }
  }

  // what is left: files of notes no manifest knows
  final firstOfId = <String, String>{};
  for (final p in candidates) {
    final i = info[p];
    if (i == null || handled.contains(p) || claims.containsKey(i.noteId)) continue;
    changes.add(NewFile(p, i.noteId!, copyOf: firstOfId[i.noteId]));
    firstOfId.putIfAbsent(i.noteId!, () => p);
  }

  return OutsideScan(changes, seen, unreadable);
}
