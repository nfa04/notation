import 'sync_devices.dart';
import 'sync_diag.dart';
import 'sync_hub.dart';
import 'sync_keys.dart';

/// Who this device is: its id and the key it proves it by, read once or made the first time, and the check that the list of devices holds
/// the key this device signs with.
class IdentityKeeper {
  final SyncHub hub;
  IdentityKeeper(this.hub);

  DeviceBook get book => hub.book;

  DeviceIdentity? identity;

  /// Whether the entry of this device on its own list holds another key than the one it signs with (see [diagSelf]).
  bool outOfStep = false;

  Future<DeviceIdentity>? _identityLoading;

  /// Who this device is: read once, or made the first time (two that ask at once get the same).
  Future<DeviceIdentity> ensure() async {
    final have = identity;
    if (have != null) return have;
    return _identityLoading ??= _load().whenComplete(() => _identityLoading = null);
  }

  Future<DeviceIdentity> _load() async {
    // the id and the secret half are one entry of the keystore, so that they cannot come from two different times
    final kept = await hub.keys.deviceIdentity();
    final settingsId = await hub.settings.get(SyncSettingKeys.deviceId);
    syncDiag(
      'identity: keystore entry ${kept == null ? 'none' : kept.id}, legacy seed ${await hub.keys.deviceSeed() == null ? 'none' : 'present'}, settings id $settingsId',
    );
    if (kept != null && kept.seed.length == 32) {
      if (settingsId != kept.id) {
        syncDiag(
          'identity: settings id $settingsId differs from the keystore id ${kept.id}; the keystore one is used',
        );
        await hub.settings.set(SyncSettingKeys.deviceId, kept.id);
      }
      final me = identity = await DeviceIdentity.fromSeed(kept.id, kept.seed);
      syncDiag(
        'identity: this device is ${me.id}, key ${keyTag(me.publicKey)} (from the keystore entry)',
      );
      diagSelf('identity loaded');
      return me;
    }
    // (a device from before: the two were kept apart - take over what is there)
    final seed = await hub.keys.deviceSeed();
    final id = await hub.settings.get(SyncSettingKeys.deviceId);
    if (seed != null && seed.length == 32 && id != null) {
      await hub.keys.setDeviceIdentity((id: id, seed: seed));
      final me = identity = await DeviceIdentity.fromSeed(id, seed);
      syncDiag(
        'identity: this device is ${me.id}, key ${keyTag(me.publicKey)} (taken over from the two old places)',
      );
      diagSelf('identity migrated');
      return me;
    }
    final fresh = await DeviceIdentity.create();
    await hub.keys.setDeviceIdentity((id: fresh.id, seed:fresh.seed));
    await hub.settings.set(SyncSettingKeys.deviceId, fresh.id);
    syncDiag(
      'identity: NEW device ${fresh.id}, key ${keyTag(fresh.publicKey)} (nothing was kept${seed != null || id != null ? ': old seed ${seed != null}, old id $id' : ''})',
    );
    return identity = fresh;
  }

  /// Logs whether the entry this device has for itself on its list holds the key it actually signs with. They must be the same: the
  /// others learn this device's key from that entry (and from the endorsement made from it), and refuse the device when it signs
  /// with another one.
  void diagSelf(String where) {
    final me = identity;
    if (me == null) return;
    PairedDevice? entry;
    for (final d in book.all) {
      if (d.id == me.id) entry = d;
    }
    final wasOut = outOfStep;
    outOfStep =
        entry != null && keyTag(entry.publicKey) != keyTag(me.publicKey);
    if (wasOut != outOfStep && hub.loaded) hub.changed();
    if (entry == null) {
      syncDiag(
        'self-check ($where): ${me.id} is not on the list (${book.all.length} devices)',
      );
    } else if (keyTag(entry.publicKey) != keyTag(me.publicKey)) {
      syncDiag(
        'self-check ($where): MISMATCH - the list has key ${keyTag(entry.publicKey)} for this device ${me.id}, it signs with ${keyTag(me.publicKey)}',
      );
    } else {
      syncDiag(
        'self-check ($where): ok, ${me.id} key ${keyTag(me.publicKey)}${entry.active ? '' : ' (but removed on the list)'}',
      );
    }
  }

  /// Makes this device a new one (a new id and key): what it was is forgotten here.
  Future<void> forget() async {
    await hub.keys.setDeviceIdentity(null);
    await hub.keys.setDeviceSeed(null);
    await hub.settings.remove(SyncSettingKeys.deviceId);
    identity = null;
    await ensure();
  }
}
