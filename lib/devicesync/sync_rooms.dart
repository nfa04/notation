import '../util/user_message.dart';
import '../util/tab_visibility.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:notation_content/collab/transport.dart';
import '../l10n/language.dart';
import 'sync_devices.dart';
import 'sync_diag.dart';
import 'sync_hub.dart';
import 'sync_keys.dart';
import 'sync_room.dart';
import 'device_sync_service.dart';

/// Opens the room of a profile on the signalling server.
typedef RoomOpener = Future<SyncRoom> Function(String server, SyncSecret secret);

typedef LinkerFactory = PeerLinker Function(SyncRoom room, String me);

/// This device in the room of its profile on the signalling server: opens and closes it as the wishes of the person ask, says that it is here
/// (sealed: the server sees no names), keeps who of the others is online, and hears of the devices that come and go.
class SyncRooms {
  final SyncHub hub;
  SyncRooms(this.hub);

  DeviceBook get book => hub.book;

  SyncRoom? room;
  PeerLinker? linker;
  StreamSubscription<Map<String, Object?>>? _roomSub;
  StreamSubscription<PeerChannel>? _incomingSub;
  StreamSubscription<bool>? _connectionSub;
  // (the signs of life, the sync every [resync], and the next try to open the room after the server could not be reached)
  Timer? _beat, _resyncTimer, _reopen;

  /// A periodic sync with the online devices was skipped because the web tab was hidden: [DeviceSyncService.wake] makes it up.
  bool missedWhileHidden = false;
  bool _opening = false;

  /// The secret of the room this device is in.
  SyncSecret? secret;

  bool get _wantRoom => hub.loaded && (hub.pairing.joinLink != null || hub.pairing.answerCode != null || (hub.secret != null && (syncWanted || shared.isNotEmpty)));

  /// The secret of the room this device should be in: the one of the link it joins with, of the browser's code it answers, or of
  /// the profile.
  SyncSecret? get wantedSecret => hub.pairing.joinLink?.secret ?? hub.pairing.answerCode?.secret ?? (hub.rotation.graceVisit && hub.rotation.previous != null ? hub.rotation.previous : hub.secret);

  /// Whether the library is synced with the devices in the room now (a device that is only there for a note that is open is not:
  /// with the automatic sync off, the person did not ask for it).
  bool get syncWanted => hub.auto || hub.pairing.offering || hub.run.manualUntil != null || hub.run.checkUntil != null || hub.pairing.joinLink != null || hub.rotation.graceVisit;

  /// The notes that are offered to be worked on live: those that are open, unless the person switched that off.
  Set<String> get shared => hub.liveTogether && hub.live != null && hub.pairing.answerCode == null ? hub.openNotes : const {};

  Future<void> applyPolicy() async {
    if (hub.disposed) return;
    if (room != null && !identical(secret, wantedSecret)) {
      // this device is in another room than the one it should be in (it went into the room of a browser's code, or came back from it)
      if (hub.run.active > 0) {
        Timer(const Duration(seconds: 2), () => unawaited(applyPolicy()));
        return;
      }
      await close();
    }
    if (_wantRoom) {
      if (room == null && !_opening) await _open();
    } else if (room != null) {
      if (hub.run.active > 0) {
        // a sync is under way: its connection goes through this room's linker, so the room stays until it is done
        Timer(const Duration(seconds: 2), () => unawaited(applyPolicy()));
        return;
      }
      await close();
    }
  }

