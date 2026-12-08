import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../data/audio_repository.dart';
import '../data/file_digest.dart';
import '../data/safe_names.dart';

/// The lecture recordings and their marks between devices, the recordings of one note at a time.
///
/// What is compared is a digest of each note's recordings (their ids, lengths, times) and marks (which moment of which recording each
/// stroke or text box was written at): a note whose digest differs is sent as a small description (the recordings and the marks) and the
/// recordings the other device does not hold, which come over in pieces (one is never whole in memory on the line) and are checked by
/// SHA-256 and length. The marks are merged as a union; of two moments for one element the earlier is kept, on both devices. A
/// recording keeps its id from the device that made it, so it is the same on every device.
///
/// A recording that was removed leaves a tombstone ('audio', `<note>/<recording>`) like a note or a card; the devices that see it remove
/// the recording, and a recording with a tombstone is not taken in again. Titles are not synced after a recording came over.
///
/// A locked note is left out entirely: its sound never leaves a device in plain (a note that is locked has no sound kept, see
/// `AudioRepository.removeAllFor`). A device whose manifest has no `audio` is an older version: it is sent nothing it does not know.
class AudioSync {
  final Database _db;
  final AudioRepository? Function() _repo;

  AudioSync(this._db, this._repo);

  /// Whether this device keeps sound (a share's library and a browser that is here for a while do not).
  bool get available => _repo() != null;

  static const _maxRecordings = 5000;
  static const _maxMarks = 500000;
  static const _maxBytes = 2 * 1024 * 1024 * 1024;
  static final _hex = RegExp(r'^[0-9a-f]{64}$');

  /// The recordings of unlocked notes whose file is there (those of one note, or all), with the length of the file.
  Future<List<({NoteAudio audio, int length})>> _recordings({String? noteId}) async {
    final repo = _repo();
    if (repo == null) return const [];
    final rows = await _db.rawQuery(
      "SELECT a.* FROM note_audio a JOIN notes n ON n.id = a.note_id WHERE a.kind = 'recording' AND n.lock_mode = 0${noteId == null ? '' : ' AND a.note_id = ?'} ORDER BY a.note_id, a.id",
      [?noteId],
    );
    final out = <({NoteAudio audio, int length})>[];
    for (final r in rows) {
      final a = AudioRepository.fromRow(r);
      final f = await repo.fileOf(a);
      if (f != null) out.add((audio: a, length: await f.length()));
    }
    return out;
  }

  /// A digest of the recordings and marks of each note that has recordings: what two devices compare. Null when this device keeps no sound.
  Future<Map<String, String>?> digests() async {
    if (_repo() == null) return null;
    final lines = <String, StringBuffer>{};
    final live = <String>{};
    for (final r in await _recordings()) {
      final a = r.audio;
      (lines[a.noteId] ??= StringBuffer()).write('r|${a.id}|${a.duration.inMilliseconds}|${r.length}|${a.createdAt.millisecondsSinceEpoch}\n');
      live.add('${a.noteId}/${a.id}');
    }
    if (lines.isNotEmpty) {
      for (final r in await _db.query('audio_marks', orderBy: 'note_id, audio_id, element_id')) {
        if (!live.contains('${r['note_id']}/${r['audio_id']}')) continue;
        lines[r['note_id'] as String]!.write('m|${r['audio_id']}|${r['element_id']}|${r['page_index']}|${r['offset_ms']}\n');
      }
    }
    return {for (final e in lines.entries) e.key: sha1.convert(utf8.encode(e.value.toString())).toString().substring(0, 20)};
  }

  /// The ids of the recordings of [noteId] that are whole here (row and file).
  Future<Set<String>> held(String noteId) async => {for (final r in await _recordings(noteId: noteId)) r.audio.id};

