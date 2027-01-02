import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../history/history_archive.dart';
import '../history/note_history.dart';
import '../ai/text_provider.dart' show AiCancel;
import '../core/app_version.dart';
import '../data/automation_rules.dart';
import '../data/content_store.dart';
import '../data/learning_repository.dart';
import '../data/lock_repository.dart';
import 'package:notation_content/data/note_file.dart' show noteFileExtension;
import '../data/note_file_service.dart';
import '../data/note_repository.dart';
import '../data/note_text_repository.dart';
import '../data/open_notes_copy.dart';
import '../data/repo_changes.dart';
import '../core/hlc.dart';
import '../core/setting_policy.dart';
import '../l10n/language.dart';
import '../core/lock_crypto.dart' show LockKdf;
import '../util/user_message.dart';
import '../util/whole_number.dart';
import 'backup_seal.dart';
import '../util/backup_zip.dart';

export 'backup_seal.dart' show BackupException, BackupProblem;

/// How a restore treats a library that has notes already.
enum RestoreMode {
  /// Only into a library without notes (a new install): refused otherwise.
  empty,

  /// Into a library that is in use: a note that is there keeps its newer version, and the older one becomes a note of its own (a
  /// conflict copy); the rows of the other tables are added, and a row that is there keeps the newer of the two.
  merge,
}

/// How far a backup or a restore has got.
class BackupProgress {
  final int done;
  final int total;
  final String what;

  const BackupProgress(this.done, this.total, this.what);
}

class BackupSummary {
  final String path;
  final int notes;
  final int lockedNotes;
  final Map<String, int> rows;
  final int bytes;
  final bool sealed;
  final List<String> warnings;

  /// Something of the library could not be put in ([warnings] says what).
  bool get incomplete => warnings.isNotEmpty;

  const BackupSummary({required this.path, required this.notes, required this.lockedNotes, required this.rows, required this.bytes, required this.sealed, required this.warnings});
}

class RestoreSummary {
  final int notes;
  final int lockedNotes;

  /// Notes that were there already and are the newer (the file's version was kept as a copy of its own, or was the same).
  final int keptLocal;

  /// Notes made as copies so that neither version is lost.
  final int conflictCopies;
  final int rows;
  final List<String> warnings;

  const RestoreSummary({required this.notes, required this.lockedNotes, required this.keptLocal, required this.conflictCopies, required this.rows, required this.warnings});
}

/// One table of the library that the backup carries, as `tables/<name>/<n>.jsonl` (a row a line, the same column names as here; a
/// blob is `{"$b": base64}`).
///
/// [key] is the primary key; [time] the columns that say when a row was last changed (the greatest is taken): where there are some
/// the newer row wins in a merge, where there are none a row that is there stays as it is. [skip] are columns that are not carried
/// (counters of this database that mean nothing in another). [afterNotes] says the table points at notes and is restored after them.
///
/// [tomb] is the kind the sync remembers a deletion of such a row under (`sync_tombstones`).
class _Table {
  final String name;
  final List<String> key;
  final List<String> time;
  final List<String> skip;
  final bool afterNotes;
  final String? tomb;

  const _Table(this.name, this.key, {this.time = const [], this.skip = const [], this.afterNotes = false, this.tomb});
}

/// What the whole-library backup carries, besides the notes themselves (`notes/<id>.notation`, `.uninote` in older backups, their places in `tables/notes_meta`,
/// and the lock records of locked notes in `locks/<id>.json`).
///
/// LEFT OUT, and why:
///  - `note_locks` is not a table of its own here: a locked note is its sealed record (see above), never its content.
///  - what is made from the notes and made again by the app: `note_chunks`, `note_chunk_state`, `note_embeddings`, `pdf_text`, `facts`,
///    `fact_state`, `note_search_rows`, `concept_mentions`, `concept_relations`, `concept_state`, `concept_same`, `concept_wrong`, `graph_versions`, `ink_text`/`ink_reads`/`note_ai` (these travel inside each note's file), `event_cache`.
///  - what belongs to this device: `sync_*` (the state of the device sync: marks, lineage, digests, tombstones, stubs), `native_shares`
///    and `native_share_items`, `task_events` (where a task was put on a calendar of this device), `graph_snapshots`.
///  - `note_versions`, `note_branches` and `note_refs` are not dumped as raw table JSONL: unlocked notes' histories travel via
///    `HistoryFiles.writeHistory` under `history/` (and are restored via `HistoryFiles.readHistory`).
///  - `citation_sources` (only a database upgraded from an old version has it; the sources are in the settings).
///  - settings that are secrets or identity, or that no declaration covers ([isSecretSetting]). Secrets themselves (CalDAV password, API keys, the data keys of locked
///    notes, the keys and pairing of the device sync) live in the platform keystore and are never in the database, so are not here.
///    After a restore on a new device the sync has to be paired again and a locked note is opened with its passphrase.
///  - `audio_marks` and the sounds themselves travel in each note's file (as far as a note's file carries them).
///
/// The `ics_calendars` rows carry the address of a calendar that is followed by link (that address may hold a private token): a
/// reason to seal the backup with a passphrase when it leaves the device.
const _tables = <_Table>[
  _Table('folders', ['id'], time: ['updated_at'], tomb: 'folder'),
  _Table('tasks', ['id'], time: ['done_at', 'created_at', 'deleted_at', 'trashed_at']),
  _Table('reminders', ['id'], time: ['fired_to', 'created_at', 'trashed_at']),
  _Table('review_cards', ['id'], time: ['last_review', 'created_at'], tomb: 'card'),
  _Table('review_log', ['card_id', 'at']),
  _Table('mastery_log', ['id']),
  _Table('page_moves', ['id']),
  _Table('learning_items', ['id'], time: ['updated_at']),
  _Table('card_meta', ['card_id'], time: ['updated_at']),
  _Table('card_pictures', ['id']),
  // (where the cards, quizzes and other made items cite; the rows of a locked note are not here: they are purged when it is put away)
  _Table('cited_places', ['made_kind', 'made_id', 'note_id', 'page', 'anchor']),
  _Table('saved_graphs', ['uid'], time: ['updated_at'], skip: ['id'], tomb: 'graph'),
  _Table('local_calendars', ['id'], time: ['updated_at']),
  _Table('local_events', ['id'], time: ['updated_at']),
  _Table('ics_calendars', ['id'], time: ['imported_at']),
  _Table('templates', ['id'], time: ['created_at']),
  _Table('styles', ['scope', 'key']),
  _Table('settings', ['key'], time: ['changed_at']),
  _Table('note_tags', ['note_id', 'tag'], afterNotes: true),
  _Table('page_bookmarks', ['note_id', 'page_index'], time: ['created_at'], afterNotes: true),
];

