import '../util/user_message.dart';
import '../util/tab_visibility.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'package:notation_content/collab/transport.dart';
import 'sync_devices.dart';
import 'sync_diag.dart';
import 'sync_hub.dart';
import 'sync_link.dart';
import 'sync_session.dart';
import 'peer_state.dart';

/// Syncing with the other devices: when (changes, the heartbeat of the room, "sync now", the looks from time to time), and one meeting with
/// another device from the connection to the outcome (see [SyncSession]).
class SyncRun {
  final SyncHub hub;
  SyncRun(this.hub);

  DeviceBook get book => hub.book;

  /// Syncs under way (also those another device started), those of this device by the id of the other, when they started and how
  /// often in a row they failed.
  int active = 0;
  final Set<String> running = {};
  final Map<String, DateTime> _attempts = {};
  final Map<String, int> _failures = {};

  /// The next try of a sync that failed, and the meetings that were asked for while one was running.
  Timer? syncRetry;
  Timer? _changeTimer;
  bool _resyncAfter = false;

  /// Counts the local changes of a temporary session; a sync clears "unsynced" only if it began after the last one (a sync that was
  /// already under way read the library before the change and did not carry it).
  int _changeSeq = 0;

  DateTime? checkUntil;
  Timer? _checkWindow, _checkTimer;
  DateTime? manualUntil;
  Timer? _manualTimer;

  /// When "sync now" (or a look from time to time) began: it ends early once every device that is online was synced with since.
  DateTime? _windowStart;

  void scheduleChecks() {
    _checkTimer?.cancel();
    if (!hub.check || !hub.isSetUp) return;
    _checkTimer = Timer.periodic(hub.checkEvery, (_) {
      if (!TabVisibility.hidden) startCheck(); // (wake() looks when the tab shows again)
    });
    startCheck();
  }

  /// One visit to the room: [hub.checkFor] long, to see whether another device is there and to sync with it if so.
  void startCheck() {
    if (!hub.loaded || !hub.check || !hub.isSetUp || hub.auto || hub.cloudCarries) return; // (in the room anyway, or the folder carries the sync)
    checkUntil = DateTime.now().add(hub.checkFor);
    _windowStart = DateTime.now();
    _checkWindow?.cancel();
    _checkWindow = Timer(hub.checkFor, () {
      checkUntil = null;
      hub.changed();
      hub.rooms.announce();
      unawaited(hub.rooms.applyPolicy());
    });
    unawaited(hub.rooms.applyPolicy().then((_) => hub.rooms.hello(ask: true)));
  }

  /// Asks the other devices to say whether they are there (when the settings are in front, every half minute). Without the
  /// automatic sync, and outside a visit to the room, there is nothing to ask: a device that is not in the room cannot know.
  void refreshStatus() {
    if (!hub.loaded || !hub.isSetUp) return;
    hub.rooms.expire();
    if (hub.rooms.room != null) {
      hub.rooms.hello(ask: true);
    } else {
      startCheck();
    }
    hub.changed();
  }

  bool get _metEveryone {
    final since = _windowStart, me = hub.ids.identity?.id;
    if (since == null) return true;
    for (final p in hub.peerStates.values) {
      if (!p.online || p.id == me || book.find(p.id) == null) continue;
      final last = hub.lastSync[p.id];
      if (last == null || last.isBefore(since)) return false;
    }
    return true;
  }

  /// Whether a manual sync is looking for the other devices.
  bool get lookingForDevices => manualUntil != null;

  /// Looks for the other devices of the profile for a couple of minutes and syncs with those that are there; they have to be
  /// looking too (or have the automatic sync on).
  Future<void> syncNow() async {
    if (!hub.isSetUp) return;
    _windowStart = DateTime.now();
    manualUntil = DateTime.now().add(hub.manualFor);
    _manualTimer?.cancel();
    _manualTimer = Timer(hub.manualFor, () {
      manualUntil = null;
      hub.changed();
      hub.rooms.announce();
      unawaited(hub.rooms.applyPolicy());
    });
    hub.changed();
    hub.rooms.announce();
    await hub.rooms.applyPolicy();
    syncOnlinePeers(force: true);
  }

