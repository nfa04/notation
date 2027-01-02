import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'concept_repository.dart';
import 'note_ai_repository.dart';
import 'package:notation_content/data/note_pdfs.dart';
import 'content_store.dart';
import 'database_cleanup.dart';
import 'hidden_text.dart';
import 'link_repository.dart';
import 'locked_graphs.dart';
import 'learning_repository.dart';
import 'locked_study.dart';
import 'note_text_repository.dart';
import 'repo_changes.dart';
import 'repo_write.dart';
import 'scrub_checkpoint.dart';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// The locks of notes (see `NoteLockService`) and which locked notes are open now. What may be read is decided here and nowhere else:
/// a locked note's content is out of the lists, the search and the graph (they ask for `lock_mode = 0`), and out of export and sharing
/// ([isReadable]) unless it has been unlocked in this run of the app.
class LockRepository {
  final Database _db;

  final ContentStore? _store;

  /// [store] holds the encrypted copies of notes as files (see [ContentStore]); it defaults to the app's, and without one they stay in
  /// the database.
  LockRepository(this._db, {ContentStore? store}) : _store = store;

  ContentStore? get _blobs => _store ?? ContentStore.shared;

  /// The flashcards and quizzes of locked notes.
  late final LockedStudy study = LockedStudy(_db, _blobs);

  /// What says something of locked notes elsewhere and is not in their blocks: messages of conversations, mainly.
  late final HiddenText hidden = HiddenText(_db, study);

  /// The notes whose content may be read now: unlocked in this run of the app. (Exporting and sharing check it.)
  final Set<String> unlocked = {};

  /// Called after every save of a note (see `NoteRepository.saveNote`); the lock service keeps the encrypted copy of an open note
  /// current with it.
  Future<void> Function(String noteId)? afterSave;

  /// Asked by the sync before it reads the encrypted copy of an open note: writes the copy that is waiting for the end of its window
  /// now, so that what is sent is as new as the version it is sent with (set by the lock service).
  Future<void> Function(String noteId)? flushSealed;

  /// Asked by the backup: writes the encrypted copy of an open note now, whether or not a save is waiting (cards and quizzes made from it
  /// change without one). False when it could not be written (set by the lock service).
  Future<bool> Function(String noteId)? sealNow;

