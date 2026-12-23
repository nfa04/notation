import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;

import 'note_history.dart';

// The history of a note as files in a library backup: the same versions and refs that go to another device, written down. Reading them
// back checks each as what comes from elsewhere is checked. Files are named by the caller's [put] and [get].

/// Where the pictures and PDFs of all histories of a backup are, each once.
const _blobs = 'history/blobs';

/// The folder of the history inside a note file (which holds one note).
const historyInFile = 'note';

/// Versions a note file may carry: more would not open within the limits of a note file.
const maxVersionsInFile = 2500;

String _folderOf(String noteId) => 'history/${Uri.encodeComponent(noteId).replaceAll('%', '~')}';

extension HistoryFiles on NoteHistory {
  /// Writes what is held of [noteId] (nothing for a locked note). [written] collects the pictures and PDFs written so far.
  /// [as]: the folder to write it under, where the reader will not know the note's id.
  ///
  /// False if some version could not be written (a file of it is gone).
  Future<bool> writeHistory(String noteId, Future<void> Function(String name, Uint8List bytes) put, Set<String> written, {String? as}) async {
    final state = await historyState(noteId);
    if (state == null || state.commits.isEmpty) return true;
    final held = (await list(noteId)).length;
    final folder = _folderOf(as ?? noteId);
    final commits = <String>[];
    for (final commit in state.commits) {
      final packed = await packCommit(noteId, commit, skip: written);
      if (packed == null) continue;
      for (final b in packed.blobs.entries) {
        await put('$_blobs/${b.key}', b.value);
        written.add(b.key);
      }
      await put('$folder/$commit.json', Uint8List.fromList(utf8.encode(jsonEncode(packed.meta))));
      await put('$folder/$commit.zip', packed.zip);
      commits.add(commit);
    }
    final refs = HistoryState(commits: commits, branches: state.branches, refs: state.refs, kept: state.kept, active: state.active);
    await put('$folder/state.json', Uint8List.fromList(utf8.encode(jsonEncode(refs.toJson()))));
    return commits.length >= held;
  }

  /// Takes in what [get] has of [noteId], beside what is here already. Returns false if some of it could not be read.
  Future<bool> readHistory(String noteId, Uint8List? Function(String name) get, {required String from, String? as}) async {
    final folder = _folderOf(as ?? noteId);
    final file = get('$folder/state.json');
    if (file == null || !await mayLeaveDevice(noteId)) return true;
    var whole = true;
    try {
      final state = HistoryState.fromJson(jsonDecode(utf8.decode(file)) as Map);
      for (final commit in await wantedCommits(noteId, state)) {
        try {
          final meta = get('$folder/$commit.json'), zip = get('$folder/$commit.zip');
          if (meta == null || zip == null) throw HistoryRejected('a version is missing');
          await takeCommit(noteId, PackedCommit((jsonDecode(utf8.decode(meta)) as Map).cast<String, Object?>(), zip, _Blobs(get)));
        } catch (e) {
          debugPrint('[history] a version of a backup was not taken: $e');
          whole = false;
        }
      }
      await takeRefs(noteId, state, from: from);
    } catch (e) {
      debugPrint('[history] the history of a note in a backup was not taken: $e');
      whole = false;
    }
    return whole;
  }
}

/// The pictures and PDFs of a backup, read as they are asked for.
class _Blobs implements Map<String, Uint8List> {
  final Uint8List? Function(String name) get;
  _Blobs(this.get);

  @override
  Uint8List? operator [](Object? sum) => sum is String ? get('$_blobs/$sum') : null;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
