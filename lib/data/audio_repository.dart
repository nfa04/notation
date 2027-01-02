import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:notation_content/audio/sound_marks.dart';
import '../audio/wav.dart';
import '../core/hlc.dart';
import '../models/recording_transcript.dart';
import '../models/said_around.dart';
import '../models/spoken.dart';
import '../util/whole_number.dart';
import 'lock_repository.dart' show LockRepository;
import 'note_repository.dart';
import 'repo_changes.dart';
import 'repo_write.dart';
import 'package:notation_content/data/safe_names.dart';

/// Where a piece of sound comes from.
enum AudioKind {
  /// Recorded while the person spoke (a meeting, a dictation); what was said is in the note as text.
  recording,

  /// The text of the note read out by a voice, to listen to later.
  speech,
}

/// A sound kept with a note.
class NoteAudio {
  final String id;
  final String noteId;
  final AudioKind kind;
  final String title;

  /// The name of the file in the audio folder.
  final String file;
  final Duration duration;
  final int bytes;
  final DateTime createdAt;

  /// The sync's versions (see `Hlc`) of the title together with the recording being there, and of the whole set of its marks (0: none was saved).
  final int hlc, marksHlc;

  const NoteAudio({required this.id, required this.noteId, required this.kind, required this.title, required this.file, required this.duration, required this.bytes, required this.createdAt, this.hlc = 0, this.marksHlc = 0});
}

/// A sound whose file is written and whose row is not yet in the database (see [AudioRepository.stage]).
class StagedAudio {
  final NoteAudio audio;
  final Map<String, Object?> row;
  final File file;

  /// Whether the file was there before (a sound of the same id, which the new file replaced).
  final bool existed;

  const StagedAudio(this.audio, this.row, this.file, this.existed);
}

/// The sounds kept with notes: a row in `note_audio` and a file in the audio folder for each.
class AudioRepository {
  final Database _db;
  final Future<Directory> Function() _root;

  /// [root] is the folder the sound files go in (made when needed).
  AudioRepository(this._db, {required Future<Directory> Function() root}) : _root = root {
    _of[_db] = this;
  }

  static final _of = Expando<AudioRepository>();

  /// The recordings of the database [db], for what reads it and was not handed them (the assistant, the search); null when there are none.
  static AudioRepository? of(Database db) => _of[db];

  final Map<String, int> _saidVersions = {};

  /// Counts up when what was said in the recordings of note [noteId] changes (written down, corrected, removed), for what holds it.
  int saidVersionOf(String noteId) => _saidVersions[noteId] ?? 0;
  void _saidChanged(String noteId) {
    _saidVersions[noteId] = saidVersionOf(noteId) + 1;
    // (what is said is kept in files, which no trigger sees: the kept passages of the note are behind)
    unawaited(_db.update('note_chunk_state', {'dirty': 1}, where: 'note_id = ?', whereArgs: [noteId]).then((_) {}, onError: (Object _) {}));
  }

  final _changes = StreamController<void>.broadcast();

  /// Fires after a sound was added, renamed or removed.
  Stream<void> get changes => _changes.stream;
  void _changed(Changes changes) {
    changes.after(() {
      if (!_changes.isClosed) _changes.add(null);
    });
    changes.add(RepoKind.audio);
  }

  /// [_changed] where no row was written here: a sound file, rows a caller wrote with [insertStaged], a sync.
  void _tellNow() => _db.tellWritten(_changed);

  /// Tells the screens that sounds or marks changed (a sync took some in).
  void announceChanged() => _tellNow();

  final _added = StreamController<NoteAudio>.broadcast();

  /// The recordings as they are kept here (what the person recorded or dictated; not a note read aloud, and not the sounds a note file
  /// brings along).
  Stream<NoteAudio> get recorded => _added.stream;

  /// A sound from its row.
  static NoteAudio fromRow(Map<String, Object?> r) => NoteAudio(
        id: r['id'] as String,
        noteId: r['note_id'] as String,
        kind: AudioKind.values.where((k) => k.name == r['kind']).firstOrNull ?? AudioKind.recording,
        title: r['title'] as String,
        file: r['file'] as String,
        duration: Duration(milliseconds: r['duration_ms'] as int),
        bytes: r['bytes'] as int,
        createdAt: DateTime.fromMillisecondsSinceEpoch(r['created_at'] as int),
        hlc: r['hlc'] == null ? Hlc.fromMs(r['created_at'] as int) : wholeNumber(r['hlc']),
        marksHlc: r['marks_hlc'] == null ? 0 : wholeNumber(r['marks_hlc']),
      );

