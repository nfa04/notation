import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../core/content_text.dart';

import 'keep_alive.dart';
import 'link_stats.dart';
import 'roster.dart';
import 'session.dart';
import 'session_hub.dart';
import 'session_keys.dart';
import 'session_peer.dart';
import 'transport.dart';

/// A guest's links to the successors (see [WarmNet]): one to each of the first successors, measured, and while this device is one of them,
/// the links of the others. What is measured goes to the host, which chooses who takes over from it.
class WarmLinks {
  final SessionHub hub;
  WarmLinks(this.hub);

  SessionRole get role => hub.role;
  String get site => hub.site;
  CollabTimings get timings => hub.timings;

  /// How the successors are reached (null: not at all).
  WarmNet? net;
  HostTransport? _listener;
  StreamSubscription<PeerChannel>? _sub;
  bool _listening = false;
  final Map<String, SessionPeer> _out = {};
  final Set<String> _connecting = {};
  final Map<String, LinkStats> stats = {};
  final Map<String, Timer> _retry = {};
  final List<SessionPeer> _in = [];
  String? _lastObs;

  /// Forget what the host was told (a host that was started again knows nothing of what was measured).
  void forgetTold() => _lastObs = null;

  /// The successors a guest keeps links to (not itself).
  Set<String> get _targets {
    if (hub.state == SessionState.ended || hub.disposed || net == null) return const {};
    return {for (final s in (hub.rosters.roster?.succession ?? const <String>[]).take(CollabSession.warmSuccessors)) if (s != site) s};
  }

  bool get _listenWanted =>
      hub.state != SessionState.ended && !hub.disposed && net != null && (hub.rosters.roster?.succession ?? const <String>[]).take(CollabSession.warmSuccessors).contains(site);

  /// The successors this guest has a checked link to (for the tests).
  Set<String> get links => {for (final e in _out.entries) if (e.value.admitted) e.key};

  /// How many guests have a checked link to this one, a successor (for the tests).
  int get incoming => _in.where((p) => p.admitted).length;

  /// Whether this guest waits for links as a successor (for the tests).
  bool get listens => _listener != null;

  /// What this guest measured on its link to [successor] (for the tests).
  LinkStats? statsOf(String successor) => stats[successor];

  /// Makes the links to and from successors match the roster: a guest keeps one to each of the first [CollabSession.warmSuccessors], and one of those
  /// waits for the others' links.
  void check() {
    if (role != SessionRole.guest) return;
    final listen = _listenWanted;
    if (listen && _listener == null && !_listening) unawaited(_listen());
    if (!listen && (_listener != null || _in.isNotEmpty)) unawaited(_unlisten());
    final targets = _targets;
    for (final s in _out.keys.toList()) {
      if (targets.contains(s)) continue;
      final p = _out.remove(s)!;
      p.leaving = true;
      p.unwatch();
      unawaited(p.channel.close().then((_) {}, onError: (Object _) {}));
    }
    for (final s in _retry.keys.toList()) {
      if (!targets.contains(s)) _retry.remove(s)!.cancel();
    }
    for (final s in targets) {
      if (!_out.containsKey(s) && !_retry.containsKey(s)) unawaited(_reach(s));
    }
    if (!hub.disposed && hub.state != SessionState.ended) report();
  }

  void _later(String s) {
    if (!_targets.contains(s)) return;
    _retry[s]?.cancel();
    _retry[s] = Timer(timings.warmRetryAfter, () {
      _retry.remove(s);
      if (_targets.contains(s) && !_out.containsKey(s)) unawaited(_reach(s));
    });
  }

  /// Connects to the successor [s]: this device says who it is (signed over the link), and the successor must answer the same way with the
  /// key the roster has for it, or the link is not used: whoever else answers there (every member can listen in that room) measures
  /// nothing.
  Future<void> _reach(String s) async {
    if (!_connecting.add(s)) return;
    final PeerChannel channel;
    final String binding;
    try {
      channel = await net!.reach(s).timeout(const Duration(seconds: 45));
    } catch (e) {
      _connecting.remove(s);
      _later(s);
      return;
    }
    try {
      binding = await channel.binding();
    } catch (_) {
      _connecting.remove(s);
      await channel.close();
      _later(s);
      return;
    }
    _connecting.remove(s);
    if (!_targets.contains(s) || _out.containsKey(s)) {
      await channel.close();
      return;
    }
    final nonce = newNonce();
    final peer = SessionPeer(channel, hub.box)
      ..site = s
      ..linkNonce = nonce
      ..linkBinding = binding
      ..onBand = _band;
    _out[s] = peer;
    channel.messages.listen((d) => peer.receive(d, _outReceive), onDone: () => peer.afterMessages(() => _outGone(peer)));
    channel.closed.then((_) => peer.afterMessages(() => _outGone(peer)));
    final keys = await hub.rosters.keys;
    try {
      await peer.send({'t': 'warm', 'site': site, 'n': nonce, 'kp': await keys.signText(SessionKeys.linkProof(site, s, nonce, binding))});
    } catch (_) {
      return; // (gone: its close handler takes it from here)
    }
    Timer(const Duration(seconds: 20), () {
      if (!peer.admitted) unawaited(channel.close().then((_) {}, onError: (Object _) {}));
    });
  }