  /// The description of the recordings of [noteId] and their marks as they travel; null when there is nothing to tell.
  Future<Map<String, Object?>?> meta(String noteId) async {
    final recs = await _recordings(noteId: noteId);
    if (recs.isEmpty) return null;
    final ids = {for (final r in recs) r.audio.id};
    final marks = <List<Object?>>[
      for (final r in await _db.query('audio_marks', where: 'note_id = ?', whereArgs: [noteId], orderBy: 'audio_id, element_id'))
        if (ids.contains(r['audio_id'])) [r['audio_id'], r['element_id'], r['page_index'], r['offset_ms']],
    ];
    final out = <Map<String, Object?>>[];
    for (final r in recs) {
      final a = r.audio;
      final f = await _repo()!.fileOf(a);
      if (f == null) continue;
      out.add({'id': a.id, 't': a.title, 'd': a.duration.inMilliseconds, 'b': r.length, 'c': a.createdAt.millisecondsSinceEpoch, 'sha': await sha256OfFile(f.path)});
    }
    return {'rec': out, 'marks': marks};
  }

  /// The file of a recording to send, if it is still there.
  Future<File?> fileOf(String noteId, String audioId) async {
    final a = (await _recordings(noteId: noteId)).where((r) => r.audio.id == audioId).firstOrNull;
    return a == null ? null : _repo()!.fileOf(a.audio);
  }

  /// The recordings deleted here: `<note>/<recording>` -> when.
  Future<Map<String, int>> _tombs() async => {
        for (final r in await _db.query('sync_tombstones', where: 'kind = ?', whereArgs: [AudioRepository.tombKind])) r['id'] as String: r['deleted_at'] as int,
      };

  /// Removes the recordings another device removed (by their tombstones); the answer is how many were here.
  Future<int> applyDeletions(Map<String, int> tombs) async {
    final repo = _repo();
    if (repo == null) return 0;
    var n = 0;
    for (final MapEntry(key: id, value: at) in tombs.entries) {
      final cut = id.indexOf('/');
      if (cut <= 0 || cut == id.length - 1) continue;
      final noteId = id.substring(0, cut), audioId = id.substring(cut + 1);
      if (!isSafeId(noteId) || !isSafeId(audioId)) continue;
      final here = await _db.query('note_audio', columns: ['id'], where: 'note_id = ? AND id = ?', whereArgs: [noteId, audioId]);
      await _db.insert('sync_tombstones', {'kind': AudioRepository.tombKind, 'id': id, 'deleted_at': at}, conflictAlgorithm: ConflictAlgorithm.ignore);
      if (here.isNotEmpty) {
        await repo.removeSynced(noteId, audioId);
        n++;
      }
    }
    return n;
  }

  /// Removes the recordings that have a tombstone here (a note that came over brings its sounds along, also one that was removed here
  /// since). Cheap when there are no tombstones.
  Future<int> sweep() async => applyDeletions(await _tombs());

  /// Takes in what comes from another device (one per meeting or run); [close] when it is over.
  AudioIntake intake() => AudioIntake._(this);
}

class _Pending {
  final String noteId, id, title, sha;
  final int duration, bytes, created;
  int got = 0;
  File? part;
  IOSink? sink;
  _Pending(this.noteId, this.id, this.title, this.duration, this.bytes, this.created, this.sha);
}

/// What one meeting (or one run on a cloud folder) takes in: the description of a note's recordings, then the pieces of the files that
/// were not here. What is sent is not trusted: names, sizes and hashes are checked, and a recording that is not whole and right is left out.
class AudioIntake {
  final AudioSync _sync;
  final Map<String, _Pending> _pending = {};

  AudioIntake._(this._sync);

