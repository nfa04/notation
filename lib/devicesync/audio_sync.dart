import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../data/audio_repository.dart';
import 'package:notation_content/data/file_digest.dart';
import 'package:notation_content/data/safe_names.dart';
import '../models/recording_transcript.dart';
import '../core/hlc.dart';

/// The lecture recordings and their marks between devices, the recordings of one note at a time.
///
/// What is compared is a digest of each note's recordings (their ids, lengths, times) and marks (which moment of which recording each
/// stroke or text box was written at): a note whose digest differs is sent as a small description (the recordings and the marks) and the
/// recordings the other device does not hold, which come over in pieces (one is never whole in memory on the line) and are checked by
/// SHA-256 and length. A recording keeps its id from the device that made it, so it is the same on every device.
///
/// What can change after a recording came over is merged by versions (hybrid logical clocks, see [Hlc]), the way notes and settings are:
///  - the **title** (and the recording being there at all, see below) has a version, `hlc`: the later one wins, an equal one is settled
///    by the larger title, so both devices end on the same;
///  - the **marks** of a recording are one set with one version, `marks_hlc`: the later set wins as a whole and replaces the other. A union
///    would bring back a mark that was left out when the marks were saved again (see `AudioRepository.saveMarks`, which replaces the set).
///    The marks of two recordings never interfere: each has its own set, so two devices that record into one note at once keep both.
///    (Per-mark tombstones would be more to carry for the same result: the set is written all at once, by whoever recorded it.)
///
/// A recording that was removed leaves a tombstone ('audio', `<note>/<recording>`, when) like a note or a card; the devices that see it
/// remove the recording - unless the recording has a later version than the removal: a recording put in again on purpose (a backup
/// restored, a note file opened by hand) is later, clears the tombstone and goes to the other devices, and a recording with a tombstone is
/// otherwise not taken in again.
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
      (lines[a.noteId] ??= StringBuffer()).write('r|${a.id}|${a.duration.inMilliseconds}|${r.length}|${a.createdAt.millisecondsSinceEpoch}|${a.hlc}|${a.marksHlc}|${jsonEncode(a.title)}\n');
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

  /// A digest of the transcripts of each note's recordings as they travel (see [RecordingTranscript.forTravel]); only notes that have one.
  /// It is told apart from [digests], so that a device of a version without transcripts goes on comparing what it knows. Null when this
  /// device keeps no sound.
  Future<Map<String, String>?> transcriptDigests() async {
    final repo = _repo();
    if (repo == null) return null;
    final lines = <String, StringBuffer>{};
    final byNote = <String, List<NoteAudio>>{};
    for (final r in await _recordings()) {
      (byNote[r.audio.noteId] ??= []).add(r.audio);
    }
    for (final MapEntry(key: noteId, value: sounds) in byNote.entries) {
      final transcripts = await repo.transcriptsOf(noteId, sounds: sounds);
      for (final a in sounds) {
        final travels = transcripts[a.id]?.forTravel();
        if (travels != null) (lines[noteId] ??= StringBuffer()).write('${a.id}|${sha1.convert(travels.encode())}\n');
      }
    }
    return {for (final e in lines.entries) e.key: sha1.convert(utf8.encode(e.value.toString())).toString().substring(0, 20)};
  }

  /// A digest of what a note file would carry of each note's recordings (their ids, lengths, titles and times; not the marks, which a note
  /// file carries but an older device only takes when it has none for the recording): it changes when a recording is added, renamed or removed. Null when this device keeps no sound.
  Future<Map<String, String>?> soundDigests() async {
    if (_repo() == null) return null;
    final lines = <String, StringBuffer>{};
    for (final r in await _recordings()) {
      final a = r.audio;
      (lines[a.noteId] ??= StringBuffer()).write('${a.id}|${r.length}|${a.createdAt.millisecondsSinceEpoch}|${jsonEncode(a.title)}\n');
    }
    return {for (final e in lines.entries) e.key: sha1.convert(utf8.encode(e.value.toString())).toString().substring(0, 20)};
  }

  /// Whether the note has a recording here (a row; the file is not looked for).
  Future<bool> hasRecordings(String noteId) async =>
      _repo() != null && (await _db.query('note_audio', columns: ['id'], where: "note_id = ? AND kind = 'recording'", whereArgs: [noteId], limit: 1)).isNotEmpty;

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
      final transcript = (await _repo()!.transcriptOf(noteId, a.id))?.forTravel();
      out.add({'id': a.id, 't': a.title, 'd': a.duration.inMilliseconds, 'b': r.length, 'c': a.createdAt.millisecondsSinceEpoch, 'h': a.hlc, 'mh': a.marksHlc, 'sha': await sha256OfFile(f.path), 'tx': ?transcript?.toJson()});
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

  /// Whether the recording [audioId] of [noteId] is gone for good: it was removed here or elsewhere (a tombstone), or its note was deleted
  /// for good. A recording that is only not here (a note that is locked, a file that is missing) is not gone.
  Future<bool> gone(String noteId, String audioId) async {
    if ((await _db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: [AudioRepository.tombKind, AudioRepository.tombId(noteId, audioId)])).isNotEmpty) return true;
    if ((await _db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['note', noteId])).isNotEmpty) return true;
    return (await _db.query('notes', columns: ['id'], where: 'id = ?', whereArgs: [noteId])).isEmpty;
  }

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
      final here = await _db.query('note_audio', where: 'note_id = ? AND id = ?', whereArgs: [noteId, audioId]);
      // (a recording put in again after the removal is later than it: the removal does not touch it)
      if (here.isNotEmpty && Hlc.ms(AudioRepository.fromRow(here.single).hlc) > at) continue;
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