/// Whether a setting is not carried in a backup: a credential or token, what says who this device is, the state of the device sync, the
/// guesses at a lock, the links that cloud shares gave out - and any key that is not declared (see `settingKeys`).
bool isSecretSetting(String key) => SettingPolicy.excludedFromBackup(key);

/// The whole library in one file, and back: every note (one `.notation` file each, written one at a time straight into the zip, so the
/// memory used does not grow with the library), the locked ones as their sealed records, and the other tables of the app (see
/// [_tables]). With a passphrase the whole zip is sealed ([BackupSeal]).
///
/// The file is a zip: `backup.json` first (the manifest), then `notes/<id>.notation`, `.uninote` in older backups, `locks/<id>.json`, `tables/<name>/<n>.jsonl`,
/// and `report.json` last (what could not be written). Restoring first checks the file as a whole (the passphrase, every piece of the
/// seal, every entry's checksum) and touches the library only after that.
class LibraryBackup {
  static const formatName = 'notation-library-backup';
  static const formatVersion = 1;
  static const fileExtension = 'notationbackup';
  static const filePrefix = 'notation-backup-';

  /// Default maximum uncompressed size of a single entry inside a backup ZIP (2 GiB).
  static const int defaultMaxEntryBytes = 2 * 1024 * 1024 * 1024;

  /// Default maximum cumulative uncompressed size across all entries in a backup ZIP (8 GiB).
  static const int defaultMaxTotalBytes = 8 * 1024 * 1024 * 1024;

  /// Maximum uncompressed size allowed for `backup.json` before full validation (16 MiB).
  static const int _maxManifestBytes = 16 * 1024 * 1024;

  /// At the end of the name of a backup that something is missing from (see [writeInto]).
  static const incompleteSuffix = '-incomplete';

  final NoteRepository _notes;
  final NoteFileService _files;
  final Future<Directory> Function()? _temp;
  final DateTime Function() _now;

  /// The key function of the seal (tests use a cheap one), a piece of the seal and the offset from which ZIP64 numbers are written.
  @visibleForTesting
  LockKdf sealKdf = BackupSeal.standardKdf;
  @visibleForTesting
  int sealChunk = BackupSeal.defaultChunk;
  @visibleForTesting
  int zip64At = 0xFFFFFFFF;
  @visibleForTesting
  int maxEntryBytes = defaultMaxEntryBytes;
  @visibleForTesting
  int maxTotalBytes = defaultMaxTotalBytes;

  /// Told when an entry has been written into the zip (a test counts what is in memory at once with it).
  @visibleForTesting
  void Function(String entry, int bytes)? onEntryWritten;

  /// [history]: the app's own where there is one, so that what a restore brings in takes its turn with what the app does there.
  LibraryBackup(this._notes, this._files, {Future<Directory> Function()? tempDirectory, DateTime Function()? now, NoteHistory? history})
      : _temp = tempDirectory,
        _now = now ?? DateTime.now,
        _appHistory = history;

  final NoteHistory? _appHistory;
  late final NoteHistory _history = _appHistory ?? NoteHistory(_db, _notes, supportDirectory: _files.supportDirectory);

  Database get _db => _notes.database;

  static int _count(List<Map<String, Object?>> rows) => rows.single['n'] as int;

  // ---- writing

  /// The name of a backup made now.
  String fileNameNow() {
    final t = _now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '$filePrefix${t.year}-${two(t.month)}-${two(t.day)}-${two(t.hour)}${two(t.minute)}${two(t.second)}.$fileExtension';
  }

  /// Makes a backup into [dir] (named by the time) and removes the oldest ones so that [keep] are left. Returns the summary.
  ///
  /// A backup that something could not be put into says so in its name, and only pushes out others like it: the last complete ones stay
  /// however often a damaged library is backed up.
  Future<BackupSummary> writeInto(String dir, {int keep = 5, String? passphrase, AiCancel? cancel, void Function(BackupProgress)? onProgress}) async {
    await Directory(dir).create(recursive: true);
    var summary = await write(p.join(dir, fileNameNow()), passphrase: passphrase, cancel: cancel, onProgress: onProgress);
    if (summary.incomplete) {
      final named = '${p.withoutExtension(summary.path)}$incompleteSuffix.$fileExtension';
      await File(summary.path).rename(named);
      summary = BackupSummary(path: named, notes: summary.notes, lockedNotes: summary.lockedNotes, rows: summary.rows, bytes: summary.bytes, sealed: summary.sealed, warnings: summary.warnings);
    }
    if (keep > 0) {
      final mine = <File>[];
      await for (final f in Directory(dir).list()) {
        final name = p.basename(f.path);
        if (f is File && name.startsWith(filePrefix) && name.endsWith('.$fileExtension') && name.endsWith('$incompleteSuffix.$fileExtension') == summary.incomplete) mine.add(f);
      }
      mine.sort((a, b) => p.basename(b.path).compareTo(p.basename(a.path)));
      for (final f in mine.skip(keep)) {
        try {
          await f.delete();
        } catch (_) {
          // (an old backup that cannot be removed is only waste)
        }
      }
    }
    return summary;
  }

  /// Writes the backup to [path] (all of it or nothing: it is written beside it and moved in at the end).
  Future<BackupSummary> write(String path, {String? passphrase, AiCancel? cancel, void Function(BackupProgress)? onProgress}) async {
    final target = File(path);
    await target.parent.create(recursive: true);
    final part = File('$path.part');
    final sealed = passphrase != null && passphrase.isNotEmpty;
    SealedWriter? seal;
    IOSink? sink;
    try {
      final ZipSink out;
      if (sealed) {
        seal = await BackupSeal.create(part, passphrase, kdf: sealKdf, chunk: sealChunk);
        out = _SealedZipSink(seal);
      } else {
        sink = part.openWrite();
        out = FileZipSink(sink);
      }
      final zip = StreamingZipWriter(out, zip64At: zip64At, now: _now());
      final summary = await _writeZip(zip, path, sealed, cancel, onProgress);
      await zip.finish();
      if (seal != null) {
        await seal.close();
      } else {
        await sink!.close();
      }
      sink = null;
      seal = null;
      await part.rename(path);
      return BackupSummary(
          path: path, notes: summary.notes, lockedNotes: summary.lockedNotes, rows: summary.rows, bytes: await target.length(), sealed: sealed, warnings: summary.warnings);
    } catch (_) {
      try {
        await seal?.abort();
        await sink?.close();
      } catch (_) {}
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      rethrow;
    }
  }