  /// The sounds of the note, the first made first.
  Future<List<NoteAudio>> list(String noteId) async {
    final rows = await _db.query('note_audio', where: 'note_id = ?', whereArgs: [noteId], orderBy: 'created_at, id');
    return rows.map(fromRow).toList();
  }

  /// [list], with whether the note is locked (open or not; false when it has no sounds, where nothing depends on it), in one query: the
  /// sound panel shows nothing until it has both.
  Future<(List<NoteAudio>, bool)> listWithLock(String noteId) async {
    final rows = await _db.rawQuery('SELECT a.*, n.lock_mode FROM note_audio a LEFT JOIN notes n ON n.id = a.note_id WHERE a.note_id = ? ORDER BY a.created_at, a.id', [noteId]);
    return (rows.map(fromRow).toList(), rows.any((r) => (r['lock_mode'] ?? 0) != 0));
  }

  /// How many sounds each note has (only notes that have any).
  Future<Map<String, int>> counts() async {
    final rows = await _db.rawQuery('SELECT note_id, COUNT(*) AS n FROM note_audio GROUP BY note_id');
    return {for (final r in rows) r['note_id'] as String: r['n'] as int};
  }

  /// The file of a sound by the name kept in its row; null if that name leads out of the audio folder.
  Future<File?> _fileFor(String file) async {
    final root = (await _root()).path;
    final path = p.join(root, file);
    return isInside(root, path) ? File(path) : null;
  }

  /// Keeps [wav] (a WAV file) with the note. [id] is given when a note file brings its sounds along (the same id again replaces it).
  Future<NoteAudio> add(String noteId, Uint8List wav, {AudioKind kind = AudioKind.recording, String title = '', Duration? duration, String? id, DateTime? createdAt}) async {
    final staged = await stage(noteId, wav, kind: kind, title: title, duration: duration, id: id, createdAt: createdAt, deliberate: id == null);
    await _db.insert('note_audio', staged.row, conflictAlgorithm: ConflictAlgorithm.replace);
    return announce(staged, fromFile: id != null);
  }

  /// The first half of [add]: writes the file of the sound and gives its row (and the file, and whether it was there before), which is
  /// not in the database yet. A note file that is being opened writes all its sounds this way, and their rows in one transaction with
  /// the rest of the note.
  ///
  /// The row gets a version (`hlc`) of its title: a new sound, or one a person puts in on purpose ([deliberate]: a backup or a note file
  /// opened by hand), gets one made now, which is later than the removal of a sound of the same id (the sound then comes back, see
  /// `AudioSync`); a sound a sync note file brings along has the version of the time it was made, so that a removal of it still wins -
  /// or, when this device holds the sound already and [keepLocal] is set (that is what the sync does), the version and the title it has,
  /// so that a rename is not undone by an old file. A sound that replaces one of the same id otherwise is a change: a later version.
  Future<StagedAudio> stage(String noteId, Uint8List wav,
      {AudioKind kind = AudioKind.recording, String title = '', Duration? duration, String? id, DateTime? createdAt, bool deliberate = false, bool keepLocal = false}) async {
    final newId = id ?? NoteRepository.newId();
    // both become parts of a path, and a note file of somebody else names its sounds
    if (!isSafeId(noteId) || !isSafeId(newId)) throw ArgumentError('A sound needs a plain note id and sound id (letters, digits, - and _).');
    final dir = await Directory(p.join((await _root()).path, noteId)).create(recursive: true);
    final name = p.join(noteId, '$newId.wav');
    final file = File(p.join(dir.path, '$newId.wav'));
    final existed = id != null && await file.exists(); // (a new sound has a new id: only one a note file brings can replace a file)
    await file.writeAsBytes(wav, flush: true);
    final length = duration ?? readWavInfo(wav)?.duration ?? Duration.zero;
    final at = createdAt ?? DateTime.now();
    var version = deliberate ? Hlc.tick(null) : Hlc.fromMs(at.millisecondsSinceEpoch);
    int? marksVersion;
    var name0 = title;
    if (id != null && existed) {
      final was = await _db.query('note_audio', where: 'note_id = ? AND id = ?', whereArgs: [noteId, newId]);
      if (was.isNotEmpty) {
        final old = fromRow(was.single);
        marksVersion = old.marksHlc == 0 ? null : old.marksHlc;
        if (keepLocal) {
          version = old.hlc;
          name0 = old.title;
        } else {
          version = Hlc.tick(old.hlc);
        }
      }
    }
    final row = <String, Object?>{
      'id': newId,
      'note_id': noteId,
      'kind': kind.name,
      'title': name0,
      'file': name,
      'duration_ms': length.inMilliseconds,
      'bytes': wav.length,
      'created_at': at.millisecondsSinceEpoch,
      'hlc': version,
      'marks_hlc': marksVersion,
    };
    return StagedAudio(NoteAudio(id: newId, noteId: noteId, kind: kind, title: name0, file: name, duration: length, bytes: wav.length, createdAt: at, hlc: version, marksHlc: marksVersion ?? 0), row, file, existed);
  }

