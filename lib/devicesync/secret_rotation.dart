import 'dart:async';

import 'package:flutter/foundation.dart';

import 'device_trust.dart';
import 'sync_devices.dart';
import 'sync_diag.dart';
import 'sync_hub.dart';
import 'sync_keys.dart';

/// The new secret of the profile after a device was taken out (see [RotationState]): the devices that have not been given it are visited in
/// the room of the old one for a while.
class SecretRotation {
  final SyncHub hub;
  SecretRotation(this.hub);

  DeviceBook get book => hub.book;

  /// The secret before the last change (null: none is owed).
  SyncSecret? previous;
  RotationState? state;
  bool graceVisit = false;
  Timer? _graceTimer, _graceEnd;

  /// Some devices have not been given the new secret yet: this one has it and visits the room of the old one for them now and then.
  bool get owing => previous != null && state != null && !state!.done;

  /// The removed devices (taken out within the time the old secret is kept) that were not told yet.
  Set<String> toTell() {
    final since = DateTime.now().millisecondsSinceEpoch - RotationState.keepFor.inMilliseconds;
    return {for (final d in book.all) if (!d.active && (d.removedAt ?? 0) > since) d.id};
  }

  /// How many devices have not been given the new secret yet (0: all have it).
  int get devicesWithoutNewSecret => owing ? state!.owed.length : 0;

  Future<void> load() async {
    final saved = RotationState.parse(await hub.settings.get(RotationState.settingKey));
    final bytes = await hub.keys.previousSecret();
    if (saved == null || bytes == null || bytes.length != SyncSecret.length || saved.expired() || hub.secret == null) {
      if (saved != null || bytes != null) await clear();
      return;
    }
    // (devices that were taken out since are not owed anything)
    saved.owed.removeWhere((id) => book.find(id) == null);
    saved.tell.removeWhere((id) => book.find(id) == null);
    previous = SyncSecret(bytes);
    state = saved;
    if (saved.done) {
      await clear();
      return;
    }
    schedule();
  }

  Future<void> save() async {
    final r = state;
    if (r == null || r.done) return clear();
    await hub.settings.set(RotationState.settingKey, r.toText());
  }

  Future<void> clear({bool apply = true}) async {
    previous = null;
    state = null;
    graceVisit = false;
    _graceTimer?.cancel();
    _graceTimer = null;
    _graceEnd?.cancel();
    await hub.keys.setPreviousSecret(null);
    await hub.settings.remove(RotationState.settingKey);
    if (apply && !hub.disposed) unawaited(hub.rooms.applyPolicy());
  }

  /// Makes a new secret (the old one is kept as the previous one) after the device [removed] was taken out.
  Future<void> rotate(String removed) async {
    final old = hub.secret!;
    final owed = {for (final d in book.active) if (d.id != hub.ids.identity?.id) d.id};
    final fresh = SyncSecret.create();
    syncDiag('rotate: $removed was taken out, a new secret is made; owed to ${owed.join(', ')}');
    await hub.keys.setProfileSecret(fresh.bytes);
    hub.secret = fresh;
    // (the removed device is told in the old room even when every device that stays has the new secret: it may show up much later)
    await hub.keys.setPreviousSecret(old.bytes);
    previous = old;
    state = RotationState(owed, DateTime.now().millisecondsSinceEpoch, {removed});
    await save();
    schedule();
    await hub.onSecretRotated?.call();
    await hub.rooms.applyPolicy();
  }

  /// Another device of the profile gave this one the new secret (see `SyncSession`).
  Future<void> take(Uint8List bytes, String from) async {
    final old = hub.secret;
    if (old == null || listEquals(old.bytes, bytes)) return; // (a device that has it already visits the old room too)
    syncDiag('rotate: $from gave this device the new secret');
    await hub.keys.setPreviousSecret(old.bytes);
    await hub.keys.setProfileSecret(bytes);
    previous = old;
    hub.secret = SyncSecret(bytes);
    // the devices that have it: this one and the one that gave it; the others may not
    final owed = {for (final d in book.active) if (d.id != hub.ids.identity?.id && d.id != from) d.id};
    state = RotationState(owed, DateTime.now().millisecondsSinceEpoch, toTell());
    await save();
    if (!(state?.done ?? true)) schedule();
    unawaited(hub.onSecretRotated?.call() ?? Future<void>.value());
  }

  void schedule() {
    _graceTimer ??= Timer.periodic(hub.graceEvery, (_) => visitNow());
    visitNow();
  }

  /// Goes into the room of the previous secret for [hub.graceFor]: the devices that were not told of the new secret are there.
  void visitNow() {
    if (hub.disposed) return;
    if (state?.expired() ?? false) {
      unawaited(clear());
      return;
    }
    if (!owing) return;
    graceVisit = true;
    _graceEnd?.cancel();
    _graceEnd = Timer(hub.graceFor, () {
      graceVisit = false;
      if (!hub.disposed) unawaited(hub.rooms.applyPolicy());
    });
    // (in the room of the old secret the devices that were not told say they are here; one that is there already is met now)
    unawaited(hub.rooms.applyPolicy().then((_) {
      if (!hub.disposed && graceVisit) hub.run.syncOnlinePeers(force: true);
    }));
  }

  void dispose() {
    _graceTimer?.cancel();
    _graceEnd?.cancel();
  }
}
