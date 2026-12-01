import 'dart:async';

import '../l10n/language.dart';
import '../web/temporary_session.dart';
import 'sync_devices.dart';
import 'sync_hub.dart';
import 'sync_keys.dart';
import 'sync_link.dart';
import 'sync_session.dart';

/// A device that asks to be added: the person here compares [code] with the one on that device and says yes or no.
class JoinRequest {
  final int id;
  final String deviceName;
  final String code;
  final Completer<bool> decision = Completer<bool>();

  JoinRequest(this.id, this.deviceName, this.code);
}

/// Adding devices: the link this device offers, the devices that ask to come in and wait for a yes, the join with a link, and the code a
/// browser shows to be connected for a while only (see [ConnectLink]).
class Pairing {
  final SyncHub hub;
  Pairing(this.hub);

  DeviceBook get book => hub.book;

  bool offering = false;
  Timer? offerTimer;
  SyncLink? offered;

  /// Devices that ask to be added and wait for a yes.
  final List<JoinRequest> requests = [];
  int _requestIds = 0;

  SyncLink? joinLink;
  Timer? _joinTimer;
  String? joinCode;
  Completer<bool>? joinConfirm;
  String? joinProblem;
  bool joined = false;
  bool joinViaConnect = false;
  ({String server, SyncSecret secret})? handed;
  Duration? joinWithin;

  /// The code that is on offer now for a device with a profile to scan (a browser), and when it runs out.
  ConnectLink? connectCode;
  Timer? _connectTimedOut;

  /// Phone: the code of a browser it waits for in the code's room, if any.
  ConnectLink? answerCode;

  /// The link that is on offer now, if any.
  SyncLink? get offeredLink => offering ? offered : null;

  /// Makes the link for another device to join this profile with (and, the first time, the profile's secret) and waits for it
  /// for a while. Throws when there is no signalling server to use.
  Future<SyncLink> offerLink() async {
    final secret = await readyToOffer();
    offering = true;
    offered = SyncLink(hub.server!, secret, from: hub.profile.name);
    offerTimer?.cancel();
    offerTimer = Timer(hub.offerFor, stopOffering);
    hub.changed();
    hub.rooms.announce();
    await hub.rooms.applyPolicy();
    return offered!;
  }

  /// Makes sure the profile has a secret and a signalling server (the first time a device is added) and that this device is on its list.
  Future<SyncSecret> readyToOffer() async {
    final server = hub.server ?? hub.serverOf();
    if (server == null || server.isEmpty) throw StateError(tr('There is no signalling server: set one in the live collaboration settings.'));
    final me = await hub.ids.ensure();
    var secret = hub.secret;
    if (secret == null) {
      secret = SyncSecret.create();
      await hub.keys.setProfileSecret(secret.bytes);
      hub.secret = secret;
    }
    if (hub.server == null) {
      // (a profile started by ensureProfile has a secret but no server yet)
      await hub.settings.set(SyncSettingKeys.server, server);
      hub.server = server;
    }
    if (book.find(me.id) == null) {
      await book.add(PairedDevice(id: me.id, name: hub.deviceName, publicKey: me.publicKey, addedAt: DateTime.now().millisecondsSinceEpoch));
    }
    hub.run.scheduleChecks();
    return secret;
  }

  void stopOffering() {
    if (!offering) return;
    offering = false;
    answerCode = null;
    offerTimer?.cancel();
    for (final r in List.of(requests)) {
      answer(r.id, false);
    }
    hub.changed();
    unawaited(hub.rooms.applyPolicy());
  }

  /// The person's answer to a device that asks to be added.
  void answer(int requestId, bool yes) {
    final r = requests.where((r) => r.id == requestId).firstOrNull;
    if (r == null) return;
    requests.remove(r);
    if (!r.decision.isCompleted) r.decision.complete(yes);
    hub.changed();
  }

  /// At most this many devices wait for a yes at once (someone who has the link could otherwise bury the person in requests).
  static const maxRequests = 3;

  Future<bool> _approve(String name, String code) {
    if (requests.length >= maxRequests) return Future.value(false);
    final r = JoinRequest(++_requestIds, name, code);
    requests.add(r);
    hub.changed();
    return r.decision.future.timeout(const Duration(minutes: 3), onTimeout: () {
      requests.remove(r);
      hub.changed();
      return false;
    });
  }