  /// Writes the row of a [stage]d sound inside the transaction [txn] of the caller.
  ///
  /// With [forget] (a person put the note file in on purpose), a recording that was removed here before is no longer: its tombstone goes,
  /// so that the clean-up after a sync keeps it and the other devices take it back (its version is later than the removal).
  Future<void> insertStaged(DatabaseExecutor txn, StagedAudio staged, {bool forget = false}) async {
    await txn.insert('note_audio', staged.row, conflictAlgorithm: ConflictAlgorithm.replace);
    if (forget && staged.audio.kind == AudioKind.recording) {
      await txn.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: [tombKind, tombId(staged.audio.noteId, staged.audio.id)]);
    }
  }

  /// The second half of [add], once the row of a [stage]d sound is in the database: tells the screens.
  NoteAudio announce(StagedAudio staged, {required bool fromFile}) {
    _tellNow();
    final audio = staged.audio;
    if (!fromFile && audio.kind == AudioKind.recording && !_added.isClosed) _added.add(audio);
    return audio;
  }

  /// Keeps which moment of the sound [audioId] each of [marks] (the strokes and text boxes written while it was recorded) belongs to.
  ///
  /// The marks of a recording are one set: saving them again replaces it, and the set has a version (`marks_hlc`) that the sync compares, so
  /// that the newer set wins as a whole on every device (a mark left out of it does not come back from a device that still has it).
  Future<void> saveMarks(String noteId, String audioId, Iterable<SoundMark> marks) async {
    final rows = await _db.query('note_audio', columns: ['marks_hlc'], where: 'note_id = ? AND id = ?', whereArgs: [noteId, audioId]);
    final batch = _db.batch();
    if (rows.isNotEmpty) {
      batch.update('note_audio', {'marks_hlc': Hlc.tick(rows.single['marks_hlc'] == null ? null : wholeNumber(rows.single['marks_hlc']))}, where: 'note_id = ? AND id = ?', whereArgs: [noteId, audioId]);
    }
    batch.delete('audio_marks', where: 'note_id = ? AND audio_id = ?', whereArgs: [noteId, audioId]);
    for (final m in marks) {
      batch.insert('audio_marks', {'note_id': noteId, 'audio_id': audioId, 'element_id': m.elementId, 'page_index': m.page, 'offset_ms': m.offsetMs},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
    _tellNow();
  }

  // ---- transcripts: a file beside each sound (`<sound>.transcript.json`), no table of their own

  /// Writes and removals of transcript files happen one after the other, so that none is written for a sound that was just taken away.
  Future<void> _transcriptLane = Future.value();

  Future<T> _inLane<T>(Future<T> Function() work) {
    final result = _transcriptLane.then((_) => work());
    _transcriptLane = result.then((_) {}, onError: (_) {});
    return result;
  }

  static String _transcriptName(String file) => '${p.withoutExtension(file)}$transcriptSuffix';

  /// What the name of a transcript file ends in.
  static const transcriptSuffix = '.transcript.json';

  Future<List<Map<String, Object?>>> _soundRow(String noteId, String audioId) =>
      _db.rawQuery('SELECT a.file, a.kind, n.lock_mode FROM note_audio a JOIN notes n ON n.id = a.note_id WHERE a.note_id = ? AND a.id = ?', [noteId, audioId]);

  Future<RecordingTranscript?> _readTranscript(File? file) async {
    if (file == null || !await file.exists()) return null;
    return RecordingTranscript.decode(await file.readAsBytes());
  }

  /// The transcript of a sound; null when there is none (or one this version cannot read).
  Future<RecordingTranscript?> transcriptOf(String noteId, String audioId) async {
    final rows = await _soundRow(noteId, audioId);
    return rows.isEmpty ? null : _readTranscript(await _fileFor(_transcriptName(rows.single['file'] as String)));
  }

  /// The transcripts of the recordings of the note, by the sound's id ([sounds]: the note's sounds, when they are at hand already).
  Future<Map<String, RecordingTranscript>> transcriptsOf(String noteId, {List<NoteAudio>? sounds}) async {
    final out = <String, RecordingTranscript>{};
    for (final a in sounds ?? await list(noteId)) {
      if (a.kind != AudioKind.recording) continue;
      // (most often there is none, which is known at once; the few small files there are take their time, as in a browser they may have to
      // be loaded first)
      final f = await _fileFor(_transcriptName(a.file));
      if (f == null || !f.existsSync()) continue;
      final t = await _readTranscript(f);
      if (t != null) out[a.id] = t;
    }
    return out;
  }

  /// Whether the note is locked (open or not).
  Future<bool> isNoteLocked(String noteId) async => (await _db.query('notes', columns: ['lock_mode'], where: 'id = ? AND lock_mode != 0', whereArgs: [noteId])).isNotEmpty;

  /// Puts what [change] makes of the transcript of a recording (null: it is left as it is) in its place. False when nothing may be written:
  /// the recording is gone, [unlockedOnly] is set and the note is locked (open or not), or the file is one of a later version.
  Future<bool> updateTranscript(String noteId, String audioId, RecordingTranscript? Function(RecordingTranscript? current) change, {bool unlockedOnly = false, bool announce = true}) async {
    var changed = false;
    final done = await _inLane(() async {
      final rows = await _soundRow(noteId, audioId);
      if (rows.isEmpty || rows.single['kind'] != AudioKind.recording.name || (unlockedOnly && rows.single['lock_mode'] != 0)) return false;
      final file = await _fileFor(_transcriptName(rows.single['file'] as String));
      if (file == null) return false;
      final was = await file.exists() ? await file.readAsBytes() : null;
      if (was != null && RecordingTranscript.isNewer(was)) return false;
      final next = change(was == null ? null : RecordingTranscript.decode(was));
      if (next == null) return true;
      final bytes = next.encode();
      if (was != null && listEquals(was, bytes)) return true;
      await file.parent.create(recursive: true);
      // (written beside it first: a cut leaves the old one, never a half)
      final part = File('${file.path}.part');
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(file.path);
      _saidChanged(noteId);
      changed = true;
      return true;
    });
    if (changed && announce) _tellNow();
    return done;
  }

  /// Marks a recording as one to write down by itself (it was made with *Record while writing*, lines or none).
  Future<void> wantTranscript(String noteId, String audioId) async {
    await updateTranscript(noteId, audioId, (t) => (t ?? const RecordingTranscript()).copyWith(wanted: true), announce: false);
  }

  /// Keeps what the person made of [line] (see [RecordingTranscript.correct]).
  Future<bool> correctLine(String noteId, String audioId, TranscriptLine line, String text, {DateTime? now}) =>
      updateTranscript(noteId, audioId, (t) => t?.correct(line, text, (now ?? DateTime.now()).millisecondsSinceEpoch));

  /// Takes in a transcript that came with a note file or from another device: merged with the one here (see [RecordingTranscript.merge]).
  Future<bool> takeTranscript(String noteId, String audioId, RecordingTranscript theirs, {bool unlockedOnly = false}) =>
      updateTranscript(noteId, audioId, (mine) => mine == null ? theirs : RecordingTranscript.merge(mine, theirs), unlockedOnly: unlockedOnly);

  Future<void> _deleteTranscript(String file, {bool wipe = false}) => _inLane(() async {
        for (final name in [_transcriptName(file), '${_transcriptName(file)}.part']) {
          final f = await _fileFor(name);
          if (f == null || !f.existsSync()) continue;
          if (wipe) {
            await LockRepository.wipeFile(f.path);
          } else {
            await f.delete();
          }
        }
      });

  /// What was said around the elements [elementIds] of the note, recording by recording (see [saidAround]).
  Future<List<SaidAround>> saidAroundElements(String noteId, Set<String> elementIds, {Duration around = const Duration(seconds: 30)}) async =>
      saidAround(elementIds, await markedRecordingsOf(noteId), around: around);

  /// The recordings of note [noteId] that are written down and have marks, with both (nothing of a locked note, open or not).
  Future<List<MarkedRecording>> markedRecordingsOf(String noteId) async {
    if (await isNoteLocked(noteId)) return const [];
    final out = <MarkedRecording>[];
    for (final a in await list(noteId)) {
      if (a.kind != AudioKind.recording) continue;
      final transcript = await transcriptOf(noteId, a.id);
      if (transcript == null) continue;
      final marks = await marksOfRecording(noteId, a.id);
      if (marks.isNotEmpty) out.add(MarkedRecording(audioId: a.id, durationMs: a.duration.inMilliseconds, marks: marks, transcript: transcript));
    }
    return out;
  }

  // ---- what was said, as passages. Nothing of a locked note, open or not: it is not to reach the search, the assistant or the cards.

  /// What was said in the recordings of note [noteId], the first made first.
  Future<List<SpokenPassage>> spokenOf(String noteId) async {
    if (await isNoteLocked(noteId)) return const [];
    final sounds = [for (final a in await list(noteId)) if (a.kind == AudioKind.recording) a];
    if (sounds.isEmpty) return const [];
    final transcripts = await transcriptsOf(noteId, sounds: sounds);
    return [
      for (final (i, a) in sounds.indexed)
        if (transcripts[a.id] case final t?) ...passagesOfLines(noteId, a.id, t.lines(), number: i + 1, recordings: sounds.length),
    ];
  }

  /// How much text the search holds of all recordings at most (about two hundred hours of speech): the newest notes first.
  static const maxSpokenChars = 8 * 1000 * 1000;

  /// What was said in all notes that are neither locked nor in the trash (for the search). It costs a query and the reading of one small
  /// file for each recording; nothing is kept in the database.
  Future<List<SpokenPassage>> spokenOfAll() async {
    final rows = await _db.rawQuery('''
      SELECT a.note_id, MAX(a.created_at) AS last FROM note_audio a JOIN notes n ON n.id = a.note_id
       WHERE a.kind = 'recording' AND n.lock_mode = 0 AND n.deleted_at IS NULL GROUP BY a.note_id ORDER BY last DESC''');
    final out = <SpokenPassage>[];
    var held = 0;
    for (final r in rows) {
      for (final p in await spokenOf(r['note_id'] as String)) {
        held += p.text.length;
        out.add(p);
      }
      if (held >= maxSpokenChars) break;
    }
    return out;
  }

  /// The recordings of notes that are neither locked nor in the trash, the newest first, with whether lines are tied to their moments:
  /// what may be written down without being asked.
  Future<List<({NoteAudio audio, bool marked})>> transcriptionCandidates() async {
    final rows = await _db.rawQuery('''
      SELECT a.*, EXISTS(SELECT 1 FROM audio_marks m WHERE m.note_id = a.note_id AND m.audio_id = a.id) AS marked
        FROM note_audio a JOIN notes n ON n.id = a.note_id
       WHERE a.kind = 'recording' AND n.lock_mode = 0 AND n.deleted_at IS NULL ORDER BY a.created_at DESC, a.id''');
    return [for (final r in rows) (audio: fromRow(r), marked: r['marked'] == 1)];
  }

  /// Whether a recording may be written down now: it is there and its note is not locked (not even one that is open).
  Future<bool> mayTranscribe(String noteId, String audioId) async {
    final rows = await _soundRow(noteId, audioId);
    return rows.isNotEmpty && rows.single['kind'] == AudioKind.recording.name && rows.single['lock_mode'] == 0;
  }

  /// The marks of one recording (see [saveMarks]), for a note file.
  Future<List<SoundMark>> marksOfRecording(String noteId, String audioId) async {
    final rows = await _db.query('audio_marks', where: 'note_id = ? AND audio_id = ?', whereArgs: [noteId, audioId], orderBy: 'offset_ms, element_id');
    return [for (final r in rows) SoundMark(r['element_id'] as String, r['page_index'] as int, r['offset_ms'] as int)];
  }

  /// Puts the marks a note file brought for a [stage]d recording into [txn], after [insertStaged]. A note file put in on purpose
  /// ([deliberate]) replaces the set with a new version (later than any the other devices have, like the recording's own); one the sync
  /// brings only fills in a recording that has no marks here, with the version of the time the recording was made, so that a set another
  /// device saved is later than it and wins.
  Future<void> putFileMarks(DatabaseExecutor txn, StagedAudio staged, List<SoundMark> marks, {required bool deliberate}) async {
    final a = staged.audio;
    if (a.kind != AudioKind.recording) return;
    if (!deliberate && a.marksHlc != 0) return;
    await txn.delete('audio_marks', where: 'note_id = ? AND audio_id = ?', whereArgs: [a.noteId, a.id]);
    for (final m in marks) {
      await txn.insert('audio_marks', {'note_id': a.noteId, 'audio_id': a.id, 'element_id': m.elementId, 'page_index': m.page, 'offset_ms': m.offsetMs}, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    final version = deliberate ? Hlc.tick(a.marksHlc == 0 ? null : a.marksHlc) : Hlc.fromMs(a.createdAt.millisecondsSinceEpoch);
    await txn.update('note_audio', {'marks_hlc': version}, where: 'note_id = ? AND id = ?', whereArgs: [a.noteId, a.id]);
  }

  /// Where each element of the note was written, by the element's id; an element that was written in two recordings has the later one.
  Future<Map<String, SoundPoint>> marksOf(String noteId) async {
    final rows = await _db.rawQuery('''
      SELECT m.element_id, m.audio_id, m.offset_ms FROM audio_marks m JOIN note_audio a ON a.note_id = m.note_id AND a.id = m.audio_id
       WHERE m.note_id = ? ORDER BY a.created_at, m.offset_ms''', [noteId]);
    return {for (final r in rows) r['element_id'] as String: SoundPoint(r['audio_id'] as String, r['offset_ms'] as int)};
  }

  /// The file of a sound, if it is still there.
  Future<File?> fileOf(NoteAudio audio) async {
    final f = await _fileFor(audio.file);
    return f != null && await f.exists() ? f : null;
  }

  Future<Uint8List?> bytesOf(NoteAudio audio) async => (await fileOf(audio))?.readAsBytes();

  Future<void> rename(NoteAudio audio, String title) async {
    final rows = await _db.query('note_audio', columns: ['hlc', 'created_at'], where: 'note_id = ? AND id = ?', whereArgs: [audio.noteId, audio.id]);
    if (rows.isEmpty) return;
    final was = rows.single['hlc'] == null ? Hlc.fromMs(rows.single['created_at'] as int) : wholeNumber(rows.single['hlc']);
    await _db.writeRow((db, changes) async {
      await db.update('note_audio', {'title': title.trim(), 'hlc': Hlc.tick(was)}, where: 'note_id = ? AND id = ?', whereArgs: [audio.noteId, audio.id]);
      _changed(changes);
    });
  }

  /// Removes a sound. A recording leaves a tombstone ('audio', `<note>/<sound>`), so that the other devices of the profile remove it too.
  Future<void> remove(NoteAudio audio) async {
    await _db.writeRow((db, changes) async {
      await _db.transaction((txn) async {
        await txn.delete('note_audio', where: 'note_id = ? AND id = ?', whereArgs: [audio.noteId, audio.id]);
        await txn.delete('audio_marks', where: 'note_id = ? AND audio_id = ?', whereArgs: [audio.noteId, audio.id]);
        if (audio.kind == AudioKind.recording) {
          await txn.insert('sync_tombstones', {'kind': tombKind, 'id': tombId(audio.noteId, audio.id), 'deleted_at': DateTime.now().millisecondsSinceEpoch},
              conflictAlgorithm: ConflictAlgorithm.replace);
        }
      });
      final f = await _fileFor(audio.file);
      if (f != null && await f.exists()) await f.delete();
      await _deleteTranscript(audio.file);
      _saidChanged(audio.noteId);
      _changed(changes);
    });
  }

  /// The kind and id of the tombstone of a recording that was removed (see `AudioSync`).
  static const tombKind = 'audio';
  static String tombId(String noteId, String audioId) => '$noteId/$audioId';

  /// Removes a sound that another device removed (no tombstone is made: it is there already).
  Future<void> removeSynced(String noteId, String audioId) async {
    await _db.writeRow((db, changes) async {
      final rows = await db.query('note_audio', where: 'note_id = ? AND id = ?', whereArgs: [noteId, audioId]);
      await db.delete('note_audio', where: 'note_id = ? AND id = ?', whereArgs: [noteId, audioId]);
      await db.delete('audio_marks', where: 'note_id = ? AND audio_id = ?', whereArgs: [noteId, audioId]);
      for (final r in rows) {
        final f = await _fileFor(r['file'] as String);
        if (f != null && await f.exists()) await f.delete();
        await _deleteTranscript(r['file'] as String);
      }
      _saidChanged(noteId);
      if (rows.isNotEmpty) _changed(changes);
    });
  }

  /// Where a sound that is coming over is written until it is whole (never a name that counts: a cut leaves nothing that looks like a sound).
  Future<File> partFile(String noteId, String audioId) async {
    if (!isSafeId(noteId) || !isSafeId(audioId)) throw ArgumentError('A sound needs a plain note id and sound id (letters, digits, - and _).');
    final dir = await Directory(p.join((await _root()).path, noteId)).create(recursive: true);
    return File(p.join(dir.path, '$audioId.wav.part'));
  }

  /// Takes a sound that came from another device: [part] (made by [partFile]) becomes the file of the sound, and its row is written. The
  /// recording is not announced as new (it was not made here).
  Future<NoteAudio> adoptPart(File part, {required String noteId, required String id, required String title, required Duration duration, required DateTime createdAt, required int hlc, int marksHlc = 0}) async {
    final name = p.join(noteId, '$id.wav');
    final target = await _fileFor(name);
    if (target == null) throw ArgumentError('A sound needs a plain note id and sound id (letters, digits, - and _).');
    await part.rename(target.path);
    final length = await target.length();
    final row = {'id': id, 'note_id': noteId, 'kind': AudioKind.recording.name, 'title': title, 'file': name, 'duration_ms': duration.inMilliseconds, 'bytes': length, 'created_at': createdAt.millisecondsSinceEpoch, 'hlc': hlc, 'marks_hlc': marksHlc == 0 ? null : marksHlc};
    await _db.writeRow((db, changes) async {
      await db.insert('note_audio', row, conflictAlgorithm: ConflictAlgorithm.replace);
      _changed(changes);
    });
    return fromRow(row);
  }

  /// Removes every sound of a note, rows and files (the note is encrypted, or its sounds were put into its sealed block).
  Future<void> removeAllFor(String noteId, {bool wipe = false}) async {
    await _db.writeRow((_, changes) async {
      final rows = await _db.transaction((txn) async {
        final rows = await txn.query('note_audio', where: 'note_id = ?', whereArgs: [noteId]);
        await txn.delete('audio_marks', where: 'note_id = ?', whereArgs: [noteId]);
        await txn.delete('note_audio', where: 'note_id = ?', whereArgs: [noteId]);
        return rows;
      });
      for (final r in rows) {
        final f = await _fileFor(r['file'] as String);
        if (f != null && await f.exists()) {
          if (wipe) {
            await LockRepository.wipeFile(f.path);
          } else {
            await f.delete();
          }
        }
        await _deleteTranscript(r['file'] as String, wipe: wipe);
      }
      _saidChanged(noteId);
      if (rows.isNotEmpty) _changed(changes);
    });
  }

  /// Deletes the files that no note has a row for any more (a note was deleted for good, and its rows with it). Answers how many.
  Future<int> purgeOrphans() async {
    final root = await _root();
    if (!await root.exists()) return 0;
    final files = [for (final r in await _db.query('note_audio', columns: ['file'])) r['file'] as String];
    // (a transcript stays as long as its sound)
    final known = {for (final f in files) ...[p.normalize(f), p.normalize(_transcriptName(f))]};
    var gone = 0;
    await for (final e in root.list(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      if (!known.contains(p.normalize(p.relative(e.path, from: root.path)))) {
        await e.delete();
        gone++;
      }
    }
    return gone;
  }
}
