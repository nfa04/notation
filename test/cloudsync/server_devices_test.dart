import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/collab/notation_server_storage.dart';
import 'package:notes/cloudsync/cloud_sync_service.dart';
import 'package:notes/cloudsync/server_devices.dart';
import 'package:notation_content/collab/secure_box.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/devicesync/device_sync_service.dart';
import 'package:notes/devicesync/server_profile_adoption.dart';
import 'package:notes/devicesync/sync_devices.dart' show MemorySyncKeys;
import 'package:notes/devicesync/sync_keys.dart';

import '../devicesync/fakes.dart';
import '../devicesync/harness.dart';
import '../support/temp_dir.dart';
import 'memory_cloud_folder.dart';

/// Two devices signed in to the same Notation server account (a laptop that made the account, a phone that signed in and took the
/// profile from the keybag) and that never sync directly: they find each other through the records in the account (see
/// ServerDeviceDirectory) and sync through the folder there. Before this, the phone joined the profile knowing no other device, and took
/// in nothing.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late FakeServer server;
  late Device a, b;
  late DeviceSyncService sa, sb;
  late CloudSyncService ca, cb;
  late ServerDeviceDirectory da, db;
  late ValueNotifier<bool> accountA, accountB;
  // the account's files, by the folder they were asked for ('' is the top of the account)
  final folders = <String, MemoryCloudFolder>{};
  MemoryCloudFolder folder(String name) => folders.putIfAbsent(name, MemoryCloudFolder.new);

  DeviceSyncService serviceFor(Device d, void Function() settingsChanged) => DeviceSyncService(
        settings: d.settings,
        keys: MemorySyncKeys(),
        library: d.library,
        profile: d.profile,
        serverOf: () => 'wss://signal.example',
        changes: d.repo.changes,
        onSettingsChanged: settingsChanged,
        openRoom: (srv, secret) async => FakeRoom(server, (await secret.roomKeys()).room),
        makeLinker: (room, me) => FakeLinker(server, (room as FakeRoom).name, me),
      );

  CloudSyncService cloudFor(Device d, DeviceSyncService s, ValueNotifier<bool> account, ServerDeviceDirectory Function() directory) => CloudSyncService(
        d.settings,
        s,
        [
          CloudProvider(id: 'nextcloud', label: 'Nextcloud', available: () => true, folderFor: (n) => folder('nextcloud:$n'), changes: ValueNotifier(0)),
          CloudProvider(
            id: 'notation-server',
            label: 'Notation server',
            available: () => account.value,
            folderFor: folder,
            changes: account,
            capabilities: NotationServerStorage.capabilities,
            beforeRun: () async {
              await directory().exchangeFor(s, s.cloud!);
            },
          ),
        ],
        changes: d.repo.changes,
        afterChange: const Duration(milliseconds: 200),
        retryDelays: const [],
      );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('serverdevices_');
    server = FakeServer();
    folders.clear();
    accountA = ValueNotifier(true);
    accountB = ValueNotifier(false);
    a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    b = await Device.create('Phone', root, profileId: 'bbbbbbbbbbbbbbbb');
    sa = serviceFor(a, () => unawaited(ca.load()));
    sb = serviceFor(b, () => unawaited(cb.load()));
    da = ServerDeviceDirectory(settings: a.settings, folder: () => folder(''), available: () => accountA.value);
    db = ServerDeviceDirectory(settings: b.settings, folder: () => folder(''), available: () => accountB.value);
    ca = cloudFor(a, sa, accountA, () => da);
    cb = cloudFor(b, sb, accountB, () => db);
    sa.cloud = ca;
    sb.cloud = cb;
    await sa.load();
    await sb.load();
    await ca.load();
    await cb.load();
  });

  tearDown(() async {
    ca.dispose();
    cb.dispose();
    sa.dispose();
    sb.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await a.db.close();
    await b.db.close();
    await deleteTree(root);
  });

  /// What the app does when the phone signs in: the secret from the keybag becomes its profile (see adoptServerProfile), then the sync
  /// through a folder goes to the server.
  Future<void> phoneSignsIn({bool? encryptedWhenAlone}) async {
    accountB.value = true;
    final taken = await adoptServerProfile(
      secret: sa.profileSecret!.bytes,
      current: sb.profileSecret?.bytes,
      confirmReplace: () async => true,
      leave: sb.leave,
      join: (s) async {
        await sb.joinWithSecret(SyncSecret(s), '', '');
      },
    );
    expect(taken, anyOf(ProfileAdoption.joined, ProfileAdoption.replaced));
    await db.useForCloud(sb, cb, providerId: 'notation-server', encryptedWhenAlone: encryptedWhenAlone);
    await cb.idle;
  }

  test('a phone that signs in takes in the laptop\'s notes, in the laptop\'s folder and kind of files, and the laptop takes in the phone\'s', () async {
    final fromLaptop = await a.note('From the laptop', 'hello');
    // the laptop syncs in plain files through the server, in a folder of its own name (what the person had)
    await sa.ensureProfile();
    await ca.setEncrypted(false);
    await ca.setFolderName('My notes');
    await da.useForCloud(sa, ca, providerId: 'notation-server');
    await ca.idle;
    expect(ca.problem, isNull);
    expect(ca.providerId, 'notation-server');

    await phoneSignsIn(encryptedWhenAlone: true);

    expect(sb.book.find(sa.deviceId!), isNotNull, reason: 'the phone knows the laptop');
    expect(cb.enabled, isTrue);
    expect(cb.providerId, 'notation-server');
    expect(cb.folderName, 'My notes');
    expect(cb.encrypted, isFalse, reason: 'the laptop\'s plain files, not the sealed ones a sealed account would make on its own');
    expect(cb.problem, isNull);
    expect(await b.text(fromLaptop), 'hello');

    // the other way: the laptop learns the phone at its next run and takes in what was written there
    final fromPhone = await b.note('From the phone', 'hi there');
    await cb.syncNow();
    await cb.idle;
    await ca.syncNow();
    await ca.idle;
    expect(sa.book.find(sb.deviceId!), isNotNull, reason: 'the laptop knows the phone');
    expect(ca.problem, isNull);
    expect(await a.text(fromPhone), 'hi there');
  });

  test('a laptop that syncs through another service is followed to the server once it moves there', () async {
    final fromLaptop = await a.note('Before', 'kept');
    await sa.ensureProfile();
    await ca.setEnabled(true); // (Nextcloud: the first service with an account)
    await ca.idle;
    expect(ca.providerId, 'nextcloud');
    await da.useForCloud(sa, ca, providerId: 'notation-server');
    await ca.idle;
    expect(ca.providerId, 'notation-server');

    await phoneSignsIn();
    expect(cb.providerId, 'notation-server');
    expect(await b.text(fromLaptop), 'kept');
  });

  test('the first device keeps its folder and its kind of files, and a sealed account seals when nothing says otherwise', () async {
    await sa.ensureProfile();
    await ca.setFolderName('Mine');
    await da.useForCloud(sa, ca, providerId: 'notation-server', encryptedWhenAlone: true);
    await ca.idle;
    expect(ca.folderName, 'Mine');
    expect(ca.encrypted, isTrue);
    expect(ca.enabled, isTrue);
  });

  test('a record of another profile, or one moved to the place of another device, is not believed', () async {
    await sa.ensureProfile();
    await da.useForCloud(sa, ca, providerId: 'notation-server');
    await ca.idle;
    final key = sa.profileSecret!.cloudKey;
    final mine = (await da.read(key)).single;
    expect(mine.device.id, sa.deviceId);

    // a record sealed with another profile's key: left out
    final otherKey = SyncSecret.create().cloudKey;
    final stranger = ServerDeviceRecord(device: mine.device, cloudOn: true, provider: 'notation-server', folder: 'X');
    final strangerPath = ServerDeviceDirectory.pathOf(otherKey, 'ffffffffffffffff');
    await folder('').write(strangerPath, await sealApart(otherKey, stranger.toBytes(1), aad: ServerDeviceDirectory.placeOf(strangerPath)));
    // the laptop's own file copied to the name of another device: opens nowhere (it is sealed to its place)
    final moved = ServerDeviceDirectory.pathOf(key, 'eeeeeeeeeeeeeeee');
    await folder('').write(moved, (await folder('').read(ServerDeviceDirectory.pathOf(key, sa.deviceId!)))!);
    expect([for (final r in await da.read(key)) r.device.id], [sa.deviceId]);
  });

  test('the record is written again only when what it says changed', () async {
    await sa.ensureProfile();
    await da.useForCloud(sa, ca, providerId: 'notation-server');
    await ca.idle;
    final path = ServerDeviceDirectory.pathOf(sa.profileSecret!.cloudKey, sa.deviceId!);
    final first = await folder('').read(path);
    await ca.syncNow();
    await ca.idle;
    expect(await folder('').read(path), first);
    await ca.setFolderName('Elsewhere');
    await ca.idle;
    expect((await da.read(sa.profileSecret!.cloudKey)).single.folder, 'Elsewhere');
  });
}
