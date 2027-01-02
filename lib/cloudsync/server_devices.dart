import 'dart:convert';

import 'package:crypto/crypto.dart' as hash;
import 'package:flutter/foundation.dart';

import 'package:notation_content/collab/secure_box.dart';
import '../data/settings_repository.dart';
import '../devicesync/device_sync_service.dart';
import '../devicesync/sync_devices.dart';
import '../devicesync/sync_diag.dart';
import 'cloud_folder.dart';
import 'cloud_sync_service.dart';

/// What a device of the profile says about itself in a Notation server account: who it is (its id, name and key, as on the list of
/// devices) and where it syncs the library through a folder.
class ServerDeviceRecord {
  final PairedDevice device;
  final bool cloudOn;
  final String? provider, folder;

  /// Whether the files in the folder are sealed.
  final bool encrypted;

  /// When the device wrote it (milliseconds).
  final int at;

  const ServerDeviceRecord({required this.device, required this.cloudOn, this.provider, this.folder, this.encrypted = true, this.at = 0});

  Map<String, Object?> _body() => {
        'v': 1,
        'device': device.toJson(),
        'cloud': {'on': cloudOn, 'provider': provider, 'folder': folder, 'mode': encrypted ? 'enc' : 'plain'},
      };

  Uint8List toBytes(int at) => Uint8List.fromList(utf8.encode(jsonEncode({..._body(), 'at': at})));

  /// What the record says, without the time it was written (to tell whether it has to be written again).
  String get fingerprint => jsonEncode(_body());

  static ServerDeviceRecord? fromBytes(Uint8List bytes) {
    try {
      final j = (jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>();
      if (j['v'] != 1) return null;
      final d = PairedDevice.fromJson(j['device']);
      final c = (j['cloud'] as Map?)?.cast<String, Object?>() ?? const {};
      if (d == null) return null;
      return ServerDeviceRecord(
        device: d,
        cloudOn: c['on'] == true,
        provider: c['provider'] as String?,
        folder: c['folder'] as String?,
        encrypted: c['mode'] != 'plain',
        at: j['at'] as int? ?? 0,
      );
    } catch (_) {
      return null;
    }
  }
}

/// How the devices of a profile that are signed in to the same Notation server account find each other.
///
/// A device that joins the profile with the secret from the account's keybag knows no other device (see
/// `DeviceSyncService.joinWithSecret`), and the sync through a folder only reads the devices on the list. So each device keeps a record of
/// itself in the directory [dir] of the account, sealed with the key of the profile, and takes the records of the others onto its list.
///
/// Who can add a device this way: someone who both reaches the account (its password or a device token) and has the secret of the
/// profile, which is what the keybag of the account hands to anyone with the password anyway. A device that was taken out of the profile
/// has the old secret: its record no longer opens.
class ServerDeviceDirectory {
  /// At the top of the account, outside the folder of the sync, so that a device that only just signed in finds it before it knows
  /// which folder the others use.
  static const dir = '.notation-devices';

  /// What this device wrote last (the fingerprint and the key it was sealed with): it is written again only when that changed.
  static const _kSent = 'nserver_device_sent';

  final SettingsRepository settings;

  /// The account's own files (a folder with no name).
  final CloudFolder Function() folder;

  /// Whether the account is signed in on this device.
  final bool Function() available;

  ServerDeviceDirectory({required this.settings, required this.folder, required this.available});

  static String pathOf(Uint8List key, String deviceId) =>
      '$dir/d-${hash.Hmac(hash.sha256, key).convert(utf8.encode('server-device:$deviceId')).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join().substring(0, 24)}';

  static List<int> placeOf(String path) => utf8.encode('notation-server-device-v1|$path');

  /// Writes the record of this device when it says something new.
  Future<void> publish(Uint8List key, ServerDeviceRecord mine) async {
    final path = pathOf(key, mine.device.id);
    final sent = '${hash.sha256.convert([...key, ...utf8.encode(mine.fingerprint)])}';
    if (await settings.get(_kSent) == sent) return;
    final sealed = await sealApart(key, mine.toBytes(DateTime.now().millisecondsSinceEpoch), aad: placeOf(path));
    await folder().write(path, sealed);
    await settings.set(_kSent, sent);
    syncDiag('server devices: wrote the record of ${mine.device.id} (${mine.device.name}) to $path');
  }

  /// The records of the profile whose key is [key] (records of other profiles, or of an older secret, do not open and are left out).
  Future<List<ServerDeviceRecord>> read(Uint8List key) async {
    final f = folder();
    final out = <ServerDeviceRecord>[];
    for (final name in await f.list(dir)) {
      if (!name.startsWith('d-')) continue;
      final path = '$dir/$name';
      final raw = await f.read(path);
      if (raw == null) continue;
      try {
        final r = ServerDeviceRecord.fromBytes(await openApart(key, raw, aad: placeOf(path)));
        // (the name of the file is tied to the id: a record moved to the place of another device is not believed)
        if (r != null && pathOf(key, r.device.id) == path) out.add(r);
      } catch (_) {
        // another profile, or a secret this profile no longer has
      }
    }
    return out;
  }

  /// Writes this device's record, then puts the devices of the other records on [book]. Returns the other records.
  Future<List<ServerDeviceRecord>> exchange({required Uint8List key, required ServerDeviceRecord mine, required DeviceBook book, VoidCallback? onNewDevices}) async {
    await publish(key, mine);
    final others = [for (final r in await read(key)) if (r.device.id != mine.device.id) r];
    if (others.isNotEmpty && await book.merge([for (final r in others) r.device], trusted: true)) {
      syncDiag('server devices: the list is now ${book.describe()}');
      onNewDevices?.call();
    }
    return others;
  }

  /// [exchange] for this device of [devices], with what [cloud] does now; an empty list when the device has no profile yet or the
  /// account is not signed in here.
  Future<List<ServerDeviceRecord>> exchangeFor(DeviceSyncService devices, CloudSyncService cloud) async {
    final secret = devices.profileSecret, id = devices.deviceId;
    final me = id == null ? null : devices.book.find(id);
    if (secret == null || me == null || !available()) return const [];
    return exchange(
      key: secret.cloudKey,
      mine: ServerDeviceRecord(device: me, cloudOn: cloud.enabled, provider: cloud.providerId, folder: cloud.folderName, encrypted: cloud.encrypted),
      book: devices.book,
      onNewDevices: devices.refreshPeers,
    );
  }

  /// Moves the sync through a folder of [cloud] to the server (the service [providerId]) and switches it on, in the folder and with the
  /// kind of files the other devices of the profile use there; when no other device does yet, this device keeps its folder, and its
  /// kind of files unless [encryptedWhenAlone] says.
  Future<void> useForCloud(DeviceSyncService devices, CloudSyncService cloud, {required String providerId, bool? encryptedWhenAlone}) async {
    await devices.ensureProfile();
    final there = choiceOf(await exchangeFor(devices, cloud), providerId);
    await cloud.useService(providerId, folder: there?.folder, encrypted: there?.encrypted ?? encryptedWhenAlone);
  }

  /// Where the other devices sync through this server: the latest record of one whose sync through a folder is on and uses
  /// [providerId]; null when none does.
  static ServerDeviceRecord? choiceOf(List<ServerDeviceRecord> others, String providerId) {
    final using = [for (final r in others) if (r.cloudOn && r.provider == providerId && (r.folder ?? '').isNotEmpty) r]..sort((a, b) => b.at.compareTo(a.at));
    return using.firstOrNull;
  }
}
