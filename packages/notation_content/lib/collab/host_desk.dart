import 'dart:async';
import 'dart:typed_data';

import '../core/content_text.dart';

import '../models/authorship.dart' show Author;
import 'link_stats.dart';
import 'page_presence.dart';
import 'pdf_transfer.dart';
import 'replica.dart';
import 'session_hub.dart';
import 'session_peer.dart';
import 'session_succession.dart';
import 'session_types.dart';
import 'transport.dart';

/// The host's door: who asks to join, who is let in (and given the note), and who has gone. A guest is admitted when the host says yes, when
/// it holds the link of a copy of the note, or when it was in before and comes back with its token.
class HostDesk {
  final SessionHub hub;
  HostDesk(this.hub);

  String get site => hub.site;
  String get name => hub.name;
  Replica get replica => hub.replica;

  final List<PendingJoin> _pending = [];
  final Map<String, SessionPeer> _pendingPeers = {};
  StreamSubscription<PeerChannel>? _incomingSub;
  HostTransport? _transport;

  /// Who asked to join and waits for an answer.
  List<PendingJoin> get pending => List.unmodifiable(_pending);

  /// The host's: who may come back without asking, by the token each was given when let in.
  final Map<String, String> _resumable = {}; // token -> site

  /// Starts listening for guests on [transport].
  void listen(HostTransport transport) {
    _transport = transport;
    _incomingSub = transport.incoming.listen(_onIncoming);
  }

  /// Makes sure the guests can reach this device again (the app is back in front).
  void wake() => _transport?.wake();

  /// Ends the session for everybody: those who wait are refused, the others told, the links closed.
  Future<void> close() async {
    for (final id in _pendingPeers.keys.toList()) {
      await deny(id, reason: 'The host ended the session');
    }
    await hub.broadcast({'t': 'bye'});
    for (final p in List.of(hub.peers)) {
      await p.channel.close();
    }
    await _incomingSub?.cancel();
    await _transport?.close();
  }

  void _onIncoming(PeerChannel channel) {
    final peer = SessionPeer(channel, hub.box);
    channel.messages.listen(
      (data) => peer.receive(data, _receive),
      onDone: () => peer.afterMessages(() => _peerGone(peer)),
    );
    channel.closed.then((_) => peer.afterMessages(() => _peerGone(peer)));
  }

  /// The id of the person in a request to join, if it has a good one.
  static String? _uidOf(Map<String, Object?> m) {
    final uid = m['uid'];
    return uid is String && Author.isId(uid) ? uid : null;
  }

