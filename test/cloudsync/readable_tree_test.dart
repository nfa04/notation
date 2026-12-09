import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/cloudsync/outside_intake.dart';
import 'package:notes/cloudsync/outside_changes.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/lock/note_lock_service.dart';

import '../devicesync/harness.dart';
import '../support/temp_dir.dart';
import 'memory_cloud_folder.dart';
import 'recording_cloud_folder.dart';

class _Vault implements PassphraseVault {
  final Map<String, String> kept = {};
  @override
  Future<String?> read(String id) async => kept[id];
  @override
  Future<void> write(String id, String s) async => kept[id] = s;
  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class _NoDevice implements DeviceAuth {
  @override
  Future<bool> available() async => false;
  @override
  Future<bool> authenticate(String reason) async => false;
}

/// The readable tree of a plain shared folder (step 2) and the intake of changes made outside the app (step 3).
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Device a, b;
  late MemoryCloudFolder memory;
  late RecordingCloudFolder cloud;
  late SyncSecret secret;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('readabletree_');
    secret = SyncSecret.create(Random(7));
    memory = MemoryCloudFolder();
    cloud = RecordingCloudFolder(memory);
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

  FolderSync syncOf(Device d, {bool encrypted = false, FolderLayout layout = FolderLayout.shared, Future<bool> Function(int, String)? confirm}) => FolderSync(
        folder: cloud,
        library: d.library,
        book: d.book,
        settings: d.settings,
        deviceId: d.identity.id,
        deviceName: d.name,
        key: secret.cloudKey,
        encrypted: encrypted,
        layout: layout,
        confirmBulkDelete: confirm,
      );

  Future<FolderSyncResult> run(Device d, {bool encrypted = false, FolderLayout layout = FolderLayout.shared, Future<bool> Function(int, String)? confirm}) async {
    final r = await syncOf(d, encrypted: encrypted, layout: layout, confirm: confirm).run();
    expect(r.problems, isEmpty);
    return r;
  }

  String manifestOf(Device d) => '.notation-sync/${FolderSync.directory(secret.cloudKey, d.identity.id, false)}/manifest.json';
  Map<String, Object?> manifestJson(Device d) => (jsonDecode(utf8.decode(memory.files[manifestOf(d)]!)) as Map).cast<String, Object?>();
  Map<String, String> claimed(Device d) => ((manifestJson(d)['notes'] ?? const {}) as Map).cast<String, String>();
  Future<void> later() => Future<void>.delayed(const Duration(milliseconds: 5));
  List<String> tree() => [for (final k in memory.files.keys) if (!k.startsWith('.notation-sync/')) k]..sort();
  String textOf(String path) => utf8.decode(memory.files[path]!, allowMalformed: true);

