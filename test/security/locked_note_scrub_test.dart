import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/audio/sound_marks.dart';
import 'package:notes/audio/wav.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notes/data/bookmark_repository.dart';
import 'package:notes/data/database_cleanup.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/note_text_repository.dart';
import 'package:notes/data/reminder_repository.dart';
import 'package:notes/data/tag_repository.dart';
import 'package:notes/export/library_backup.dart';
import 'package:notes/history/note_history.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notes/previews/note_preview.dart';
import 'package:notes/reminders/reminder.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/quick_seal.dart';
import '../support/temp_dir.dart';

class _Vault implements PassphraseVault {
  final Map<String, String> kept = {};
  @override
  Future<String?> read(String id) async => kept[id];
  @override
  Future<void> write(String id, String s) async => kept[id] = s;
  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class _Device implements DeviceAuth {
  @override
  Future<bool> available() async => true;
  @override
  Future<bool> authenticate(String reason) async => true;
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late Database db;
  late NoteRepository repo;
  late NoteFileService files;
  late AudioRepository audio;
  late NoteHistory history;
  late NoteLockService locks;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('locked_scrub');
    db = await AppDatabase.open(path: p.join(dir.path, 'notes.db'));
    repo = NoteRepository(db);
    files = NoteFileService(repo, supportDirectory: () async => dir);
    audio = AudioRepository(db, root: () async => Directory(p.join(dir.path, 'audio')));
    files.audio = audio;
    history = NoteHistory(db, repo, supportDirectory: () async => dir);
    locks = NoteLockService(
      repo,
      files,
      deviceAuth: _Device(),
      vault: _Vault(),
      iterations: 1000,
      onSealed: (id) async {
        await history.forgetNote(id, wipe: true);
        await audio.removeAllFor(id, wipe: true);
        await NotePreviews.forget(id, supportDirectory: files.supportDirectory);
      },
    );
  });

  tearDown(() async {
    history.dispose();
    await db.close();
    await deleteTree(dir);
  });

  test('sealing a locked note purges sync_bases, note_properties, audio_marks, note_branches, previews, audio and version files', () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final lockedId = await repo.createNote(title: 'Secret Diary', id: 'note-1');
    final plainId = await repo.createNote(title: 'Public Note', id: 'note-10');

    final n = (await repo.loadNote(lockedId))!;
    n.documentText = 'Private thoughts';
    n.strokes = {
      0: [DrawingStroke(id: 's1', color: Colors.black, width: 2, points: [const Offset(1, 1), const Offset(10, 10)])],
    };
    await repo.saveNote(n);

    // Properties
    await db.insert('note_properties', {'note_id': lockedId, 'key': 'mood', 'type': 'text', 'value': 'secret', 'hlc': now, 'removed': 0});
    await db.insert('note_properties', {'note_id': plainId, 'key': 'mood', 'type': 'text', 'value': 'public', 'hlc': now, 'removed': 0});

    // Sync bases, marks, digests
    await db.insert('sync_bases', {'sha': 'base-locked-only', 'body': Uint8List.fromList([1, 2, 3])});
    await db.insert('sync_bases', {'sha': 'base-shared', 'body': Uint8List.fromList([4, 5, 6])});
    await db.insert('sync_marks', {'peer': 'peer-a', 'kind': 'note', 'id': lockedId, 'version': 10, 'meta': '', 'base': 'base-locked-only'});
    await db.insert('sync_digest', {'id': lockedId, 'version': 10, 'digest': 'dig1', 'base': 'base-locked-only'});
    await db.insert('sync_marks', {'peer': 'peer-a', 'kind': 'note', 'id': plainId, 'version': 10, 'meta': '', 'base': 'base-shared'});

    // Audio + audio_marks
    final wav = wavFromMuLaw(Uint8List.fromList(List.generate(400, (i) => 0x80 + i % 20)), 8000);
    final recLocked = await audio.add(lockedId, wav, title: 'Secret Audio');
    await audio.saveMarks(lockedId, recLocked.id, [const SoundMark('s1', 0, 120)]);
    final lockedAudioFile = (await audio.fileOf(recLocked))!;
    expect(await lockedAudioFile.exists(), isTrue);

    final recPlain = await audio.add(plainId, wav, title: 'Public Audio');
    await audio.saveMarks(plainId, recPlain.id, [const SoundMark('s2', 0, 50)]);
    final plainAudioFile = (await audio.fileOf(recPlain))!;

    // History versions + branches
    await history.snapshot(lockedId);
    await history.createBranch(lockedId, 'draft');
    await history.snapshot(lockedId);
    final lockedVersions = await history.list(lockedId);
    expect(lockedVersions.length, greaterThanOrEqualTo(2));
    final versionDir = Directory(p.join(dir.path, 'versions', lockedId));
    expect(versionDir.listSync().whereType<File>().where((f) => f.path.endsWith('.zip')).isNotEmpty, isTrue);

    await history.snapshot(plainId);

    // Preview PNGs (including a note id whose name starts with lockedId + '-' is NOT matched falsely: note-1 vs note-10)
    final previewsDir = await Directory(p.join(dir.path, 'previews')).create(recursive: true);
    final p1 = File(p.join(previewsDir.path, '$lockedId-1000.png'))..writeAsBytesSync([1, 2, 3, 4]);
    final p2 = File(p.join(previewsDir.path, '$lockedId-2000.png'))..writeAsBytesSync([5, 6, 7, 8]);
    final pPlain = File(p.join(previewsDir.path, '$plainId-1000.png'))..writeAsBytesSync([9, 10, 11]);

    // Lock and seal
    await locks.lockEncrypted(lockedId, 'correct horse');
    expect(locks.isOpen(lockedId), isFalse);

    // Sync bases & marks cleared for lockedId; shared base for plainId kept
    final marksLocked = await db.query('sync_marks', where: 'id = ?', whereArgs: [lockedId]);
    expect(marksLocked.single['base'], isNull);
    final digestLocked = await db.query('sync_digest', where: 'id = ?', whereArgs: [lockedId]);
    expect(digestLocked.single['base'], isNull);
    final remainingBases = [for (final r in await db.query('sync_bases')) r['sha']];
    expect(remainingBases, ['base-shared']);

    // Properties, audio_marks, note_audio, note_branches, note_versions purged
    expect(await db.query('note_properties', where: 'note_id = ?', whereArgs: [lockedId]), isEmpty);
    expect(await db.query('audio_marks', where: 'note_id = ?', whereArgs: [lockedId]), isEmpty);
    expect(await db.query('note_audio', where: 'note_id = ?', whereArgs: [lockedId]), isEmpty);
    expect(await db.query('note_branches', where: 'note_id = ?', whereArgs: [lockedId]), isEmpty);
    expect(await db.query('note_versions', where: 'note_id = ?', whereArgs: [lockedId]), isEmpty);

    // Files wiped & removed
    expect(await lockedAudioFile.exists(), isFalse);
    expect(versionDir.listSync().whereType<File>().where((f) => f.path.endsWith('.zip')), isEmpty);
    expect(await p1.exists(), isFalse);
    expect(await p2.exists(), isFalse);

    // Plain note data untouched
    expect(await db.query('note_properties', where: 'note_id = ?', whereArgs: [plainId]), hasLength(1));
    expect(await db.query('audio_marks', where: 'note_id = ?', whereArgs: [plainId]), hasLength(1));
    expect(await plainAudioFile.exists(), isTrue);
    expect(await history.list(plainId), hasLength(1));
    expect(await pPlain.exists(), isTrue);
  });

  test('the words of a locked note are not in the database bytes, and putting it away again does not rebuild the search index', () async {
    // (enough different words for several pages of the index: the first word of a page also stands in note_fts_idx)
    final words = [for (final c in 'abcdefghij'.split('')) for (var i = 0; i < 600; i++) '${c}qzx$i'];
    final lockedId = await repo.createNote(title: 'Diary', id: 'words-1');
    final n = (await repo.loadNote(lockedId))!;
    n.documentText = words.join(' ');
    await repo.saveNote(n);
    final other = (await repo.loadNote(await repo.createNote(title: 'Other', id: 'words-2')))!;
    other.documentText = 'ordinary words that stay searchable';
    await repo.saveNote(other);

    Future<List<String>> found() async {
      final bytes = StringBuffer();
      for (final f in [File(p.join(dir.path, 'notes.db')), File(p.join(dir.path, 'notes.db-wal'))]) {
        if (await f.exists()) bytes.write(latin1.decode(await f.readAsBytes(), allowInvalid: true));
      }
      // (one pass: to look for each of the 6000 words takes longer than a test may)
      return [for (final m in RegExp(r'[a-j]qzx\d').allMatches(bytes.toString())) m.group(0)!];
    }

    Future<List<String>> indexData() async =>
        [for (final r in await db.rawQuery('SELECT id, hex(block) AS block FROM note_fts_data ORDER BY id')) '${r['id']}:${r['block']}'];

    Future<Iterable<String>> separators() async =>
        [for (final r in await db.rawQuery('SELECT CAST(term AS TEXT) AS term FROM note_fts_idx')) r['term'] as String].where((t) => t.contains('qzx'));

    expect(await found(), isNotEmpty);
    expect(await separators(), isNotEmpty); // (else there is too little text to prove anything)
    await locks.lockEncrypted(lockedId, 'correct horse');
    expect(await found(), isEmpty);
    expect(await db.rawQuery('SELECT note_id FROM note_fts WHERE note_fts MATCH ?', ['ordinary']), hasLength(1));

    // opened and put away again: nothing of it went into the index, so there is nothing to rebuild it for
    final before = await indexData();
    expect(await locks.unlock(lockedId, 'correct horse'), isTrue);
    expect(await found(), isNotEmpty);
    await locks.seal(lockedId);
    expect(await found(), isEmpty);
    expect(await indexData(), before);
    expect(await db.query('note_fts', where: 'note_id = ?', whereArgs: [lockedId]), isEmpty);
    expect(await separators(), isEmpty);
  });

  test('a note left open when the app stopped is taken out of the database bytes at the next start', () async {
    final words = [for (final c in 'abcdefghij'.split('')) for (var i = 0; i < 600; i++) '${c}qzx$i'];
    final id = await repo.createNote(title: 'Diary', id: 'words-4');
    await locks.lockEncrypted(id, 'correct horse');
    expect(await locks.unlock(id, 'correct horse'), isTrue);
    final n = (await repo.loadNote(id))!;
    n.documentText = words.join(' ');
    await repo.saveNote(n);
    await db.close(); // (the app stops with the note open)

    db = await AppDatabase.open(path: p.join(dir.path, 'notes.db'));
    repo = NoteRepository(db);
    final next = NoteLockService(repo, NoteFileService(repo, supportDirectory: () async => dir), deviceAuth: _Device(), vault: _Vault(), iterations: 1000);
    await next.startup();

    expect((await repo.locks.lockRow(id))!.open, isFalse);
    final bytes = StringBuffer();
    for (final f in [File(p.join(dir.path, 'notes.db')), File(p.join(dir.path, 'notes.db-wal'))]) {
      if (await f.exists()) bytes.write(latin1.decode(await f.readAsBytes(), allowInvalid: true));
    }
    final all = bytes.toString();
    expect([for (final w in words) if (all.contains(w)) w], isEmpty);
  });

  test('a passage edited away before the note was locked is not in the database bytes', () async {
    final words = [for (final c in 'abcdefghij'.split('')) for (var i = 0; i < 300; i++) '${c}qzx$i'];
    final id = await repo.createNote(title: 'Diary', id: 'words-5');
    final n = (await repo.loadNote(id))!;
    n.documentText = words.join(' ');
    await repo.saveNote(n);
    // taken out bit by bit, as typing does it, until nothing of it is left
    for (var end = words.length; end >= 0; end -= 100) {
      n.documentText = 'kept ${words.take(end).join(' ')}';
      await repo.saveNote(n);
    }
    await locks.lockEncrypted(id, 'correct horse');
    expect(await DatabaseCleanup.due(db), isTrue);
    final bytes = StringBuffer();
    for (final f in [File(p.join(dir.path, 'notes.db')), File(p.join(dir.path, 'notes.db-wal'))]) {
      if (await f.exists()) bytes.write(latin1.decode(await f.readAsBytes(), allowInvalid: true));
    }
    final all = bytes.toString();
    expect([for (final w in words) if (all.contains(w)) w], isEmpty);
  });

  test('rows of a locked note that are still in the search index are taken out of its shadow tables too', () async {
    final id = await repo.createNote(title: 'Diary', id: 'words-3');
    await locks.lockEncrypted(id, 'correct horse');
    expect(await NoteTextRepository.lockedBefore(db, id), isTrue);
    await db.insert('note_fts', {'note_id': id, 'place': 'document', 'page': 0, 'text': 'aqzxleftover'});
    await NoteTextRepository.purgeNoteFts(db, id);
    final blocks = [for (final r in await db.rawQuery('SELECT block FROM note_fts_data')) latin1.decode(r['block'] as List<int>, allowInvalid: true)];
    expect(blocks.where((b) => b.contains('qzx')), isEmpty);
  });

  test('LibraryBackup redacts locked note titles, tags, bookmarks, reminders and Drive OAuth client settings', () async {
    final lockedId = await repo.createNote(title: 'Secret Note Title', id: 'locked-1');
    final plainId = await repo.createNote(title: 'Public Note Title', id: 'plain-1');
    final n = (await repo.loadNote(lockedId))!;
    n.documentText = 'Hidden text';
    await repo.saveNote(n);

    // Lock and then unlock it so its plaintext title is present in the notes table at backup time
    await locks.lockEncrypted(lockedId, 'passphrase');
    expect(await locks.unlock(lockedId, 'passphrase'), isTrue);
    expect((await repo.loadNote(lockedId))!.title, 'Secret Note Title');

    final tags = TagRepository(db);
    await tags.setTags(lockedId, ['secret-tag']);
    await tags.setTags(plainId, ['public-tag']);

    final bookmarks = BookmarkRepository(db);
    await bookmarks.toggle(lockedId, 0);
    await bookmarks.setLabel(lockedId, 0, 'Secret Bookmark');
    await bookmarks.toggle(plainId, 0);
    await bookmarks.setLabel(plainId, 0, 'Public Bookmark');

    final reminders = ReminderRepository(db);
    final at = DateTime(2026, 12, 20, 9);
    await reminders.add(kind: ReminderKind.note, refId: lockedId, title: 'Secret Reminder', at: at);
    await reminders.add(kind: ReminderKind.note, refId: plainId, title: 'Public Reminder', at: at);
    await reminders.add(kind: ReminderKind.custom, title: 'Custom Reminder', at: at);

    await repo.settings.set('google_drive_client_id', 'client-id-123');
    await repo.settings.set('googledrive_client_id', 'client-id-456 client-secret-789');
    await repo.settings.set('google_drive_client_secret', 'secret-xyz');
    await repo.settings.set('app_accent', '42');

    expect(isSecretSetting('google_drive_client_id'), isTrue);
    expect(isSecretSetting('googledrive_client_id'), isTrue);
    expect(isSecretSetting('google_drive_client_secret'), isTrue);

    final backupPath = p.join(dir.path, 'backup.notationbackup');
    final backup = LibraryBackup(repo, files)..sealKdf = quickSealKdf;
    await backup.write(backupPath);

    final archive = ZipDecoder().decodeBytes(File(backupPath).readAsBytesSync());
    final allText = archive.files.map((f) => latin1.decode(f.readBytes()!, allowInvalid: true)).join('\n');

    expect(allText.contains('Secret Note Title'), isFalse);
    expect(allText.contains('secret-tag'), isFalse);
    expect(allText.contains('Secret Bookmark'), isFalse);
    expect(allText.contains('Secret Reminder'), isFalse);
    expect(allText.contains('google_drive_client_id'), isFalse);
    expect(allText.contains('googledrive_client_id'), isFalse);
    expect(allText.contains('google_drive_client_secret'), isFalse);
    expect(allText.contains('client-id-123'), isFalse);
    expect(allText.contains('client-id-456'), isFalse);

    expect(allText.contains('Public Note Title'), isTrue);
    expect(allText.contains('public-tag'), isTrue);
    expect(allText.contains('Public Bookmark'), isTrue);
    expect(allText.contains('Public Reminder'), isTrue);
    expect(allText.contains('Custom Reminder'), isTrue);
    expect(allText.contains('app_accent'), isTrue);

    // Specifically check notes_meta scrubbed locked note title to ''
    final metaEntries = archive.files.where((f) => f.name.startsWith('tables/notes_meta/')).toList();
    expect(metaEntries, isNotEmpty);
    final metaRows = [
      for (final f in metaEntries)
        for (final line in const LineSplitter().convert(utf8.decode(f.readBytes()!)))
          if (line.trim().isNotEmpty) jsonDecode(line) as Map<String, dynamic>,
    ];
    final lockedMeta = metaRows.singleWhere((r) => r['id'] == lockedId);
    expect(lockedMeta['title'], '');
    final plainMeta = metaRows.singleWhere((r) => r['id'] == plainId);
    expect(plainMeta['title'], 'Public Note Title');
  });
}