class _Mark {
  final String element;
  final int page, offset;
  const _Mark(this.element, this.page, this.offset);
}

class _Pending {
  final String noteId, id, title, sha;
  final int duration, bytes, created, hlc, marksHlc;
  final RecordingTranscript? transcript;
  final List<_Mark> marks;
  final bool forgetTombstone;
  int got = 0;
  File? part;
  // ignore: close_sinks
  IOSink? sink;
  _Pending(
    this.noteId,
    this.id,
    this.title,
    this.duration,
    this.bytes,
    this.created,
    this.sha,
    this.hlc,
    this.marksHlc,
    this.transcript, {
    this.marks = const [],
    this.forgetTombstone = false,
  });
}

/// What one meeting (or one run on a cloud folder) takes in: the description of a note's recordings, then the pieces of the files that
/// were not here. What is sent is not trusted: names, sizes and hashes are checked, and a recording that is not whole and right is left out.
class AudioIntake {
  final AudioSync _sync;
  final Map<String, _Pending> _pending = {};

  AudioIntake._(this._sync);

  /// Takes in a note's description: what changed of the recordings that are here (a newer title, a newer set of marks) and the marks of
  /// those that are to come, and notes down which recordings are to come (those not whole here). Returns the ids of those.
  Future<List<String>> meta(String noteId, Object? json) async {
    final repo = _sync._repo();
    if (repo == null || !isSafeId(noteId) || json is! Map) return const [];
    final db = _sync._db;
    final note = await db.query('notes', columns: ['lock_mode'], where: 'id = ?', whereArgs: [noteId]);
    if (note.isEmpty || note.single['lock_mode'] != 0) return const [];
    if ((await db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['note', noteId])).isNotEmpty) return const [];
    final tombs = await _sync._tombs();
    final here = {for (final r in await _sync._recordings(noteId: noteId)) r.audio.id: r.audio};
    final recs = json['rec'], marks = json['marks'];
    if (recs is! List || marks is! List || recs.length > AudioSync._maxRecordings || marks.length > AudioSync._maxMarks) return const [];
    // the marks by recording, as they came (checked one by one; one element has one moment in a set: of two the earlier)
    final theirMarks = <String, List<_Mark>>{};
    for (final m in marks) {
      if (m is! List || m.length != 4) continue;
      final a = m[0], e = m[1], p = m[2], o = m[3];
      if (a is! String || e is! String || e.isEmpty || e.length > 300 || p is! int || p < 0 || o is! int || o < 0) continue;
      final list = theirMarks.putIfAbsent(a, () => []);
      final at = list.indexWhere((x) => x.element == e);
      if (at < 0) {
        list.add(_Mark(e, p, o));
      } else if (o < list[at].offset) {
        list[at] = _Mark(e, p, o);
      }
    }
    final need = <String>[];
    final forget = <String>[];
    final changes = <Future<void> Function(Transaction txn)>[];
    final transcripts = <String, RecordingTranscript>{};
    for (final r in recs) {
      if (r is! Map) continue;
      final id = r['id'], title = r['t'], d = r['d'], b = r['b'], c = r['c'], sha = r['sha'];
      if (id is! String || !isSafeId(id) || title is! String || title.length > 1000 || d is! int || d < 0 || b is! int || b <= 0 || b > AudioSync._maxBytes) continue;
      if (c is! int || sha is! String || !AudioSync._hex.hasMatch(sha)) continue;
      final h = r['h'] is int ? r['h'] as int : Hlc.fromMs(c);
      final mh = r['mh'] is int && (r['mh'] as int) >= 0 ? r['mh'] as int : 0;
      final tomb = tombs[AudioRepository.tombId(noteId, id)];
      var forgetTombstone = false;
      if (tomb != null) {
        // removed here: it stays so, unless it was put in again after that (a later version than the removal)
        if (Hlc.ms(h) <= tomb) continue;
        forgetTombstone = true;
      }
      final mine = here[id];
      final set = theirMarks[id] ?? const <_Mark>[];
      final transcript = RecordingTranscript.fromJson(r['tx']);
      if (mine != null && transcript != null) transcripts[id] = transcript;
      if (mine == null) {
        _pending['$noteId/$id'] = _Pending(
          noteId,
          id,
          title,
          d,
          b,
          c,
          sha,
          h,
          mh,
          transcript,
          marks: set,
          forgetTombstone: forgetTombstone,
        );
        need.add(id);
        continue;
      }
      if (forgetTombstone) forget.add(id);
      // a recording that is here: the later title wins (an equal version: the larger title, so that both end on the same), the later set
      // of marks wins as a whole
      final order = Hlc.compare(h, mine.hlc);
      if (order > 0 || (order == 0 && title.compareTo(mine.title) > 0)) {
        changes.add((txn) async {
          await txn.update('note_audio', {'title': title, 'hlc': h}, where: 'note_id = ? AND id = ?', whereArgs: [noteId, id]);
        });
      }
      final marksOrder = Hlc.compare(mh, mine.marksHlc);
      if (marksOrder > 0) {
        changes.add((txn) async {
          await _replaceMarks(txn, noteId, id, set);
          await txn.update('note_audio', {'marks_hlc': mh}, where: 'note_id = ? AND id = ?', whereArgs: [noteId, id]);
        });
      } else if (marksOrder == 0) {
        // the same version with other marks (two devices saved at once): the set with the larger text wins, on both
        final mineSet = [
          for (final m in await db.query('audio_marks', where: 'note_id = ? AND audio_id = ?', whereArgs: [noteId, id])) _Mark(m['element_id'] as String, m['page_index'] as int, m['offset_ms'] as int),
        ];
        if (_canon(set).compareTo(_canon(mineSet)) > 0) changes.add((txn) => _replaceMarks(txn, noteId, id, set));
      }
    }
    // (merged, not replaced: a correction made here stays)
    for (final MapEntry(key: id, value: theirs) in transcripts.entries) {
      await repo.takeTranscript(noteId, id, theirs, unlockedOnly: true);
    }
    if (changes.isEmpty && forget.isEmpty) return need;
    await db.transaction((txn) async {
      for (final id in forget) {
        await txn.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: [AudioRepository.tombKind, AudioRepository.tombId(noteId, id)]);
      }
      for (final change in changes) {
        await change(txn);
      }
    });
    repo.announceChanged();
    return need;
  }

  /// A set of marks as text, to tell two sets of one version apart in the same way on both devices.
  static String _canon(List<_Mark> set) => ([for (final m in set) '${m.element}|${m.page}|${m.offset}']..sort()).join('\n');

  /// Puts [set] in place of the marks of the recording.
  static Future<void> _replaceMarks(Transaction txn, String noteId, String id, List<_Mark> set) async {
    await txn.delete('audio_marks', where: 'note_id = ? AND audio_id = ?', whereArgs: [noteId, id]);
    for (final m in set) {
      await txn.insert('audio_marks', {'note_id': noteId, 'audio_id': id, 'element_id': m.element, 'page_index': m.page, 'offset_ms': m.offset}, conflictAlgorithm: ConflictAlgorithm.replace);
    }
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
    final tombNow = (await _sync._tombs())[AudioRepository.tombId(noteId, id)];
    if (note.isEmpty || note.single['lock_mode'] != 0 || (tombNow != null && (!p.forgetTombstone || Hlc.ms(p.hlc) <= tombNow))) {
      await part.delete();
      return false;
    }
    await repo.adoptPart(part,
        noteId: noteId, id: id, title: p.title, duration: Duration(milliseconds: p.duration), createdAt: DateTime.fromMillisecondsSinceEpoch(p.created), hlc: p.hlc, marksHlc: p.marksHlc);
    if (p.forgetTombstone || p.marks.isNotEmpty) {
      await _sync._db.transaction((txn) async {
        if (p.forgetTombstone) {
          await txn.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: [AudioRepository.tombKind, AudioRepository.tombId(noteId, id)]);
        }
        await _replaceMarks(txn, noteId, id, p.marks);
      });
      repo.announceChanged();
    }
    if (p.transcript != null) await repo.takeTranscript(noteId, id, p.transcript!, unlockedOnly: true);
    return true;
  }

  /// Gives up a recording whose pieces did not all come (one is not up there yet): what was written of it is deleted.
  Future<void> abandon(String noteId, String id) async {
    final p = _pending['$noteId/$id'];
    if (p != null) await _drop(p);
  }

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
