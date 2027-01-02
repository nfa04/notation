import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/bookmark_repository.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/data/reminder_repository.dart';
import 'package:notes/data/tag_repository.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notation_content/models/layers.dart';
import 'package:notes/reminders/reminder.dart';
import 'package:path/path.dart' as p;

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
  Future<bool> available() async => false;
  @override
  Future<bool> authenticate(String reason) async => false;
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  late NoteRepository repo;
  late NoteLockService locks;
  late TagRepository tags;
  late BookmarkRepository bookmarks;
  late ReminderRepository reminders;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lockprivacy');
    final db = await AppDatabase.open(path: p.join(dir.path, 'notes.db'));
    repo = NoteRepository(db);
    locks = NoteLockService(
      repo,
      NoteFileService(repo, supportDirectory: () async => dir),
      deviceAuth: _Device(),
      vault: _Vault(),
      iterations: 1000,
    );
    tags = TagRepository(db);
    bookmarks = BookmarkRepository(db);
    reminders = ReminderRepository(db);
  });

  tearDown(() => deleteTree(dir));

  test('purgeContent returns inline document image targets and clears layers', () async {
    final id = await repo.createNote(title: 'Layers Note');
    final data = (await repo.loadNote(id))!;
    data.documentText = 'Hello ![secret](image:only-secret.png) and ![shared](image:shared.png)';
    data.layers = LayerStack([const NoteLayer('base', 'Base'), const NoteLayer('l2', 'Secret Layer')]);
    await repo.saveNote(data);

    final gone = await repo.locks.purgeContent(id);
    expect(gone, containsAll(['image:only-secret.png', 'image:shared.png']));

    final row = (await repo.database.query('notes', columns: ['document_text', 'layers'], where: 'id = ?', whereArgs: [id])).single;
    expect(row['document_text'], '');
    expect(row['layers'], isNull);
  });

  test('sealing wipes unreferenced inline document images while sparing shared ones', () async {
    final imagesDir = await Directory(p.join(dir.path, 'images')).create(recursive: true);
    final secretImg = File(p.join(imagesDir.path, 'secret.png'))..writeAsBytesSync([1, 2, 3, 4]);
    final sharedImg = File(p.join(imagesDir.path, 'shared.png'))..writeAsBytesSync([5, 6, 7, 8]);

    final lockedId = await repo.createNote(title: 'Locked');
    final lockedData = (await repo.loadNote(lockedId))!;
    lockedData.documentText = '![a](image:secret.png) ![b](image:shared.png)';
    await repo.saveNote(lockedData);

    final openId = await repo.createNote(title: 'Open');
    final openData = (await repo.loadNote(openId))!;
    openData.documentText = '![b](image:shared.png)';
    await repo.saveNote(openData);

    await locks.lockEncrypted(lockedId, 'strong-passphrase');

    expect(secretImg.existsSync(), isFalse);
    expect(sharedImg.existsSync(), isTrue);

    expect(await locks.unlock(lockedId, 'strong-passphrase'), isTrue);
    expect(secretImg.existsSync(), isTrue);
    expect(sharedImg.existsSync(), isTrue);
  });

  test('tags, bookmarks, and note reminders are purged and encrypted on lock, hidden while locked/open, and restored on unlock', () async {
    final lockedId = await repo.createNote(title: 'Secret Diary');
    final openId = await repo.createNote(title: 'Public Note');

    await tags.setTags(lockedId, ['private/diary', 'shared-tag']);
    await tags.setTags(openId, ['shared-tag']);

    await bookmarks.replace(lockedId, [const PageBookmark(0, 'Secret Bookmark')]);
    await reminders.add(kind: ReminderKind.note, refId: lockedId, title: 'SECRET REMINDER', at: DateTime(2030, 1, 1, 9));
    await reminders.add(kind: ReminderKind.note, refId: openId, title: 'OPEN REMINDER', at: DateTime(2030, 1, 2, 9));

    // Lock with passcode (stays open first) -> repo queries still hide locked-note tags and reminders
    await locks.lockWithPasscode(lockedId, '1234');
    expect(await tags.counts(), {'shared-tag': 1});
    expect((await tags.all()).keys, [openId]);
    expect(await tags.notesWith('shared-tag'), {openId});
    expect(await tags.notesWith('private/diary'), isEmpty);
    expect((await reminders.all()).map((r) => r.title), ['OPEN REMINDER']);

    // Seal -> rows are removed from SQLite plaintext tables
    await locks.seal(lockedId);
    expect(await repo.database.query('note_tags', where: 'note_id = ?', whereArgs: [lockedId]), isEmpty);
    expect(await repo.database.query('page_bookmarks', where: 'note_id = ?', whereArgs: [lockedId]), isEmpty);
    expect(await repo.database.query('reminders', where: "kind = 'note' AND ref_id = ?", whereArgs: [lockedId]), isEmpty);

    // Unlock -> rows are restored completely
    expect(await locks.unlock(lockedId, '1234'), isTrue);
    expect(await tags.tagsOf(lockedId), ['private/diary', 'shared-tag']);
    expect(await bookmarks.list(lockedId), [const PageBookmark(0, 'Secret Bookmark')]);
    final restoredReminders = await repo.database.query('reminders', where: "kind = 'note' AND ref_id = ?", whereArgs: [lockedId]);
    expect(restoredReminders.single['title'], 'SECRET REMINDER');

    // Remove lock -> global queries see them again
    expect(await locks.removeLock(lockedId), isTrue);
    expect(await tags.counts(), {'private/diary': 1, 'shared-tag': 2});
    expect((await reminders.all()).map((r) => r.title), containsAll(['SECRET REMINDER', 'OPEN REMINDER']));
  });
}