  /// This device came with a link and is looking for the device that made it.
  bool get joining => joinLink != null;
  /// Comes into the profile of [link]: looks for the device that made it, shows the code, and - when the person there says yes -
  /// takes over the profile (id and name) and the notes, folders and settings.
  Future<void> joinWith(SyncLink link) => beginJoin(link);

  Future<void> beginJoin(SyncLink link, {bool viaConnect = false, Duration? within}) async {
    await hub.ids.ensure();
    joinViaConnect = viaConnect;
    handed = null;
    joinWithin = within;
    joinLink = link;
    joinCode = null;
    joinProblem = null;
    joined = false;
    _armJoinTimer();
    hub.changed();
    await hub.rooms.close(); // the room of the link, not the one of a profile this device had
    await hub.rooms.applyPolicy();
  }

  /// Ends the join when [hub.joinFor] is over without the device that made the link having answered. A meeting that is under way (the
  /// code is compared, the person on the other device decides, the notes are brought over) is not cut off for it: ending the join
  /// closes the room and with it the connection, and the sync would fail with "the connection was lost" half-way.
  void _armJoinTimer() {
    _joinTimer?.cancel();
    _joinTimer = Timer(joinWithin ?? hub.joinFor, () {
      if (joinLink == null) return;
      if (hub.run.active > 0) {
        _armJoinTimer();
        return;
      }
      joinProblem = tr('The device that made the link was not found. Is it online, and is its link still on offer?');
      endJoin();
    });
  }

  void cancelJoin() => endJoin();

  /// The person's answer to "does the other device show the same code?". A no ends the join and takes nothing over.
  void confirmJoinCode(bool same) {
    final c = joinConfirm;
    if (c != null && !c.isCompleted) c.complete(same);
    if (!same) {
      joinProblem = tr('The codes were not the same, so this device was not added');
      endJoin();
    } else {
      hub.changed();
    }
  }

  /// Whether the code is shown and waits for the person to say it is the same.
  bool get joinCodeNeedsAnswer => joinConfirm != null && !joinConfirm!.isCompleted;

  void endJoin() {
    joinLink = null;
    joinViaConnect = false;
    handed = null;
    joinWithin = null;
    if (connectCode != null) {
      connectCode = null;
      _connectTimedOut?.cancel();
    }
    _joinTimer?.cancel();
    joinCode = null;
    final c = joinConfirm;
    joinConfirm = null;
    if (c != null && !c.isCompleted) c.complete(false);
    hub.changed();
    unawaited(hub.rooms.close().then((_) => hub.rooms.applyPolicy()));
  }

  Future<void> commitJoin(SyncLink link) async {
    // (a join through a browser's code came with a secret made for the visit: the profile's own was handed over with the yes)
    final taken = joinViaConnect ? handed : (server: link.server, secret: link.secret);
    joinViaConnect = false;
    handed = null;
    joinWithin = null;
    if (taken == null) throw StateError(tr('The other device did not hand over its profile'));
    await hub.keys.setProfileSecret(taken.secret.bytes);
    await hub.settings.set(SyncSettingKeys.server, taken.server);
    hub.secret = taken.secret;
    hub.server = taken.server;
    joined = true;
    if (hub.temp.isTemporary) {
      // (a browser that is here for a while only keeps the notes in step by itself: there is no later time to press "Sync now")
      await hub.forceAuto();
      hub.temp.isUnsynced = false;
      hub.temp.updateLeaveGuard();
    }
    hub.run.scheduleChecks();
    joinLink = null;
    _joinTimer?.cancel();
    joinCode = null;
    hub.peerStates.clear();
    hub.lastSync.clear();
    hub.onSettingsChanged?.call();
    hub.changed();
  }

  /// The code that is on offer now for a device with a profile to scan.
  ConnectLink? get connectOffer => connectCode;

  /// Browser: a device answered the code and the six digits are shown ([joinCode]); [takeConnect] goes on with the join.
  bool get connectAnswered => connectCode != null && joinViaConnect && joinCode != null;

