import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../collab/secure_box.dart';
import '../data/safe_zip.dart';
import '../data/settings_repository.dart';
import '../devicesync/sync_devices.dart';
import '../devicesync/sync_library.dart';
import '../history/note_history.dart';
import 'cloud_folder.dart';
import 'folder_sync.dart';

/// The histories of notes in the folder the person's own devices sync through, run after [FolderSync] has brought the notes over.
///
/// Everything here is sealed with the key of the profile, also where the notes themselves lie readable, as it holds what was erased.
/// Each device writes, in its own directory, an index (`history`: which notes, and which shared files each needs) and one file per note
/// saying what it holds (`h/<name>`). Versions and the pictures they show are shared, once each, under `_history/`. The files are
/// written before what names them. A file no index names any more goes after [orphanGrace]; those of a note that was locked go at once.
/// A locked note has no history here.
class CloudHistory {
  final CloudFolder folder;
  final NoteHistory history;
  final SyncLibrary library;
  final DeviceBook book;
  final SettingsRepository settings;
  final String deviceId;

  /// The key of the profile.
  final Uint8List key;

  /// Which folder this is, so that what is remembered of one is not believed of another.
  final String place;

  final Duration orphanGrace;
  final DateTime Function() clock;

  /// The most that is sent, and the most that is fetched, in one run; the rest follows in the next.
  final int mostBytes;

  CloudHistory({
    required this.folder,
    required this.history,
    required this.library,
    required this.book,
    required this.settings,
    required this.deviceId,
    required this.key,
    this.place = '',
    this.orphanGrace = const Duration(days: 7),
    DateTime Function()? clock,
    this.mostBytes = 200 << 20,
    this.stop,
  }) : clock = clock ?? DateTime.now;

  /// Asked between files: whether to leave the rest for later (the notes' own sync, or a person, is waiting).
  final bool Function()? stop;

  /// Whether the last run was cut off by [stop] or [mostBytes], so that another one soon would get further.
  bool stopped = false;

  bool _enough(int bytes) {
    if (bytes < mostBytes && !(stop?.call() ?? false)) return false;
    stopped = true;
    complete = false;
    return true;
  }

  static const _shared = '${FolderSync.syncDir}/_history';
  static const _kState = 'cloud_history';

  /// Whether the last [run] left nothing for later.
  bool complete = true;

  String _dirOfDevice(String id) => '${FolderSync.syncDir}/${FolderSync.directory(key, id, true)}';
  String _indexOf(String id) => '${_dirOfDevice(id)}/history';
  String _noteFileOf(String id, String noteId) => '${_dirOfDevice(id)}/h/${_name('n:$noteId')}';
  String _name(String of) => Hmac(sha256, key).convert(utf8.encode('history:$of')).toString().substring(0, 32);
  String _commitFile(String commit) => 'p/${_name('c:$commit')}';
  String _blobFile(String sum) => 'b/${_name('b:$sum')}';

  static List<int> _placeOf(String path) => utf8.encode('notation-cloud-history-v1|$path');
  Future<void> _write(String path, Uint8List bytes) async => folder.write(path, await sealApart(key, bytes, aad: _placeOf(path)));

  /// The content of the file at [path]; null when there is none. Throws if it is not sealed by a device of the profile.
  Future<Uint8List?> _read(String path) async {
    final raw = await folder.read(path);
    return raw == null ? null : openApart(key, raw, aad: _placeOf(path));
  }