  Future<void> _open() async {
    final link = hub.pairing.joinLink;
    final answer = link == null ? hub.pairing.answerCode : null;
    final secret = wantedSecret;
    final server = link?.server ?? answer?.server ?? hub.signalServer;
    if (secret == null || server == null || server.isEmpty) return;
    _opening = true;
    final me = await hub.ids.ensure();
    try {
      syncDiag(
        'room: opening on $server as ${me.id} (${keyTag(me.publicKey)})${link == null ? '' : ' with a link'}',
      );
      final opened = await hub.openRoom(server, secret);
      if (hub.disposed || !_wantRoom) {
        await opened.close();
        return;
      }
      syncDiag('opened: open, name ${opened.name}');
      hub.ids.diagSelf('opened open');
      room = opened;
      this.secret = secret;
      hub.problemText = null;
      linker = hub.makeLinker(opened, me.id);
      _roomSub = opened.messages.listen(_onRoom);
      _incomingSub = linker!.incoming.listen((c) => unawaited(hub.run.meet(null, channel: c)));
      var wasUp = true;
      _connectionSub = opened.connection.listen((up) {
        if (up) {
          hello(ask: !wasUp);
          // the connection to the server was lost and is back: the other devices may have changed things (or tried to reach this one)
          if (!wasUp) hub.run.syncRetry = Timer(const Duration(seconds: 3), () => hub.run.syncOnlinePeers(force: true));
          // and the notes that are open on two devices are worked on live again (the sessions broke with the connection)
          if (!wasUp) {
            hub.liveFailures.clear();
            hub.live?.wake(); // (a guest that lost its host tries again now that the way to it is back)
            unawaited(hub.evaluateLive());
          }
        } else {
          // what was known of the others is old now (the phone was asleep, the network changed): they say again when it is back
          for (final p in hub.peerStates.values) {
            p.away();
          }
        }
        wasUp = up;
        hub.changed();
      });
      hello();
      _beat = Timer.periodic(hub.heartbeat, (_) {
        hello();
        expire();
      });
      _resyncTimer = Timer.periodic(hub.resync, (_) {
        if (TabVisibility.hidden) {
          missedWhileHidden = true;
          return;
        }
        hub.run.syncOnlinePeers();
      });
    } catch (e) {
      syncDiag('room: could not be opened: $e');
      hub.problemText = tr('The signalling server could not be reached: {error}', {'error': userMessage(e)});
      _reopen?.cancel();
      _reopen = Timer(const Duration(seconds: 30), () => unawaited(applyPolicy()));
    } finally {
      _opening = false;
      hub.changed();
    }
  }

  Future<void> close() async {
    _rollCall?.cancel();
    _beat?.cancel();
    _resyncTimer?.cancel();
    _reopen?.cancel();
    final current = room;
    final me = hub.ids.identity?.id;
    if (current != null && me != null && current.connected) {
      try {
        await current.send({'t': 'gone', 'd': me});
      } catch (_) {
        // going away anyway
      }
    }
    room = null;
    secret = null;
    await _roomSub?.cancel();
    await _incomingSub?.cancel();
    await _connectionSub?.cancel();
    await linker?.close();
    linker = null;
    await current?.close();
    for (final p in hub.peerStates.values) {
      p.online = false;
    }
    hub.changed();
  }

  void hello({bool ask = false}) {
    final me = hub.ids.identity;
    if (me == null) return;
    // (sealed and padded to one size, see [ServerSyncRoom.send]: the server sees neither the notes nor how many there are)
    room?.send({
      't': 'here',
      'd': me.id,
      'n': hub.deviceName,
      if (ask) 'q': true,
      if (shared.isNotEmpty) 'o': shared.take(DeviceSyncService.maxOpenNotes).toList(),
      's': syncWanted ? 1 : 0,
    });
  }

  /// Whether a sync is wanted here changed: the others hear of it now, not at the next sign of life.
  void announce() {
    if (room != null) hello();
  }

  Timer? _rollCall;

  /// A device may have gone without a word (the app was killed, or crashed, while it hosted a note): every device is asked to say
  /// it is here, and one that does not within [hub.rollCallWait] is taken for gone, instead of after [hub.offlineAfter].
  void callRoll() {
    if (_rollCall?.isActive ?? false) return;
    final current = room;
    if (current == null || !current.connected) return;
    final since = DateTime.now();
    hello(ask: true);
    _rollCall = Timer(hub.rollCallWait, () {
      if (!identical(current, room) || !current.connected) return; // (with the connection gone, nothing is known of the others anyway)
      var changed = false;
      for (final p in hub.peerStates.values) {
        if (p.online && (p.seen == null || p.seen!.isBefore(since))) {
          p.away();
          changed = true;
        }
      }
      if (changed) {
        hub.changed();
        unawaited(hub.evaluateLive());
      }
    });
  }