  group('the readable tree', () {
    test('an edited note is one write to its readable file and one to the manifest, and nothing is moved or deleted', () async {
      final folder = await a.repo.createFolder('Biology');
      final id = await a.note('Cell structure', 'one');
      await a.repo.moveNote(id, folder);
      await run(a);
      expect(tree(), ['Biology/Cell structure.notation']);
      expect(memory.files.keys.where((k) => k.startsWith('.notation-sync/n/')), isEmpty);
      await later();
      await a.edit(id, 'two');
      cloud.reset();
      await run(a);
      expect(cloud.written.keys.toSet(), {'Biology/Cell structure.notation', manifestOf(a)});
      expect(cloud.removed, isEmpty);
      expect(cloud.moved, isEmpty);
      expect(tree(), ['Biology/Cell structure.notation']);
    });

    test('a note outside every folder is at the top', () async {
      await a.note('Loose', 'x');
      await run(a);
      expect(tree(), ['Loose.notation']);
    });

    test('renaming a note is one move (and the write of the new content over it)', () async {
      final id = await a.note('Cells', 'one');
      await run(a);
      await later();
      await a.repo.renameNote(id, 'Genetics');
      cloud.reset();
      await run(a);
      expect(cloud.moved, ['Cells.notation -> Genetics.notation']);
      expect(cloud.removed, isEmpty);
      expect(tree(), ['Genetics.notation']);
      expect(claimed(a)[id], 'Genetics.notation');
    });

    test('moving a note to a folder is one move and no write of the note', () async {
      final id = await a.note('Cells', 'one');
      final folder = await a.repo.createFolder('Biology');
      await run(a);
      await later();
      await a.repo.moveNote(id, folder);
      cloud.reset();
      await run(a);
      expect(cloud.moved, ['Cells.notation -> Biology/Cells.notation']);
      expect(cloud.written.keys.toSet(), {manifestOf(a)});
      expect(tree(), ['Biology/Cells.notation']);
    });

    test('renaming a folder is one directory move, whatever is in it', () async {
      final folder = await a.repo.createFolder('Biology');
      for (final t in ['One', 'Two', 'Three']) {
        final id = await a.note(t, t);
        await a.repo.moveNote(id, folder);
      }
      await run(a);
      expect(tree(), hasLength(3));
      await later();
      await a.repo.renameFolder(folder, 'Life science');
      cloud.reset();
      await run(a);
      expect(cloud.moved, ['Biology -> Life science']);
      expect(cloud.written.keys.toSet(), {manifestOf(a)}, reason: 'no note was written again');
      expect(tree(), ['Life science/One.notation', 'Life science/Three.notation', 'Life science/Two.notation']);
      // and the files are what the manifest says
      final j = manifestJson(a);
      for (final f in claimed(a).values) {
        expect((j['hashes'] as Map)[f], sha256.convert(memory.files[f]!).toString());
      }
    });

    test('two notes that swap their titles end up in the right files', () async {
      final one = await a.note('A', 'text of one');
      final two = await a.note('B', 'text of two');
      await run(a);
      await later();
      await a.repo.renameNote(one, 'B');
      await a.repo.renameNote(two, 'A');
      await run(a);
      final ids = [one, two]..sort();
      expect(tree(), ['A.notation', 'B.notation']);
      final other = Device.create('Third', root, profileId: 'aaaaaaaaaaaaaaaa');
      final c = await other;
      for (final o in [a, b, c]) {
        await c.book.add(PairedDevice(id: o.identity.id, name: o.name, publicKey: o.identity.publicKey, addedAt: 1));
        await o.book.add(PairedDevice(id: c.identity.id, name: c.name, publicKey: c.identity.publicKey, addedAt: 1));
      }
      await run(c);
      expect(await c.text(one), 'text of one');
      expect(await c.text(two), 'text of two');
      expect(ids, hasLength(2));
      await c.db.close();
    });

    test('a note put in the trash, locked or deleted leaves the readable tree', () async {
      final trash = await a.note('Trashed', 't');
      final gone = await a.note('Gone', 'g');
      final locked = await a.note('Secret', 's');
      final keep = await a.note('Keep', 'k');
      await run(a);
      expect(tree(), ['Gone.notation', 'Keep.notation', 'Secret.notation', 'Trashed.notation']);
      final lock = NoteLockService(a.repo, a.files, deviceAuth: _NoDevice(), vault: _Vault(), iterations: 1000);
      await lock.lockEncrypted(locked, 'pw');
      await a.repo.trashNote(trash);
      await a.repo.deleteNote(gone);
      await later();
      await run(a);
      expect(tree(), ['Keep.notation'], reason: 'a locked note must never show under its title');
      expect(memory.files.keys.where((k) => k.startsWith('.notation-sync/n/')).toSet(), {'.notation-sync/n/$trash.notation', '.notation-sync/n/$locked.notation'});
      expect(claimed(a).keys.toSet(), containsAll([keep, trash, locked]));
      expect(claimed(a).containsKey(gone), isFalse);
      // coming back out of the trash: the file goes back to its title
      await a.repo.restoreNote(trash);
      cloud.reset();
      await run(a);
      expect(tree(), ['Keep.notation', 'Trashed.notation']);
      expect(cloud.moved, ['.notation-sync/n/$trash.notation -> Trashed.notation']);
    });

    test('a clash of titles and characters that are not allowed come out the same on two devices, and the second moves nothing', () async {
      final ids = [await a.note('Same', '1'), await a.note('Same', '2'), await a.note('A/B: what?', '3'), await a.note('', '4')];
      await run(a);
      final paths = tree();
      expect(paths, hasLength(4));
      expect(paths.where((p) => p.startsWith('Same')), hasLength(2));
      expect(paths.any((p) => p.contains(':') || p.contains('?')), isFalse);
      cloud.reset();
      await run(b);
      for (final id in ids) {
        expect(await b.text(id), isNotEmpty);
      }
      await run(b);
      await run(a);
      expect(cloud.moved, isEmpty, reason: 'both devices work out the same places');
      expect(cloud.removed.keys.where((k) => !k.startsWith('.notation-sync/')), isEmpty);
      expect(tree(), paths);
      expect(claimed(b), claimed(a));
    });

    test('the second device reads a note at the place the newest claim says, also in a folder that it renames', () async {
      final folder = await a.repo.createFolder('Biology');
      final id = await a.note('Cells', 'one');
      await a.repo.moveNote(id, folder);
      await run(a);
      await run(b);
      expect(await b.text(id), 'one');
      await later();
      await a.repo.renameFolder(folder, 'Life');
      await a.repo.renameNote(id, 'Cell');
      await a.edit(id, 'two');
      await run(a);
      expect(tree(), ['Life/Cell.notation']);
      await run(b);
      expect(await b.text(id), 'two');
      cloud.reset();
      await run(b);
      expect(cloud.moved, isEmpty);
      expect(tree(), ['Life/Cell.notation']);
    });

    test('a device that works out another place is followed by its claim, not by the reader\'s own computation', () async {
      final id = await a.note('Cells', 'one');
      await run(a);
      // the file is at a place the reader would not compute: the manifest says where
      final j = manifestJson(a);
      final bytes = memory.files.remove('Cells.notation')!;
      memory.files['Elsewhere/Odd name.notation'] = bytes;
      (j['notes'] as Map)[id] = 'Elsewhere/Odd name.notation';
      final hashes = (j['hashes'] as Map);
      hashes['Elsewhere/Odd name.notation'] = hashes.remove('Cells.notation');
      memory.files[manifestOf(a)] = Uint8List.fromList(utf8.encode(jsonEncode(j)));
      final r = await syncOf(b).run();
      expect(r.problems, isEmpty);
      expect(await b.text(id), 'one');
    });

    test('a manifest that names a place outside the tree rules is refused for that note', () async {
      final id = await a.note('Cells', 'one');
      await run(a);
      final bad = [
        '../Cells.notation',
        '/Cells.notation',
        'Biology//Cells.notation',
        '.notation-sync/${FolderSync.directory(secret.cloudKey, a.identity.id, false)}/manifest.json',
        '.notation-sync/Cells.notation',
        'Cells.txt',
        'r-shared/x.notation',
      ];
      for (final ref in bad) {
        final j = manifestJson(a);
        (j['notes'] as Map)[id] = ref;
        memory.files[manifestOf(a)] = Uint8List.fromList(utf8.encode(jsonEncode(j)));
        final r = await syncOf(b).run();
        expect(r.problems, isNotEmpty, reason: ref);
        expect(await b.repo.listNotes(), isEmpty, reason: ref);
      }
    });

    test('plain files of the step before (.notation-sync/n/<id>.notation) are moved to the readable place by the next publish', () async {
      final id = await a.note('Cells', 'one');
      await run(a);
      // make the folder look as the step before left it
      final hidden = '.notation-sync/n/$id.notation';
      memory.files[hidden] = memory.files.remove('Cells.notation')!;
      final published = (jsonDecode((await a.settings.get('cloud_published'))!) as Map).cast<String, Object?>();
      final entry = (published['n:$id'] as Map).cast<String, Object?>();
      final hash = entry['h'];
      entry['f'] = hidden;
      published['n:$id'] = entry;
      published.remove('p:folders');
      await a.settings.set('cloud_published', jsonEncode(published));
      await a.settings.set('cloud_published_hash', '');
      final j = manifestJson(a);
      (j['notes'] as Map)[id] = hidden;
      (j['hashes'] as Map)
        ..clear()
        ..[hidden] = hash;
      memory.files[manifestOf(a)] = Uint8List.fromList(utf8.encode(jsonEncode(j)));
      await later();
      cloud.reset();
      await run(a);
      expect(cloud.moved, ['$hidden -> Cells.notation']);
      expect(tree(), ['Cells.notation']);
      expect(memory.files.containsKey(hidden), isFalse);
      expect(claimed(a)[id], 'Cells.notation');
      await run(b);
      expect(await b.text(id), 'one');
    });

    test('sealed and per-device folders are as they were: no readable names', () async {
      await a.note('Cells', 'one');
      await run(a, encrypted: true);
      expect(tree(), isEmpty);
      await run(b, layout: FolderLayout.perDevice, encrypted: true);
      expect(tree().where((k) => k.endsWith('.notation')), isEmpty);
      expect(cloud.moved, isEmpty);
    });
  });

