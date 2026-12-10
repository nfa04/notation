import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/data/note_file_service.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/devicesync/hlc.dart';
import 'package:notes/devicesync/learning_sync.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/devicesync/sync_library.dart';
import 'package:notes/export/library_backup.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../cloudsync/memory_cloud_folder.dart';
import '../support/temp_dir.dart';
import 'harness.dart';

/// What takes rows in on a library of the version before the study content was synced: nothing may reach it.
class _Untouched extends LearningSync {
  _Untouched(super.db);
  int calls = 0;

  @override
  Future<int> applyRows(String grp, List<Object?> theirs) async {
    calls++;
    return 0;
  }
}

/// A library of that version: its manifest has no `learn`.
class _BeforeLearning extends SyncLibrary {
  _BeforeLearning(super.base) : super.sharing();

  late final _Untouched untouched = _Untouched(database);

  @override
  LearningSync get learning => untouched;

  @override
  Future<SyncManifest> manifest() async {
    final j = (await super.manifest()).toJson()..remove('learn');
    return SyncManifest.fromJson(j);
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late SyncSecret secret;
  late String room;
  late Device a, b;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('learnsync_');
    secret = SyncSecret.create(Random(11));
    room = (await secret.roomKeys()).room;
    a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa');
    for (final d in [a, b]) {
      for (final other in [a, b]) {
        await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
      }
    }
  });
  tearDown(() async {
    await a.db.close();
    await b.db.close();
    await deleteTree(root);
  });

  Future<void> meet() async {
    final (c1, c2) = await pipe();
    final r = await Future.wait([a.session(c1, secret, room).run(), b.session(c2, secret, room).run()]);
    expect(r[0].ok && r[1].ok, isTrue, reason: '${r[0].problem} ${r[1].problem}');
  }

  /// Everything of the two tables, in a fixed order.
  Future<String> everything(Database db) async => jsonEncode([await db.query('learning_items', orderBy: 'id'), await db.query('card_meta', orderBy: 'card_id')]);

  Future<void> same() async => expect(await everything(a.db), await everything(b.db));

  /// What two devices do with the study content, whichever way they meet.
  Future<void> story(Future<void> Function() sync) async {
    final ra = LearningRepository(a.db), rb = LearningRepository(b.db);
    final deck = await ra.put(LearningRepository.decksGroup, 'deck', {'name': 'Cells', 'extra': {'z': 1, 'a': 2.0}});
    final q1 = await ra.put('q:quiz1', 'question', {'text': 'one'});
    final q2 = await ra.put('q:quiz1', 'question', {'text': 'two'});
    await rb.put('g:graph1', 'gnode', {'label': 'node'});
    await ra.setDeck(['0abc', 'zzz'], deck.id);
    await rb.setSuspended(['f123'], true);
    await sync();
    await sync();
    await same();
    expect((await rb.list('q:quiz1')).map((i) => i.data['text']).toSet(), {'one', 'two'});
    expect((await rb.cardMeta('0abc'))!.deckId, deck.id);
    expect((await ra.cardMeta('f123'))!.suspended, isTrue);
    expect((await a.library.manifest()).learn, (await b.library.manifest()).learn);

    // different questions of one quiz edited apart: both edits stay; a removal reaches the other side
    final seen = <Set<String>>[];
    final listening = rb.changes.listen(seen.add);
    await ra.update(q1.id, {'text': 'one, edited'});
    await rb.update(q2.id, {'text': 'two, edited'});
    await rb.remove(deck.id);
    await rb.setSuspended(['0abc'], true);
    await sync();
    await sync();
    await same();
    expect((await ra.get(q1.id))!.data['text'], 'one, edited');
    expect((await ra.get(q2.id))!.data['text'], 'two, edited');
    expect(await ra.get(deck.id), isNull);
    expect((await ra.get(deck.id, includeRemoved: true))!.removed, isTrue);
    final meta = (await ra.cardMeta('0abc'))!;
    expect((meta.deckId, meta.suspended), (deck.id, true));
    expect(seen.expand((g) => g), containsAll(['q:quiz1', 'decks', 'cm:0']));
    await listening.cancel();
  }

  test('study content goes between two devices that meet', () async {
    await story(meet);
  });

  for (final (name, encrypted, layout) in [
    ('sealed, per device', true, FolderLayout.perDevice),
    ('plain, per device', false, FolderLayout.perDevice),
    ('sealed, shared', true, FolderLayout.shared),
    ('plain, shared', false, FolderLayout.shared),
  ]) {
    test('study content goes through a cloud folder ($name)', () async {
      final cloud = MemoryCloudFolder();
      Future<void> run(Device d) async {
        final r = await FolderSync(
          folder: cloud,
          library: d.library,
          book: d.book,
          settings: d.settings,
          deviceId: d.identity.id,
          deviceName: d.name,
          key: secret.cloudKey,
          encrypted: encrypted,
          layout: layout,
        ).run();
        expect(r.problems, isEmpty);
      }

      await story(() async {
        await run(a);
        await run(b);
        await run(a);
        await run(b);
      });
    });
  }

  test('a folder with keys this version does not know is read all the same (what an older version does with `learn`)', () async {
    final cloud = MemoryCloudFolder();
    Future<FolderSyncResult> run(Device d) => FolderSync(folder: cloud, library: d.library, book: d.book, settings: d.settings, deviceId: d.identity.id, deviceName: d.name, key: secret.cloudKey, encrypted: false).run();
    final n = await a.note('One', 'text');
    await run(a);
    final dir = 'd-${a.identity.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}';
    final json = jsonDecode(utf8.decode((await cloud.read('$dir/manifest.json'))!)) as Map<String, dynamic>;
    json['laterFiles'] = {'x': 'y'};
    (json['m'] as Map)['later'] = {'x': 'y'};
    await cloud.write('$dir/manifest.json', Uint8List.fromList(utf8.encode(jsonEncode(json))));
    expect((await run(b)).problems, isEmpty);
    expect(await b.text(n), 'text');
  });

  test('a device of an older version is sent no study content and no message it does not know', () async {
    expect(SyncManifest.fromJson(const {}).learn, isNull);
    final old = _BeforeLearning(b.library);
    b.library = old;
    await LearningRepository(a.db).put(LearningRepository.decksGroup, 'deck', {'name': 'x'});
    await LearningRepository(b.db).put(LearningRepository.decksGroup, 'deck', {'name': 'y'});
    await meet();
    await meet();
    expect(old.untouched.calls, 0);
    expect(await LearningRepository(a.db).list(LearningRepository.decksGroup), hasLength(1));
    expect(await LearningRepository(b.db).list(LearningRepository.decksGroup), hasLength(1));
    // an empty device of this version still says it syncs them
    expect((await a.library.manifest()).learn, isNotNull);
    expect(SyncManifest.fromJson((await a.library.manifest()).toJson()).learn, (await a.library.manifest()).learn);
  });

  test('of two versions of a row the later wins, and of two equal ones the same on both sides', () async {
    Map<String, Object?> row(String text, int hlc) => {'id': 'x', 'kind': 'deck', 'data': {'name': text}, 'hlc': hlc, 'at': Hlc.ms(hlc), 'removed': 0};
    final now = Hlc.tick(null);
    final rows = [row('b', now), row('a', now), row('old', now - 5000)];
    await a.library.learning.applyRows('decks', rows);
    await b.library.learning.applyRows('decks', rows.reversed.toList());
    await same();
    expect((await LearningRepository(a.db).get('x'))!.data['name'], 'b');
    expect(await a.library.learning.applyRows('decks', [row('a', now)]), 0);
    expect(await a.library.learning.applyRows('decks', [row('z', now - 1)]), 0);
    expect(await a.library.learning.applyRows('decks', [row('z', now + 1)]), 1);
    // the same for what is set on a card
    Map<String, Object?> meta(String deck) => {'card': 'abc', 'deck': deck, 'suspended': 0, 'hlc': now, 'at': Hlc.ms(now)};
    await a.library.learning.applyRows('cm:a', [meta('d1'), meta('d2')]);
    await b.library.learning.applyRows('cm:a', [meta('d2'), meta('d1')]);
    expect((await LearningRepository(a.db).cardMeta('abc'))!.deckId, (await LearningRepository(b.db).cardMeta('abc'))!.deckId);
  });

  test('rows that are not of the shape are left out', () async {
    final hlc = Hlc.tick(null);
    Map<String, Object?> row(String id, {Object? kind = 'question', Object? data = const {}, Object? v, Object? removed = 0}) => {'id': id, 'kind': kind, 'data': data, 'hlc': v ?? hlc, 'at': 1, 'removed': removed};
    final taken = await a.library.learning.applyRows('q:1', [
      row('ok'),
      row('', kind: 'quiz'),
      row('kind', kind: 'deck'),
      row('data', data: 'text'),
      row('big', data: {'t': 'x' * (70 * 1024)}),
      row('inf', data: {'t': double.infinity}),
      row('hlc', v: -1),
      row('hlc2', v: 1.5),
      row('removed', removed: 'yes'),
      'rubbish',
      null,
    ]);
    expect(taken, 1);
    expect((await LearningRepository(a.db).list('q:1')).single.id, 'ok');
    expect(await a.library.learning.applyRows('x:1', [row('y')]), 0);
    expect(
        await a.library.learning.applyRows('cm:a', [
          {'card': 'bcd', 'deck': null, 'suspended': 0, 'hlc': hlc, 'at': 1}, // another bucket
          {'card': 'abc', 'deck': 5, 'suspended': 0, 'hlc': hlc, 'at': 1},
          {'card': 'abc', 'deck': null, 'suspended': 7, 'hlc': hlc, 'at': 1},
        ]),
        0);
  });

  test('the repository keeps what it does not know, and refuses what a peer would refuse', () async {
    final repo = LearningRepository(a.db);
    final item = await repo.put('q:1', 'quiz', {'name': 'n', 'later': {'k': 1}});
    final changed = (await repo.update(item.id, {'name': 'm'}))!;
    expect(changed.data, {'name': 'm', 'later': {'k': 1}});
    expect(changed.hlc, greaterThan(item.hlc));
    expect((await repo.update(item.id, {'name': null}))!.data.containsKey('name'), isFalse);
    await expectLater(repo.put('q:1', 'deck', const {}), throwsArgumentError);
    await expectLater(repo.put('q:1', 'quiz', {'t': 'x' * (70 * 1024)}), throwsArgumentError);
    await expectLater(repo.put('q:2', 'quiz', const {}, id: item.id), throwsArgumentError);
    expect(await repo.groups(prefix: 'q:'), ['q:1']);
    await repo.removeGroup('q:1');
    expect(await repo.groups(), isEmpty);
    expect(await repo.list('q:1', includeRemoved: true), hasLength(1));
    expect([LearningRepository.cardGroup('F00'), LearningRepository.cardGroup('hand')], ['cm:f', 'cm:_']);
  });

  test('a database of version 75 gets the two tables', () async {
    final path = '${root.path}/old.db';
    var db = await AppDatabase.open(path: path);
    await db.execute('DROP TABLE learning_items');
    await db.execute('DROP TABLE card_meta');
    await db.execute('PRAGMA user_version = 75');
    await db.close();
    db = await AppDatabase.open(path: path);
    final repo = LearningRepository(db);
    await repo.put(LearningRepository.decksGroup, 'deck', const {});
    await repo.setSuspended(['a'], true);
    expect((await db.rawQuery("SELECT name FROM sqlite_master WHERE name = 'idx_learning_items_grp'")), hasLength(1));
    await db.close();
  });

  test('a backup carries the study content; the newer row wins in a merge', () async {
    final repo = LearningRepository(a.db);
    final deck = await repo.put(LearningRepository.decksGroup, 'deck', {'name': 'first'});
    final gone = await repo.put(LearningRepository.decksGroup, 'deck', {'name': 'gone'});
    await repo.remove(gone.id);
    await repo.setSuspended(['abc'], true);
    LibraryBackup backupOf(NoteRepository notes, Directory dir) => LibraryBackup(notes, NoteFileService(notes, supportDirectory: () async => dir));
    final file = '${root.path}/all.notationbackup';
    await backupOf(a.repo, a.dir).write(file);
    await backupOf(b.repo, b.dir).restore(file);
    await same();

    await Future<void>.delayed(const Duration(milliseconds: 5));
    await LearningRepository(b.db).update(deck.id, {'name': 'newer here'});
    await backupOf(b.repo, b.dir).restore(file, mode: RestoreMode.merge);
    expect((await LearningRepository(b.db).get(deck.id))!.data['name'], 'newer here');
  });
}
