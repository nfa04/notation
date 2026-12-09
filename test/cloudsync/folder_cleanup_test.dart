import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/folder_sync.dart';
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

/// Empty directories of the readable tree after moves, and what is left behind when the kind of files (plain or sealed) is changed.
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

  Future<void> later() => Future<void>.delayed(const Duration(milliseconds: 5));
  List<String> tree() => [for (final k in memory.files.keys) if (!k.startsWith('.notation-sync/')) k]..sort();

  Future<FolderSyncResult> raw(Device d, {bool encrypted = false}) => syncOf(d, encrypted: encrypted).run();
  bool dirOf(String path) => memory.dirExists(path);
  List<String> notes() => [for (final k in tree()) if (k.endsWith('.notation')) k];
  const profile = '.notation-sync/_profile';

  group('empty directories', () {
    test('a renamed folder leaves no directory of the old name', () async {
      final folder = await a.repo.createFolder('Biology');
      final id = await a.note('Cells', 'x');
      await a.repo.moveNote(id, folder);
      await run(a);
      expect(dirOf('Biology'), isTrue);
      await later();
      await a.repo.renameFolder(folder, 'Life');
      await run(a);
      expect(dirOf('Biology'), isFalse);
      expect(dirOf('Life'), isTrue);
      expect(notes(), ['Life/Cells.notation']);
    });

    test('a note moved out of a folder takes the folder with it when it was the last, and not when others are in it; the parents too', () async {
      final outer = await a.repo.createFolder('Science');
      final inner = await a.repo.createFolder('Biology', parentId: outer);
      final one = await a.note('One', '1');
      final two = await a.note('Two', '2');
      await a.repo.moveNote(one, inner);
      await a.repo.moveNote(two, inner);
      await run(a);
      expect(notes(), ['Science/Biology/One.notation', 'Science/Biology/Two.notation']);
      await later();
      await a.repo.moveNote(one, null);
      await run(a);
      expect(dirOf('Science/Biology'), isTrue, reason: 'Two is still in it');
      await later();
      await a.repo.moveNote(two, null);
      await run(a);
      expect(dirOf('Science/Biology'), isFalse);
      expect(dirOf('Science'), isFalse, reason: 'the parent became empty too');
      expect(notes(), ['One.notation', 'Two.notation']);
    });

    test('a note that is deleted, locked or trashed leaves no empty directory', () async {
      final folder = await a.repo.createFolder('Bin');
      final ids = [for (final t in ['A', 'B', 'C']) await a.note(t, t)];
      for (final id in ids) {
        await a.repo.moveNote(id, folder);
      }
      await run(a);
      await later();
      final lock = NoteLockService(a.repo, a.files, deviceAuth: _NoDevice(), vault: _Vault(), iterations: 1000);
      await lock.lockEncrypted(ids[0], 'pw');
      await a.repo.trashNote(ids[1]);
      await a.repo.deleteNote(ids[2]);
      await run(a);
      expect(notes(), isEmpty);
      expect(dirOf('Bin'), isFalse);
    });

    test('a directory with a file in it that is not a note, or with a directory in it, is kept', () async {
      final folder = await a.repo.createFolder('Biology');
      final id = await a.note('Cells', 'x');
      await a.repo.moveNote(id, folder);
      await run(a);
      await memory.write('Biology/readme.txt', Uint8List.fromList([1, 2, 3]));
      await later();
      await a.repo.moveNote(id, null);
      await run(a);
      expect(memory.files.containsKey('Biology/readme.txt'), isTrue);
      expect(dirOf('Biology'), isTrue);
      // a directory that holds only an empty directory is not empty either
      await memory.delete('Biology/readme.txt');
      memory.makeDir('Biology/Pictures');
      await later();
      await a.repo.moveNote(id, folder);
      await run(a);
      await later();
      await a.repo.moveNote(id, null);
      await run(a);
      expect(dirOf('Biology/Pictures'), isTrue);
      expect(dirOf('Biology'), isTrue);
    });

    test('a directory the library still puts a note into is kept even when it looks empty in the cloud', () async {
      final folder = await a.repo.createFolder('Shared');
      final one = await a.note('One', '1');
      final two = await a.note('Two', '2');
      await a.repo.moveNote(one, folder);
      await a.repo.moveNote(two, folder);
      await run(a);
      // the files are not there (another device took them away for the moment), the directory is
      await memory.delete('Shared/One.notation');
      await memory.delete('Shared/Two.notation');
      await later();
      await a.repo.moveNote(two, null);
      await run(a);
      expect(dirOf('Shared'), isTrue, reason: 'One belongs there');
    });

    test('a directory that another device puts a file into at that moment is not removed, and the file is not lost', () async {
      final folder = await a.repo.createFolder('Biology');
      final id = await a.note('Cells', 'x');
      await a.repo.moveNote(id, folder);
      await run(a);
      await later();
      await a.repo.moveNote(id, null);
      memory.beforeConditionalDelete = (path) async {
        memory.beforeConditionalDelete = null;
        await memory.write('Biology/Other.notation', Uint8List.fromList([9]));
      };
      await run(a);
      expect(memory.dirConflicts, 1);
      expect(memory.files.containsKey('Biology/Other.notation'), isTrue);
    });

    test('a service that cannot say what is in a directory is no problem for the run, the directory stays', () async {
      final folder = await a.repo.createFolder('Biology');
      final id = await a.note('Cells', 'x');
      await a.repo.moveNote(id, folder);
      await run(a);
      memory.canStamp = false;
      await later();
      await a.repo.moveNote(id, null);
      await run(a);
      expect(dirOf('Biology'), isTrue);
      expect(notes(), ['Cells.notation']);
    });

    test('the scan of outside changes does not take a removed directory for a deletion', () async {
      await setTakesOutsideChanges(a.settings, true);
      final folder = await a.repo.createFolder('Biology');
      final id = await a.note('Cells', 'x');
      final other = await a.note('Other', 'y');
      await a.repo.moveNote(id, folder);
      for (var i = 0; i < 2; i++) {
        await run(a);
        await later();
      }
      await a.repo.moveNote(id, null);
      await a.repo.renameNote(other, 'Else');
      for (var i = 0; i < 4; i++) {
        await run(a);
        await later();
      }
      expect(dirOf('Biology'), isFalse);
      expect([for (final n in await a.repo.listNotes()) n.title]..sort(), ['Cells', 'Else']);
      expect(notes(), ['Cells.notation', 'Else.notation']);
    });
  });

  group('changing the kind of files', () {
    Future<void> setUpTwo() async {
      final folder = await a.repo.createFolder('Biology');
      final one = await a.note('Cells', 'one');
      await a.repo.moveNote(one, folder);
      await a.note('Loose', 'two');
      await b.note('From B', 'three');
      await run(a);
      await run(b);
      await run(a);
      expect(notes(), ['Biology/Cells.notation', 'From B.notation', 'Loose.notation']);
    }

    test('plain to sealed takes away the readable files and the plain bookkeeping, and nothing else', () async {
      await memory.write(profile, Uint8List.fromList([7, 7]));
      await setUpTwo();
      await later();
      final r = await raw(a, encrypted: true);
      expect(r.problems, isEmpty);
      expect(notes(), isEmpty);
      expect([for (final k in memory.files.keys) if (k.endsWith('/manifest.json')) k], isEmpty, reason: 'the plain manifests of both devices are gone');
      expect(dirOf('Biology'), isFalse);
      expect(memory.files[profile], [7, 7]);
      // the sealed files are there
      expect(memory.files.keys.where((k) => RegExp(r'^\.notation-sync/x[0-9a-f]{20}/m$').hasMatch(k)), hasLength(1));
    });

    test('a file that was changed outside stays and is told once, and so does a foreign file', () async {
      await setUpTwo();
      memory.files['Biology/Cells.notation'] = Uint8List.fromList([1, 2, 3, 4]);
      await memory.write('Biology/readme.txt', Uint8List.fromList([5]));
      await later();
      final r = await raw(a, encrypted: true);
      expect(r.problems, hasLength(1));
      expect(r.problems.single, contains('One file'));
      expect(r.problems.single, contains('changed outside Notation'));
      expect(notes(), ['Biology/Cells.notation']);
      expect(memory.files.containsKey('Biology/readme.txt'), isTrue);
      final again = await raw(a, encrypted: true);
      expect(again.problems, isEmpty);
    });

    test('two devices that change at different times end with no readable files, also when the late one wrote the tree again meanwhile', () async {
      await setUpTwo();
      await later();
      await raw(a, encrypted: true);
      expect(notes(), isEmpty);
      // B has not heard yet: it changes a note and writes the readable tree again
      await b.note('Late', 'four');
      await later();
      await raw(b);
      expect(notes(), isNotEmpty, reason: 'the old kind came back on the device that did not switch yet');
      await later();
      await raw(b, encrypted: true);
      expect(notes(), isEmpty);
      expect([for (final k in memory.files.keys) if (k.endsWith('/manifest.json')) k], isEmpty);
      await raw(a, encrypted: true);
      await raw(b, encrypted: true);
      expect(notes(), isEmpty);
      expect(dirOf('Biology'), isFalse);
      expect([for (final n in await a.repo.listNotes()) n.title]..sort(), ['Cells', 'From B', 'Late', 'Loose']);
    });

    test('sealed to plain takes away the sealed files that the manifests point to, and the sealed manifests', () async {
      await setUpTwo();
      await raw(a, encrypted: true);
      await later();
      await raw(b, encrypted: true);
      await raw(a, encrypted: true);
      bool sealed(String k) => RegExp(r'^\.notation-sync/(x[0-9a-f]{20}/(m|b/.*|q/.*)|[ngkmaf]/[0-9a-f]{24})$').hasMatch(k);
      expect(memory.files.keys.where(sealed), isNotEmpty);
      await memory.write('.notation-sync/n/stranger', Uint8List.fromList([4]));
      await memory.write(profile, Uint8List.fromList([7]));
      await later();
      final r = await raw(a);
      expect(r.problems, isEmpty);
      expect(memory.files.keys.where(sealed), isEmpty);
      expect(memory.files.containsKey('.notation-sync/n/stranger'), isTrue, reason: 'no manifest points to it');
      expect(memory.files.containsKey(profile), isTrue);
      expect(notes(), isNotEmpty);
    });

    test('shared folders (the per-device layout) are changed as before', () async {
      await a.note('Cells', 'one');
      final plain = await syncOf(a, layout: FolderLayout.perDevice).run();
      expect(plain.problems, isEmpty);
      final plainManifest = '${FolderSync.directory(secret.cloudKey, a.identity.id, false)}/manifest.json';
      expect(memory.files.containsKey(plainManifest), isTrue);
      await later();
      final sealed = await syncOf(a, layout: FolderLayout.perDevice, encrypted: true).run();
      expect(sealed.problems, isEmpty);
      expect(memory.files.containsKey(plainManifest), isFalse);
      expect(memory.files.keys.where((k) => k.startsWith('.notation-sync/')), isEmpty);
      expect(await a.settings.get('cloud_mode_cleanup'), isNull);
    });

    group('lecture recordings', () {
      bool plainRec(String k) => k.startsWith('r-shared/');
      bool sealedRec(String k) => RegExp(r'^x[0-9a-f]{20}/').hasMatch(k);
      Uint8List sound(int seed, [int length = 3000]) => Uint8List.fromList([for (var i = 0; i < length; i++) (i * 31 + seed) & 255]);

      Future<String> recorded({bool both = true}) async {
        a.withAudio();
        if (both) b.withAudio();
        final n = await a.note('Lecture', 'text');
        await a.audio!.add(n, sound(1), title: 'Monday', duration: const Duration(minutes: 3));
        await run(a);
        await run(b);
        await run(a);
        return n;
      }

      test('plain to sealed takes the plain recordings away once the sealed ones are up, and keeps what nothing claims', () async {
        await recorded();
        expect(memory.files.keys.where(plainRec), isNotEmpty);
        await memory.write('r-shared/stranger.0', Uint8List.fromList([9]));
        await memory.write(profile, Uint8List.fromList([7]));
        await later();
        await run(a, encrypted: true);
        expect(memory.files.keys.where(sealedRec), isNotEmpty, reason: 'the recording is up in the new kind');
        expect(memory.files.keys.where(plainRec).toList(), ['r-shared/stranger.0']);
        expect(memory.files.containsKey(profile), isTrue);
        expect(await a.settings.get('cloud_mode_cleanup'), isEmpty);
        await later();
        await run(b, encrypted: true);
        expect(await b.audio!.counts(), isNotEmpty, reason: 'the other device keeps its copy');
        expect(memory.files.keys.where(plainRec).toList(), ['r-shared/stranger.0']);
      });

      test('with nothing else in the directory it goes away with the recordings', () async {
        await recorded();
        await later();
        await run(a, encrypted: true);
        expect(memory.files.keys.where(plainRec), isEmpty);
        expect(dirOf('r-shared'), isFalse);
      });

      test('sealed to plain takes the sealed pieces away, and an unclaimed file in their directory stays', () async {
        await recorded();
        await later();
        await run(a, encrypted: true);
        await later();
        await run(b, encrypted: true);
        await run(a, encrypted: true);
        final dir = memory.files.keys.firstWhere(sealedRec).split('/').first;
        await memory.write('$dir/stranger.0', Uint8List.fromList([9]));
        await later();
        await run(a);
        expect(memory.files.keys.where(plainRec), isNotEmpty);
        expect(memory.files.keys.where(sealedRec).toList(), ['$dir/stranger.0']);
        await later();
        await run(b);
        expect(await b.audio!.counts(), isNotEmpty);
      });

      test('a recording that this device does not hold stays in the old kind until some device has put it up in the new one', () async {
        await recorded(both: false); // B keeps no sound: it cannot put the recording up
        await later();
        await run(b, encrypted: true);
        expect(memory.files.keys.where(plainRec), isNotEmpty, reason: 'the only copy stays');
        expect(memory.files.keys.where(sealedRec), isEmpty);
        expect(memory.files.keys.any((k) => k.startsWith('.notation-sync/a/') && k.endsWith('.json')), isTrue, reason: 'the description that names it stays too');
        expect(await b.settings.get('cloud_mode_cleanup'), isNotEmpty, reason: 'the cleanup is still to be done');
        await later();
        await run(a, encrypted: true); // A holds the file and puts it up, and finishes the cleanup itself
        expect(memory.files.keys.where(sealedRec), isNotEmpty);
        expect(memory.files.keys.where(plainRec), isEmpty);
        await later();
        await run(b, encrypted: true);
        expect(await b.settings.get('cloud_mode_cleanup'), isEmpty);
        expect(memory.files.keys.where(sealedRec), isNotEmpty);
        expect(memory.files.keys.where(plainRec), isEmpty);
      });

      test('a recording whose marker was changed outside stays (it is not the one that was claimed)', () async {
        await recorded();
        final pieces = memory.files.keys.where(plainRec).toList()..sort();
        final marker = pieces.firstWhere((k) => k.endsWith('.i'));
        memory.files[marker] = Uint8List.fromList([1, 2, 3]); // not the marker that was written
        await later();
        await run(a, encrypted: true);
        expect(memory.files.keys.where(plainRec).length, pieces.length, reason: 'nothing of it is taken away');
        expect(await a.settings.get('cloud_mode_cleanup'), isEmpty);
      });

      test('two devices that change at different times: the second finds nothing left to remove and loses nothing', () async {
        await recorded();
        await later();
        await run(a, encrypted: true);
        expect(memory.files.keys.where(plainRec), isEmpty);
        await later();
        await run(b, encrypted: true);
        await run(a, encrypted: true);
        expect(memory.files.keys.where(plainRec), isEmpty);
        expect(memory.files.keys.where(sealedRec), isNotEmpty);
        expect(await b.audio!.counts(), isNotEmpty);
        expect(await a.audio!.counts(), isNotEmpty);
      });
    });
  });
}
