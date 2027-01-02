import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/text_provider.dart' show AiCancel;
import 'package:notation_content/audio/sound_marks.dart';
import 'package:notes/audio/wav.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/automation_rules.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notes/data/database_cleanup.dart';
import 'package:notation_content/data/note_file.dart' show sameNoteContent;
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/tag_repository.dart';
import 'package:notes/export/library_backup.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../support/quick_seal.dart';
import '../support/temp_dir.dart';
import 'package:notes/util/backup_zip.dart';

/// Counts the note files that exist at once: one is made, then written into the backup and dropped.
class _Counting extends NoteFileService {
  _Counting(super.notes, {required super.supportDirectory});
  int live = 0, peak = 0, made = 0;

  // (the backup reads one note, streams its file in and drops it: it is "made" when it is read)
  @override
  Future<Future<void> Function(ZipSink)?> prepareExport(String noteId, {bool locked = false}) async {
    final write = await super.prepareExport(noteId, locked: locked);
    if (write != null) {
      made++;
      peak = max(peak, ++live);
    }
    return write;
  }
}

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

class _Lib {
  final Directory dir;
  final Database db;
  final NoteRepository repo;
  final _Counting files;
  late final LibraryBackup backup = LibraryBackup(repo, files)..sealKdf = quickSealKdf;

  _Lib(this.dir, this.db, this.repo, this.files);

  static Future<_Lib> make(String name, Directory root) async {
    final dir = await Directory('${root.path}/$name').create(recursive: true);
    final db = await AppDatabase.open(path: '${dir.path}/n.db');
    final repo = NoteRepository(db);
    return _Lib(dir, db, repo, _Counting(repo, supportDirectory: () async => dir));
  }

  NoteLockService locks() => NoteLockService(repo, files, deviceAuth: _Device(), vault: _Vault(), iterations: 1000);

  Future<List<Map<String, Object?>>> rows(String table, [String order = 'rowid']) => db.rawQuery('SELECT * FROM $table ORDER BY $order');
}

