// What the history tests share: a note store with its history in a temporary folder, small things to put in a note, and checks that the
// stored graph is whole.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/history/commit_graph.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/history/note_history.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'temp_dir.dart';

DrawingStroke line(String id, double y, {double x = 100}) =>
    DrawingStroke(id: id, color: Colors.black, width: 3, points: [for (var i = 0; i < 6; i++) Offset(x + i * 5, y + i)]);

/// Applies changes as the editor does when it takes in a restored version or a merge.
NoteData applyOps(NoteData note, List<CollabOp> ops, {ImageSaver? saveImage}) {
  final raw = Replica('test');
  for (final op in ops) {
    raw.apply(note, op,
        ownPictures: true,
        makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
        saveImage: saveImage ?? (id, bytes, ext) => id,
        onNoteField: (f, d) => Replica.applyNoteField(note, f, d));
  }
  return note;
}

class Bench {
  final Directory dir;
  Database db;
  NoteRepository notes;
  late NoteHistory history;
  DateTime clock = DateTime(2026, 5, 1, 10);

  /// Holds up the next time history asks for its folder, to put something else in the middle of what it is doing.
  Future<void> Function()? gate;

  Bench._(this.dir, this.db, this.notes) {
    history = newHistory();
  }

  NoteHistory newHistory() => NoteHistory(db, notes, now: () => clock, supportDirectory: () async {
        final wait = gate;
        gate = null;
        if (wait != null) await wait();
        return Directory(support);
      });

  String get support => '${dir.path}/support';

  static Future<Bench> open() async {
    final dir = await Directory.systemTemp.createTemp('bench_');
    Directory('${dir.path}/support/images').createSync(recursive: true);
    final db = await AppDatabase.open(path: '${dir.path}/n.db');
    return Bench._(dir, db, NoteRepository(db));
  }

  Future<void> close() async {
    history.dispose();
    await db.close();
    await deleteTree(dir);
  }

  Future<NoteData> load(String id) async => (await notes.loadNote(id))!;

  Future<void> change(String id, void Function(NoteData n) edit) async {
    final n = await load(id);
    edit(n);
    await notes.saveNote(n);
  }

  /// A minute later: the note is changed by [edit] and kept as a version.
  Future<NoteVersion> commit(String id, void Function(NoteData n) edit) async {
    clock = clock.add(const Duration(minutes: 1));
    await change(id, edit);
    return (await history.snapshot(id))!;
  }

  File picture(String name, List<int> bytes) => File('$support/images/$name')..writeAsBytesSync(bytes, flush: true);

  ImageItem image(String id, List<int> bytes) => ImageItem(id: id, path: picture('$id.png', bytes).path, position: const Offset(10, 20), size: const Size(30, 40));

  /// What makes the note what it was in [version], saved.
  Future<void> becomes(NoteVersion version) async {
    final note = await load(version.noteId);
    final saver = await history.pictureSaver();
    applyOps(note, await history.restoreChanges(version, note), saveImage: saver);
    await notes.saveNote(note);
  }

  File blobOf(List<int> bytes, String sum) => File(p.join(support, 'versions', 'blobs', sum));

  /// Nothing in the stored graph names something that is not there, every name of a commit is right, and every version opens.
  Future<void> checkGraph(String id, {String? after}) async {
    final versions = await db.query('note_versions', where: 'note_id = ?', whereArgs: [id]);
    final ids = {for (final v in versions) v['id']};
    final why = after == null ? '' : ' after $after';
    for (final v in versions) {
      for (final link in ['parent', 'merge_parent']) {
        if (v[link] != null) expect(ids, contains(v[link]), reason: '$link of a version is gone$why');
      }
      expect(File(v['file'] as String).existsSync(), isTrue, reason: 'the file of a version is gone$why');
      if (v['commit_hash'] != null) {
        final parents = [for (final x in (v['parents'] as String).split(',')) if (x.isNotEmpty) x];
        expect(
            commitHash(parents: parents, tree: v['tree'] as String, author: v['author'] as String? ?? '', time: v['created_at'] as int, reason: v['reason'] as String), v['commit_hash'],
            reason: 'a commit is not named by what it is$why');
      }
    }
    for (final b in await db.query('note_branches', where: 'note_id = ? AND deleted = 0', whereArgs: [id])) {
      for (final link in ['head', 'base']) {
        if (b[link] != null) expect(ids, contains(b[link]), reason: '$link of branch ${b['name']} is gone$why');
      }
    }
    for (final r in await db.query('note_refs', where: "note_id = ? AND deleted = 0 AND kind IN ('tag', 'stash')", whereArgs: [id])) {
      expect(ids, contains(r['target']), reason: '${r['kind']} ${r['name']} names nothing$why');
    }
    for (final v in await history.list(id)) {
      final note = (await history.read(v)).note;
      final row = versions.firstWhere((x) => x['id'] == v.id);
      expect(NoteHistory.fingerprint(note), row['fingerprint'], reason: 'a version does not read back as it was written$why');
    }
  }

  static String json(Object? o) => jsonEncode(o);
}