  /// Browser: makes a code for a device that has a profile to scan, and waits in the room of the code's secret - a secret made for this
  /// visit only - as a device that joins. The device that scans it meets this one there; the six digits come from the code's secret; and
  /// only with the person's yes on that device does this one get the profile's own secret (see [PairingOffer.handOver]). Throws when there
  /// is no signalling server.
  Future<ConnectLink> startConnect() async {
    final server = hub.server ?? hub.serverOf();
    if (server == null || server.isEmpty) throw StateError(tr('There is no signalling server: set one in the live collaboration settings.'));
    stopConnect();
    final secret = SyncSecret.create();
    final code = ConnectLink(server, secret);
    await beginJoin(SyncLink(server, secret), viaConnect: true, within: hub.offerFor);
    if (hub.disposed) throw StateError('closed');
    connectCode = code;
    _connectTimedOut?.cancel();
    _connectTimedOut = Timer(hub.offerFor, stopConnect);
    hub.changed();
    return code;
  }

  /// Browser: no device is wanted for the code any more (the dialog was closed, or the time is up).
  void stopConnect() {
    _connectTimedOut?.cancel();
    if (connectCode == null) return;
    connectCode = null;
    if (hub.disposed) return;
    if (joinViaConnect && joinLink != null) {
      endJoin();
    } else {
      hub.changed();
    }
  }

  /// Browser: a device answered the code. The session is marked as temporary from here on (also when the join then fails: the next
  /// start throws away what the browser holds), and the join goes on (the person compares the digits). False when no device answered.
  bool takeConnect() {
    if (!connectAnswered) return false;
    connectCode = null;
    _connectTimedOut?.cancel();
    markTemporary();
    hub.temp.isTemporary = true;
    hub.temp.isUnsynced = false;
    hub.changed();
    return true;
  }

  /// Phone: a device with a profile read the code of a browser that wants to be connected for a while. It goes into the room of the
  /// code (sealed with the code's secret, which is not the profile's) and waits there for the browser, as for any device that is added:
  /// both show six digits and the person says yes here. Nothing of the profile goes to the browser before that yes; with it, the
  /// profile's server and secret go over the proven, sealed line.
  Future<void> answerConnect(ConnectLink code) async {
    await readyToOffer();
    answerCode = code;
    offering = true;
    offerTimer?.cancel();
    offerTimer = Timer(hub.offerFor, stopOffering);
    hub.changed();
    await hub.rooms.applyPolicy(); // (the room of the profile is left for the room of the code)
  }


  /// Phone: it waits for a browser that showed a code.
  bool get answeringConnect => offering && answerCode != null;

  /// What this device holds out when another device meets it: the question whether to let it in (and, in the room of a browser's code,
  /// the profile to hand over with the yes).
  PairingOffer? offerOn(SyncSecret secret, SyncLink? link) => offering && link == null
      ? PairingOffer(
          _approve,
          // (only in the room of the browser's code, which came without the profile's secret)
          handOver: answerCode != null && identical(secret, answerCode!.secret) && hub.secret != null && hub.server != null ? (server: hub.server!, secret: hub.secret!) : null,
        )
      : null;

  /// What this device answers when it comes with a link: the code is shown and the person says whether it is the same. [onAsked] is
  /// called when the other device is found and the code comes.
  PairingJoin joinOn({required void Function() onAsked}) => PairingJoin((code) {
        onAsked();
        joinCode = code;
        final c = joinConfirm = Completer<bool>();
        hub.changed();
        return c.future.timeout(const Duration(minutes: 3), onTimeout: () => false);
      }, hub.profile.adopt, received: joinViaConnect ? (server, secret) => handed = (server: server, secret: secret) : null);

  /// A sync with a device that was added (or that this device was added to) went through: the join is committed, or the offer is over.
  Future<void> finishPairing(SyncLink? link, String? id) async {
    if (link != null) {
      await commitJoin(link);
      await hub.rooms.close();
      await hub.rooms.applyPolicy();
      return;
    }
    final answered = answerCode != null;
    if (answered && id != null) {
      // the device that was let in came from a code of a browser: it is not a device of the person, only a visit
      hub.temp.devices[id] = DateTime.now().millisecondsSinceEpoch;
      await hub.temp.save();
    }
    answerCode = null;
    offering = false;
    offerTimer?.cancel();
    if (answered) {
      // back to the room of the profile; the other devices there hear of the new one now, not at their next meeting
      unawaited(hub.rooms.applyPolicy().then((_) => hub.run.syncNow()));
    } else {
      hub.run.syncOnlinePeers(force: true); // (the other devices of the profile hear of the new one now, not at their next meeting)
    }
  }

  void dispose() {
    offerTimer?.cancel();
    _joinTimer?.cancel();
    stopConnect();
    _connectTimedOut?.cancel();
  }
}
