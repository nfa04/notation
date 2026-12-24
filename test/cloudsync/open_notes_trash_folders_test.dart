import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/devicesync/hlc.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';

import '../devicesync/harness.dart';
import '../support/temp_dir.dart';
import 'memory_cloud_folder.dart';

/// A folder whose reads of anything but a manifest wait for [gate] (the network is slow just when the content is fetched).
class _SlowContent extends MemoryCloudFolder {
  final Completer<void> gate = Completer<void>(), waiting = Completer<void>();

  _SlowContent(MemoryCloudFolder from) {
    files.addAll(from.files);
    dirs.addAll(from.dirs);
  }

  @override
  Future<Uint8List?> read(String path) async {
    if (path.split('/').last != 'm') { // (the manifest of a sealed folder)
      if (!waiting.isCompleted) waiting.complete();
      await gate.future;
    }
    return super.read(path);
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Device a, b;
  late MemoryCloudFolder cloud;
  late SyncSecret secret;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('open_trash_');
    secret = SyncSecret.create(Random(5));
    cloud = MemoryCloudFolder();
    a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa');
    for (final d in [a, b]) {
      for (final other in [a, b]) {
        await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
      }
    }
  });
  tearDown(() async {
    for (final d in [a, b]) {
      await d.db.close();
    }
    await deleteTree(root);
  });

  FolderSync syncOf(Device d, [MemoryCloudFolder? folder]) =>
      FolderSync(folder: folder ?? cloud, library: d.library, book: d.book, settings: d.settings, deviceId: d.identity.id, deviceName: d.name, key: secret.cloudKey, encrypted: true);

  Future<void> run(Device d) async => expect((await syncOf(d).run()).problems, isEmpty);

  Future<void> settle() async {
    for (var i = 0; i < 3; i++) {
      await run(a);
      await run(b);
    }
  }

  Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 3));

  test('while the newer copy of an open note is fetched, no other sync replaces the note, and what was typed meanwhile stays', () async {
    final id = await a.note('Open me', 'first text');
    await settle();
    await tick();
    await a.edit(id, 'second text');
    await run(a);

    b.library.busy = () => {id}; // (an editor has it open)
    final slow = _SlowContent(cloud);
    var untouched = true;
    final pull = syncOf(b, slow).pullNote(id, allow: () => untouched);
    await slow.waiting.future;
    // the person types, and a meeting with the other device goes on at the same time
    untouched = false;
    final info = (await a.library.noteInfo(id))!;
    await b.library.applyNote(a.identity.id, info, await a.library.noteBytes(id), data: true, meta: false);
    expect(await b.text(id), 'first text', reason: 'the note is open: a meeting leaves it alone');
    slow.gate.complete();
    expect(await pull, isFalse);
    expect(await b.text(id), 'first text');
  });

  test('a look for a newer copy that was cut short leaves the note protected', () async {
    final x = await a.note('X', 'x1'), y = await a.note('Y', 'y1');
    await settle();
    await tick();
    await a.edit(x, 'x2');
    await a.edit(y, 'y2');
    await run(a);
    b.library.busy = () => {x, y};
    // two looks that overlap, the first ending before the second
    final slowX = _SlowContent(cloud), slowY = _SlowContent(cloud);
    final first = syncOf(b, slowX).pullNote(x, allow: () => false);
    await slowX.waiting.future;
    final second = syncOf(b, slowY).pullNote(y, allow: () => false);
    await slowY.waiting.future;
    slowX.gate.complete();
    await first;
    slowY.gate.complete();
    await second;
    await run(b);
    expect(await b.text(x), 'x1');
    expect(await b.text(y), 'y1');
  });

  test('a note brought back from the trash stays when another device, which has not heard of it, empties its trash', () async {
    final id = await a.note('Shared', 'text');
    await settle();
    await tick();
    await a.repo.trashNote(id);
    await settle();
    await tick();
    await b.repo.restoreNote(id);
    await tick();
    await a.repo.purgeTrash(keep: null);
    await settle();
    for (final d in [a, b]) {
      expect({for (final n in await d.repo.listNotes()) n.id}, {id}, reason: d.name);
      expect(await d.repo.listTrash(), isEmpty, reason: d.name);
      expect(await d.text(id), 'text');
    }
  });

  test('what lay in the trash for a year and is emptied goes on the other devices too', () async {
    final id = await a.note('Shared', 'text');
    // (last edited before that: the deletion is not dated by a fresh version)
    final edited = DateTime.now().subtract(const Duration(days: 400)).millisecondsSinceEpoch;
    await a.db.update('notes', {'updated_at': edited, 'hlc': Hlc.fromMs(edited)}, where: 'id = ?', whereArgs: [id]);
    await settle();
    await a.repo.trashNote(id);
    await a.db.update('notes', {'deleted_at': DateTime.now().subtract(const Duration(days: 365)).millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [id]);
    await settle();
    await a.repo.purgeTrash();
    await a.library.pruneSyncData([b.identity.id], force: true);
    await settle();
    for (final d in [a, b]) {
      expect(await d.repo.listNotes(), isEmpty, reason: d.name);
      expect(await d.repo.listTrash(), isEmpty, reason: d.name);
    }
  });

  test('two devices that move two folders into each other end with one tree, without a circle', () async {
    final x = await a.repo.createFolder('X'), y = await a.repo.createFolder('Y');
    await settle();
    await tick();
    await a.repo.moveFolder(x, y);
    await b.repo.moveFolder(y, x);
    await settle();
    final trees = <Map<String, String?>>[];
    for (final d in [a, b]) {
      final parents = {for (final f in await d.repo.listFolders()) f.id: f.parentId};
      expect(parents.keys.toSet(), {x, y}, reason: d.name);
      expect(parents.values.where((p) => p == null), hasLength(1), reason: '${d.name}: one of the two is at the top');
      trees.add(parents);
    }
    expect(trees.first, trees.last);
  });

  test('moving a folder ends also in a library that has a circle already', () async {
    final x = await a.repo.createFolder('X'), y = await a.repo.createFolder('Y'), z = await a.repo.createFolder('Z');
    await a.db.update('folders', {'parent_id': y}, where: 'id = ?', whereArgs: [x]);
    await a.db.update('folders', {'parent_id': x}, where: 'id = ?', whereArgs: [y]);
    await a.repo.moveFolder(z, x).timeout(const Duration(seconds: 5));
    expect((await a.repo.listFolders()).firstWhere((f) => f.id == z).parentId, x);
  });
}
