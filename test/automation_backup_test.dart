import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/automations/automation.dart';
import 'package:notes/automations/automation_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/content_store.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/events/event_bus.dart';
import 'package:notes/export/library_backup.dart';
import 'package:notes/sync/caldav_service.dart' show SecretStore;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'support/temp_dir.dart';

class _Secret implements SecretStore {
  String? value;
  _Secret([this.value]);
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

/// The automation "Back up the whole library into a folder".
void main() {
  setUpAll(AppDatabase.initFfi);

  late Database db;
  late NoteRepository notes;
  late Directory dir;
  late NoteFileService files;
  var now = DateTime(2026, 3, 5, 10, 30);
  final secrets = <String, _Secret>{};

  setUp(() async {
    db = await AppDatabase.open(path: inMemoryDatabasePath);
    for (final t in ['settings', 'tasks', 'notes', 'folders']) {
      await db.delete(t);
    }
    notes = NoteRepository(db);
    dir = await Directory.systemTemp.createTemp('autobackup');
    files = NoteFileService(notes, supportDirectory: () async => dir);
    now = DateTime(2026, 3, 5, 10, 30);
    secrets.clear();
  });
  tearDown(() => deleteTree(dir));

  Future<AutomationService> service() async {
    final s = AutomationService(notes, TaskRepository(db), now: () => now, noteFiles: files, backupSecret: (id) => secrets.putIfAbsent(id, _Secret.new));
    await s.load();
    return s;
  }

  List<String> backups(String folder) => [for (final f in Directory(folder).listSync()) if (f.path.endsWith('.${LibraryBackup.fileExtension}')) f.path.split(RegExp(r'[/\\]')).last]..sort();

  test('it works after the app starts and not after a note event', () {
    expect(AutomationAction.backupLibrary.worksAfter(AutomationEvent.appStarted), isTrue);
    expect(AutomationAction.backupLibrary.worksAfter(AutomationEvent.noteClosed), isFalse);
    expect(chainable(AutomationAction.backupLibrary), isFalse);
  });

  test('one backup a day into the folder, the last N kept', () async {
    await notes.createNote(title: 'One');
    final folder = '${dir.path}/backups';
    final s = await service();
    await s.add(Automation(id: 'b', event: AutomationEvent.appStarted, action: AutomationAction.backupLibrary, params: {'dir': folder, 'keep': '2'}));
    await s.bus.emit(AppEvent('appStarted'));
    await s.filesDone;
    expect(backups(folder), hasLength(1));
    expect(s.runsOf('b').first.result, contains('Backed up 1 notes'));
    // the same day: nothing more
    await s.bus.emit(AppEvent('appStarted'));
    await s.filesDone;
    expect(backups(folder), hasLength(1));
    expect(s.runsOf('b').first.result, contains('there already'));
    for (var i = 0; i < 3; i++) {
      now = now.add(const Duration(days: 1));
      await s.bus.emit(AppEvent('appStarted'));
      await s.filesDone;
    }
    expect(backups(folder), ['notation-backup-2026-03-07-103000.notationbackup', 'notation-backup-2026-03-08-103000.notationbackup']);
    // and the file restores
    final other = NoteRepository(await AppDatabase.open(path: '${dir.path}/other.db'));
    final restored = await LibraryBackup(other, NoteFileService(other, supportDirectory: () async => dir)).restore('$folder/${backups(folder).last}');
    expect(restored.notes, 1);
    s.dispose();
  });

  test('a backup that something is missing from says so in the log of the rule', () async {
    final store = ContentStore.shared = ContentStore(Directory('${dir.path}/blobs'));
    addTearDown(() => ContentStore.shared = null);
    await notes.createNote(title: 'One');
    final png = Uint8List.fromList([1, 2, 3]);
    await CardRepository(db).putPicture(png, width: 1, height: 1);
    addTearDown(() => db.delete('card_pictures'));
    await store.delete(ContentStore.hashOf(png));
    final folder = '${dir.path}/backups';
    final s = await service();
    await s.add(Automation(id: 'b', event: AutomationEvent.appStarted, action: AutomationAction.backupLibrary, params: {'dir': folder}));
    await s.bus.emit(AppEvent('appStarted'));
    await s.filesDone;
    expect(backups(folder).single, contains(LibraryBackup.incompleteSuffix));
    expect(s.runsOf('b').first.result, allOf(contains('Backed up 1 notes'), contains('Not everything could be put in (1)')));
    s.dispose();
  });

  test('a sealed backup uses the passphrase of the keystore; without one the rule says so', () async {
    await notes.createNote(title: 'One');
    final folder = '${dir.path}/sealed';
    final s = await service();
    await s.add(Automation(id: 'b', event: AutomationEvent.appStarted, action: AutomationAction.backupLibrary, params: {'dir': folder, 'encrypt': 'yes'}));
    await s.bus.emit(AppEvent('appStarted'));
    await s.filesDone;
    expect(Directory(folder).existsSync() ? backups(folder) : [], isEmpty);
    expect(s.runsOf('b').first.result, contains('passphrase'));
    secrets['b'] = _Secret('open sesame');
    await s.bus.emit(AppEvent('appStarted'));
    await s.filesDone;
    final file = '$folder/${backups(folder).single}';
    expect(File(file).readAsBytesSync().sublist(0, 8), 'NTNBKUP1'.codeUnits);
    // the rule itself does not hold the passphrase
    expect(s.all.single.params.values, isNot(contains('open sesame')));
    expect((await db.query('settings')).map((r) => r['value']).join(), isNot(contains('open sesame')));
    final other = NoteRepository(await AppDatabase.open(path: '${dir.path}/other2.db'));
    final backup = LibraryBackup(other, NoteFileService(other, supportDirectory: () async => dir));
    await expectLater(backup.restore(file, passphrase: 'wrong'), throwsA(isA<BackupException>()));
    expect((await backup.restore(file, passphrase: 'open sesame')).notes, 1);
    s.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