  void expire() {
    final now = DateTime.now();
    var changed = false;
    for (final p in hub.peerStates.values) {
      if (p.online && p.seen != null && now.difference(p.seen!) > hub.offlineAfter) {
        p.away();
        changed = true;
      }
    }
    if (changed) {
      hub.changed();
      unawaited(hub.evaluateLive()); // (a device that went without a word may have been the host)
    }
  }

  /// (a removed device that is still to be told is met too, whichever of the two has the lower id and so calls)
  bool canMeet(String peer) => book.find(peer) != null || hub.pairing.offering || hub.pairing.joinLink != null || (hub.rotation.graceVisit && (hub.rotation.state?.tell.contains(peer) ?? false));

  void _onRoom(Map<String, Object?> m) {
    final me = hub.ids.identity?.id;
    if (me == null) return;
    switch (m['t']) {
      case 'here':
        final peer = m['d'] as String?;
        if (peer == null || peer == me) return;
        if (!hub.peerStates.containsKey(peer) && hub.peerStates.length >= 64) return; // (only devices with the secret can say this; no need to grow for ever)
        final state = hub.peerStates.putIfAbsent(peer, () => PeerState(peer, (m['n'] as String?) ?? peer));
        final wasOnline = state.online;
        if (!wasOnline) {
          final known = book.find(peer);
          syncDiag(
            'room: $peer (${m['n']}) is here; ${known == null ? 'NOT on the list' : 'on the list with key ${keyTag(known.publicKey)}'}',
          );
        }
        state.online = true;
        state.seen = DateTime.now();
        if (hub.temp.devices.containsKey(peer)) hub.temp.devices[peer] = state.seen!.millisecondsSinceEpoch;
        if (m['n'] is String && book.find(peer) == null) state.name = m['n'] as String;
        final open = m['o'] is List ? {for (final id in (m['o'] as List).take(DeviceSyncService.maxOpenNotes)) if (id is String) id} : <String>{};
        final openChanged = !setEquals(open, state.open);
        state.open = open;
        final syncs = m['s'] != 0;
        final startedSyncing = syncs && !state.syncs;
        state.syncs = syncs;
        if (!wasOnline || m['q'] == true) {
          hello(); // it does not know this device is here yet (or asked)
          hub.changed();
        }
        // (a device that is being added or adds one tries again at every sign of life: one failed attempt must not end it)
        final pairing = hub.pairing.joinLink != null || hub.pairing.offering;
        if ((!wasOnline || pairing || startedSyncing) && (syncWanted || pairing) && (syncs || pairing) && me.compareTo(peer) < 0) unawaited(hub.run.meet(peer));
        // (also when it asks: it has just come back, and what was live between the two may have broken meanwhile)
        if (openChanged || !wasOnline || m['q'] == true) unawaited(hub.evaluateLive());
      case 'gone':
        final peer = m['d'] as String?;
        if (peer != null && hub.temp.devices.containsKey(peer)) hub.temp.devices[peer] = DateTime.now().millisecondsSinceEpoch;
        if (peer != null && hub.peerStates[peer] != null) {
          hub.peerStates[peer]!.away();
          hub.changed();
          unawaited(hub.evaluateLive()); // (it may have hosted a note that is still open on two others)
        }
      case 'left':
        // the server saw a connection in the room close (it does not know whose): who is still here?
        callRoll();
      case 'poke':
        // (asked to sync by a device with the automatic sync on: only if a sync is wanted here, not when only a note is worked on live)
        if (m['to'] == me && m['from'] is String && syncWanted) hub.run.poked(m['from'] as String);
    }
  }
}