  Future<void> _receive(SessionPeer peer, Uint8List data) async {
    final m = await peer.open(data);
    if (m == null) {
      if (!peer.admitted) await peer.channel.close();
      return;
    }
    peer.alive?.heard();
    switch (m['t']) {
      case 'ping':
        if (peer.admitted) await hub.heartbeat.answerPing(peer, m);
      case 'pong':
        hub.heartbeat.gotPong(peer, m);
      case 'join':
        if (hub.state == SessionState.ended) {
          await peer.channel.close(); // not here any more: the guest tries again elsewhere instead of waiting
          return;
        }
        if (peer.admitted || peer.pendingId != null) return;
        peer.key = await hub.rosters.provenKey(m);
        peer.web = m['pf'] == 'web';
        peer.veto = SuccessionKeeper.vetoFrom(m['nv']);
        peer.pv = m['pv'] is int ? m['pv'] as int : 1;
        final claimed = m['site'];
        if (claimed is! String || claimed.isEmpty) {
          await peer.channel.close();
          return;
        }
        final rawName = m['name'];
        final cleanName = rawName is String && rawName.trim().isNotEmpty ? rawName.trim() : 'Someone';
        final known = hub.rosters.members.where((x) => x.site == claimed).firstOrNull;
        if (known != null && known.key != peer.key) {
          // somebody asks to be a device that is in already, and cannot show its key: not that device (it only knows its site)
          contentLog('[live] a request in the name of a device that is in, with another key, was refused');
          await peer.channel.close();
          return;
        }
        final token = m['resume'];
        if (token is String && _resumable[token] == claimed) {
          // a guest that was let in before and lost the link: back in without asking again
          peer.site = claimed;
          peer.name = cleanName;
          peer.uid = _uidOf(m);
          // awaited: a link that breaks while the guest is let back in is an error of this message (told and dropped by receive), not one
          // that nobody catches
          await _admit(peer, resumeToken: token);
          return;
        }
        peer.site = claimed;
        peer.name = cleanName;
        peer.uid = _uidOf(m);
        if (hub.trust?.call(m) ?? false) {
          // it holds the link of a copy of this note: no need to ask
          await _admit(peer);
          return;
        }
        final rawNonce = m['nonce'];
        final guestNonce = rawNonce is String ? rawNonce : '';
        final hostNonce = newNonce();
        final id = '${peer.site}-$hostNonce';
        peer.pendingId = id;
        _pendingPeers[id] = peer;
        _pending.add(PendingJoin(id, peer.name!, hub.invite.verificationCode(hostNonce, guestNonce), uid: peer.uid));
        hub.changed();
        await peer.send({'t': 'pending', 'z': 1, 'nonce': hostNonce, 'host': name});
      case 'wet':
        // (a guest speaks only for the lines it draws itself)
        if (!peer.admitted || peer.site == null) return;
        if (hub.lanes.wet.take(m, from: peer.site, self: site)) hub.lanes.pumpSoon();
      case 'ops':
        if (!peer.admitted) return;
        replica.sender = peer.site;
        try {
          hub.holder.takeRemote(m);
        } finally {
          replica.sender = null;
        }
        await hub.relayOps(m['ops'], from: peer);
      case 'seen':
        if (!peer.admitted || peer.pv < 2) return;
        final seen = Replica.reportFrom(m['d']);
        if (seen == null) return;
        peer.seen = seen;
        hub.collector.tryCollect();
      case 'pages':
        if (!peer.admitted) return;
        if (await hub.pdfs.takePages(m['a'])) await hub.broadcast({'t': 'pages', 'a': m['a']}, except: peer);
      case 'renumber':
        if (!peer.admitted) return;
        if (await hub.pdfs.takeRenumber(m['id'], m['a'])) await hub.broadcast({'t': 'renumber', 'id': m['id'], 'a': m['a']}, except: peer);
      case 'pdf':
        if (!peer.admitted) return;
        if (await hub.pdfs.takePdf(m['f'])) await hub.broadcast({'t': 'pdf', 'f': m['f']}, except: peer);
      case 'layout':
        if (!peer.admitted) return;
        if (await hub.pdfs.takeLayout(m['c'])) await hub.broadcast({'t': 'layout', 'c': m['c']}, except: peer);
      case 'at':
        if (!peer.admitted) return;
        if (hub.presence.takePage(peer.site, m['page'], m['sheet'], m['q'])) {
          await hub.broadcast(PagePresence.atMessage(peer.site, m['page'], m['sheet'], seq: m['q']), except: peer);
        }
      case 'obs':
        if (peer.admitted) hub.successors.takeObservations(peer.site, m['o']);
      case 'inkfix':
        // (a guest corrected what the handwriting says: the host keeps it and tells the others)
        hub.readings.takeReadingFix(peer, m);
      case 'check':
        // (a guest that checks the maths: the host reads by lines for it)
        hub.readings.takeCheck(peer, m);
      case 'veto':
        final veto = SuccessionKeeper.vetoFrom(m['why']);
        if (veto == peer.veto) return;
        peer.veto = veto;
        if (peer.admitted) hub.successors.reconsider();
      case 'bye':
        peer.leaving = true;
        await peer.channel.close();
    }
  }

  /// The host says yes to a request: the guest is given the note as it is now, and every change from then on.
  Future<void> approve(String pendingId) async {
    final peer = _pendingPeers.remove(pendingId);
    _pending.removeWhere((p) => p.id == pendingId);
    if (peer == null || hub.state == SessionState.ended) return;
    await _admit(peer);
  }

  /// The link that a guest (by site) was most recently let in on, or is being: when a guest comes back twice in a short time (the host is
  /// busy with others, the guest gives up on the first try and makes a second one), the first admission is still waiting for the note
  /// while the second starts, and must not add its dead link behind the second's.
  final Map<String, SessionPeer> _latestAdmit = {};

