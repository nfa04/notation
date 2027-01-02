import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/database_schema.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/lock_repository.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/l10n/french.dart';
import 'package:notes/l10n/german.dart';
import 'package:notes/l10n/italian.dart';
import 'package:notes/l10n/spanish.dart';
import 'package:notes/core/lock_crypto.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notation_content/models/canvas_models.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notes/review/quiz.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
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

  late NoteRepository repo;
  late NoteFileService files;
  late Directory dir;
  late _Vault vault;
  late NoteLockService locks;
  final sealedNotes = <String>[];

  NoteLockService service({DateTime Function()? clock}) =>
      NoteLockService(repo, files, deviceAuth: _Device(), vault: vault, iterations: 1000, clock: clock, onSealed: (id) async => sealedNotes.add(id));

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lockhard');
    repo = NoteRepository(await AppDatabase.open(path: inMemoryDatabasePath));
    files = NoteFileService(repo, supportDirectory: () async => dir);
    vault = _Vault();
    sealedNotes.clear();
    locks = service();
  });
  tearDown(() => deleteTree(dir));

  Future<(String, String)> secretNote() async {
    final id = await repo.createNote(title: 'Diary');
    final pic = '${dir.path}/pic.png';
    await File(pic).writeAsBytes([1, 2, 3, 4, 5, 6, 7, 8]);
    final n = (await repo.loadNote(id))!;
    n.documentText = 'Dear diary, my secret';
    n.strokes = {
      0: [DrawingStroke(id: 's1', color: Colors.red, width: 3, points: [const Offset(1, 1), const Offset(20, 30)])],
    };
    n.images = {
      0: [ImageItem(id: 'im', path: pic, position: const Offset(5, 5), size: const Size(40, 30))],
    };
    await repo.saveNote(n);
    return (id, pic);
  }

  bool holds(Uint8List? bytes, String word) => bytes != null && latin1.decode(bytes, allowInvalid: true).contains(word);

  /// What a build before data keys wrote for an encrypted note (put away) with [passphrase].
  Future<void> writeOldEncrypted(String id, String passphrase, {bool open = false}) async {
    final salt = randomBytes(16);
    final key = await deriveKey(passphrase, salt, 1000);
    final sealed = await encrypt(key, (await files.exportBytes(id, locked: true))!);
    await repo.locks.putLock(id, LockRow(mode: 2, salt: salt, iterations: 1000, nonce: sealed.nonce, data: sealed.data, open: open));
    if (!open) await repo.locks.purgeContent(id);
  }

  /// What a build before data keys wrote for a passcode note: the verifier only, the content stays in the database.
  Future<void> writeOldPasscode(String id, String passcode) async {
    final salt = randomBytes(16);
    await repo.locks.putLock(id, LockRow(mode: 1, salt: salt, iterations: 1000, verifier: await passcodeVerifier(passcode, salt, 1000)));
  }

  group('passcode notes are encrypted', () {
    test('the block is cipher text, wrapped under the passcode, and the passcode opens it', () async {
      final (id, _) = await secretNote();
      await locks.lockWithPasscode(id, '1234');
      await locks.seal(id);
      final row = (await repo.locks.lockRow(id))!;
      expect(row.mode, 1);
      expect(row.verifier, isNull);
      expect(row.wrappedKey!.length, 12 + 32 + 16);
      expect(row.data, isNotNull);
      expect(holds(row.data, 'secret'), isFalse);
      expect(holds(row.data, 'Diary'), isFalse);
      expect((await repo.loadNote(id))!.title, '');
      expect(await locks.unlock(id, '0000'), isFalse);
      expect(await locks.unlock(id, '1234'), isTrue);
      expect((await repo.loadNote(id))!.documentText, 'Dear diary, my secret');
    });

    test('the lock dialog says what a passcode holds against, for a passcode and not for a passphrase', () async {
      // (the dialog itself is covered by lock_ui_test; here only that the key text exists in every language)
      const text = 'Someone with a copy of your files can try passcodes as often as they like. Digits alone are quick to find. Use eight letters and digits or more.';
      for (final (l, texts) in [('german', germanTexts), ('french', frenchTexts), ('italian', italianTexts), ('spanish', spanishTexts)]) {
        expect(texts[text], isNotEmpty, reason: l);
      }
    });
  });

  group('the data key', () {
    test('the keystore holds the data key and never the passphrase, and the device opens a note after a restart', () async {
      final (id, _) = await secretNote();
      await locks.lockEncrypted(id, 'correct horse', allowDevice: true);
      final kept = vault.kept[id]!;
      expect(kept.startsWith(NoteLockService.keyPrefix), isTrue);
      expect(kept.contains('correct horse'), isFalse);
      expect(base64.decode(kept.substring(NoteLockService.keyPrefix.length)).length, 32);

      repo.locks.unlocked.clear();
      final next = service();
      expect(await next.unlockWithDevice(id, 'open'), isTrue);
      expect((await repo.loadNote(id))!.documentText, 'Dear diary, my secret');
      // what the keystore holds does not open the note as a typed secret
      await next.seal(id);
      expect(await next.unlock(id, kept), isFalse);
    });

    test('a new passphrase makes a new data key: the one the keystore held opens nothing any more', () async {
      final (id, _) = await secretNote();
      await locks.lockEncrypted(id, 'one', allowDevice: true);
      final old = vault.kept[id]!;
      await locks.unlock(id, 'one');
      await locks.changeSecret(id, 'two'); // (and no device)
      expect(vault.kept.containsKey(id), isFalse);
      await locks.seal(id);
      vault.kept[id] = old;
      expect(await locks.unlockWithDevice(id, 'open'), isFalse);
      expect(await locks.unlock(id, 'two'), isTrue);
    });

    test('keystore entries from an older build (the passphrase) are replaced by the data key at the next opening', () async {
      final (a, _) = await secretNote();
      await writeOldEncrypted(a, 'old pass');
      vault.kept[a] = 'old pass';
      final b = await repo.createNote(title: 'Plain passcode note');
      await writeOldPasscode(b, '4321');
      vault.kept[b] = '4321';

      expect(await locks.unlockWithDevice(a, 'open'), isTrue); // (the passphrase in the keystore still works once)
      expect(vault.kept[a], startsWith(NoteLockService.keyPrefix));
      expect(vault.kept[a], isNot(contains('old pass')));
      expect(await locks.unlock(b, '4321'), isTrue); // (typed, not through the device)
      expect(vault.kept[b], startsWith(NoteLockService.keyPrefix));
      expect(vault.kept[b], isNot(contains('4321')));

      // and the data key it now holds opens them
      await locks.seal(a);
      await locks.seal(b);
      expect(await locks.unlockWithDevice(a, 'open'), isTrue);
      expect(await locks.unlockWithDevice(b, 'open'), isTrue);
      expect(vault.kept.values.any((v) => v == 'old pass' || v == '4321'), isFalse);
    });
  });

  group('notes of the earlier format', () {
    test('an encrypted note without a data key opens with its passphrase and is converted', () async {
      final (id, _) = await secretNote();
      await writeOldEncrypted(id, 'old pass');
      expect((await repo.locks.lockRow(id))!.wrappedKey, isNull);
      expect(await locks.unlock(id, 'wrong'), isFalse);
      expect(await locks.unlock(id, 'old pass'), isTrue);
      final row = (await repo.locks.lockRow(id))!;
      expect(row.wrappedKey, isNotNull);
      expect((await repo.loadNote(id))!.documentText, 'Dear diary, my secret');
      await locks.seal(id);
      expect((await repo.loadNote(id))!.documentText, '');
      expect(await locks.unlock(id, 'old pass'), isTrue);
      expect((await repo.loadNote(id))!.documentText, 'Dear diary, my secret');
    });

    test('a passcode note kept in plain is encrypted at its next unlock, and keeps its content', () async {
      final (id, pic) = await secretNote();
      await writeOldPasscode(id, '1234');
      expect((await repo.locks.lockRow(id))!.data, isNull);
      expect(await locks.unlock(id, '0000'), isFalse);
      expect(await locks.unlock(id, '1234'), isTrue);
      final row = (await repo.locks.lockRow(id))!;
      expect(row.wrappedKey, isNotNull);
      expect(row.verifier, isNull);
      expect(row.data, isNotNull);
      expect(holds(row.data, 'secret'), isFalse);
      await locks.seal(id);
      expect(File(pic).existsSync(), isFalse);
      expect((await repo.loadNote(id))!.documentText, '');
      expect(await locks.unlock(id, '1234'), isTrue);
      final back = (await repo.loadNote(id))!;
      expect(back.documentText, 'Dear diary, my secret');
      expect(File(back.images[0]!.single.path).readAsBytesSync(), [1, 2, 3, 4, 5, 6, 7, 8]);
    });
  });

  group('the app stops while a note is open', () {
    for (final passcode in [false, true]) {
      test('${passcode ? 'passcode' : 'encrypted'}: the next start takes the plain content out and nothing is lost', () async {
        final (id, pic) = await secretNote();
        if (passcode) {
          await locks.lockWithPasscode(id, '1234');
          await locks.seal(id);
          await locks.unlock(id, '1234');
        } else {
          await locks.lockEncrypted(id, 'pw');
          await locks.unlock(id, 'pw');
        }
        // written while open: every save writes the encrypted copy again
        final before = (await repo.locks.lockRow(id))!.data;
        final n = (await repo.loadNote(id))!;
        n.documentText = 'written just before it stopped';
        await repo.saveNote(n);
        final row = (await repo.locks.lockRow(id))!;
        expect(row.open, isTrue);
        expect(row.data, isNot(before));
        expect(holds(row.data, 'just before'), isFalse);
        expect((await repo.loadNote(id))!.documentText, 'written just before it stopped'); // (still in plain: it is open)

        // the app stops (nothing is put away), and a new run starts
        repo.locks.unlocked.clear();
        sealedNotes.clear();
        final fresh = service();
        await fresh.startup();
        expect((await repo.locks.lockRow(id))!.open, isFalse);
        final gone = (await repo.loadNote(id))!;
        expect(gone.documentText, '');
        expect(gone.title, '');
        expect(gone.strokes, isEmpty);
        expect(File(pic).existsSync(), isFalse);
        expect(sealedNotes, contains(id)); // (and any other note an earlier test left open: the in-memory database is shared)

        expect(await fresh.unlock(id, passcode ? '1234' : 'pw'), isTrue);
        final back = (await repo.loadNote(id))!;
        expect(back.documentText, 'written just before it stopped');
        expect(back.title, 'Diary');
        expect(File(back.images[0]!.single.path).readAsBytesSync(), [1, 2, 3, 4, 5, 6, 7, 8]);
      });
    }

    test('saves are written to the encrypted copy at most every 20 seconds; going out of sight writes at once', () async {
      var now = DateTime(2026, 1, 1);
      final svc = service(clock: () => now);
      final (id, _) = await secretNote();
      await svc.lockEncrypted(id, 'pw');
      await svc.unlock(id, 'pw');
      Future<void> save(String text) async {
        final n = (await repo.loadNote(id))!;
        n.documentText = text;
        await repo.saveNote(n);
      }

      Future<Uint8List?> block() async => (await repo.locks.lockRow(id))!.data;
      final opened = await block();
      await save('first');
      final afterFirst = await block();
      expect(afterFirst, isNot(opened), reason: 'the first save is written');
      now = now.add(const Duration(seconds: 1));
      await save('second');
      expect(await block(), afterFirst, reason: 'a save one second later waits for the end of the window');

      // the app leaves the screen: the second save is written at once
      await svc.flushAll();
      final afterFlush = await block();
      expect(afterFlush, isNot(afterFirst));
      // and while it is out of sight nothing is held back
      now = now.add(const Duration(seconds: 1));
      await save('third');
      expect(await block(), isNot(afterFlush));
      svc.resumed();

      // a crash now loses at most the saves of the last window: here nothing, the third was written
      repo.locks.unlocked.clear();
      final fresh = service();
      await fresh.startup();
      expect(await fresh.unlock(id, 'pw'), isTrue);
      expect((await repo.loadNote(id))!.documentText, 'third');
      await fresh.seal(id);

      // back in front, a save after the window is written at once, one inside it waits (and sealing writes everything)
      await svc.unlock(id, 'pw');
      now = now.add(const Duration(seconds: 30));
      await save('fourth');
      final afterFourth = await block();
      now = now.add(const Duration(seconds: 2));
      await save('fifth');
      expect(await block(), afterFourth);
      await svc.seal(id);
      await svc.unlock(id, 'pw');
      expect((await repo.loadNote(id))!.documentText, 'fifth');
    });

    test('a note of the earlier format that was left open is not touched (its block may be older than the database)', () async {
      final (id, _) = await secretNote();
      await writeOldEncrypted(id, 'pw', open: true);
      final n = (await repo.loadNote(id))!;
      n.documentText = 'newer than the block';
      await repo.saveNote(n);
      await service().startup();
      expect((await repo.loadNote(id))!.documentText, 'newer than the block');
      expect(await service().unlock(id, 'pw'), isTrue);
      expect((await repo.loadNote(id))!.documentText, 'newer than the block');
    });

    test('files of a note put away are overwritten before they are deleted', () async {
      final (id, pic) = await secretNote();
      final other = '${dir.path}/pic-link.png';
      final linked = await Process.run('ln', [pic, other]); // (the same file under another name: it shows what was written to it)
      expect(linked.exitCode, 0);
      await locks.lockEncrypted(id, 'pw');
      expect(File(pic).existsSync(), isFalse);
      expect(File(other).readAsBytesSync(), List.filled(8, 0));
    }, skip: Platform.isWindows ? 'needs the ln program (a hard link)' : false);
  });

  group('wrong secrets', () {
    test('the wait survives a new run of the app, and a right secret clears it', () async {
      var now = DateTime(2026, 1, 1);
      final slow = service(clock: () => now);
      final (id, _) = await secretNote();
      await slow.lockEncrypted(id, 'pw');
      for (var i = 0; i < 5; i++) {
        await slow.unlock(id, 'no$i');
        now = now.add(const Duration(seconds: 10));
      }
      await slow.unlock(id, 'no5');
      expect(slow.waitFor(id), const Duration(seconds: 8));

      // a new run: the wait is read at the start
      final fresh = service(clock: () => now);
      expect(fresh.waitFor(id), Duration.zero, reason: 'nothing read yet');
      await fresh.startup();
      expect(fresh.waitFor(id), const Duration(seconds: 8));
      expect(await fresh.unlock(id, 'pw'), isFalse);
      expect(fresh.isOpen(id), isFalse);

      // and one that did not call startup reads it at the first try
      final lazy = service(clock: () => now);
      expect(await lazy.unlock(id, 'pw'), isFalse);

      now = now.add(const Duration(seconds: 9));
      expect(fresh.waitFor(id), Duration.zero);
      expect(await fresh.unlock(id, 'pw'), isTrue);
      expect(await repo.settings.allWhere((k) => k == 'lock_guess:$id'), isEmpty);
      expect(await service(clock: () => now).unlock(id, 'pw'), isTrue);
    });
  });

  group('the copy made before an upgrade', () {
    late Directory db;
    setUp(() async => db = await Directory.systemTemp.createTemp('lockcopy'));
    tearDown(() => deleteTree(db));

    test('holds no plain content of an open locked note, the database itself is not touched, and the copy goes after a week', () async {
      final path = '${db.path}/n.db';
      final old = await databaseFactory.openDatabase(path, options: OpenDatabaseOptions(version: schemaVersion - 1, onCreate: (d, _) async {
        for (final sql in createStatements) {
          await d.execute(sql);
        }
      }));
      final r = NoteRepository(old);
      final id = await r.createNote(title: 'zebrafinch title');
      final n = (await r.loadNote(id))!;
      n.documentText = 'zebrafinch body';
      await r.saveNote(n);
      final plain = NoteFileService(r, supportDirectory: () async => dir);
      final bytes = (await plain.exportBytes(id, locked: true))!;
      final key = randomBytes(32);
      final sealed = await encrypt(key, bytes);
      await r.locks.putLock(id, LockRow(mode: 2, salt: randomBytes(16), iterations: 1000, nonce: sealed.nonce, data: sealed.data, open: true, wrappedKey: randomBytes(60)));
      await old.close();

      final upgraded = await AppDatabase.open(path: path);
      final copy = File('$path.before-upgrade');
      expect(copy.existsSync(), isTrue);
      final copyBytes = [copy.readAsBytesSync(), if (File('$path.before-upgrade-wal').existsSync()) File('$path.before-upgrade-wal').readAsBytesSync()];
      for (final b in copyBytes) {
        expect(holds(b, 'zebrafinch'), isFalse);
      }
      final inCopy = await databaseFactory.openDatabase(copy.path, options: OpenDatabaseOptions(readOnly: true, singleInstance: false));
      expect((await inCopy.query('notes', columns: ['title', 'document_text'])).single, {'title': '', 'document_text': ''});
      expect((await inCopy.query('note_locks', columns: ['open'])).single['open'], 0);
      expect((await inCopy.query('note_locks', columns: ['data'])).single['data'], isNotNull);
      await inCopy.close();
      // the database itself still has the note (the app puts it away when it starts, see NoteLockService.startup)
      expect((await upgraded.query('notes', columns: ['document_text'])).single['document_text'], 'zebrafinch body');

      // the first run with the copy was noted; a week later it is deleted
      expect((await upgraded.query('settings', where: "key = 'upgrade_copy_first_run'")), isNotEmpty);
      await AppDatabase.dropOldUpgradeCopy(upgraded, path, now: DateTime.now().add(const Duration(days: 6)));
      expect(copy.existsSync(), isTrue);
      await AppDatabase.dropOldUpgradeCopy(upgraded, path, now: DateTime.now().add(const Duration(days: 8)));
      expect(copy.existsSync(), isFalse);
      expect((await upgraded.query('settings', where: "key = 'upgrade_copy_first_run'")), isEmpty);
      await upgraded.close();
    });

    test('of version 85 (cards, but no record of what they cite) keeps nothing of the study content of an open locked note', () async {
      final path = '${db.path}/n.db';
      final old = await databaseFactory.openDatabase(path, options: OpenDatabaseOptions(version: 85, onCreate: (d, _) async {
        for (final sql in createStatements) {
          await d.execute(sql);
        }
      }));
      final r = NoteRepository(old);
      final id = await r.createNote(title: 'zebrafinch title');
      final cards = CardRepository(old);
      await cards.insertNew(id, const [Flashcard('zebrafinch front', 'zebrafinch back')], now: DateTime(2026));
      final quizzes = QuizRepository(LearningRepository(old));
      await quizzes.create(name: 'zebrafinch quiz', questions: [QuizItem(type: QuizType.free, prompt: 'zebrafinch prompt', answer: 'zebrafinch answer', noteId: id)]);
      await r.settings.set('mock_exam:e1', jsonEncode({'id': 'e1', 'title': 'Exam', 'min': 10, 'cards': ['m1'], 'answers': {'m1': 'zebrafinch typed'}, 'q': {'m1': {'src': id, 'f': 'zebrafinch exam', 'b': 'b', 'k': 'basic'}}}));
      final service = NoteLockService(r, NoteFileService(r, supportDirectory: () async => dir), deviceAuth: _Device(), vault: _Vault(), iterations: 1000);
      await service.lockWithPasscode(id, '1234'); // (open: the content is in the database)
      // as version 85 had it: no table of what is cited, and no triggers on the tables it is about
      for (final t in ['ai_gone', 'card_gone', 'item_gone', 'item_removed']) {
        await old.execute('DROP TRIGGER cited_places_$t');
      }
      await old.execute('DROP TABLE cited_places');
      await old.close();

      final upgraded = await AppDatabase.open(path: path);
      addTearDown(upgraded.close);
      final copy = File('$path.before-upgrade');
      expect(copy.existsSync(), isTrue, reason: 'a copy that could not be cleaned is removed');
      expect(holds(copy.readAsBytesSync(), 'zebrafinch'), isFalse);
      final inCopy = await databaseFactory.openDatabase(copy.path, options: OpenDatabaseOptions(readOnly: true, singleInstance: false));
      addTearDown(inCopy.close);
      for (final t in await inCopy.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")) {
        for (final row in await inCopy.query(t['name'] as String)) {
          expect([for (final v in row.values) v is Uint8List ? latin1.decode(v) : '$v'].join('|'), isNot(contains('zebrafinch')), reason: '${t['name']}');
        }
      }
      expect(await inCopy.query('review_cards'), isEmpty);
      // the database itself keeps them
      expect(await upgraded.query('review_cards'), hasLength(1));
    });
  });
}
