import 'dart:math';
import 'dart:typed_data';

import '../core/content_text.dart';
import '../src/list_equals.dart';

import 'roster.dart';
import 'session_hub.dart';
import 'session_keys.dart';
import 'session_types.dart';

/// Who is in the session as the host signed it: the roster (see [Roster]) with the keys of the devices, made by the host and taken in by a
/// guest only when it checks out.
class RosterKeeper {
  final SessionHub hub;
  RosterKeeper(this.hub);

  String get site => hub.site;

  /// The seed of this device's signing key in this session (the key is made from it when first needed; see [SessionKeys]).
  final Uint8List _keySeed = Uint8List.fromList(List.generate(32, (_) => Random.secure().nextInt(256)));
  late final Future<SessionKeys> keys = SessionKeys.fromSeed(_keySeed);

  /// Who is in the session as the host has signed it: the host's own, or on a guest the latest one that checked out. Null until the
  /// first device is let in (the host), or while the host has sent none (an older app).
  Roster? roster;

  /// The host: the devices it let in (the oldest first), the number of its changes, and the line that keeps them in order.
  final List<RosterMember> members = [];
  int _rev = 0;
  Future<void> _rosterLine = Future.value();

  /// A guest: the key of the host, as the first welcome said it (this is who signs rosters), and how many times a host came with another.
  String? trustedHostKey;
  int hostKeyChanges = 0;

  /// The key in a request to join, if the request shows that the device holds it (it signed this request with it); else null.
  Future<String?> provenKey(Map<String, Object?> m) async {
    final key = m['key'], proof = m['kp'], site = m['site'], nonce = m['nonce'];
    if (key is! String || proof is! String || site is! String || nonce is! String) return null;
    return await SessionKeys.verifyText(key, SessionKeys.joinProof(site, nonce, key), proof) ? key : null;
  }

  /// The host lets a device in: it is put on the roster (with its key) unless it is on it, and the roster is signed again if that
  /// changed it. Done one after the other, so that every roster has the members it was made with and a later number than the one before.
  /// Null when the roster is full of devices that are all here.
  Future<({Roster roster, bool changed})?> registerMember(String site, String? key, {bool web = false}) {
    final done = _rosterLine.then((_) async {
      var changed = false;
      final at = members.indexWhere((x) => x.site == site);
      if (at >= 0 && web && !members[at].web) {
        // (it can only say so: that makes it less likely to be chosen)
        members[at] = RosterMember(site, members[at].key, web: true);
        changed = true;
      }
      if (at < 0) {
        if (members.length >= Roster.maxMembers) {
          final gone = members.indexWhere((x) => !hub.peers.any((p) => p.site == x.site));
          if (gone < 0) return null;
          members.removeAt(gone);
        }
        members.add(RosterMember(site, key, web: web));
        changed = true;
      }
      if (changed || roster == null) {
        roster = await Roster.make(keys: await keys, epoch: 1, rev: ++_rev, hostSite: this.site, members: members, succession: hub.successors.now());
        changed = true;
      }
      return (roster: roster!, changed: changed);
    });
    _rosterLine = done.then((_) {}, onError: (Object _) {});
    return done;
  }

  /// A guest takes in the roster the host sent. It counts when the host signed it with the key this guest holds for the host (the key of the
  /// first welcome), it names this device with the key it sent, and it is newer than the one held. A host that comes with another key
  /// after it was gone (the app was started again: it knows nothing of the session) is taken as the new host, and counted in
  /// [hostKeyChanges]; nothing yet says that it may be (that is what the host chain of a later step is for).
  Future<void> acceptRoster(Roster? r, {required bool restarted}) async {
    if (r == null || !await r.verify()) return;
    final mine = (await keys).publicKeyText;
    if (r.member(site)?.key != mine) return; // (it does not have me as I am)
    if (r.hostSite != hub.hostSite) return;
    final pinned = trustedHostKey;
    if (pinned == null) {
      trustedHostKey = r.hostKey;
    } else if (pinned != r.hostKey) {
      if (!restarted) return;
      trustedHostKey = r.hostKey;
      hostKeyChanges++;
      roster = r;
      hub.changed();
      hub.warm.check();
      return;
    }
    final held = roster;
    if (held == null || r.newerThan(held)) {
      roster = r;
      hub.changed();
      hub.warm.check();
    }
  }

  /// The host signs a new roster with [list] as the successors, when that is not what the roster has (done in the line of the others).
  Future<void> resignSuccession() {
    _rosterLine = _rosterLine.then((_) async {
      final list = hub.successors.now();
      if (hub.state != SessionState.live || listEquals(roster?.succession, list)) return;
      roster = await Roster.make(keys: await keys, epoch: 1, rev: ++_rev, hostSite: site, members: members, succession: list);
      hub.changed();
      await hub.broadcast({'t': 'roster', 'r': roster!.toJson()});
    }).then((_) {}, onError: (Object e) => contentLog('[live] the roster could not be made: $e'));
    return _rosterLine;
  }
}