  /// Takes in the marks of a note's description and notes down which of its recordings are to come (those not whole here).
  /// Returns the ids of those.
  Future<List<String>> meta(String noteId, Object? json) async {
    final repo = _sync._repo();
    if (repo == null || !isSafeId(noteId) || json is! Map) return const [];
    final db = _sync._db;
    final note = await db.query('notes', columns: ['lock_mode'], where: 'id = ?', whereArgs: [noteId]);
    if (note.isEmpty || note.single['lock_mode'] != 0) return const [];
    if ((await db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['note', noteId])).isNotEmpty) return const [];
    final tombs = await _sync._tombs();
    final held = await _sync.held(noteId);
    final recs = json['rec'], marks = json['marks'];
    if (recs is! List || marks is! List || recs.length > AudioSync._maxRecordings || marks.length > AudioSync._maxMarks) return const [];
    final need = <String>[];
    final known = <String>{...held};
    for (final r in recs) {
      if (r is! Map) continue;
      final id = r['id'], title = r['t'], d = r['d'], b = r['b'], c = r['c'], sha = r['sha'];
      if (id is! String || !isSafeId(id) || title is! String || title.length > 1000 || d is! int || d < 0 || b is! int || b <= 0 || b > AudioSync._maxBytes) continue;
      if (c is! int || sha is! String || !AudioSync._hex.hasMatch(sha)) continue;
      if (tombs.containsKey(AudioRepository.tombId(noteId, id))) continue;
      known.add(id);
      if (held.contains(id)) continue;
      _pending['$noteId/$id'] = _Pending(noteId, id, title, d, b, c, sha);
      need.add(id);
    }
    // (marks of a recording that is here or is coming; one element has one moment, the earlier of two)
    final mine = <String, int>{
      for (final r in await db.query('audio_marks', columns: ['audio_id', 'element_id', 'offset_ms'], where: 'note_id = ?', whereArgs: [noteId]))
        '${r['audio_id']}\n${r['element_id']}': r['offset_ms'] as int,
    };
    await db.transaction((txn) async {
      for (final m in marks) {
        if (m is! List || m.length != 4) continue;
        final a = m[0], e = m[1], p = m[2], o = m[3];
        if (a is! String || !known.contains(a) || e is! String || e.isEmpty || e.length > 300 || p is! int || p < 0 || o is! int || o < 0) continue;
        final key = '$a\n$e';
        final was = mine[key];
        if (was != null && was <= o) continue;
        await txn.insert('audio_marks', {'note_id': noteId, 'audio_id': a, 'element_id': e, 'page_index': p, 'offset_ms': o}, conflictAlgorithm: ConflictAlgorithm.replace);
        mine[key] = o;
      }
    });
    if (marks.isNotEmpty) repo.announceChanged();
    return need;
  }

  /// A piece of a recording that [meta] said was to come. When [last] is set the file is checked and taken; the answer is whether the
  /// recording is whole here now.
  Future<bool> piece(String noteId, String id, Uint8List data, {required bool last}) async {
    final p = _pending['$noteId/$id'];
    final repo = _sync._repo();
    if (p == null || repo == null) return false;
    if (p.got + data.length > p.bytes) {
      await _drop(p);
      return false;
    }
    p.part ??= await repo.partFile(noteId, id);
    p.sink ??= p.part!.openWrite();
    p.sink!.add(data);
    p.got += data.length;
    if (!last && p.got < p.bytes) return false;
    await p.sink!.flush();
    await p.sink!.close();
    p.sink = null;
    final part = p.part!;
    if (p.got != p.bytes || await sha256OfFile(part.path) != p.sha) {
      await _drop(p);
      return false;
    }
    _pending.remove('$noteId/$id');
    // (the note may have been locked or deleted while the file came)
    final note = await _sync._db.query('notes', columns: ['lock_mode'], where: 'id = ?', whereArgs: [noteId]);
    if (note.isEmpty || note.single['lock_mode'] != 0 || (await _sync._tombs()).containsKey(AudioRepository.tombId(noteId, id))) {
      await part.delete();
      return false;
    }
    await repo.adoptPart(part,
        noteId: noteId, id: id, title: p.title, duration: Duration(milliseconds: p.duration), createdAt: DateTime.fromMillisecondsSinceEpoch(p.created));
    return true;
  }

  /// A whole recording (from a cloud folder).
  Future<bool> whole(String noteId, String id, Uint8List bytes) => piece(noteId, id, bytes, last: true);

  Future<void> _drop(_Pending p) async {
    _pending.remove('${p.noteId}/${p.id}');
    try {
      await p.sink?.close();
    } catch (_) {
      // closed already
    }
    p.sink = null;
    try {
      if (p.part != null && await p.part!.exists()) await p.part!.delete();
    } on FileSystemException {
      // left for the clean-up at the start
    }
  }

  /// Drops the recordings that did not come whole (the line was cut): nothing of them stays.
  Future<void> close() async {
    for (final p in [..._pending.values]) {
      await _drop(p);
    }
  }
}