  /// Connects to [peer] (or takes the connection [channel] it made) and runs a sync with it.
  Future<void> meet(String? peer, {PeerChannel? channel}) async {
    final me = await hub.ids.ensure();
    final secret = hub.rooms.secret;
    if (secret == null) {
      await channel?.close();
      return;
    }
    if (peer != null) {
      if (!hub.rooms.canMeet(peer) || running.contains(peer)) return;
      // a device that keeps knocking (or whose proof keeps failing) is not let to make this one set up connections non-stop
      final last = _attempts[peer];
      final failed = _failures[peer] ?? 0;
      final wait = failed == 0 ? Duration.zero : _backoff(failed);
      if (last != null && DateTime.now().difference(last) < wait) return;
      _attempts[peer] = DateTime.now();
      running.add(peer);
    }
    active++;
    final seqAtStart = _changeSeq;
    final state = peer == null ? null : hub.peerStates.putIfAbsent(peer, () => PeerState(peer, peer));
    state?.syncing = true;
    hub.changed();
    var who = peer;
    var askedForCode = false; // (this meeting got as far as comparing the code of a device that wants to be added)
    try {
      final link = hub.pairing.joinLink;
      final roomName = hub.rooms.room?.name ?? (await secret.roomKeys()).room; // (the room of today)
      final c = channel ?? await hub.rooms.linker!.connect(peer!);
      final session = SyncSession(
        channel: c,
        secret: secret,
        roomName: roomName,
        identity: me,
        deviceName: hub.deviceName,
        book: book,
        profile: hub.profile,
        library: hub.library,
        history: hub.history,
        offer: hub.pairing.offerOn(secret, link),
        liveSecretFor: hub.liveSecretFor,
        confirmBulkDelete: hub.bulkDelete.allow,
        rotationFor: (who) => hub.rotation.owing && identical(secret, hub.rotation.previous) && hub.rotation.state!.owed.contains(who) ? hub.secret!.bytes : null,
        rotationDelivered: (who) async {
          hub.rotation.state?.owed.remove(who);
          await hub.rotation.save();
        },
        removedTold: (who) async {
          if (hub.rotation.state?.tell.remove(who) ?? false) await hub.rotation.save();
        },
        onRotation: hub.rotation.take,
        syncsLibrary: hub.rooms.syncWanted,
        lazyNotes: hub.temp.lazyNotes,
        accounts: hub.accounts,
        visiting: hub.temp.isTemporary,
        isVisitor: hub.temp.devices.containsKey,
        join: link == null ? null : hub.pairing.joinOn(onAsked: () => askedForCode = true),
        onProgress: (what, fraction) {
          _progress = what;
          _fraction = fraction;
          hub.changed();
        },
      );
      syncDiag(
        'meeting: ${peer == null ? 'a device called' : 'calling $peer'}, this device ${me.id} (${keyTag(me.publicKey)}), room $roomName',
      );
      final outcome = await session.run();
      who = outcome.peerId ?? who;
      syncDiag(
        'meeting: ended ${outcome.end}${outcome.problem == null ? '' : ' (${outcome.problem})'} with ${outcome.peerId} (${outcome.peerName})',
      );
      if (outcome.live != null) {
        hub.acceptLive(outcome.live!); // (a device that wants to work on a note live with this one)
      } else {
        await _finished(outcome, link, askedForCode: askedForCode, seqAtStart: seqAtStart);
      }
    } catch (e) {
      syncDiag('meeting: failed with $e');
      hub.problemText = userMessage(e);
      if (state != null) state.problem = hub.problemText;
      if (peer != null) _failures[peer] = (_failures[peer] ?? 0) + 1;
    } finally {
      active--;
      if (peer != null) running.remove(peer);
      state?.syncing = false;
      _progress = null;
      _fraction = null;
      hub.changed();
      if (_resyncAfter && running.isEmpty) {
        _resyncAfter = false;
        syncOnlinePeers();
      } else if (peer != null && (_failures[peer] ?? 0) > 0 && (_failures[peer] ?? 0) <= maxRetries && !hub.disposed) {
        // the connection broke or the other device did not answer: once more after a pause (longer each time), the sync starts over
        // from the lists of both, so nothing that was taken in is taken twice
        syncRetry?.cancel();
        syncRetry = Timer(_backoff(_failures[peer]!) + const Duration(seconds: 1), () => syncOnlinePeers(force: true));
      }
    }
  }

  /// How long to wait before meeting a device again after [failures] failed meetings in a row: 10 s, 20 s, ... at most 5 minutes.
  static Duration _backoff(int failures) => Duration(seconds: min(300, 5 << min(failures, 6)));

  /// How many times in a row a sync that failed is tried again by itself.
  static const maxRetries = 4;

  String? _progress;
  double? _fraction;

  /// What the sync that is running does now, and how far it is.
  String? get progress => _progress;
  double? get fraction => _fraction;