  /// 0 not locked, 1 passcode, 2 encrypted; 0 for a note that is not there.
  Future<int> lockModeOf(String id) async {
    final rows = await _db.query('notes', columns: ['lock_mode'], where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? 0 : rows.single['lock_mode'] as int;
  }

  /// Whether the note may be read, written out or shared now: it is not locked, or has been unlocked.
  Future<bool> isReadable(String id) async => await lockModeOf(id) == 0 || unlocked.contains(id);

  /// The lock of a note; null if it has none.
  Future<LockRow?> lockRow(String id) async {
    final rows = await _db.query('note_locks', where: 'note_id = ?', whereArgs: [id]);
    if (rows.isEmpty) return null;
    final r = rows.single;
    return LockRow(
      mode: r['mode'] as int,
      salt: Uint8List.fromList(r['salt'] as List<int>),
      iterations: r['iterations'] as int,
      verifier: r['verifier'] == null ? null : Uint8List.fromList(r['verifier'] as List<int>),
      nonce: r['nonce'] == null ? null : Uint8List.fromList(r['nonce'] as List<int>),
      data: r['data_sha'] == null ? (r['data'] == null ? null : Uint8List.fromList(r['data'] as List<int>)) : await BlobColumn.lockData.unpack(_blobs, r),
      open: (r['open'] as int) == 1,
      wrappedKey: r['wrapped_key'] == null ? null : Uint8List.fromList(r['wrapped_key'] as List<int>),
      kdf: r['kdf'] as String?,
      aadVersion: (r['aad_version'] as int?) ?? 0,
      aadNoteId: r['aad_note_id'] as String?,
      aadOriginVersion: r['aad_origin_ver'] as int?,
    );
  }

  /// The notes that are marked open, with whether their encrypted copy can be trusted to be current (it has a data key: every save
  /// of an open note writes it again). After the app stopped, none of them is really open.
  Future<List<({String id, bool current})>> openRows() async {
    final rows = await _db.query('note_locks', columns: ['note_id', 'wrapped_key', 'data', 'data_sha'], where: 'open = 1');
    return [for (final r in rows) (id: r['note_id'] as String, current: r['wrapped_key'] != null && (r['data'] != null || r['data_sha'] != null))];
  }

  /// Writes only the encrypted copy of a note that is open (every save of it does), leaving the rest of its lock as it is.
  Future<void> putSealed(String id, Uint8List nonce, Uint8List data, {int? aadVersion}) {
    // (without a store the bytes stay in the row, and nothing else is looked at: no extra step on the way)
    if (_blobs == null) {
      return _db.update(
        'note_locks',
        {'nonce': nonce, 'data': data, 'data_sha': null, 'aad_version': ?aadVersion},
        where: 'note_id = ?',
        whereArgs: [id],
      );
    }
    return _putSealedInStore(id, nonce, data, aadVersion: aadVersion);
  }

  Future<void> _putSealedInStore(String id, Uint8List nonce, Uint8List data, {int? aadVersion}) async {
    final was = await BlobColumn.lockData.shaOf(_db, id);
    // (the file is whole before the row points to it)
    await _db.update(
      'note_locks',
      {'nonce': nonce, ...await BlobColumn.lockData.pack(_blobs, data), 'aad_version': ?aadVersion},
      where: 'note_id = ?',
      whereArgs: [id],
    );
    await BlobColumn.release(_db, _blobs, was);
  }

  /// Counts a change of the lock itself (locking, a new secret, taking the lock off) as an edit of the note: its version moves on, so
  /// that the sync takes the new state to the other devices as the newer one. Never goes back.
  Future<void> touch(String id) async {
    final rows = await _db.query('notes', columns: ['updated_at'], where: 'id = ?', whereArgs: [id]);
    if (rows.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch, was = rows.single['updated_at'] as int;
    await _db.writeRow((db, changes) async {
      await db.update('notes', {'updated_at': now > was ? now : was + 1}, where: 'id = ?', whereArgs: [id]);
      changes.add(RepoKind.note, [id]);
    });
  }

  /// Marks the note closed (its content is out of the database).
  Future<void> markClosed(String id) async {
    await _db.update('note_locks', {'open': 0}, where: 'note_id = ?', whereArgs: [id]);
    hidden.done(id);
    hidden.announce();
  }

  /// Takes the content out of every note that is marked open and has a current encrypted copy, and marks it closed (the app stopped
  /// while they were open). Gives back each one with the files that held its pictures and PDFs, for the caller to wipe.
  Future<Map<String, List<String>>> purgeLeftOpen({Future<void> Function(String noteId)? extraPurge}) async {
    final out = <String, List<String>>{};
    for (final r in await openRows()) {
      if (!r.current) continue;
      out[r.id] = await purgeContent(r.id, extraPurge: extraPurge == null ? null : () => extraPurge(r.id));
      await markClosed(r.id);
    }
    return out;
  }

  /// Overwrites [path] with zeros and deletes it. Flash storage gives no guarantee that the blocks overwritten are the ones that held
  /// the file (it remaps writes), so this only makes the content harder to get back, as `secure_delete` does for the database.
  static Future<void> wipeFile(String path) async {
    try {
      final f = File(path);
      if (!await f.exists()) return;
      final length = await f.length();
      final raf = await f.open(mode: FileMode.writeOnly);
      try {
        final zeros = Uint8List(math.min(length, 1 << 20));
        var left = length;
        while (left > 0) {
          final n = math.min(left, zeros.length);
          await raf.writeFrom(zeros, 0, n);
          left -= n;
        }
        await raf.flush();
      } finally {
        await raf.close();
      }
    } on FileSystemException {
      // (it could not be overwritten: it is deleted all the same)
    }
    try {
      await File(path).delete();
    } on FileSystemException {
      // already gone
    }
  }

  /// Removes the copy of a damaged database (see `AppDatabase.repairSearchIndex`). It holds the notes as they were, so it goes when a
  /// note is locked for the first time; it cannot be purged like the database.
  static Future<void> dropDamagedCopy(String dbPath) async {
    if (kIsWeb || dbPath == inMemoryDatabasePath) return;
    for (final f in ['$dbPath.damaged', '$dbPath.damaged-wal', '$dbPath.damaged-shm']) {
      await wipeFile(f);
    }
  }

  /// Keeps the lock of a note (and its mode, which the lists look at).
  Future<void> putLock(String id, LockRow lock) {
    if (_blobs == null) return _writeLock(id, lock, {'data': lock.data, 'data_sha': null}).then((_) => _lockChanged(id));
    return _putLockInStore(id, lock);
  }

  void _lockChanged(String id) {
    noteLockChanged(id);
    _db.tellWritten((changes) => changes.add(RepoKind.note, [id]));
    hidden.announce();
  }

  Future<void> _putLockInStore(String id, LockRow lock) async {
    final was = await BlobColumn.lockData.shaOf(_db, id);
    await _writeLock(id, lock, await BlobColumn.lockData.pack(_blobs, lock.data));
    await BlobColumn.release(_db, _blobs, was);
    _lockChanged(id);
  }

  /// Cuts off the log if a purge could not (see [ScrubCheckpoint]).
  Future<void> finishCheckpoint() => ScrubCheckpoint.finishPending(_db);

  Future<void> _writeLock(String id, LockRow lock, Map<String, Object?> blob) async {
    // (before the lock is written, so that a stop in between leaves no copy with the note in it)
    if (lock.mode != 0 && !await NoteTextRepository.lockedBefore(_db, id)) await dropDamagedCopy(_db.path);
    await _db.transaction((txn) async {
      final wasLocked = await NoteTextRepository.lockedBefore(txn, id); // (asked before the lock is written below)
      await txn.insert(
        'note_locks',
        {
          'note_id': id,
          'mode': lock.mode,
          'salt': lock.salt,
          'iterations': lock.iterations,
          'verifier': lock.verifier,
          'nonce': lock.nonce,
          ...blob,
          'open': lock.open ? 1 : 0,
          'wrapped_key': lock.wrappedKey,
          'kdf': lock.kdf,
          'aad_version': lock.aadVersion,
          'aad_note_id': lock.aadNoteId,
          'aad_origin_ver': lock.aadOriginVersion,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await txn.update('notes', {'lock_mode': lock.mode}, where: 'id = ?', whereArgs: [id]);
      if (lock.mode != 0) {
        await NoteTextRepository.purgeNoteFts(txn, id, wasLocked: wasLocked);
        await DatabaseCleanup.markDue(txn);
        await LinkRepository.deleteNoteLinks(txn, id);
      } else {
        await NoteTextRepository.reindexNoteFts(txn, id);
        await LinkRepository.reindexNoteLinks(txn, id);
      }
    });
  }

  Future<void> removeLock(String id) async {
    if (_blobs == null) {
      await _dropLock(id);
    } else {
      final was = await BlobColumn.lockData.shaOf(_db, id);
      await _dropLock(id);
      await BlobColumn.release(_db, _blobs, was);
    }
    hidden.done(id);
    await hidden.restoreStudy();
    await hidden.sweepChats();
    _lockChanged(id);
  }

  Future<void> _dropLock(String id) => _db.transaction((txn) async {
        await txn.delete('note_locks', where: 'note_id = ?', whereArgs: [id]);
        await txn.delete('locked_study', where: 'note_id = ?', whereArgs: [id]);
        await txn.update('notes', {'lock_mode': 0}, where: 'id = ?', whereArgs: [id]);
        await NoteTextRepository.reindexNoteFts(txn, id);
        await LinkRepository.reindexNoteLinks(txn, id);
      });

  static final _documentImage = RegExp(r'\(image:([^)\s]+)\)');

  /// Takes everything of a note out of the database (its pen strokes, text, pictures, PDF, title, what was read from it) and
  /// gives back the files that held pictures and the PDF (and `image:<file>` targets from its document text), for the caller to
  /// wipe if no other note still uses them. The note itself stays, empty.
  Future<List<String>> purgeContent(String id, {Future<void> Function()? extraPurge}) async {
    final files = <String>[];
    // (what a database of an older schema has is purged too: this also runs on the copy made before an upgrade)
    final tables = {for (final r in await _db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'")) r['name'] as String};
    Future<Set<String>> columnsOf(String table) async =>
        {for (final r in await _db.rawQuery('PRAGMA table_info($table)')) r['name'] as String};
    final columns = await columnsOf('notes');
    final hasMarksBase = tables.contains('sync_marks') && (await columnsOf('sync_marks')).contains('base');
    final hasDigestBase = tables.contains('sync_digest') && (await columnsOf('sync_digest')).contains('base');
    final rows = await _db.query('notes', columns: [for (final c in ['pdf_path', 'pdf_files', 'theme_image', 'document_text']) if (columns.contains(c)) c], where: 'id = ?', whereArgs: [id]);
    if (rows.isNotEmpty) {
      for (final k in ['pdf_path', 'theme_image']) {
        if (rows.single[k] != null) files.add(rows.single[k] as String);
      }
      for (final f in NotePdfs.fromJsonText(rows.single['pdf_files'] as String?)?.files ?? const <NotePdf>[]) {
        if (!files.contains(f.path)) files.add(f.path);
      }
      final doc = columns.contains('document_text') ? rows.single['document_text'] as String? : null;
      if (doc != null && doc.contains('image:')) {
        for (final m in _documentImage.allMatches(doc)) {
          final target = 'image:${m.group(1)!}';
          if (!files.contains(target)) files.add(target);
        }
      }
    }
    if (tables.contains('images')) {
      for (final r in await _db.query('images', columns: ['path'], where: 'note_id = ?', whereArgs: [id])) {
        files.add(r['path'] as String);
      }
    }
    // (what other conversations say of it goes too; from here on nothing of it is written back)
    hidden.closing(id);
    noteLockChanged(id);
    await ScrubCheckpoint.markPending(_db); // (an app that stops before the end does it at the next start)
    await _purge(id, tables, columns, hasMarksBase: hasMarksBase, hasDigestBase: hasDigestBase);
    await study.purge(id);
    await scrubGraphs(_db, {id});
    // (not in a copy from before an upgrade whose settings have no place for what is written)
    if (tables.contains('settings') && tables.contains('note_locks') && (await columnsOf('settings')).containsAll(const ['changed_at', 'hlc'])) await hidden.sweepChats();
    if (extraPurge != null) await extraPurge();
    // the write-ahead log still holds the pages that were changed: fold it into the file and cut it short
    await ScrubCheckpoint.run(_db);
    noteLockChanged(id);
    _db.tellWritten((changes) => changes.add(RepoKind.note, [id]));
    return files;
  }

  Future<void> _purge(String id, Set<String> tables, Set<String> columns, {required bool hasMarksBase, required bool hasDigestBase}) async {
    await _db.transaction((txn) async {
      for (final t in [
        'strokes',
        'text_boxes',
        'highlights',
        'images',
        'pdf_text',
        'ink_text',
        'ink_reads',
        'note_embeddings',
        'note_chunks',
        'note_chunk_state',
        'note_ai',
        'facts',
        'fact_state',
        'concept_mentions',
        'concept_relations',
        'concept_state',
        'note_properties',
        'audio_marks',
        'note_branches',
        'note_refs',
      ]) {
        if (tables.contains(t)) await txn.delete(t, where: 'note_id = ?', whereArgs: [id]);
      }
      // (the answers to which names are one concept hold names: none that only this note used stays)
      if (tables.contains('concept_same') && tables.contains('concept_mentions')) await ConceptRepository.forgetUnusedNames(txn);
      // (the start of a question it was asked about, kept with what was shown to be known of it)
      if (tables.contains('mastery_log')) await txn.update('mastery_log', {'ref': null}, where: "note_id = ? AND kind = 'quiz' AND ref IS NOT NULL", whereArgs: [id]);
      // (what cites this note says where in it: nothing of that is kept in the open)
      if (tables.contains('cited_places')) await txn.delete('cited_places', where: 'note_id = ?', whereArgs: [id]);
      if (tables.contains('note_ai')) await NoteAiRepository.forgetPlacesIn(txn, id);
      await NoteTextRepository.purgeNoteFts(txn, id);
      if (tables.contains('note_links')) await txn.delete('note_links', where: 'source_id = ?', whereArgs: [id]);
      if (hasMarksBase) {
        await txn.update('sync_marks', {'base': null}, where: "kind = 'note' AND id = ? AND base IS NOT NULL", whereArgs: [id]);
      }
      if (hasDigestBase) {
        await txn.update('sync_digest', {'base': null}, where: 'id = ? AND base IS NOT NULL', whereArgs: [id]);
      }
      if (tables.contains('sync_bases')) {
        final checks = <String>[
          if (hasMarksBase) 'NOT EXISTS (SELECT 1 FROM sync_marks WHERE base = sha)',
          if (hasDigestBase) 'NOT EXISTS (SELECT 1 FROM sync_digest WHERE base = sha)',
        ];
        await txn.delete('sync_bases', where: checks.isEmpty ? null : checks.join(' AND '));
      }
      final cleared = <String, Object?>{
          'title': '',
          'document_text': '',
          'document_spans': '[]',
          'theme_image': null,
          'pdf_name': null,
          'pdf_path': null,
          'pdf_sha256': null,
          'pdf_page_count': null,
          'pdf_files': null,
          'native_pages': '[]',
          'document_page': null,
          'form_values': null,
          'ink_looks': null,
          'layers': null,
      };
      cleared.removeWhere((k, _) => !columns.contains(k));
      await txn.update('notes', cleared, where: 'id = ?', whereArgs: [id]);
      // (a chat about the note, kept before it was locked: a locked note keeps none)
      if (tables.contains('settings')) await txn.delete('settings', where: 'key = ?', whereArgs: ['assistant_chat:$id']);
      if (tables.contains('learning_items')) await LearningRepository.forgetCoach(txn, id);
    });
  }
}

/// A row of `note_locks`.
class LockRow {
  final int mode;
  final Uint8List salt;
  final int iterations;
  final Uint8List? verifier;
  final Uint8List? nonce;
  final Uint8List? data;
  final bool open;

  /// The data key of the note, encrypted (AES-256-GCM) under the key the secret makes: 12 bytes of nonce, then the cipher text with its
  /// tag. Null for a lock made before data keys (its note is encrypted under the secret's key itself, or, for a passcode, not at all).
  final Uint8List? wrappedKey;

  /// Key derivation parameters (`'pbkdf2'`, `'argon2id:<m>:<t>:<p>'`, or null for legacy PBKDF2).
  final String? kdf;

  /// Associated-data binding version: `0` for legacy optional/empty AAD, `1` for strict note-bound AES-GCM AAD.
  final int aadVersion;

  /// The [aadVersion] new locks are made with. It is 0 (format 2 of `SealedLock`) although this build reads 1 (format 3): 0.3.0 to 0.3.2
  /// leave a lock of format 3 out without a word, so a note locked, or only opened, here would stop reaching a device that is not updated
  /// yet, and what that device has of it would stay readable there. Set it to 1 once the versions people still use read format 3. What is
  /// kept of the other devices (`sync_lock_peers`) was learnt for format 2 and has to be learnt again then (docs/profile-sync.md,
  /// "Locked notes").
  static const writtenAad = 0;

  /// Original note ID whose AAD binds a locked conflict copy (null when bound to the row's own `note_id`).
  final String? aadNoteId;

  /// Original note version that produced the conflict copy ID (null when not a conflict copy).
  final int? aadOriginVersion;

  const LockRow({
    required this.mode,
    required this.salt,
    required this.iterations,
    this.verifier,
    this.nonce,
    this.data,
    this.open = false,
    this.wrappedKey,
    this.kdf,
    this.aadVersion = 0,
    this.aadNoteId,
    this.aadOriginVersion,
  });

  LockRow copyWith({
    Uint8List? nonce,
    Uint8List? data,
    bool? open,
    String? kdf,
    int? aadVersion,
    String? aadNoteId,
    int? aadOriginVersion,
    bool clearAadOrigin = false,
  }) =>
      LockRow(
        mode: mode,
        salt: salt,
        iterations: iterations,
        verifier: verifier,
        nonce: nonce ?? this.nonce,
        data: data ?? this.data,
        open: open ?? this.open,
        wrappedKey: wrappedKey,
        kdf: kdf ?? this.kdf,
        aadVersion: aadVersion ?? this.aadVersion,
        aadNoteId: clearAadOrigin ? null : (aadNoteId ?? this.aadNoteId),
        aadOriginVersion: clearAadOrigin ? null : (aadOriginVersion ?? this.aadOriginVersion),
      );
}
