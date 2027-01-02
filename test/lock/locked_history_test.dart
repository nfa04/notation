// An open passcode note keeps the versions a person asks for, none besides, and none once it is put away.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/history/note_history.dart';
import 'package:notes/lock/note_lock_service.dart';

import '../support/temp_dir.dart';

class _Vault implements PassphraseVault {
  @override
  Future<String?> read(String id) async => null;
  @override
  Future<void> write(String id, String s) async {}
  @override
  Future<void> delete(String id) async {}
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late NoteRepository notes;
  late NoteHistory history;
  late NoteLockService locks;
  late String id;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('locked_history_');
    notes = NoteRepository(await AppDatabase.open(path: '${dir.path}/n.db'));
    history = NoteHistory(notes.database, notes, supportDirectory: () async => Directory('${dir.path}/support'));
    locks = NoteLockService(notes, NoteFileService(notes, supportDirectory: () async => dir), vault: _Vault(), iterations: 1000, onSealed: (id) => history.forgetNote(id, wipe: true));
    id = await notes.createNote(title: 'Diary');
    await locks.lockWithPasscode(id, '1234');
    expect(locks.isOpen(id), isTrue);
  });
  tearDown(() async {
    history.dispose();
    await notes.database.close();
    await deleteTree(dir);
  });

  Future<int> files() async {
    final support = Directory('${dir.path}/support');
    return await support.exists() ? support.list(recursive: true).where((e) => e is File).length : 0;
  }

  Future<void> write(String text) async => notes.saveNote((await notes.loadNote(id))!..documentText = text);

  test('editing and leaving make no version', () async {
    await write('one');
    expect(await history.snapshot(id), isNull);
    expect(await history.snapshot(id, reason: VersionReason.left), isNull);
    expect(await history.snapshot(id, reason: VersionReason.assistantBefore), isNull);
    expect(await history.list(id), isEmpty);
    expect(await files(), 0);
  });

  test('a version the person saves is kept until the note is put away', () async {
    await write('one');
    expect(await history.snapshot(id, manual: true), isNotNull);
    await write('two');
    await history.safetySnapshot(id, reason: VersionReason.restore);
    expect(await history.list(id), hasLength(2));
    expect(await files(), greaterThan(0));

    await locks.seal(id);
    expect(await history.list(id), isEmpty);
    expect(await files(), 0);
  });
}