  /// Takes the links the same guest had before [peer] out of the session, and closes them.
  void _dropOldLinksOf(SessionPeer peer) {
    for (final old in hub.peers.where((p) => p.site == peer.site && !identical(p, peer)).toList()) {
      hub.peers.remove(old);
      hub.people.removeWhere((p) => p.site == old.site);
      old.unwatch();
      unawaited(old.channel.close());
    }
  }

  Future<void> _admit(SessionPeer peer, {String? resumeToken}) async {
    // the same guest on an old link that is not known to be gone yet
    _latestAdmit[peer.site!] = peer;
    _dropOldLinksOf(peer);
    peer.admitted = true;
    peer.pendingId = null;
    final token = resumeToken ?? newNonce() + newNonce();
    _resumable[token] = peer.site!;
    final registered = await hub.rosters.registerMember(peer.site!, peer.key, web: peer.web);
    if (registered == null) {
      contentLog('[live] the session is full: a device was not let in');
      unawaited(peer.channel.close());
      return;
    }
    hub.flushLocal(); // what was changed just now is in what the guest gets
    for (var i = 0; i < 100 && hub.holder.binding == null && hub.holder.headless == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20)); // the screen is just going away
    }
    final note = hub.holder.binding?.note() ?? hub.holder.headless!;
    final pdf = await hub.pdfs.provider?.call();
    final ops = replica.state(note, readImage: hub.imageReader, wholeTexts: peer.pv < 2 ? true : null);
    if (peer.pv < 2) replica.rememberWholeTexts(peer.site!);
    if (!identical(_latestAdmit[peer.site], peer) || hub.state == SessionState.ended) {
      // the guest came again meanwhile (this link is the old one, and probably dead), or the session is over
      unawaited(peer.channel.close());
      return;
    }
    _dropOldLinksOf(peer);
    hub.peers.add(peer);
    hub.retryHeldPictures();
    hub.people.add(Participant(peer.site!, peer.name!, uid: peer.uid));
    hub.heartbeat.start(peer, hub.heartbeat.guestStats.putIfAbsent(peer.site!, () => LinkStats(timing: hub.timings.linkTiming)));
    hub.changed();
    await peer.send({
      't': 'welcome',
      'z': 1,
      'site': site,
      'pv': hub.pv,
      'token': token,
      if (resumeToken != null) 'resume': true,
      'roster': (hub.rosters.roster ?? registered.roster).toJson(), // (the latest: one made meanwhile went to the others, not to this link)
      'ops': [for (final o in ops) o.toJson()],
      'peers': [for (final p in hub.people) p.toJson()],
      if (pdf != null) 'pdf': PdfTransfer.json(pdf),
    });
    await hub.broadcast({'t': 'peers', 'peers': [for (final p in hub.people) p.toJson()]}, except: peer);
    await hub.presence.sendAllTo(peer);
    await peer.send(hub.heartbeat.bandsMessage());
    await hub.readings.sendFlagsTo(peer);
    if (registered.changed) await hub.broadcast({'t': 'roster', 'r': registered.roster.toJson()}, except: peer);
    hub.successors.watch();
    hub.successors.reconsider();
    if (resumeToken == null) hub.onJoined?.call(Participant(peer.site!, peer.name!, uid: peer.uid));
  }

  Future<void> deny(String pendingId, {String reason = 'The host did not accept the request'}) async {
    final peer = _pendingPeers.remove(pendingId);
    _pending.removeWhere((p) => p.id == pendingId);
    hub.changed();
    if (peer == null) return;
    await peer.send({'t': 'deny', 'reason': reason});
    await peer.channel.close();
  }

  void _peerGone(SessionPeer peer) {
    hub.heartbeat.countDrop(peer);
    final id = peer.pendingId;
    if (id != null) {
      _pendingPeers.remove(id);
      _pending.removeWhere((p) => p.id == id);
      hub.changed();
    }
    if (hub.peers.remove(peer)) {
      // (not when the same guest is in on another link: the entry is theirs, not this old link's)
      if (!hub.peers.any((p) => p.site == peer.site)) {
        hub.people.removeWhere((p) => p.site == peer.site);
        hub.readings.dropGuest(peer.site);
      }
      hub.presence.pruneViewing();
      hub.changed();
      unawaited(hub.broadcast({'t': 'peers', 'peers': [for (final p in hub.people) p.toJson()]}));
      hub.successors.reconsider();
    }
  }
}
