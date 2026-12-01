import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'keep_alive.dart';
import 'link_stats.dart';
import 'session_hub.dart';
import 'session_peer.dart';
import 'session_types.dart';
import 'transport.dart';

/// Watches the links of a session: a sealed question every few seconds on a link that does not watch itself, what is measured on every
/// link ([LinkStats]), and the bands that the host tells the guests.
class Heartbeat {
  final SessionHub hub;
  Heartbeat(this.hub);

  SessionRole get role => hub.role;
  String get site => hub.site;
  CollabTimings get timings => hub.timings;

  /// The host's: what is measured on the link to each guest by site (kept while the guest is away, so that drops add up).
  final Map<String, LinkStats> guestStats = {};

  /// A guest's: what is measured on the link to the host, and what the host says of the others'.
  late final LinkStats hostStats = LinkStats(timing: timings.linkTiming);
  final Map<String, ({LinkBand band, bool relayed})> _bands = {};

  /// Some bytes that do not shrink when packed, for the larger question now and then (a link may answer a tiny one at once and still
  /// carry little).
  static final String _probePad = base64.encode(List.generate(1500, (_) => Random.secure().nextInt(256)));

  /// Watches the link of [peer] and puts what is measured into [stats]. There is one watch for each link: a link that watches itself (a
  /// WebRTC connection asks its own questions and closes itself when the answers stop) hands on what it measured, and nothing more is sent;
  /// only a link that does not gets the session's own questions, and is closed by the session when it falls silent.
  void start(SessionPeer peer, LinkStats stats) {
    peer.unwatch();
    peer.stats = stats;
    peer.watched = true;
    final channel = peer.channel;
    final check = peer.onBand ?? bandCheck;
    void route() => unawaited(routeOf(channel).then((r) {
          stats.route = r;
          check(stats);
        }, onError: (Object _) {}));
    if (channel is WatchedChannel && (channel as WatchedChannel).watching) {
      var answers = 0;
      route();
      peer.watch = (channel as WatchedChannel).roundTrips.listen((rtt) {
        if (hub.state == SessionState.ended || hub.disposed) return;
        if (rtt == null) {
          stats.missed();
        } else {
          stats.record(rtt);
          if (++answers % 6 == 0) route(); // (the route can change while a link stays up)
        }
        check(stats);
      });
      return;
    }
    var asked = 0;
    void ask() {
      if (hub.state == SessionState.ended || hub.disposed) return;
      final now = DateTime.now();
      final wait = timings.heartbeatEvery * 2;
      stats.expire(now, wait > timings.linkTiming.lostAfter ? wait : timings.linkTiming.lostAfter);
      final data = asked++ % 6 == 5;
      final n = stats.probe(now, data: data);
      unawaited(peer.send({'t': 'ping', 'n': n, if (data) 'pad': _probePad}).then((_) {}, onError: (Object _) {}));
      if (data || asked == 1) route(); // (the route can change while a link stays up: asked again now and then)
      check(stats);
    }

    peer.alive = KeepAlive(
      every: timings.heartbeatEvery,
      deadAfter: timings.heartbeatDeadAfter,
      grace: timings.heartbeatEvery,
      ping: ask,
      dead: () {
        debugPrint('[live] a link was silent for ${timings.heartbeatDeadAfter.inSeconds} s: it is given up');
        unawaited(peer.channel.close().then((_) {}, onError: (Object _) {}));
      },
    )..start();
    ask();
  }

  /// The question of the other side: answered at once, with what came along (a bounded amount: nobody can make this device send a lot).
  Future<void> answerPing(SessionPeer peer, Map<String, Object?> m) async {
    final pad = m['pad'];
    await peer.send({'t': 'pong', 'n': m['n'], if (pad is String && pad.length <= 4096) 'pad': pad});
  }

  void gotPong(SessionPeer peer, Map<String, Object?> m) {
    peer.alive?.heard(pong: true);
    final n = m['n'], stats = peer.stats;
    if (n is! int || stats == null) return;
    stats.answered(n, DateTime.now());
    (peer.onBand ?? bandCheck)(stats);
  }

  /// A link broke: it counts once, and not when the guest said goodbye.
  void countDrop(SessionPeer peer) {
    peer.unwatch();
    final stats = peer.stats;
    if (stats == null || peer.leaving || peer.counted || hub.state == SessionState.ended) return;
    peer.counted = true;
    stats.dropped(DateTime.now());
    (peer.onBand ?? bandCheck)(stats);
  }

  /// The band of a link changed: whoever shows it is told, and the host tells the guests (only changes are sent).
  void bandCheck(LinkStats stats) {
    if (!stats.bandChanged(DateTime.now())) return;
    hub.changed();
    if (role == SessionRole.host && hub.state == SessionState.live) {
      unawaited(hub.broadcast(bandsMessage()));
      hub.successors.reconsider();
    }
  }

  Map<String, Object?> bandsMessage() {
    final now = DateTime.now();
    return {
      't': 'bands',
      'b': {
        for (final e in guestStats.entries)
          if (hub.peers.any((p) => p.site == e.key)) e.key: {'b': e.value.band(now).name, if (e.value.relayed) 'r': 1},
      },
    };
  }

  void takeBands(Object? b) {
    if (b is! Map) return;
    _bands.clear();
    for (final e in b.entries) {
      final v = e.value;
      if (e.key is! String || v is! Map) continue;
      final band = LinkBand.values.where((x) => x.name == v['b']).firstOrNull ?? LinkBand.unknown;
      _bands[e.key as String] = (band: band, relayed: v['r'] == 1);
    }
    hub.changed();
  }

  /// How good the link of [site] to the host is. On the host: measured on the link to that guest. On a guest: its own link is measured
  /// here (so is the host's, being the same link), the others' are what the host measured. [LinkBand.unknown] when nothing is known.
  LinkBand bandOf(String site) {
    final now = DateTime.now();
    if (role == SessionRole.host) return guestStats[site]?.band(now) ?? LinkBand.unknown;
    if (site == this.site || site == hub.hostSite) return hostStats.band(now);
    return _bands[site]?.band ?? LinkBand.unknown;
  }

  /// Whether the link of [site] to the host goes through a relay (TURN), as far as is known: the relay's bandwidth is spent on it.
  bool relayedVia(String site) {
    if (role == SessionRole.host) return guestStats[site]?.relayed ?? false;
    if (site == this.site || site == hub.hostSite) return hostStats.relayed;
    return _bands[site]?.relayed ?? false;
  }


  /// What this device should show of its own situation: a guest's link to the host; for the host the worst of its guests' links (one
  /// that is poor drags the session down for everybody). [LinkBand.unknown] while nothing is known.
  LinkBand get linkBand {
    if (hub.state != SessionState.live) return LinkBand.unknown;
    if (role == SessionRole.guest) return bandOf(site);
    var worst = LinkBand.unknown;
    for (final p in hub.peers) {
      final b = bandOf(p.site ?? '');
      if (b.index > worst.index) worst = b; // (the order of [LinkBand]: unknown, good, fair, poor)
    }
    return worst;
  }

  /// No more watching of any link.
  void stopAll() {
    hub.hostPeer?.unwatch();
    for (final p in hub.peers) {
      p.unwatch();
    }
  }
}