  group('changes made in the cloud folder outside the app', () {
    Future<void> on(Device d, bool value) => setTakesOutsideChanges(d.settings, value);

    /// Two runs: a change is done when the second scan finds it still there (the first sight may be a device in the middle of publishing).
    Future<void> settle(Device d, {Future<bool> Function(int, String)? confirm}) async {
      await run(d, confirm: confirm);
      await later();
      await run(d, confirm: confirm);
    }

    /// The note file of a note made on [d] (which is then deleted): what a note file from somewhere else looks like.
    Future<Uint8List> noteFileWith(Device d, String title, String text) async {
      final id = await d.note(title, text);
      final bytes = (await d.library.noteBytes(id))!;
      await d.repo.deleteNote(id);
      return bytes;
    }

    /// The note file of the note [id] with another text in it (what the web page's copy of the file has).
    Future<Uint8List> editedElsewhere(Device d, String id, String text) async {
      await d.edit(id, text);
      return (await d.library.noteBytes(id))!;
    }

    Future<List<String>> titles(Device d) async => [for (final n in await d.repo.listNotes()) n.title]..sort();

    test('on: a note file dropped into a folder becomes a note (in a folder made for it), once', () async {
      await on(a, true);
      await a.note('Mine', 'm');
      await run(a);
      memory.files['Uni/Dropped.notation'] = await noteFileWith(b, 'Dropped', 'from the web');
      await run(a);
      expect(await titles(a), ['Mine'], reason: 'not on first sight');
      await later();
      await run(a);
      expect(await titles(a), ['Dropped', 'Mine']);
      final got = (await a.repo.listNotes()).firstWhere((n) => n.title == 'Dropped');
      expect(await a.text(got.id), 'from the web');
      expect([for (final f in await a.repo.listFolders()) f.name], ['Uni']);
      expect(got.folderId, isNotNull);
      for (var i = 0; i < 3; i++) {
        await later();
        await run(a);
      }
      expect(await titles(a), ['Dropped', 'Mine'], reason: 'not taken in again');
      expect(tree(), ['Mine.notation', 'Uni/Dropped.notation']);
      await run(b);
      expect(await titles(b), ['Dropped', 'Mine']);
    });

    test('on: a title with a hash is not taken as an outside rename of its file', () async {
      await on(a, true);
      final id = await a.note('C# basics', 'one');
      await run(a);
      expect(tree(), ['C_ basics.notation']);
      await settle(a);
      await settle(a);
      expect((await a.repo.loadNote(id))!.title, 'C# basics');
      expect(tree(), ['C_ basics.notation']);
    });

    test('on: a note synced under the old rule (100% sure) is moved once to its new name, with no outside-change confusion', () async {
      await on(a, true);
      final id = await a.note('100% sure', 'one');
      await run(a);
      // Put the cloud folder in the state the old rule left: the file and the claim under the name with the percent sign.
      memory.files['100% sure.notation'] = memory.files.remove('100_ sure.notation')!;
      final published = (jsonDecode((await a.settings.get('cloud_published'))!) as Map).cast<String, Object?>();
      final entry = (published['n:$id'] as Map).cast<String, Object?>();
      final hash = entry['h'];
      entry['f'] = '100% sure.notation';
      published['n:$id'] = entry;
      await a.settings.set('cloud_published', jsonEncode(published));
      await a.settings.set('cloud_published_hash', '');
      final m = manifestJson(a);
      (m['notes'] as Map)[id] = '100% sure.notation';
      (m['hashes'] as Map)
        ..clear()
        ..['100% sure.notation'] = hash;
      memory.files[manifestOf(a)] = Uint8List.fromList(utf8.encode(jsonEncode(m)));
      await later();
      cloud.reset();
      await settle(a);
      expect(cloud.moved, ['100% sure.notation -> 100_ sure.notation']);
      expect(cloud.removed.keys.where((k) => !k.startsWith('.notation-sync/')), isEmpty);
      expect(tree(), ['100_ sure.notation']);
      expect(claimed(a)[id], '100_ sure.notation');
      expect((await a.repo.loadNote(id))!.title, '100% sure');
      expect(await a.text(id), 'one');
    });

    test('on: a rename in the web page is taken in as a rename, and the file stays where it was put', () async {
      await on(a, true);
      final id = await a.note('Cells', 'one');
      await run(a);
      memory.files['Genetics.notation'] = memory.files.remove('Cells.notation')!;
      await settle(a);
      expect((await a.repo.loadNote(id))!.title, 'Genetics');
      expect(tree(), ['Genetics.notation']);
      expect(await a.text(id), 'one');
      expect(claimed(a)[id], 'Genetics.notation');
      await run(b);
      expect((await b.repo.loadNote(id))!.title, 'Genetics');
    });

    test('on: moving a file to another folder in the web page moves the note', () async {
      await on(a, true);
      final folder = await a.repo.createFolder('Biology');
      final id = await a.note('Cells', 'one');
      await run(a);
      memory.files['Biology/Cells.notation'] = memory.files.remove('Cells.notation')!;
      await settle(a);
      expect((await a.repo.loadNote(id))!.title, 'Cells');
      expect((await a.repo.listNotes()).single.folderId, folder);
      expect(tree(), ['Biology/Cells.notation']);
    });

    test('on: an edit of the file in the web page is taken in as an edit of the note and travels on', () async {
      await on(a, true);
      final id = await a.note('Cells', 'one');
      await run(a);
      await run(b);
      memory.files['Cells.notation'] = await editedElsewhere(b, id, 'changed outside');
      await settle(a);
      expect(await a.text(id), 'changed outside');
      expect(await a.repo.listNotes(), hasLength(1));
      await later();
      await run(a);
      await run(b);
      expect(await b.text(id), 'changed outside');
      expect(await b.repo.listNotes(), hasLength(1));
    });

    test('on: an outside edit of a note that was also changed here since is kept as a note of its own, nothing is lost', () async {
      await on(a, true);
      final id = await a.note('Cells', 'one');
      await run(a);
      await run(b);
      memory.files['Cells.notation'] = await editedElsewhere(b, id, 'changed outside');
      await run(a); // (first sight)
      await later();
      await a.edit(id, 'changed here');
      await later();
      await run(a);
      expect(await a.text(id), 'changed here');
      final texts = [for (final n in await a.repo.listNotes()) await a.text(n.id)]..sort();
      expect(texts, ['changed here', 'changed outside']);
    });

    test('on: what this device wrote itself is no outside change', () async {
      await on(a, true);
      final id = await a.note('Cells', 'one');
      await run(a);
      for (var i = 0; i < 3; i++) {
        await later();
        await a.edit(id, 'text $i');
        await run(a);
        await later();
        await run(a);
      }
      expect(await a.repo.listNotes(), hasLength(1));
      expect(await a.text(id), 'text 2');
      await later();
      cloud.reset();
      final r = await run(a);
      expect(r.put, 0);
      expect(r.taken, 0);
    });

    test('on: a note deleted in the web page goes to the trash', () async {
      await on(a, true);
      final id = await a.note('Cells', 'one');
      await a.note('Keep', 'k');
      await run(a);
      memory.files.remove('Cells.notation');
      await settle(a);
      expect(await titles(a), ['Keep']);
      expect(await a.repo.loadNote(id), isNotNull, reason: 'it is in the trash, not gone');
    });

    test('on: many notes deleted at once ask first, and nothing goes when the person says no', () async {
      await on(a, true);
      for (var i = 0; i < 60; i++) {
        await a.note('N$i', '$i');
      }
      await run(a);
      for (var i = 0; i < 55; i++) {
        memory.files.remove('N$i.notation');
      }
      var asked = 0;
      await settle(a, confirm: (n, from) async {
        asked++;
        expect(n, 55);
        return false;
      });
      expect(asked, 1);
      expect(await a.repo.listNotes(), hasLength(60), reason: 'refused: nothing was deleted');
      await later();
      await run(a, confirm: (n, from) async => true);
      expect(await a.repo.listNotes(), hasLength(5));
    });

    test('on: a listing that fails or comes back empty deletes nothing', () async {
      await on(a, true);
      await a.note('One', '1');
      await a.note('Two', '2');
      await run(a);
      // the folder cannot say what is in it
      memory.canStamp = false;
      for (final k in tree()) {
        memory.files.remove(k);
      }
      await settle(a, confirm: (n, f) async => true);
      expect(await a.repo.listNotes(), hasLength(2));
      // the folder looks empty (the sync's own files are there)
      memory.canStamp = true;
      await settle(a, confirm: (n, f) async => true);
      expect(await a.repo.listNotes(), hasLength(2));
    });

    test('on: a file of a note that was deleted here does not bring it back', () async {
      await on(a, true);
      final id = await a.note('Cells', 'one');
      await a.note('Keep', 'k');
      await run(a);
      final file = memory.files['Cells.notation']!;
      await a.repo.deleteNote(id);
      await later();
      await run(a);
      memory.files['Cells.notation'] = file;
      await settle(a);
      expect(await titles(a), ['Keep']);
    });

    test('off: an outside edit is written over by the next publish, nothing is imported', () async {
      final id = await a.note('Cells', 'one');
      await run(a);
      await run(b);
      memory.files['Dropped.notation'] = await noteFileWith(b, 'Dropped', 'x');
      memory.files['Cells.notation'] = await editedElsewhere(b, id, 'changed outside');
      await settle(a);
      expect(await a.text(id), 'one');
      expect(await a.repo.listNotes(), hasLength(1));
      await later();
      await a.edit(id, 'two');
      await run(a);
      expect(await a.text(id), 'two');
      expect(textOf('Cells.notation'), isNot(contains('changed outside')));
    });

    Future<List<String>> texts(Device d) async => [for (final n in await d.repo.listNotes()) await d.text(n.id)]..sort();

    test('on: a note changed here and edited outside in the same run: the file is not written over, the outside edit is kept as a note of its own and the local one is published', () async {
      await on(a, true);
      final id = await a.note('Cells', 'one');
      await run(a);
      await run(b);
      final outside = await editedElsewhere(b, id, 'from the web');
      await memory.write('Cells.notation', outside);
      await later();
      await a.edit(id, 'local two');
      cloud.reset();
      await run(a); // (first sight of the outside edit: the note is held back)
      expect(memory.files['Cells.notation'], outside, reason: 'not written over');
      expect(cloud.written.keys, isNot(contains('Cells.notation')));
      expect(await texts(a), ['local two']);
      await later();
      await run(a); // (confirmed: kept as a note of its own, the local one is published)
      expect(await texts(a), ['from the web', 'local two']);
      await later();
      await run(a);
      expect(memory.files['Cells.notation'], isNot(outside));
      expect(await a.text(id), 'local two');
      expect(tree().where((k) => k.endsWith('.notation')), hasLength(2));
    });

    test('on: a note is held back for three runs at most when the file changes again before every scan, then the file as it is comes in as a note of its own', () async {
      await on(a, true);
      final id = await a.note('Cells', 'one');
      await run(a);
      await run(b);
      await later();
      await a.edit(id, 'local two');
      for (var i = 1; i <= deferLimit; i++) {
        await memory.write('Cells.notation', await editedElsewhere(b, id, 'outside $i'));
        await later();
        await run(a);
        expect(await texts(a), ['local two'], reason: 'run $i: held back');
        expect(textOf('Cells.notation'), isNot(contains('local two')));
      }
      await memory.write('Cells.notation', await editedElsewhere(b, id, 'outside last'));
      await later();
      await run(a);
      expect(await texts(a), ['local two', 'outside last']);
      await later();
      await run(a);
      expect(await texts(a), ['local two', 'outside last']);
      expect(await a.text(id), 'local two');
      expect(tree().where((k) => k.endsWith('.notation')), hasLength(2));
    });

    test('on: a file edited outside between the scan and the write is not written over, and the next runs keep both', () async {
      await on(a, true);
      final id = await a.note('Cells', 'one');
      await run(a);
      await run(b);
      await later();
      await a.edit(id, 'local two');
      final outside = await editedElsewhere(b, id, 'from the web');
      memory.beforeConditionalWrite = (path) async {
        memory.beforeConditionalWrite = null;
        await memory.write(path, outside);
      };
      await run(a);
      expect(memory.conflicts, 1);
      expect(memory.files['Cells.notation'], outside);
      expect(await texts(a), ['local two']);
      await later();
      await run(a); // (first sight)
      expect(await texts(a), ['local two']);
      await later();
      await run(a);
      expect(await texts(a), ['from the web', 'local two'], reason: 'the outside edit is seen as one by the next scans');
      await later();
      await run(a);
      expect(await texts(a), ['from the web', 'local two']);
      expect(tree().where((k) => k.endsWith('.notation')), hasLength(2));
    });

    test('on: a file removed outside does not hold back the note: a note changed here is written again, one not changed is trashed after the second scan', () async {
      await on(a, true);
      final changed = await a.note('Changed', 'one');
      final kept = await a.note('Untouched', 'u');
      await a.note('Other', 'o');
      await run(a);
      memory.files.remove('Changed.notation');
      memory.files.remove('Untouched.notation');
      await later();
      await a.edit(changed, 'two');
      await run(a);
      expect(tree(), contains('Changed.notation'), reason: 'written again at once');
      await later();
      await run(a);
      final notes = {for (final n in await a.repo.listNotes()) n.id: n};
      expect(notes[changed], isNotNull);
      expect(notes[kept], isNull, reason: 'in the trash');
    });
  });

}