  Future<void> _finished(SyncOutcome outcome, SyncLink? link, {bool askedForCode = false, int? seqAtStart}) async {
    if (outcome.declined) return; // (this device turned a sync away, as it does not sync now: nothing went wrong)
    final id = outcome.peerId;
    final state = id == null ? null : hub.peerStates.putIfAbsent(id, () => PeerState(id, outcome.peerName ?? id));
    if (id != null) {
      if (outcome.ok) {
        _failures.remove(id);
      } else {
        _failures[id] = (_failures[id] ?? 0) + 1;
      }
    }
    if (outcome.removedSelf) {
      await hub.leave();
      hub.problemText = outcome.problem;
      return;
    }
    if (outcome.rotated) {
      // (the new secret was given or taken; no libraries were synced): on to the room it names
      hub.changed();
      await hub.rooms.applyPolicy();
      return;
    }
    if (outcome.ok) {
      try {
        await hub.library.pruneSyncData([for (final d in book.active) if (d.id != hub.ids.identity?.id) d.id]);
      } catch (e) {
        debugPrint('[sync] pruning failed: $e');
      }
      if (state != null) {
        state.problem = null;
        state.lastSync = DateTime.now();
        hub.lastSync[state.id] = state.lastSync!;
        if (hub.temp.devices.containsKey(state.id)) hub.temp.devices[state.id] = state.lastSync!.millisecondsSinceEpoch;
        await hub.settings.set(SyncSettingKeys.last, jsonEncode({for (final e in hub.lastSync.entries) e.key: e.value.millisecondsSinceEpoch}));
      }
      if (outcome.paired) await hub.pairing.finishPairing(link, id);
      if (hub.temp.isTemporary && hub.temp.isUnsynced && seqAtStart == _changeSeq && !(_changeTimer?.isActive ?? false) && !_resyncAfter) {
        hub.temp.isUnsynced = false; // (nothing changed since this sync started)
        hub.temp.updateLeaveGuard();
      } else if (hub.temp.isTemporary && hub.temp.isUnsynced && seqAtStart != _changeSeq && !(_changeTimer?.isActive ?? false)) {
        // a change came while this sync was under way and its timer has fired already (it found this sync running, or its poke was
        // taken for part of it): nothing else will carry the change, so one more sync follows this one
        _resyncAfter = true;
      }
      if (outcome.changes > 0 || outcome.paired) hub.onSettingsChanged?.call();
      // "sync now" and a look from time to time end once every device that is online was synced with (not at the first one)
      if (_metEveryone && (manualUntil != null || checkUntil != null)) {
        manualUntil = null;
        _manualTimer?.cancel();
        checkUntil = null;
        _checkWindow?.cancel();
        _windowStart = null;
        hub.rooms.announce();
      }
      hub.problemText = null;
      if (!hub.auto && !hub.pairing.offering) unawaited(hub.rooms.applyPolicy());
    } else {
      state?.problem = outcome.problem;
      if (link != null && !askedForCode) {
        // (a device that joins tries every device it finds: one that is not offering the link turns it away, and that is not the
        // end of the join - it goes on until the device that made the link answers, or the time is up)
        return;
      }
      hub.problemText = outcome.problem;
      if (link != null) {
        hub.pairing.joinProblem = outcome.problem;
        hub.pairing.endJoin();
      }
    }
  }

  // ---- again and again

  void localChanged() {
    _changeSeq++;
    if (hub.temp.isTemporary && !hub.temp.isUnsynced) {
      hub.temp.isUnsynced = true;
      hub.temp.updateLeaveGuard();
      hub.changed();
    }
    if (hub.rooms.room == null) return;
    _changeTimer?.cancel();
    _changeTimer = Timer(hub.changeDelay, () => syncOnlinePeers(force: true));
  }

  /// [peer] has something new and asks for a sync. While one with it is still running, that one may have read the other library before
  /// the change: once more afterwards (or the change would wait for the next sync from time to time).
  void poked(String peer) {
    if (running.contains(peer)) {
      _resyncAfter = true;
    } else {
      unawaited(meet(peer));
    }
  }

  /// Syncs with the devices that are online: those with the lower id are asked to connect, the others connect themselves.
  void syncOnlinePeers({bool force = false}) {
    final me = hub.ids.identity?.id;
    final room = hub.rooms.room;
    if (me == null || room == null || !room.connected || !hub.rooms.syncWanted) return;
    for (final p in hub.peerStates.values.where((p) => p.online && p.syncs && book.find(p.id) != null)) {
      if (running.contains(p.id)) {
        _resyncAfter = true; // something changed while it was syncing: once more afterwards
        continue;
      }
      if (me.compareTo(p.id) < 0) {
        unawaited(meet(p.id));
      } else {
        room.send({'t': 'poke', 'from': me, 'to': p.id});
      }
    }
  }

  /// What the sync that is running does now, and how far it is (see [progress]).
  void stopWindows() {
    manualUntil = null;
    checkUntil = null;
    _checkTimer?.cancel();
  }

  void dispose() {
    _changeTimer?.cancel();
    _manualTimer?.cancel();
    _checkTimer?.cancel();
    _checkWindow?.cancel();
    syncRetry?.cancel();
  }
}