  Future<void> _outReceive(SessionPeer peer, Uint8List data) async {
    final m = await peer.open(data);
    if (m == null || !identical(_out[peer.site], peer)) return;
    peer.alive?.heard();
    switch (m['t']) {
      case 'warmok':
        if (peer.admitted) return;
        final key = hub.rosters.roster?.member(peer.site!)?.key, sig = m['sig'];
        final ok = key != null && sig is String && await SessionKeys.verifyText(key, SessionKeys.linkProof(peer.site!, site, peer.linkNonce!, peer.linkBinding!), sig);
        if (!ok) {
          contentLog('[live] the device that answered for a successor could not show its key: the link is not used');
          await peer.channel.close();
          return;
        }
        peer.admitted = true;
        hub.heartbeat.start(peer, stats.putIfAbsent(peer.site!, () => LinkStats(timing: timings.linkTiming)));
        hub.changed();
      case 'ping':
        if (peer.admitted) await hub.heartbeat.answerPing(peer, m);
      case 'pong':
        if (peer.admitted) hub.heartbeat.gotPong(peer, m);
    }
  }

  void _outGone(SessionPeer peer) {
    hub.heartbeat.countDrop(peer);
    if (identical(_out[peer.site], peer)) {
      _out.remove(peer.site);
      hub.changed();
      _later(peer.site!);
    }
  }

  void _band(LinkStats stats) {
    if (stats.bandChanged(DateTime.now())) hub.changed();
    report();
  }

  /// Tells the host what this guest measured on its links to the successors, when that changed.
  void report() {
    final host = hub.hostPeer;
    if (role != SessionRole.guest || host == null || !hub.guestLink.welcomed || hub.state == SessionState.ended) return;
    final now = DateTime.now();
    final o = <String, Object?>{
      for (final s in _targets)
        if (stats[s] case final st?) s: {'b': st.band(now).name, if (st.relayed) 'r': 1},
    };
    final text = jsonEncode(o);
    if (text == _lastObs) return;
    _lastObs = text;
    unawaited(host.send({'t': 'obs', 'o': o}).then((_) {}, onError: (Object _) {}));
  }

  Future<void> _listen() async {
    _listening = true;
    try {
      final listener = await net!.listen(site);
      if (!_listenWanted || _listener != null) {
        await listener.close();
        return;
      }
      _listener = listener;
      _sub = listener.incoming.listen(_onIncoming);
      hub.changed();
    } catch (e) {
      contentLog('[live] could not wait for links as a successor: $e');
      Timer(timings.warmRetryAfter, check);
    } finally {
      _listening = false;
    }
  }

  Future<void> _unlisten() async {
    final listener = _listener, sub = _sub;
    _listener = null;
    _sub = null;
    for (final p in List.of(_in)) {
      p.unwatch();
      unawaited(p.channel.close().then((_) {}, onError: (Object _) {}));
    }
    _in.clear();
    await sub?.cancel();
    await listener?.close();
    hub.changed();
  }

  /// A guest connected to this device as a successor. It is answered once it has shown, with its key from the roster, who it is; a link that
  /// does not show it soon, or falls silent, is closed.
  void _onIncoming(PeerChannel channel) {
    if (_in.length >= Roster.maxMembers || !_listenWanted) {
      unawaited(channel.close().then((_) {}, onError: (Object _) {}));
      return;
    }
    final peer = SessionPeer(channel, hub.box);
    _in.add(peer);
    void gone() {
      peer.unwatch();
      if (_in.remove(peer)) hub.changed();
    }

    channel.messages.listen((d) => peer.receive(d, _inReceive), onDone: () => peer.afterMessages(gone));
    channel.closed.then((_) => peer.afterMessages(gone));
    if (!(channel is WatchedChannel && (channel as WatchedChannel).watching)) {
      // (the guest asks; a link that watches itself closes itself)
      peer.alive = KeepAlive(
        every: timings.heartbeatEvery,
        deadAfter: timings.heartbeatDeadAfter * 2,
        grace: timings.heartbeatEvery,
        ping: () {},
        dead: () => unawaited(channel.close().then((_) {}, onError: (Object _) {})),
      )..start();
    }
    Timer(const Duration(seconds: 20), () {
      if (!peer.admitted) unawaited(channel.close().then((_) {}, onError: (Object _) {}));
    });
  }

  Future<void> _inReceive(SessionPeer peer, Uint8List data) async {
    final m = await peer.open(data);
    if (m == null) {
      await peer.channel.close();
      return;
    }
    peer.alive?.heard(pong: true);
    switch (m['t']) {
      case 'warm':
        if (peer.admitted) return;
        final from = m['site'], n = m['n'], kp = m['kp'];
        final key = from is String && from != site ? hub.rosters.roster?.member(from)?.key : null;
        if (key == null || n is! String || n.length > 64 || kp is! String) {
          await peer.channel.close();
          return;
        }
        final String binding;
        try {
          binding = await peer.channel.binding();
        } catch (_) {
          await peer.channel.close();
          return;
        }
        if (!await SessionKeys.verifyText(key, SessionKeys.linkProof(from as String, site, n, binding), kp)) {
          await peer.channel.close();
          return;
        }
        peer
          ..site = from
          ..admitted = true;
        hub.changed();
        await peer.send({'t': 'warmok', 'sig': await (await hub.rosters.keys).signText(SessionKeys.linkProof(site, from, n, binding))});
      case 'ping':
        if (peer.admitted) await hub.heartbeat.answerPing(peer, m);
    }
  }
}