  void _checkCancel(AiCancel? cancel) {
    if (cancel?.cancelled ?? false) throw const BackupException(BackupProblem.cancelled, 'The backup was stopped.');
  }

  /// The tables are read from the database itself, or, in a library with locked notes, from a copy of it in which they are all put away
  /// ([OpenNotesCopy]; also when none is open now, as one may be opened while the backup runs). The encrypted copies of the open ones are
  /// written again first, as what is left out of the tables is in them.
  Future<BackupSummary> _writeZip(StreamingZipWriter zip, String path, bool sealed, AiCancel? cancel, void Function(BackupProgress)? onProgress) async {
    final warnings = <String>[];
    if (_count(await _db.rawQuery('SELECT COUNT(*) AS n FROM note_locks')) == 0) return _writeEntries(zip, _db, const {}, warnings, path, sealed, cancel, onProgress);
    // (the rows are read before: a note that is written in meanwhile is in the backup with content newer than its version, never older)
    final open = <String, Map<String, Object?>>{};
    for (final (:id, current: _) in await _notes.locks.openRows()) {
      final row = await _metaRow(id);
      if (row == null) continue;
      open[id] = row;
      // (said by its id: the title of a locked note is not written anywhere)
      if (!(await _notes.locks.sealNow?.call(id) ?? false)) warnings.add(tr('Locked note ({id}): it is open and could not be encrypted again, its last changes may be missing', {'id': id}));
    }
    return OpenNotesCopy.use(_db, await _files.supportDirectory(), warnings.add, (copy) => _writeEntries(zip, copy, open, warnings, path, sealed, cancel, onProgress));
  }

  static const _metaColumns = ['id', 'title', 'folder_id', 'favorite', 'lock_mode', 'deleted_at', 'last_opened_at', 'created_at', 'updated_at', 'hlc'];

  Future<Map<String, Object?>?> _metaRow(String id) async => (await _db.query('notes', columns: _metaColumns, where: 'id = ?', whereArgs: [id])).firstOrNull;

  /// Reads the content of the note [id] with [read] and gives its row as it was then: the version in the row and the content must be of the
  /// same moment, or the sync takes the one for the other where the backup is restored. Null: it could not be read ([read] says false).
  Future<Map<String, Object?>?> _withRow(String id, {required bool locked, required Future<bool> Function() read}) async {
    var before = await _metaRow(id);
    for (var i = 0; before != null; i++) {
      if (((before['lock_mode'] as int) != 0) != locked) return null; // (locked, or its lock taken off, meanwhile)
      if (!await read()) return null;
      final after = await _metaRow(id);
      if (after == null) return null;
      // (a note that is being written in all the time: with the older version, so that what is here counts as the newer)
      if (after['lock_mode'] == before['lock_mode'] && (after['hlc'] == before['hlc'] || i == 4)) return before;
      before = after;
    }
    return null;
  }