const secretPhrase = 'Dear diary, my very secret phrase';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  setUp(() async => root = await Directory.systemTemp.createTemp('libbackup'));
  tearDown(() => deleteTree(root));

  /// A library with notes of several kinds and rows in the other tables.
  Future<_Lib> populated(String name, {bool locked = true}) async {
    final lib = await _Lib.make(name, root);
    final repo = lib.repo;
    final folder = await repo.createFolder('School');
    final pic = File('${lib.dir.path}/pic.png')..writeAsBytesSync(List.generate(5000, (i) => (i * 7) % 251));
    final a = await repo.createNote(title: 'Maths', folderId: folder, id: 'note-a');
    final na = (await repo.loadNote(a))!;
    na.documentText = 'Hello world from the maths note';
    na.strokes = {
      0: [DrawingStroke(id: 's1', color: Colors.red, width: 3, points: [const Offset(1, 1), const Offset(20, 30)])],
    };
    na.images = {
      0: [ImageItem(id: 'im', path: pic.path, position: const Offset(5, 5), size: const Size(40, 30))],
    };
    await repo.saveNote(na);
    await repo.setFavorite(a, true);
    await repo.createNote(title: 'Plain', id: 'note-b');
    await repo.createNote(title: 'Trashed', id: 'note-t');
    await repo.trashNote('note-t');
    await TagRepository(lib.db).setTags(a, ['school/maths']);
    if (locked) {
      final id = await repo.createNote(title: 'Diary', id: 'note-l');
      final n = (await repo.loadNote(id))!;
      n.documentText = secretPhrase;
      await repo.saveNote(n);
      final service = lib.locks();
      await service.lockEncrypted(id, 'open sesame');
      // (left open on purpose: its content is in the database in plain now, and must still not be written out)
      expect(await service.unlock(id, 'open sesame'), isTrue);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    await lib.db.insert('tasks', {'id': 't1', 'title': 'Hand in', 'due_date': '2026-12-01', 'created_at': now, 'dirty': 0});
    await lib.db.insert('tasks', {'id': 't2', 'title': 'Done one', 'done_at': now, 'created_at': now - 5});
    await lib.db.insert('review_cards', {'id': 'c1', 'source': 'note-a', 'front': 'Q', 'back': 'A', 'due': now, 'created_at': now});
    await lib.db.insert('review_log', {'card_id': 'c1', 'at': now, 'recall': 3});
    await lib.db.insert('reminders', {'id': 'r1', 'kind': 'custom', 'title': 'Call', 'at': now, 'created_at': now});
    await lib.db.insert('local_calendars', {'id': 'cal', 'name': 'Mine', 'updated_at': now});
    await lib.db.insert('local_events', {'id': 'ev', 'calendar_id': 'cal', 'title': 'Exam', 'start_at': now, 'end_at': now + 1000, 'updated_at': now});
    await lib.db.insert('styles', {'scope': 'day', 'key': '2026-12-01', 'emoji': 'x'});
    await lib.db.insert('card_pictures', {'id': 'p1', 'png': Uint8List.fromList([1, 2, 3, 0, 255]), 'width': 1, 'height': 1});
    await repo.settings.set('app_accent', '123');
    await repo.settings.set('automations', '[{"id":"1"}]');
    await repo.settings.set('ai_openai_token', 'sk-SECRET');
    await repo.settings.set('sync_devices', 'paired');
    await repo.settings.set('lock_guess:note-l', '3');
    return lib;
  }

  Future<void> expectSameLibrary(_Lib a, _Lib b) async {
    final listB = await b.repo.listNotes();
    for (final n in listB) {
      if (n.lockMode != 0) expect(n.title, '');
    }
    List<Object?> listed(List<dynamic> l) =>
        [for (final n in l) (n.id, n.lockMode != 0 ? '' : n.title, n.folderId, n.favorite, n.lockMode)]..sort((x, y) => '$x'.compareTo('$y'));
    expect(listed(listB), listed(await a.repo.listNotes()));
    for (final n in await a.repo.listNotes()) {
      if (n.lockMode != 0) continue;
      final x = await a.files.exportBytes(n.id);
      final y = await b.files.exportBytes(n.id);
      expect(sameNoteContent(x!, y!), isTrue, reason: n.title);
      expect(await b.repo.noteTimes(n.id), await a.repo.noteTimes(n.id));
    }
    for (final t in ['tasks', 'review_cards', 'review_log', 'reminders', 'local_calendars', 'local_events', 'styles', 'card_pictures', 'folders', 'note_tags']) {
      expect(await b.rows(t), await a.rows(t), reason: t);
    }
    // settings: the same minus the secrets and what is of the device (whether its database file is still to be cleaned)
    Map<String, Object?> safe(List<Map<String, Object?>> r) => {
      for (final e in r)
        if (!isSecretSetting(e['key'] as String) && e['key'] != DatabaseCleanup.stateKey) e['key'] as String: e['value'],
    };
    expect(safe(await b.rows('settings')), safe(await a.rows('settings')));
    expect((await b.rows('settings')).where((r) => isSecretSetting(r['key'] as String) && r['key'] != DatabaseCleanup.stateKey), isEmpty);
    // the trash too
    expect(await b.db.query('notes', columns: ['id'], where: 'deleted_at IS NOT NULL'), await a.db.query('notes', columns: ['id'], where: 'deleted_at IS NOT NULL'));
  }

  test('a backup restored into an empty library gives the same notes, files and rows', () async {
    final a = await populated('a');
    final b = await _Lib.make('b', root);
    final summary = await a.backup.write('${root.path}/out/all.notationbackup');
    expect(summary.notes, 4);
    expect(summary.lockedNotes, 1);
    expect(summary.sealed, isFalse);
    final result = await b.backup.restore(summary.path);
    expect(result.notes, 4);
    expect(result.lockedNotes, 1);
    await expectSameLibrary(a, b);
    // the locked note is its sealed record, and opens with its passphrase on the other library
    expect((await b.repo.locks.lockRow('note-l'))!.data, (await a.repo.locks.lockRow('note-l'))!.data);
    expect(await b.db.query('notes', columns: ['title', 'document_text'], where: 'id = ?', whereArgs: ['note-l']), [
      {'title': '', 'document_text': ''}
    ]);
    final service = b.locks();
    expect(await service.unlock('note-l', 'wrong'), isFalse);
    expect(await service.unlock('note-l', 'open sesame'), isTrue);
    final unlocked = (await b.repo.loadNote('note-l'))!;
    expect(unlocked.title, 'Diary');
    expect(unlocked.documentText, secretPhrase);
    // nothing is left of the work: no .part file, no unsealed copy
    expect(Directory('${root.path}/out').listSync().map((f) => f.path.split(RegExp(r'[/\\]')).last), ['all.notationbackup']);
  });

  test('a source whose key has the word of a secret in it is in the backup and comes back', () async {
    final a = await _Lib.make('a', root);
    final b = await _Lib.make('b', root);
    const sources = {'cite:passweg2019': '{"title":"One"}', 'cite:tokenization2021': '{"title":"Two"}', 'cite:private2018': '{"title":"Three"}', 'cite:smith2020': '{"title":"Four"}'};
    for (final e in sources.entries) {
      await a.repo.settings.set(e.key, e.value);
    }
    await a.repo.settings.set('caldav_password', 'hunter2');
    final summary = await a.backup.write('${root.path}/out/sources.notationbackup');
    await b.backup.restore(summary.path);
    expect(await b.repo.settings.withPrefix('cite:'), sources);
    expect(await b.repo.settings.get('caldav_password'), isNull);
  });

  test('a backup keeps the marks of a recording: the follow-along works after a restore', () async {
    final a = await _Lib.make('a', root);
    final b = await _Lib.make('b', root);
    final audioA = AudioRepository(a.db, root: () async => Directory('${a.dir.path}/audio'));
    final audioB = AudioRepository(b.db, root: () async => Directory('${b.dir.path}/audio'));
    a.files.audio = audioA;
    b.files.audio = audioB;
    await a.repo.createNote(title: 'Lecture', id: 'note-r');
    await a.repo.saveNote((await a.repo.loadNote('note-r'))!..strokes[0] = [DrawingStroke(id: 's1', color: Colors.red, width: 3, points: [const Offset(1, 1), const Offset(20, 30)])]);
    final rec = await audioA.add('note-r', wavFromMuLaw(Uint8List.fromList(List.generate(800, (i) => 0x80 + i % 40)), 8000), title: 'L');
    await audioA.saveMarks('note-r', rec.id, [const SoundMark('s1', 0, 250)]);
    final summary = await a.backup.write('${root.path}/out/rec.notationbackup');
    await b.backup.restore(summary.path);
    final marks = await audioB.marksOf('note-r');
    expect(marks['s1']!.offsetMs, 250);
    expect(SoundTimeline(rec.id, marks).isEmpty, isFalse);
  });

  test('a locked note is never written out in plain', () async {
    final a = await populated('a');
    final path = '${root.path}/locked.notationbackup';
    await a.backup.write(path);
    final bytes = File(path).readAsBytesSync();
    expect(latin1.decode(bytes, allowInvalid: true).contains(secretPhrase), isFalse);
    final archive = ZipDecoder().decodeBytes(bytes);
    expect(archive.files.any((f) => f.name.startsWith('notes/') && f.name.contains('note-l')), isFalse);
    for (final f in archive.files) {
      expect(latin1.decode(f.readBytes()!, allowInvalid: true).contains(secretPhrase), isFalse, reason: f.name);
    }
    final lock = archive.files.singleWhere((f) => f.name.startsWith('locks/'));
    expect(jsonDecode(utf8.decode(lock.readBytes()!)), containsPair('mode', 2));
    // the secrets of the settings are not in it either
    final all = archive.files.map((f) => latin1.decode(f.readBytes()!, allowInvalid: true)).join();
    expect(all.contains('sk-SECRET'), isFalse);
    expect(all.contains('paired'), isFalse);
    expect(all.contains('app_accent'), isTrue);
  });

  test('a sealed backup restores with its passphrase, and is not readable without it', () async {
    final a = await populated('a');
    final b = await _Lib.make('b', root);
    a.backup.sealChunk = 4096; // (many pieces)
    final path = '${root.path}/sealed.notationbackup';
    final summary = await a.backup.write(path, passphrase: 'correct horse');
    expect(summary.sealed, isTrue);
    final raw = File(path).readAsBytesSync();
    expect(latin1.decode(raw, allowInvalid: true).contains('note-a'), isFalse);
    expect(latin1.decode(raw, allowInvalid: true).contains('Hello world'), isFalse);
    expect(raw.sublist(0, 8), 'NTNBKUP1'.codeUnits);
    await expectLater(b.backup.restore(path), throwsA(isA<BackupException>().having((e) => e.problem, 'problem', BackupProblem.needsPassphrase)));
    await expectLater(b.backup.restore(path, passphrase: 'wrong'), throwsA(isA<BackupException>().having((e) => e.problem, 'problem', BackupProblem.wrongPassphrase)));
    // nothing was restored, and no unsealed copy is left
    expect(await b.repo.listNotes(), isEmpty);
    expect(await b.rows('tasks'), isEmpty);
    expect(await b.rows('settings'), isEmpty);
    final tmp = Directory('${b.dir.path}/backup_tmp');
    expect(!tmp.existsSync() || tmp.listSync().isEmpty, isTrue);
    expect((await b.backup.inspect(path, passphrase: 'correct horse'))['format'], LibraryBackup.formatName);
    await b.backup.restore(path, passphrase: 'correct horse');
    await expectSameLibrary(a, b);
  });

  test('a sealed backup that was cut short, reordered or changed is refused, and nothing is restored', () async {
    final a = await populated('a', locked: false);
    a.backup.sealChunk = 2048;
    final path = '${root.path}/sealed.notationbackup';
    await a.backup.write(path, passphrase: 'pw');
    final raw = File(path).readAsBytesSync();
    // the pieces: where each starts
    final starts = <int>[];
    var at = 33;
    while (at < raw.length) {
      starts.add(at);
      at += 4 + (ByteData.sublistView(raw, at, at + 4).getUint32(0) & 0x7fffffff);
    }
    expect(at, raw.length);
    expect(starts.length, greaterThan(4));
    Future<void> refuses(String name, List<int> bytes, BackupProblem problem) async {
      final b = await _Lib.make('b-$name', root);
      final f = File('${root.path}/$name.notationbackup')..writeAsBytesSync(bytes);
      await expectLater(b.backup.restore(f.path, passphrase: 'pw'), throwsA(isA<BackupException>().having((e) => e.problem, name, problem)), reason: name);
      expect(await b.repo.listNotes(), isEmpty, reason: name);
      expect(await b.rows('settings'), isEmpty, reason: name);
    }

    await refuses('cut-in-a-piece', raw.sublist(0, raw.length - 10), BackupProblem.damaged);
    // cut exactly between two pieces: every piece is whole, but the last one is not there
    await refuses('cut-at-a-piece', raw.sublist(0, starts.last), BackupProblem.damaged);
    await refuses('cut-two-pieces', raw.sublist(0, starts[starts.length - 3]), BackupProblem.damaged);
    // two pieces swapped
    final swapped = Uint8List.fromList(raw);
    final p1 = starts[1], p2 = starts[2], p3 = starts[3];
    swapped.setRange(p1, p3, [...raw.sublist(p2, p3), ...raw.sublist(p1, p2)]);
    await refuses('swapped', swapped, BackupProblem.damaged);
    // a bit flipped in a later piece
    final flipped = Uint8List.fromList(raw);
    flipped[starts[3] + 40] ^= 1;
    await refuses('flipped', flipped, BackupProblem.damaged);
    // junk after the end
    await refuses('trailing', [...raw, 1, 2, 3], BackupProblem.damaged);
    // a header changed to ask for other passes (3 instead of 1, a cost that is allowed): the key is wrong
    final header = Uint8List.fromList(raw);
    expect(header[10], 1);
    header[10] = 3;
    await refuses('header', header, BackupProblem.wrongPassphrase);
  });

  test('a backup that is not complete or not ours is refused', () async {
    final b = await _Lib.make('b', root);
    final junk = File('${root.path}/junk')..writeAsBytesSync(List.filled(100, 7));
    await expectLater(b.backup.restore(junk.path), throwsA(isA<BackupException>().having((e) => e.problem, 'p', BackupProblem.unsupported)));
    // a zip without the manifest
    final other = File('${root.path}/other.zip')..writeAsBytesSync(ZipEncoder().encodeBytes(Archive()..addFile(ArchiveFile.bytes('x.txt', [1, 2, 3]))));
    await expectLater(b.backup.restore(other.path), throwsA(isA<BackupException>().having((e) => e.problem, 'p', BackupProblem.unsupported)));
    await expectLater(b.backup.restore('${root.path}/missing'), throwsA(isA<BackupException>()));
  });

  test('an empty restore is refused when the library has notes', () async {
    final a = await populated('a', locked: false);
    final b = await _Lib.make('b', root);
    await b.repo.createNote(title: 'Mine');
    final path = '${root.path}/x.notationbackup';
    await a.backup.write(path);
    await expectLater(b.backup.restore(path), throwsA(isA<BackupException>().having((e) => e.problem, 'p', BackupProblem.libraryNotEmpty)));
    expect((await b.repo.listNotes()).length, 1);
  });

  test('a merge keeps the newer version of a note and makes the other a copy', () async {
    final a = await populated('a', locked: false);
    final b = await _Lib.make('b', root);
    final first = '${root.path}/first.notationbackup';
    await a.backup.write(first);
    await b.backup.restore(first);
    // here a note is edited after the backup: it is the newer
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final nb = (await b.repo.loadNote('note-a'))!;
    nb.documentText = 'Changed here';
    await b.repo.saveNote(nb);
    final merged = await b.backup.restore(first, mode: RestoreMode.merge);
    expect(merged.conflictCopies, 1);
    expect(merged.keptLocal, 3);
    expect((await b.repo.loadNote('note-a'))!.documentText, 'Changed here');
    final copies = [for (final n in await b.repo.listNotes()) if (n.title.contains('(from the backup)')) n];
    expect(copies.length, 1);
    expect((await b.repo.loadNote(copies.single.id))!.documentText, 'Hello world from the maths note');
    // and again: the same copy, not a second one
    await b.backup.restore(first, mode: RestoreMode.merge);
    expect((await b.repo.listNotes()).where((n) => n.title.contains('(from the backup)')).length, 1);

    // the backup is the newer one for another note: what is here becomes the copy
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final nbPlain = (await a.repo.loadNote('note-b'))!;
    nbPlain.documentText = 'Newer in the backup';
    await a.repo.saveNote(nbPlain);
    await a.repo.settings.set('app_accent', '999');
    final second = '${root.path}/second.notationbackup';
    await a.backup.write(second);
    final again = await b.backup.restore(second, mode: RestoreMode.merge);
    expect(again.conflictCopies, greaterThanOrEqualTo(1));
    expect((await b.repo.loadNote('note-b'))!.documentText, 'Newer in the backup');
    final before = [for (final n in await b.repo.listNotes()) if (n.title.contains('(from before the restore)')) n];
    expect(before.length, 1);
    expect((await b.repo.loadNote(before.single.id))!.documentText, '');
    // rows: the newer setting came in, and a row only here stays
    expect((await b.repo.settings.get('app_accent')), '999');
    await b.repo.settings.set('only_here', '1');
    await b.backup.restore(second, mode: RestoreMode.merge);
    expect(await b.repo.settings.get('only_here'), '1');
    // a task that is newer here is not replaced by the backup's
    await b.db.update('tasks', {'title': 'Edited here', 'done_at': DateTime.now().millisecondsSinceEpoch + 100000}, where: 'id = ?', whereArgs: ['t1']);
    await b.backup.restore(second, mode: RestoreMode.merge);
    expect((await b.db.query('tasks', where: 'id = ?', whereArgs: ['t1'])).single['title'], 'Edited here');
  });

  test('a key nothing declares is left out and the backup says so; a restore keeps one that an older backup holds', () async {
    final a = await _Lib.make('a', root);
    final b = await _Lib.make('b', root);
    await a.repo.settings.set('app_accent', '7');
    await a.repo.settings.set('made_up_thing', '1');
    await a.repo.settings.set('made_up_token', 'sk-SECRET');
    final path = '${root.path}/out/unknown.notationbackup';
    final summary = await a.backup.write(path);
    expect(summary.warnings.single, contains('made_up_thing'));
    expect(summary.warnings.single, isNot(contains('made_up_token')));
    await b.backup.restore(path, mode: RestoreMode.merge);
    expect(await b.repo.settings.get('app_accent'), '7');
    expect(await b.repo.settings.get('made_up_thing'), isNull);
    expect(await b.repo.settings.get('made_up_token'), isNull);
  });

  test('the automation rules of a backup that kept them in one list become rules, also where one was deleted since', () async {
    final a = await _Lib.make('a', root);
    final b = await _Lib.make('b', root);
    const rule = '{"id":"1","event":"appStarted","action":"addTask","params":{"title":"x"}}';
    await a.repo.settings.set('automations', '[$rule]');
    final path = '${root.path}/out/rules.notationbackup';
    await a.backup.write(path);
    final rules = AutomationRules(b.repo.settings);
    await rules.put('2', {'id': '2', 'event': 'appStarted', 'action': 'addTask', 'params': const <String, String>{}});
    await rules.publish();
    await b.backup.restore(path, mode: RestoreMode.merge);
    expect((await rules.all()).keys, ['1', '2']);
    await rules.delete('1');
    await rules.publish();
    await b.backup.restore(path, mode: RestoreMode.merge);
    expect((await rules.all()).keys, ['1', '2']);
    expect(await b.repo.settings.get('automations'), contains('"id":"1"'));
  });

  test('a locked note that is there already is never replaced by a merge', () async {
    final a = await populated('a');
    final path = '${root.path}/x.notationbackup';
    await a.backup.write(path);
    final before = (await a.repo.locks.lockRow('note-l'))!.data;
    final merged = await a.backup.restore(path, mode: RestoreMode.merge);
    expect(merged.conflictCopies, 0);
    expect((await a.repo.locks.lockRow('note-l'))!.data, before);
  });

  test('a backup is written streaming: one note file at a time, and a stopped one leaves nothing', () async {
    final lib = await _Lib.make('big', root);
    final pic = File('${lib.dir.path}/big.png')..writeAsBytesSync(Uint8List.fromList(List.generate(2 * 1024 * 1024, (i) => Random(i ~/ 4096).nextInt(256))));
    for (var i = 0; i < 50; i++) {
      final id = await lib.repo.createNote(title: 'Note $i', id: 'n$i');
      final n = (await lib.repo.loadNote(id))!;
      n.images = {
        0: [ImageItem(id: 'p', path: pic.path, position: Offset.zero, size: const Size(10, 10))],
      };
      await lib.repo.saveNote(n);
    }
    // each note file leaves memory as soon as it is in the zip
    lib.backup.onEntryWritten = (entry, bytes) {
      if (entry.endsWith('.notation')) lib.files.live--;
    };
    final path = '${root.path}/big.notationbackup';
    final summary = await lib.backup.write(path, passphrase: 'pw');
    expect(lib.files.made, 50);
    expect(lib.files.peak, 1);
    expect(summary.bytes, greaterThan(50 * 2 * 1024 * 1024 ~/ 2));
    // reading it back goes entry by entry as well
    final b = await _Lib.make('b', root);
    await b.backup.restore(path, passphrase: 'pw');
    expect((await b.repo.listNotes()).length, 50);

    // stopped: no file, no part
    final cancel = AiCancel()..cancel();
    await expectLater(lib.backup.write('${root.path}/stopped.notationbackup', cancel: cancel), throwsA(isA<BackupException>().having((e) => e.problem, 'p', BackupProblem.cancelled)));
    expect(File('${root.path}/stopped.notationbackup').existsSync(), isFalse);
    expect(File('${root.path}/stopped.notationbackup.part').existsSync(), isFalse);
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('a zip with ZIP64 records reads back', () async {
    final a = await populated('a', locked: false);
    a.backup.zip64At = 0; // (every entry is written as if it were far into a big file)
    final b = await _Lib.make('b', root);
    final path = '${root.path}/z.notationbackup';
    await a.backup.write(path);
    await b.backup.restore(path);
    await expectSameLibrary(a, b);
  });

  test('backups into a folder are named by the time, and only the last few are kept', () async {
    final a = await populated('a', locked: false);
    var t = DateTime(2026, 12, 1, 8);
    final timed = LibraryBackup(a.repo, a.files, now: () => t)..sealKdf = quickSealKdf;
    final dir = '${root.path}/auto';
    await File('$dir/notes.txt').create(recursive: true);
    for (var i = 0; i < 4; i++) {
      t = t.add(const Duration(days: 1));
      await timed.writeInto(dir, keep: 2);
    }
    final names = Directory(dir).listSync().map((f) => f.path.split(RegExp(r'[/\\]')).last).toList()..sort();
    expect(names, ['notation-backup-2026-12-04-080000.notationbackup', 'notation-backup-2026-12-05-080000.notationbackup', 'notes.txt']);
  });

  test('which settings are secrets', () {
    for (final k in ['ai_openai_token', 'caldav_password', 'mcp_token', 'sync_devices', 'sync_cloud_on', 'lock_guess:x', 'profile_id', 'x_secret', 'ice_relay_user', 'sync_signin_verifier', 'api_key', 'onedrive_share_links']) {
      expect(isSecretSetting(k), isTrue, reason: k);
    }
    for (final k in ['app_accent', 'automations', 'keyboard_shortcuts', 'toolbar_layout', 'features_enabled', 'ai_enabled', 'card_retention']) {
      expect(isSecretSetting(k), isFalse, reason: k);
    }
  });

  test('a backup ZIP whose deflated payload exceeds its declared size or caps is rejected', () async {
    Uint8List patchUncompressedSize(Uint8List zip, String targetName, int fakeSize) {
      final out = Uint8List.fromList(zip);
      final bd = ByteData.sublistView(out);
      final target = utf8.encode(targetName);
      var patched = 0;
      for (var i = 0; i <= out.length - 30; i++) {
        final sig = bd.getUint32(i, Endian.little);
        if (sig == 0x04034b50) {
          final fnLen = bd.getUint16(i + 26, Endian.little);
          if (i + 30 + fnLen <= out.length && latin1.decode(out.sublist(i + 30, i + 30 + fnLen)) == latin1.decode(target)) {
            expect(bd.getUint16(i + 6, Endian.little) & 0x08, 0);
            bd.setUint32(i + 22, fakeSize, Endian.little);
            patched++;
          }
        } else if (sig == 0x02014b50 && i <= out.length - 46) {
          final fnLen = bd.getUint16(i + 28, Endian.little);
          if (i + 46 + fnLen <= out.length && latin1.decode(out.sublist(i + 46, i + 46 + fnLen)) == latin1.decode(target)) {
            bd.setUint32(i + 24, fakeSize, Endian.little);
            patched++;
          }
        }
      }
      expect(patched, 2, reason: 'expected both local and central directory headers for $targetName');
      return out;
    }

    final manifest = jsonEncode({
      'format': LibraryBackup.formatName,
      'version': LibraryBackup.formatVersion,
      'counts': {'notes': 0, 'lockedNotes': 0, 'tables': <String, int>{}},
    });
    final archive = Archive()
      ..addFile(ArchiveFile.string('backup.json', manifest))
      ..addFile(ArchiveFile.bytes('bomb.bin', Uint8List(2 * 1024 * 1024)));
    final honestZip = Uint8List.fromList(ZipEncoder().encodeBytes(archive));
    final b = await _Lib.make('bomb', root);

    // 1. Declared size smaller than actual deflated payload (2 MiB claiming 10 bytes)
    final bombFile = File('${root.path}/bomb.notationbackup')..writeAsBytesSync(patchUncompressedSize(honestZip, 'bomb.bin', 10));
    await expectLater(
      b.backup.restore(bombFile.path),
      throwsA(isA<BackupException>().having((e) => e.problem, 'problem', BackupProblem.damaged)),
    );
    expect(await b.repo.listNotes(), isEmpty);

    // 2. Declared size larger than actual deflated payload (claiming 3 MiB for 2 MiB)
    final inflatedSizeFile = File('${root.path}/short.notationbackup')
      ..writeAsBytesSync(patchUncompressedSize(honestZip, 'bomb.bin', 3 * 1024 * 1024));
    await expectLater(
      b.backup.restore(inflatedSizeFile.path),
      throwsA(isA<BackupException>().having((e) => e.problem, 'problem', BackupProblem.damaged)),
    );

    // 3. Per-entry cap exceeded
    final validFile = File('${root.path}/valid.notationbackup')..writeAsBytesSync(honestZip);
    b.backup.maxEntryBytes = 1024 * 1024;
    await expectLater(
      b.backup.restore(validFile.path),
      throwsA(isA<BackupException>().having((e) => e.problem, 'problem', BackupProblem.unsupported)),
    );

    // 4. Cumulative cap exceeded across entries
    b.backup.maxEntryBytes = 4 * 1024 * 1024;
    b.backup.maxTotalBytes = 2 * 1024 * 1024; // backup.json + 2 MiB bomb.bin exceeds 2 MiB
    await expectLater(
      b.backup.restore(validFile.path),
      throwsA(isA<BackupException>().having((e) => e.problem, 'problem', BackupProblem.unsupported)),
    );
  });

  test('inspect and restore of a sealed backup remove restore-*.zip from backup_tmp', () async {
    final a = await populated('a-wipe', locked: false);
    final b = await _Lib.make('b-wipe', root);
    final path = '${root.path}/sealed-wipe.notationbackup';
    await a.backup.write(path, passphrase: 'correct horse');
    final tmp = Directory('${b.dir.path}/backup_tmp');

    bool hasRestoreZip() => tmp.existsSync() && tmp.listSync().any((f) => f.path.contains('restore-') && f.path.endsWith('.zip'));

    expect((await b.backup.inspect(path, passphrase: 'correct horse'))['format'], LibraryBackup.formatName);
    expect(hasRestoreZip(), isFalse);

    await expectLater(
      b.backup.restore(path, passphrase: 'wrong'),
      throwsA(isA<BackupException>().having((e) => e.problem, 'problem', BackupProblem.wrongPassphrase)),
    );
    expect(hasRestoreZip(), isFalse);

    await b.backup.restore(path, passphrase: 'correct horse');
    expect(hasRestoreZip(), isFalse);
  });
}