  Future<Map<String, Object?>?> _readJson(String path) async {
    final bytes = await _read(path);
    return bytes == null ? null : (jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>();
  }

  /// The notes an index names: for each the checksum of what is held of it and the shared files it needs.
  static Map<String, ({String digest, Set<String> files})> _notesOf(Map<String, Object?> index) => {
        for (final e in (index['notes'] as Map).entries)
          e.key as String: (digest: (e.value as Map)['d'] as String, files: {for (final f in (e.value as Map)['f'] as List) if (_fileName.hasMatch(f as String)) f}),
      };

  static final _fileName = RegExp(r'^[pb]/[0-9a-f]{32}$');

  static const _listEvery = Duration(days: 1);

  String get _place => '$place/${_name('key')}';

  Future<Map<String, Object?>> _remembered() async {
    try {
      final kept = jsonDecode(await settings.get(_kState) ?? '') as Map;
      if (kept['place'] == _place) return kept.cast<String, Object?>();
    } catch (_) {}
    return {};
  }

  Future<void> _remember(Map<String, Object?> memory) => settings.set(_kState, jsonEncode({...memory, 'place': _place}));

  static Map<String, int> _orphansOf(Map<String, Object?> memory) => {for (final e in ((memory['orphans'] as Map?) ?? const {}).entries) e.key as String: e.value as int};
  static Map<String, Map<String, Object?>> _takenOf(Map<String, Object?> memory) =>
      {for (final e in ((memory['taken'] as Map?) ?? const {}).entries) e.key as String: (e.value as Map).cast<String, Object?>()};

  Future<void> run({Set<String> unchanged = const {}}) async {
    complete = true;
    stopped = false;
    final memory = await _remembered();
    final orphans = _orphansOf(memory);
    final taken = _takenOf(memory);
    final peers = [for (final d in book.active) if (d.id != deviceId) d];
    final now = clock().millisecondsSinceEpoch;
    final due = orphans.values.any((since) => now - since >= orphanGrace.inMilliseconds);
    final old = now - (memory['listed'] as int? ?? 0) >= _listEvery.inMilliseconds;
    if (memory['signature'] == await history.historySignature() && !due && !old && peers.every((d) => unchanged.contains(d.id))) return;
    // (said first, so that a run that ends in an error is done again)
    final cutShort = memory['uploading'] == true;
    await _remember({...memory, 'signature': null});

    final indexes = <String, Map<String, ({String digest, Set<String> files})>>{};
    var allRead = true;
    for (final id in [deviceId, for (final d in peers) d.id]) {
      try {
        final index = await _readJson(_indexOf(id));
        indexes[id] = index == null ? {} : _notesOf(index);
      } on CloudAccountMissing {
        rethrow;
      } catch (e) {
        debugPrint('[cloud] the history index of a device was not read: $e');
        allRead = false;
        complete = false;
      }
    }

    final digests = <String, String>{};
    for (final peer in peers) {
      final theirs = indexes[peer.id];
      if (theirs != null) await _take(peer, theirs, taken.putIfAbsent(peer.id, () => {}), digests);
    }

    // What the folder holds is taken from the indexes, and looked up now and then: after a cut upload, and when something is due.
    Set<String>? listed;
    if (old || due || cutShort) {
      listed = {
        for (final sub in const ['p', 'b'])
          for (final name in await folder.list('$_shared/$sub')) '$sub/$name',
      };
    }
    await _remember({...memory, 'signature': null, 'uploading': true, 'taken': taken});
    final published = await _publish(indexes, digests, listed, orphans);
    if (allRead) await _sweep(published, indexes, listed, orphans);

    await _remember({
      'orphans': orphans,
      'taken': taken,
      'listed': listed != null ? now : memory['listed'],
      // (only after a run that left nothing does the same state mean nothing to do)
      'signature': complete ? await history.historySignature() : null,
    });
  }

  /// Takes the history of the one note [noteId] that was just brought over, open or not: what is written in it next then
  /// follows on from what the other device had.
  Future<void> takeNote(String noteId) async {
    complete = true;
    final memory = await _remembered();
    final taken = _takenOf(memory);
    for (final peer in book.active) {
      if (peer.id == deviceId) continue;
      try {
        final index = await _readJson(_indexOf(peer.id));
        final note = index == null ? null : _notesOf(index)[noteId];
        if (note != null) await _takeOne(peer, noteId, note.digest, taken.putIfAbsent(peer.id, () => {}), 0);
      } on CloudAccountMissing {
        rethrow;
      } catch (e) {
        debugPrint('[cloud] the history of a note was not looked for: $e');
      }
    }
    await _remember({...memory, 'taken': taken, 'signature': null});
  }

  Future<void> _take(PairedDevice peer, Map<String, ({String digest, Set<String> files})> theirs, Map<String, Object?> taken, Map<String, String> digests) async {
    if (theirs.entries.every((e) => taken[e.key] == e.value.digest)) return;
    if (digests.isEmpty) digests.addAll(await history.historyDigests());
    var fetched = 0;
    for (final e in theirs.entries) {
      final noteId = e.key, digest = e.value.digest;
      // (not a note of this device, or a locked one; '' is one that is still going up)
      if (!digests.containsKey(noteId) || digest.isEmpty || taken[noteId] == digest) continue;
      if (digests[noteId] == digest) {
        taken[noteId] = digest;
        continue;
      }
      if (_enough(fetched)) return;
      if (library.busy().contains(noteId)) {
        complete = false;
        continue;
      }
      try {
        fetched = await _takeOne(peer, noteId, digest, taken, fetched);
        digests[noteId] = await history.historyDigest(noteId);
      } on CloudAccountMissing {
        rethrow;
      } catch (err) {
        debugPrint('[cloud] the history of a note was not taken: $err');
        complete = false;
      }
    }
  }

  /// One note of [peer]. Returns [fetched] with what was fetched for it added.
  Future<int> _takeOne(PairedDevice peer, String noteId, String digest, Map<String, Object?> taken, int fetched) async {
    final json = await _readJson(_noteFileOf(peer.id, noteId));
    if (json == null) {
      complete = false;
      return fetched;
    }
    final state = HistoryState.fromJson(json);
    final held = {...await history.blobsOf(noteId)};
    for (final commit in await history.wantedCommits(noteId, state)) {
      if (_enough(fetched)) return fetched;
      final pack = await _read('$_shared/${_commitFile(commit)}');
      if (pack == null) {
        complete = false; // (its device puts it back when it next looks what is there)
        return fetched;
      }
      fetched += pack.length;
      final length = ByteData.sublistView(pack, 0, 4).getUint32(0);
      final meta = (jsonDecode(utf8.decode(Uint8List.sublistView(pack, 4, 4 + length))) as Map).cast<String, Object?>();
      final zip = Uint8List.sublistView(pack, 4 + length);
      final named = decodeZipLimited(zip, maxTotalBytes: 256 << 20).find('blobs.json');
      final blobs = <String, Uint8List>{};
      if (named != null) {
        for (final sum in (jsonDecode(utf8.decode(named.content)) as Map).values.cast<String>().toSet()) {
          if (held.contains(sum)) continue;
          final bytes = await _read('$_shared/${_blobFile(sum)}');
          if (bytes == null) continue; // (it may be held for another note: taking the version says if not)
          blobs[sum] = bytes;
          fetched += bytes.length;
        }
      }
      await history.takeCommit(noteId, PackedCommit(meta, zip, blobs));
      held.addAll(blobs.keys);
    }
    final merge = library.cleanMerges[noteId];
    await history.takeRefs(noteId, state, from: peer.name, mergedAt: merge != null && merge.peer == peer.id ? merge.at : null);
    if (merge != null && merge.peer == peer.id) library.cleanMerges.remove(noteId);
    taken[noteId] = digest;
    return fetched;
  }

  /// Puts up what changed here. Returns the index as it is in the folder afterwards. [listed] is what is there, where it was
  /// looked up; what stops being named is added to [orphans].
  Future<Map<String, ({String digest, Set<String> files})>> _publish(
      Map<String, Map<String, ({String digest, Set<String> files})>> indexes, Map<String, String> digests, Set<String>? listed, Map<String, int> orphans) async {
    if (digests.isEmpty) digests.addAll(await history.historyDigests());
    final before = indexes[deviceId] ?? const {};
    final next = {...before};
    var changed = false;
    final there = listed ?? {for (final index in indexes.values) for (final e in index.values) ...e.files};
    // (a note of which something is missing is put up again)
    if (listed != null) {
      for (final e in before.entries) {
        if (!listed.containsAll(e.value.files)) next[e.key] = (digest: '', files: e.value.files);
      }
    }

    // what was locked goes at once, whoever put it up
    final everyone = {for (final index in indexes.values) ...index.keys};
    final locked = <String>{};
    for (final noteId in everyone) {
      if (await history.isLocked(noteId)) locked.add(noteId);
    }
    if (locked.isNotEmpty) {
      final needed = {for (final index in indexes.values) for (final e in index.entries) if (!locked.contains(e.key)) ...e.value.files};
      // (with an index that was not read, a picture may be one of its notes' too: it waits until all are read)
      final allRead = indexes.length == 1 + book.active.where((d) => d.id != deviceId).length;
      final doomed = {
        for (final index in indexes.values)
          for (final e in index.entries)
            if (locked.contains(e.key)) ...e.value.files.difference(needed),
      };
      for (final file in doomed) {
        if ((allRead || file.startsWith('p/')) && (listed == null || listed.contains(file))) await folder.delete('$_shared/$file');
        there.remove(file);
      }
      for (final noteId in locked) {
        for (final device in indexes.keys) {
          if (indexes[device]!.containsKey(noteId)) await folder.delete(_noteFileOf(device, noteId));
        }
        if (next.remove(noteId) != null) changed = true;
      }
    }

    Future<void> writeIndex() async {
      if (!changed) return;
      final dropped = {for (final e in before.values) ...e.files}.difference({for (final e in next.values) ...e.files});
      for (final file in dropped) {
        orphans.putIfAbsent(file, () => clock().millisecondsSinceEpoch);
      }
      await _write(_indexOf(deviceId), Uint8List.fromList(utf8.encode(jsonEncode({
        'v': 1,
        'notes': {for (final e in next.entries) e.key: {'d': e.value.digest, 'f': [...e.value.files]}},
      }))));
    }

    var sent = 0;
    for (final noteId in {...next.keys}) {
      if ((digests[noteId] ?? '').isEmpty) {
        next.remove(noteId); // (deleted, or nothing left of its history)
        await folder.delete(_noteFileOf(deviceId, noteId));
        changed = true;
      }
    }
    for (final e in digests.entries) {
      final noteId = e.key;
      if (e.value.isEmpty || next[noteId]?.digest == e.value) continue;
      if (_enough(sent)) break;
      final state = await history.stateToSend(noteId);
      if (state == null) continue;
      final blobsOf = await history.blobsByCommit(noteId);
      final commits = <String>[];
      final files = <String>{};
      var whole = true;
      for (final commit in state.commits) {
        final file = _commitFile(commit);
        final shows = blobsOf[commit] ?? const <String>[];
        final missing = {for (final sum in shows) if (!there.contains(_blobFile(sum))) sum};
        if (!there.contains(file) || missing.isNotEmpty) {
          if (_enough(sent)) {
            whole = false;
            break;
          }
          final packed = await history.packCommit(noteId, commit, skip: shows.toSet().difference(missing));
          if (packed != null) {
            for (final b in packed.blobs.entries) {
              await _write('$_shared/${_blobFile(b.key)}', b.value);
              there.add(_blobFile(b.key));
              sent += b.value.length;
            }
            if (!there.contains(file)) {
              final meta = utf8.encode(jsonEncode(packed.meta));
              final pack = BytesBuilder()
                ..add((ByteData(4)..setUint32(0, meta.length)).buffer.asUint8List())
                ..add(meta)
                ..add(packed.zip);
              await _write('$_shared/$file', pack.takeBytes());
              there.add(file);
              sent += packed.zip.length;
            }
          }
          if (!there.contains(file)) continue; // (a file of it is lost here)
        }
        commits.add(commit);
        files.add(file);
        files.addAll([for (final sum in shows) if (there.contains(_blobFile(sum))) _blobFile(sum)]);
      }
      if (!whole) {
        // (named so that they are not taken for left over, but not as done)
        next[noteId] = (digest: '', files: {...?next[noteId]?.files, ...files});
        changed = true;
        break;
      }
      final refs = HistoryState(commits: commits, branches: state.branches, refs: state.refs, kept: state.kept, active: state.active, headAt: state.headAt);
      await _write(_noteFileOf(deviceId, noteId), Uint8List.fromList(utf8.encode(jsonEncode(refs.toJson()))));
      next[noteId] = (digest: e.value, files: files);
      changed = true;
    }

    await writeIndex();
    return next;
  }

  /// Takes away the shared files no index names, once they have been unnamed for a while (another device may be putting one up).
  Future<void> _sweep(Map<String, ({String digest, Set<String> files})> published, Map<String, Map<String, ({String digest, Set<String> files})>> indexes,
      Set<String>? listed, Map<String, int> orphans) async {
    final needed = {
      for (final e in published.values) ...e.files,
      for (final other in indexes.entries)
        if (other.key != deviceId)
          for (final e in other.value.values) ...e.files,
    };
    final now = clock().millisecondsSinceEpoch;
    final left = <String, int>{};
    for (final file in {...?listed, if (listed == null) ...orphans.keys}) {
      if (needed.contains(file)) continue;
      final since = orphans[file] ?? now;
      if (listed != null && now - since >= orphanGrace.inMilliseconds) {
        await folder.delete('$_shared/$file');
      } else {
        left[file] = since;
      }
    }
    orphans
      ..clear()
      ..addAll(left);
  }
}