  /// [open] are the rows of the locked notes that were open, as they were before their encrypted copies were written again.
  Future<BackupSummary> _writeEntries(StreamingZipWriter zip, Database db, Map<String, Map<String, Object?>> open, List<String> warnings, String path, bool sealed, AiCancel? cancel, void Function(BackupProgress)? onProgress) async {
    final noteRows = await _db.query('notes', columns: _metaColumns, orderBy: 'created_at, id');
    final existing = await _existingTables();
    final counts = <String, int>{};
    for (final t in _tables) {
      if (!existing.contains(t.name)) continue;
      counts[t.name] = _count(await db.rawQuery('SELECT COUNT(*) AS n FROM ${t.name}'));
    }
    final total = noteRows.length + counts.length + 1;
    var done = 0;
    void step(String what) => onProgress?.call(BackupProgress(++done, total, what));
    final lockedIds = <String>{
      for (final r in noteRows)
        if ((r['lock_mode'] as int) != 0) r['id'] as String,
    };
    final locked = lockedIds.length;
    Future<void> put(String name, Uint8List bytes, {bool deflate = true}) async {
      await zip.add(name, bytes, deflate: deflate);
      onEntryWritten?.call(name, bytes.length);
    }

    final manifest = {
      'format': formatName,
      'version': formatVersion,
      'app': {'name': 'Notation', 'version': appVersion.name, 'build': appVersion.build},
      'createdAt': _now().toUtc().toIso8601String(),
      'sealed': sealed,
      'counts': {'notes': noteRows.length, 'lockedNotes': locked, 'tables': counts},
    };
    await put('backup.json', Uint8List.fromList(utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest))));

    var notesWritten = 0;
    final usedNames = <String>{};
    final meta = <Map<String, Object?>>[];
    final historyBlobs = <String>{};
    for (var r in noteRows) {
      _checkCancel(cancel);
      final id = r['id'] as String;
      final isLocked = (r['lock_mode'] as int) != 0;
      var entry = (isLocked ? 'locks/' : 'notes/') + Uri.encodeComponent(id).replaceAll('%', '~');
      entry += isLocked ? '.json' : '.$noteFileExtension';
      for (var n = 2; !usedNames.add(entry); n++) {
        entry = '${entry.substring(0, entry.lastIndexOf('.'))}-$n${entry.substring(entry.lastIndexOf('.'))}';
      }
      var written = false;
      if (isLocked) {
        // the sealed record only: the lock's salt, verifier, wrapped data key and the encrypted copy; the secret and the data key are
        // not in the database (the keystore of this device has the data key), so the note opens on a new device with its passphrase
        LockRow? lock;
        try {
          final row = await _withRow(id, locked: true, read: () async => (lock = await _notes.locks.lockRow(id)) != null);
          if (row == null) lock = null;
          r = open[id] ?? row ?? r;
          if (lock == null) warnings.add(tr('Locked note ({id}): it has no lock record, it was left out', {'id': id}));
        } catch (e) {
          warnings.add(tr('Locked note ({id}): it was left out ({error})', {'id': id, 'error': userMessage(e)})); // (the file of its encrypted copy is lost)
        }
        if (lock case final LockRow lock) {
          await put(entry, Uint8List.fromList(utf8.encode(jsonEncode(_lockToJson(lock)))));
          written = true;
        }
      } else {
        try {
          // the note file goes straight into the backup (its PDFs and pictures are read one at a time): a big note is never whole in
          // memory, and nothing of it is written to a file of its own, where it would lie in plain beside a sealed backup
          Future<void> Function(ZipSink)? write;
          final row = await _withRow(id, locked: false, read: () async => (write = await _files.prepareExport(id)) != null);
          if (row == null) {
            warnings.add(tr('{title}: the note could not be read, it was left out', {'title': r['title']}));
          } else {
            r = row;
            final size = await zip.addStreamed(entry, write!);
            onEntryWritten?.call(entry, size);
            written = true;
          }
        } catch (e) {
          warnings.add(tr('{title}: it was left out ({error})', {'title': r['title'], 'error': userMessage(e)}));
        }
      }
      // the earlier versions of the note (a locked note has none here)
      if (written && !isLocked) {
        try {
          if (!await _history.writeHistory(id, (name, bytes) => put(name, bytes, deflate: name.endsWith('.json')), historyBlobs)) {
            warnings.add('${r['title']}: ${tr('its earlier versions could not be backed up')}');
          }
        } catch (e) {
          warnings.add('${r['title']}: ${tr('its earlier versions could not be backed up')} (${userMessage(e)})');
        }
      }
      if (written) notesWritten++;
      meta.add({...r, if (isLocked) 'title': '', 'entry': written ? entry : null});
      step(isLocked ? '' : r['title'] as String);
    }
    await _writeRows(zip, 'notes_meta', meta, put);

    for (final t in _tables) {
      _checkCancel(cancel);
      if (!existing.contains(t.name)) continue;
      await _writeTable(db, t, put, warnings, lockedIds: lockedIds);
      step(t.name);
    }
    await put('report.json', Uint8List.fromList(utf8.encode(jsonEncode({'warnings': warnings, 'finishedAt': _now().toUtc().toIso8601String()}))));
    return BackupSummary(path: path, notes: notesWritten, lockedNotes: locked, rows: counts, bytes: 0, sealed: sealed, warnings: warnings);
  }

  Future<Set<String>> _existingTables() async => {for (final r in await _db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'")) r['name'] as String};

  static Map<String, Object?> _lockToJson(LockRow l) => {
        'mode': l.mode,
        'salt': base64Encode(l.salt),
        'iterations': l.iterations,
        'verifier': l.verifier == null ? null : base64Encode(l.verifier!),
        'nonce': l.nonce == null ? null : base64Encode(l.nonce!),
        'data': l.data == null ? null : base64Encode(l.data!),
        'wrappedKey': l.wrappedKey == null ? null : base64Encode(l.wrappedKey!),
        if (l.kdf != null) 'kdf': l.kdf,
        'aadVersion': l.aadVersion,
        if (l.aadNoteId != null) 'aadNoteId': l.aadNoteId,
        if (l.aadOriginVersion != null) 'aadOriginVersion': l.aadOriginVersion,
      };

  static LockRow _lockFromJson(Map<String, Object?> j) {
    Uint8List? b(String k) => j[k] == null ? null : base64Decode(j[k] as String);
    return LockRow(
      mode: j['mode'] as int,
      salt: b('salt')!,
      iterations: j['iterations'] as int,
      verifier: b('verifier'),
      nonce: b('nonce'),
      data: b('data'),
      open: false,
      wrappedKey: b('wrappedKey'),
      kdf: j['kdf'] as String?,
      aadVersion: (j['aadVersion'] as int?) ?? 0,
      aadNoteId: j['aadNoteId'] as String?,
      aadOriginVersion: j['aadOriginVersion'] as int?,
    );
  }

  static Object? _encodeValue(Object? v) => v is Uint8List ? {r'$b': base64Encode(v)} : v;

  static Object? _decodeValue(Object? v) => v is Map && v.containsKey(r'$b') ? base64Decode(v[r'$b'] as String) : v;

  /// Writes [rows] as `tables/<name>/<n>.jsonl`, a new entry about every 2 MB.
  Future<void> _writeRows(StreamingZipWriter zip, String name, Iterable<Map<String, Object?>> rows, Future<void> Function(String, Uint8List, {bool deflate}) put) async {
    var part = 0;
    final buffer = StringBuffer();
    var size = 0;
    Future<void> flush() async {
      if (size == 0) return;
      await put('tables/$name/${(part++).toString().padLeft(5, '0')}.jsonl', Uint8List.fromList(utf8.encode(buffer.toString())));
      buffer.clear();
      size = 0;
    }

    for (final r in rows) {
      final line = jsonEncode({for (final e in r.entries) e.key: _encodeValue(e.value)});
      buffer.writeln(line);
      size += line.length + 1;
      if (size >= 2 << 20) await flush();
    }
    await flush();
  }

  Future<void> _writeTable(Database db, _Table t, Future<void> Function(String, Uint8List, {bool deflate}) put, List<String> warnings, {Set<String> lockedIds = const {}}) async {
    var last = -1;
    var part = 0;
    final buffer = StringBuffer();
    var size = 0;
    final unknown = <String>[];
    Future<void> flush() async {
      if (size == 0) return;
      await put('tables/${t.name}/${(part++).toString().padLeft(5, '0')}.jsonl', Uint8List.fromList(utf8.encode(buffer.toString())));
      buffer.clear();
      size = 0;
    }

    while (true) {
      final rows = await db.rawQuery('SELECT rowid AS _rid, * FROM ${t.name} WHERE rowid > ? ORDER BY rowid LIMIT 200', [last]);
      if (rows.isEmpty) break;
      for (final r in rows) {
        last = r['_rid'] as int;
        if (t.name == 'settings' && isSecretSetting(r['key'] as String)) {
          if (SettingPolicy.isUnknown(r['key'] as String)) unknown.add(r['key'] as String);
          continue;
        }
        if (lockedIds.isNotEmpty) {
          if ((t.name == 'note_tags' || t.name == 'page_bookmarks') && lockedIds.contains(r['note_id'])) continue;
          if (t.name == 'reminders' && r['kind'] == 'note' && lockedIds.contains(r['ref_id'])) continue;
        }
        // (a blob that lives in the content store goes into the backup as its bytes, in the column it used to be in)
        final blob = BlobColumn.forTable(t.name);
        final Uint8List? bytes;
        try {
          bytes = blob == null ? null : await blob.unpack(ContentStore.shared, r);
        } catch (e) {
          warnings.add(tr('An entry could not be read and was left out ({name}): {error}', {'name': '${t.name} ${r[t.key.first]}', 'error': userMessage(e)}));
          continue;
        }
        final line = jsonEncode({
          for (final e in r.entries)
            if (e.key != '_rid' && !t.skip.contains(e.key) && e.key != blob?.sha) e.key: _encodeValue(blob != null && e.key == blob.data ? bytes : e.value),
        });
        buffer.writeln(line);
        size += line.length + 1;
        if (size >= 2 << 20) await flush();
      }
    }
    await flush();
    if (unknown.isNotEmpty) warnings.add(tr('Settings this version does not know were left out ({names})', {'names': unknown.join(', ')}));
  }

  // ---- reading

  /// Looks at a backup without restoring it: its manifest. Throws [BackupException] (a passphrase is needed, is wrong, the file is damaged).
  Future<Map<String, Object?>> inspect(String path, {String? passphrase}) async {
    return _withOpened(path, passphrase, null, (archive, files) async => _manifestOf(files));
  }

  /// What is in one entry, unpacked with bounded counting and CRC-32 check.
  /// (Not [ArchiveFile.readBytes]: that keeps the unpacked bytes with the entry, and a library read
  /// entry by entry would end up whole in memory.)
  static Uint8List _bytesOf(ArchiveFile f, {int maxEntryBytes = defaultMaxEntryBytes, int maxRemainingBytes = defaultMaxTotalBytes}) {
    final buffer = OutputMemoryStream();
    _decompressChecked(f, maxEntryBytes: maxEntryBytes, maxRemainingBytes: maxRemainingBytes, buffer: buffer);
    return buffer.getBytes();
  }

  /// Decompresses [f] through a bounded counting + CRC-32 stream without keeping bytes unless [buffer] is provided.
  /// Returns the actual decompressed byte length after verifying `actualBytes == f.size` and CRC-32.
  static int _decompressChecked(
    ArchiveFile f, {
    required int maxEntryBytes,
    required int maxRemainingBytes,
    OutputMemoryStream? buffer,
  }) {
    if (f.size < 0 || f.size > maxEntryBytes) {
      throw const BackupException(BackupProblem.unsupported, 'A file in the backup is too big.');
    }
    if (f.size > maxRemainingBytes) {
      throw const BackupException(BackupProblem.unsupported, 'The backup is too big.');
    }
    final out = _BoundedCrcOutputStream(
      entryName: f.name,
      maxEntryBytes: maxEntryBytes,
      maxRemainingBytes: maxRemainingBytes,
      expectedSize: f.size,
      buffer: buffer,
    );
    try {
      f.decompress(out);
    } on BackupException {
      rethrow;
    } catch (_) {
      throw BackupException(BackupProblem.damaged, 'The backup is damaged (${f.name}).');
    }
    if (out.length != f.size) {
      throw BackupException(BackupProblem.damaged, 'The backup is damaged (${f.name}).');
    }
    if (f.crc32 != null && out.crc32 != f.crc32) {
      throw BackupException(BackupProblem.damaged, 'The backup is damaged (${f.name}).');
    }
    return out.length;
  }

  Uint8List _readEntry(ArchiveFile f) => _bytesOf(f, maxEntryBytes: maxEntryBytes, maxRemainingBytes: maxTotalBytes);

  Map<String, Object?> _manifestOf(Map<String, ArchiveFile> files) {
    final f = files['backup.json'];
    if (f == null) throw const BackupException(BackupProblem.unsupported, 'This is not a backup of the notes.');
    final manifestCap = maxEntryBytes < _maxManifestBytes ? maxEntryBytes : _maxManifestBytes;
    final Object? m;
    try {
      m = jsonDecode(utf8.decode(_bytesOf(f, maxEntryBytes: manifestCap, maxRemainingBytes: manifestCap)));
    } on BackupException {
      rethrow;
    } catch (_) {
      throw const BackupException(BackupProblem.damaged, 'The backup is damaged.');
    }
    if (m is! Map || m['format'] != formatName) throw const BackupException(BackupProblem.unsupported, 'This is not a backup of the notes.');
    if ((m['version'] as int? ?? 0) > formatVersion) throw const BackupException(BackupProblem.unsupported, 'This backup was made by a newer version of the app.');
    return m.cast<String, Object?>();
  }

  Future<File> _tempFile() async {
    final base = _temp != null ? await _temp() : await _files.supportDirectory();
    final dir = await Directory(p.join(base.path, 'backup_tmp')).create(recursive: true);
    return File(p.join(dir.path, 'restore-${DateTime.now().microsecondsSinceEpoch}.zip'));
  }

  /// Opens the backup (unsealing it into a temporary file when it is sealed), reads its directory, checks every entry, and gives [action]
  /// the entries by name. Removes the temporary file at the end.
  Future<T> _withOpened<T>(String path, String? passphrase, AiCancel? cancel, Future<T> Function(Archive archive, Map<String, ArchiveFile> files) action) async {
    final source = File(path);
    if (!await source.exists()) throw const BackupException(BackupProblem.unsupported, 'The backup file is not there.');
    final head = await source.open();
    Uint8List start;
    try {
      start = await head.read(16);
    } finally {
      await head.close();
    }
    File zipFile = source;
    File? temp;
    InputStream? input;
    try {
      if (BackupSeal.isSealed(start)) {
        if (passphrase == null || passphrase.isEmpty) throw const BackupException(BackupProblem.needsPassphrase, 'This backup is sealed: it needs its passphrase.');
        temp = await _tempFile();
        await BackupSeal.open(source, temp, passphrase);
        zipFile = temp;
      }
      // (in a browser the files are in memory, and the archive package cannot open them as streams)
      input = kIsWeb ? InputMemoryStream(await zipFile.readAsBytes()) : InputFileStream(zipFile.path);
      final Archive archive;
      try {
        archive = ZipDecoder().decodeStream(input);
      } catch (_) {
        throw const BackupException(BackupProblem.unsupported, 'This is not a backup of the notes, or it is damaged.');
      }
      if (archive.files.length > 2000000) throw const BackupException(BackupProblem.unsupported, 'The backup has too many files.');
      final files = <String, ArchiveFile>{for (final f in archive.files) if (f.isFile) f.name: f};
      _manifestOf(files);
      // reject declared sizes that exceed per-entry or cumulative caps before decompressing anything
      var declaredTotal = 0;
      for (final f in files.values) {
        if (f.size < 0 || f.size > maxEntryBytes) throw const BackupException(BackupProblem.unsupported, 'A file in the backup is too big.');
        if (f.size > maxTotalBytes - declaredTotal) throw const BackupException(BackupProblem.unsupported, 'The backup is too big.');
        declaredTotal += f.size;
      }
      // every entry is streamed once through a bounded counter and checked against its declared size and checksum, before anything is changed
      var actualTotal = 0;
      for (final f in files.values) {
        if (cancel?.cancelled ?? false) throw const BackupException(BackupProblem.cancelled, 'The restore was stopped.');
        actualTotal += _decompressChecked(f, maxEntryBytes: maxEntryBytes, maxRemainingBytes: maxTotalBytes - actualTotal);
        await Future<void>.delayed(Duration.zero);
      }
      return await action(archive, files);
    } finally {
      try {
        await input?.close();
      } catch (_) {}
      try {
        if (temp != null && await temp.exists()) {
          if (kIsWeb) {
            await temp.delete();
          } else {
            await LockRepository.wipeFile(temp.path);
          }
        }
      } catch (_) {}
    }
  }

  // ---- restoring

  Future<RestoreSummary> restore(String path, {String? passphrase, RestoreMode mode = RestoreMode.empty, AiCancel? cancel, void Function(BackupProgress)? onProgress}) {
    // (the restore writes tables directly: the lists on screen are told when it is over, also when it was stopped half way)
    return _withOpened(path, passphrase, cancel, (archive, files) => _restoreFrom(files, mode, cancel, onProgress)).whenComplete(RepoChanges.shared.announceAll);
  }

  Iterable<Map<String, Object?>> _rowsOf(Map<String, ArchiveFile> files, String name) sync* {
    final prefix = 'tables/$name/';
    final names = [for (final n in files.keys) if (n.startsWith(prefix) && n.endsWith('.jsonl')) n]..sort();
    for (final n in names) {
      final text = utf8.decode(_readEntry(files[n]!));
      for (final line in const LineSplitter().convert(text)) {
        if (line.trim().isEmpty) continue;
        final j = jsonDecode(line);
        if (j is Map) yield {for (final e in j.entries) '${e.key}': _decodeValue(e.value)};
      }
    }
  }

  Future<RestoreSummary> _restoreFrom(Map<String, ArchiveFile> files, RestoreMode mode, AiCancel? cancel, void Function(BackupProgress)? onProgress) async {
    final db = _db;
    if (mode == RestoreMode.empty) {
      final n = _count(await db.rawQuery('SELECT COUNT(*) AS n FROM notes'));
      if (n > 0) throw const BackupException(BackupProblem.libraryNotEmpty, 'The library has notes: restore into it by merging, or into an empty one.');
    }
    final meta = _rowsOf(files, 'notes_meta').toList();
    final tables = [for (final t in _tables) if (files.keys.any((n) => n.startsWith('tables/${t.name}/'))) t];
    final total = meta.length + tables.length;
    var done = 0;
    void step(String what) => onProgress?.call(BackupProgress(++done, total, what));
    final warnings = <String>[];
    var rowCount = 0;
    void check() {
      if (cancel?.cancelled ?? false) throw const BackupException(BackupProblem.cancelled, 'The restore was stopped (what was already restored stays).');
    }

    // the tables the notes point at (folders first among them); in one transaction, so that they are all in or none
    final existingTables = await _existingTables();
    final columnsOf = <String, Set<String>>{};
    for (final t in tables) {
      if (existingTables.contains(t.name)) columnsOf[t.name] = {for (final c in await db.rawQuery('PRAGMA table_info(${t.name})')) c['name'] as String};
    }
    Future<int> applyTables(bool afterNotes) async {
      var n = 0;
      await db.transaction((txn) async {
        // (a folder may come before its parent)
        await txn.execute('PRAGMA defer_foreign_keys = ON');
        for (final t in tables.where((t) => t.afterNotes == afterNotes && columnsOf.containsKey(t.name))) {
          check();
          var rows = _rowsOf(files, t.name);
          if (afterNotes) {
            // (what belongs to a note that did not come in would fail the whole step)
            final there = {for (final r in await txn.query('notes', columns: ['id'])) r['id']};
            rows = rows.where((r) => there.contains(r['note_id']));
          }
          n += await _applyTable(txn, t, columnsOf[t.name]!, rows);
          step(t.name);
        }
      });
      return n;
    }

    rowCount += await applyTables(false);
    // (a backup of a version that kept the automation rules in one list only: its rules become rules here)
    if (columnsOf.containsKey('settings')) {
      for (final r in _rowsOf(files, 'settings')) {
        if (r['key'] == AutomationRules.listKey && r['value'] is String) await AutomationRules(_notes.settings).restore(r['value'] as String);
      }
    }

    var notes = 0, lockedNotes = 0, keptLocal = 0, copies = 0;
    final folderIds = {for (final r in await db.query('folders', columns: ['id'])) r['id'] as String};
    Future<void> restoreNote(Map<String, Object?> m) async {
      final id = m['id'] as String;
      final entry = m['entry'] as String?;
      final title = (m['title'] as String?) ?? '';
      if (entry == null) {
        warnings.add(tr('{title}: it was not in the backup', {'title': title}));
        step(title);
        return;
      }
      final folder = folderIds.contains(m['folder_id']) ? m['folder_id'] as String? : null;
      final here = await db.query('notes', columns: ['id', 'title', 'updated_at', 'lock_mode', 'created_at', 'folder_id'], where: 'id = ?', whereArgs: [id]);
      final isLocked = (m['lock_mode'] as int? ?? 0) != 0;
      final theirs = m['updated_at'] as int? ?? 0;
      final file = files[entry];
      if (file == null) {
        warnings.add(tr('{title}: it was not in the backup', {'title': title}));
        step(title);
        return;
      }
      if (here.isNotEmpty) {
        final mine = here.single['updated_at'] as int;
        final mineLocked = (here.single['lock_mode'] as int) != 0;
        if (isLocked || mineLocked) {
          // (a locked note's content cannot be put side by side with another: the one that is here is never replaced)
          keptLocal++;
          if (isLocked != mineLocked || mine != theirs) warnings.add(tr('{title}: a locked note is there already, it was left as it is', {'title': title}));
          step(title);
          return;
        }
        if (mine == theirs) {
          keptLocal++;
          step(title);
          return;
        }
        final bytes = _readEntry(file);
        if (theirs > mine) {
          // the file's version is newer: what is here is kept as a copy of its own
          if (await _keepAsCopy(id, here.single, tr('(from before the restore)'), 'before')) copies++;
          await _put(id, Uint8List.fromList(bytes), m, folder, replace: true);
          notes++;
        } else {
          // what is here is newer: the file's version becomes a copy
          final copyId = _copyId(id, 'from-backup', theirs);
          if ((await db.query('notes', columns: ['id'], where: 'id = ?', whereArgs: [copyId])).isEmpty) {
            await _put(copyId, Uint8List.fromList(bytes), m, folder, replace: false, title: '${title.isEmpty ? tr('Untitled') : title} ${tr('(from the backup)')}');
            copies++;
          }
          keptLocal++;
        }
      } else if (isLocked) {
        final lock = _lockFromJson((jsonDecode(utf8.decode(_readEntry(file))) as Map).cast<String, Object?>());
        await db.insert('notes', {..._noteRow(m, id, folder, title: title), 'hlc': _versionOf(m)});
        try {
          await _notes.locks.putLock(id, lock);
        } catch (_) {
          await db.delete('notes', where: 'id = ?', whereArgs: [id]);
          rethrow;
        }
        await _comeBack(id, m);
        lockedNotes++;
        notes++;
      } else {
        await _put(id, Uint8List.fromList(_readEntry(file)), m, folder, replace: false);
        notes++;
      }
      step(title);
    }

    for (final m in meta) {
      check();
      try {
        await restoreNote(m);
      } catch (e) {
        // (one note that cannot be read costs that note only)
        warnings.add(tr('{title}: it could not be restored ({error})', {'title': (m['title'] as String?) ?? '', 'error': userMessage(e)}));
        step('');
      }
    }

    rowCount += await applyTables(true);

    // the earlier versions, after the notes they are of
    for (final m in meta) {
      check();
      final id = m['id'] as String;
      final whole = await _history.readHistory(id, (name) => files[name] == null ? null : _readEntry(files[name]!), from: tr('Backup'));
      if (!whole) warnings.add(tr('{title}: not all of its earlier versions could be restored', {'title': (m['title'] as String?) ?? ''}));
    }
    // (the study content was written into its tables directly: what shows it is told)
    LearningRepository.announce(db, {
      if (tables.any((t) => t.name == 'learning_items')) for (final r in await db.query('learning_items', distinct: true, columns: ['grp'])) r['grp'] as String,
      if (tables.any((t) => t.name == 'card_meta')) for (final r in await db.query('card_meta', columns: ['card_id'])) LearningRepository.cardGroup(r['card_id'] as String),
    });
    return RestoreSummary(notes: notes, lockedNotes: lockedNotes, keptLocal: keptLocal, conflictCopies: copies, rows: rowCount, warnings: warnings);
  }

  static String _copyId(String id, String kind, int version) =>
      'r${sha256.convert(utf8.encode('$id@$kind@$version')).bytes.take(12).map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';

  Map<String, Object?> _noteRow(Map<String, Object?> m, String id, String? folder, {String? title}) => {
        'id': id,
        'title': title ?? (m['title'] as String? ?? ''),
        'folder_id': folder,
        'favorite': m['favorite'] ?? 0,
        'lock_mode': m['lock_mode'] ?? 0,
        'deleted_at': m['deleted_at'],
        'last_opened_at': m['last_opened_at'],
        'created_at': m['created_at'] ?? 0,
        'updated_at': m['updated_at'] ?? 0,
      };

  /// Puts the note file [bytes] in as note [id] (the row is made first, without telling the screens a note was created: nothing is
  /// to react to a note that comes back from a backup), then its places and dates are set as the backup says.
  Future<void> _put(String id, Uint8List bytes, Map<String, Object?> m, String? folder, {required bool replace, String? title}) async {
    final db = _db;
    final there = await db.query('notes', columns: ['hlc'], where: 'id = ? AND hlc IS NOT NULL', whereArgs: [id]);
    final here = there.isEmpty ? 0 : wholeNumber(there.single['hlc']); // (the version that is replaced; 0: none)
    if (!replace) await db.insert('notes', _noteRow(m, id, folder, title: ''), conflictAlgorithm: ConflictAlgorithm.abort);
    try {
      await _files.restoreDeliberately(id, bytes);
      await _history.markArrived(id);
    } catch (_) {
      if (!replace) await db.delete('notes', where: 'id = ?', whereArgs: [id]);
      rethrow;
    }
    await db.update(
        'notes',
        {
          'folder_id': folder,
          'favorite': m['favorite'] ?? 0,
          'deleted_at': m['deleted_at'],
          'last_opened_at': m['last_opened_at'],
          'created_at': m['created_at'] ?? 0,
          'title': ?title,
        },
        where: 'id = ?',
        whereArgs: [id]);
    // (what the replaced note said goes out of the full-text index whatever `note_search_rows` knows of it)
    if (replace) await db.transaction((txn) => NoteTextRepository.reindexNoteFts(txn, id, scan: true));
    await _comeBack(id, m, over: here);
  }

  /// The version the sync knew a note, a folder or a graph by when it was backed up (a backup of an earlier version of the app has only its time).
  static int _versionOf(Map<String, Object?> m) {
    if (m['hlc'] case final int version) return version;
    return Hlc.fromMs(m['updated_at'] as int? ?? 0);
  }

  /// The version of something that is restored and was at [version] in the backup: that one, so that a device that has it too sees the same;
  /// but where it was deleted here meanwhile ([deletedAt], a time or a version), or replaces the version [over], one later than that. The
  /// person asked for it back: the deletion that the other devices know of, or will hear of, must not take it away again.
  static int _restored(int version, {int? deletedAt, int over = 0}) {
    final least = [over, if (deletedAt != null) Hlc.norm(deletedAt)].reduce((a, b) => a > b ? a : b);
    return least == 0 || version > least ? version : Hlc.tick(least);
  }

  static Future<int?> _deletedAt(DatabaseExecutor db, String kind, Object? id) async {
    final rows = await db.query('sync_tombstones', columns: ['deleted_at'], where: 'kind = ? AND id = ?', whereArgs: [kind, id]);
    return rows.isEmpty ? null : wholeNumber(rows.single['deleted_at']);
  }

  /// Gives the note [id], whose content is in, its time and version ([_restored]), and forgets that it was deleted.
  Future<void> _comeBack(String id, Map<String, Object?> m, {int over = 0}) => _db.transaction((txn) async {
        final version = _restored(_versionOf(m), deletedAt: await _deletedAt(txn, 'note', id), over: over);
        // (in two steps: a write of the time moves the version on by itself unless the version changes with it, see `notes_hlc_tick`)
        await txn.update('notes', {'hlc': null}, where: 'id = ?', whereArgs: [id]);
        await txn.update('notes', {'updated_at': m['updated_at'] ?? 0, 'hlc': version}, where: 'id = ?', whereArgs: [id]);
        await txn.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: ['note', id]);
      });

  /// Keeps the note [here] (a row of `notes`) as a note of its own.
  Future<bool> _keepAsCopy(String id, Map<String, Object?> here, String suffix, String kind) async {
    final db = _db;
    final copyId = _copyId(id, kind, here['updated_at'] as int);
    if ((await db.query('notes', columns: ['id'], where: 'id = ?', whereArgs: [copyId])).isNotEmpty) return false;
    final bytes = await _files.exportBytes(id);
    if (bytes == null) return false;
    final title = here['title'] as String;
    await db.insert('notes', {'id': copyId, 'title': '', 'folder_id': here['folder_id'], 'created_at': here['created_at'], 'updated_at': here['updated_at']});
    try {
      await _files.restoreInto(copyId, bytes);
    } catch (_) {
      await db.delete('notes', where: 'id = ?', whereArgs: [copyId]);
      rethrow;
    }
    await db.update('notes', {'title': '${title.isEmpty ? tr('Untitled') : title} $suffix', 'created_at': here['created_at'], 'updated_at': here['updated_at']}, where: 'id = ?', whereArgs: [copyId]);
    return true;
  }

  /// Puts the rows of one table in: a row that is not there is inserted; one that is there is replaced when the file's is newer (by
  /// [_Table.time]) and left alone otherwise (also when the table has no time).
  Future<int> _applyTable(Transaction txn, _Table t, Set<String> columns, Iterable<Map<String, Object?>> rows) async {
    var n = 0;
    for (final raw in rows) {
      if (t.name == 'settings' && SettingPolicy.excludedFromRestore('${raw['key']}')) continue;
      final row = {for (final e in raw.entries) if (columns.contains(e.key) && !t.skip.contains(e.key) && e.key != BlobColumn.forTable(t.name)?.sha) e.key: e.value};
      if (t.key.any((k) => row[k] == null)) continue;
      // (a blob is put where the app keeps them now: in the content store, with its name in the row)
      final blob = BlobColumn.forTable(t.name);
      if (blob != null && row[blob.data] is Uint8List && columns.contains(blob.sha)) row.addAll(await blob.pack(ContentStore.shared, row[blob.data] as Uint8List));
      final where = t.key.map((k) => '$k = ?').join(' AND ');
      final args = [for (final k in t.key) row[k]];
      final timeColumns = [for (final c in t.time) if (columns.contains(c)) c];
      final found = await txn.query(t.name, columns: timeColumns.isEmpty ? [t.key.first] : timeColumns, where: where, whereArgs: args);
      if (found.isEmpty) {
        final gone = t.tomb == null ? null : await _deletedAt(txn, t.tomb!, args.single);
        if (gone != null) {
          // (deleted here since: it comes back for good, as the notes do; a card has no version to say so with, see `CardSync.applyDeletions`)
          if (columns.contains('hlc')) row['hlc'] = _restored(_versionOf(row), deletedAt: gone);
          await txn.delete('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: [t.tomb, args.single]);
        }
        await txn.insert(t.name, row, conflictAlgorithm: ConflictAlgorithm.ignore);
        n++;
      } else if (timeColumns.isNotEmpty && _latest(row, timeColumns) > _latest(found.single, timeColumns)) {
        final set = {for (final e in row.entries) if (!t.key.contains(e.key)) e.key: e.value};
        if (set.isNotEmpty) await txn.update(t.name, set, where: where, whereArgs: args);
        n++;
      }
    }
    return n;
  }

  static int _latest(Map<String, Object?> row, List<String> columns) {
    var best = 0;
    for (final c in columns) {
      final v = row[c];
      if (v is num && v.toInt() > best) best = v.toInt();
    }
    return best;
  }
}

class _BoundedCrcOutputStream extends OutputStream {
  final int maxEntryBytes;
  final int maxRemainingBytes;
  final String entryName;
  final int? expectedSize;
  final OutputMemoryStream? _buffer;
  int _length = 0;
  int _crc = 0;

  _BoundedCrcOutputStream({
    required this.entryName,
    required this.maxEntryBytes,
    required this.maxRemainingBytes,
    this.expectedSize,
    OutputMemoryStream? buffer,
  })  : _buffer = buffer,
        super(byteOrder: ByteOrder.littleEndian);

  @override
  int get length => _length;

  int get crc32 => _crc;

  @override
  void clear() {
    _length = 0;
    _crc = 0;
    _buffer?.clear();
  }

  @override
  void flush() {
    _buffer?.flush();
  }

  void _count(int n) {
    if (n < 0) throw BackupException(BackupProblem.damaged, 'The backup is damaged ($entryName).');
    if (n > maxEntryBytes - _length) throw const BackupException(BackupProblem.unsupported, 'A file in the backup is too big.');
    if (n > maxRemainingBytes - _length) throw const BackupException(BackupProblem.unsupported, 'The backup is too big.');
    final expected = expectedSize;
    if (expected != null && n > expected - _length) {
      throw BackupException(BackupProblem.damaged, 'The backup is damaged ($entryName).');
    }
    _length += n;
  }

  @override
  void writeByte(int value) {
    _count(1);
    _crc = getCrc32Byte(_crc ^ 0xffffffff, value) ^ 0xffffffff;
    _buffer?.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final n = length ?? bytes.length;
    if (n < 0 || n > bytes.length) {
      throw BackupException(BackupProblem.damaged, 'The backup is damaged ($entryName).');
    }
    _count(n);
    if (n == 0) return;
    final slice = n == bytes.length
        ? bytes
        : (bytes is Uint8List ? Uint8List.sublistView(bytes, 0, n) : bytes.sublist(0, n));
    _crc = getCrc32(slice, _crc);
    _buffer?.writeBytes(slice);
  }

  @override
  void writeStream(InputStream stream) {
    final total = stream.length;
    _count(total);
    if (total == 0) return;
    const chunkSize = 64 * 1024;
    final savedPos = stream.position;
    try {
      var remaining = total;
      var offset = savedPos;
      while (remaining > 0) {
        final take = remaining < chunkSize ? remaining : chunkSize;
        final chunk = stream.subset(position: offset, length: take).toUint8List();
        _crc = getCrc32(chunk, _crc);
        _buffer?.writeBytes(chunk);
        offset += take;
        remaining -= take;
      }
    } finally {
      stream.setPosition(savedPos);
    }
  }

  @override
  Uint8List subset(int start, [int? end]) => _buffer?.subset(start, end) ?? Uint8List(0);
}

class _SealedZipSink implements ZipSink {
  final SealedWriter _w;

  _SealedZipSink(this._w);

  @override
  Future<void> write(Uint8List bytes) => _w.write(bytes);
}
