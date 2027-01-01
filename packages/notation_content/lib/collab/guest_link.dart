import 'dart:async';
import 'dart:typed_data';
import '../ui_types.dart' show Offset;


import '../core/content_text.dart';
import '../models/canvas_models.dart';
import 'backoff.dart';
import 'pdf_transfer.dart';
import 'replica.dart';
import 'roster.dart';
import 'session.dart';
import 'session_hub.dart';
import 'session_keys.dart';
import 'session_peer.dart';
import 'transport.dart';

/// A guest's side: the link to the host, the join (and the welcome that gives the note), and the way back when the link breaks.
class GuestLink {
  final SessionHub hub;
  GuestLink(this.hub);

  String get site => hub.site;
  String get name => hub.name;
  String? get userId => hub.userId;
  Replica get replica => hub.replica;

  PeerChannel? hostChannel; // a guest's link to the host
  String? _hostNonce, _guestNonce;

  /// What a guest should show while it waits for the host to say yes.
  String? code;

  /// The site of the host, once a guest has been let in.
  String? hostSite;

  /// The token the host gave when it let this guest in, and how this guest connects again.
  String? _token;
  JoinTransport? joinTransport;
  bool _reconnecting = false;
  Completer<void>? _resumed;
  Completer<void>? _nudge;

  /// What the guest changed on a note it has already while it was away (taken over what the host has), and the key of the copy it has,
  /// which proves it may come in without the host being asked.
  List<CollabOp> offline = const [];
  Uint8List? proofKey;

  /// Whether the first welcome has come (the note was made from it).
  bool welcomed = false;

  /// Set when the link that is current was lost while a way back was still being made: the loop in [_reconnect] has to go on.
  bool _lostAgain = false;

  /// The app is back in front: a guest that lost the host tries now.
  void wake() {
    if (_nudge != null && !_nudge!.isCompleted) _nudge!.complete();
  }

  /// Says goodbye to the host and closes the link.
  Future<void> leave() async {
    try {
      await hub.hostPeer?.send({'t': 'bye'});
    } catch (_) {
      // already gone
    }
    await hostChannel?.close();
  }

  Future<void> connect(PeerChannel channel) async {
    hostChannel = channel;
    _lostAgain = false; // (a new link: what was lost before is not this)
    hub.heartbeat.hostStats.route = LinkRoute.unknown;
    final peer = hub.hostPeer = SessionPeer(channel, hub.box);
    channel.messages.listen((data) => peer.receive(data, _receive), onDone: () => peer.afterMessages(() => _hostGone(peer)));
    channel.closed.then((_) => peer.afterMessages(() => _hostGone(peer)));
    _guestNonce = newNonce();
    final keys = await hub.rosters.keys;
    final keyText = keys.publicKeyText;
    final keyProof = await keys.signText(SessionKeys.joinProof(site, _guestNonce!, keyText));
    hub.successors.vetoSent = hub.successors.budget?.value;
    await peer.send({
      't': 'join',
      'z': 1,
      'site': site,
      'pv': hub.pv,
      'name': name,
      if (userId != null) 'uid': userId,
      'nonce': _guestNonce,
      'key': keyText,
      'kp': keyProof,
      if (hub.isWeb) 'pf': 'web',
      if (hub.successors.vetoSent != null) 'nv': hub.successors.vetoSent,
      if (_token != null) 'resume': _token,
      if (proofKey != null) 'proof': CollabSession.copyProof(proofKey!, _guestNonce!),
    });
  }

  Future<void> _receive(SessionPeer peer, Uint8List data) async {
    final m = await peer.open(data);
    if (m == null) return;
    // a link that was given up for a new one may still have messages to work through: they are older than what the new one brings
    // (which starts with the whole state again), and a list of who is there or a page from them would undo what is newer
    if (!identical(peer, hub.hostPeer)) return;
    peer.alive?.heard();
    switch (m['t']) {
      case 'ping':
        await hub.heartbeat.answerPing(peer, m);
      case 'pong':
        hub.heartbeat.gotPong(peer, m);
      case 'bands':
        hub.heartbeat.takeBands(m['b']);
      case 'roster':
        await hub.rosters.acceptRoster(Roster.fromJson(m['r']), restarted: false);
      case 'pending':
        final hostNonce = m['nonce'];
        if (hostNonce is! String) return;
        _hostNonce = hostNonce;
        code = hub.invite.verificationCode(_hostNonce!, _guestNonce!);
        hub.setState(SessionState.waiting);
      case 'deny':
        final reason = m['reason'];
        hub.finish(contentTr(reason is String ? reason : 'The host did not accept the request'));
        await peer.channel.close();
      case 'welcome':
        _token = m['token'] is String ? m['token'] as String : _token;
        hostSite = m['site'] is String ? m['site'] as String : hostSite;
        hub.hostPv = m['pv'] is int ? m['pv'] as int : 1;
        hub.collector.resetSeen(); // (a host - maybe another one - that knows nothing of it yet)
        if (hub.hostPv < 2) {
          // a host of an older version: it takes whole texts, and the last change of a text wins there; so it is here (for good: this
          // device stays so, also with a newer host later, as one of that version)
          replica.mergesTexts = false;
        }
        replica.wholeTexts = !replica.mergesTexts;
        await hub.rosters.acceptRoster(Roster.fromJson(m['roster']), restarted: m['resume'] != true && welcomed);
        hub.warm.forgetTold(); // (a host that was started again knows nothing of what was measured)
        hub.warm.report();
        hub.successors.reportVeto(); // (it changed while the host had not answered yet)
        if (m['resume'] == true) {
          // back after a break: what happened meanwhile is merged into the note as it is now
          hub.holder.takeRemote({'ops': m['ops']});
          hub.setParticipants(m['peers']);
          hub.setState(SessionState.live);
          if (!(_resumed?.isCompleted ?? true)) _resumed!.complete();
          // and everything here goes out: not only what was changed meanwhile, but also what was sent just before the link broke and
          // never arrived (a message handed to a link that died is not known to be lost - the host has no way to ask for it again).
          // Changes that are known on the other side are no change there (the later version wins, see Replica), so this is safe to repeat.
          hub.holder.sendAll();
          hub.presence.sendOwn();
          hub.readings.sendOwnCheck();
          return;
        }
        if (welcomed) {
          // a host that does not know this session any more (its app was started again): its note is merged into
          // the one here, everything here goes to it (it may have lost what it was sent before), and the session goes on. Its texts
          // were made anew from the saved note: they are put together with the ones here by what they say, not by their characters
          replica.startOver();
          hub.holder.takeRemote({'ops': m['ops']});
          hub.setParticipants(m['peers']);
          hub.setState(SessionState.live);
          if (!(_resumed?.isCompleted ?? true)) _resumed!.complete();
          hub.holder.sendAll();
          hub.presence.sendOwn();
          hub.readings.sendOwnCheck();
          return;
        }
        welcomed = true;
        final headless = hub.holder.headless!;
        final saver = hub.headlessImageSaver ?? (id, bytes, ext) => throw StateError('no place for pictures');
        final welcomeOps = m['ops'];
        for (final j in (welcomeOps is List ? welcomeOps : const []).map(CollabOp.fromJson).whereType<CollabOp>()) {
          replica.apply(headless, j,
              makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero),
              saveImage: saver,
              onNoteField: (f, d) => Replica.applyNoteField(headless, f, d));
        }
        if (offline.isNotEmpty) {
          // what the person changed while away stays (as if they had just done it)
          final raw = Replica('offline');
          for (final op in offline) {
            raw.apply(headless, op,
                makeBox: (id) => TextBoxWidgetModel(id: id, position: Offset.zero), saveImage: saver, onNoteField: (f, d) => Replica.applyNoteField(headless, f, d));
          }
          offline = const [];
        }
        // whatever the note has that the host does not (and what was just put back) goes to the host
        final mine = replica.localChanges(headless, readImage: hub.imageReader);
        if (mine.isNotEmpty) unawaited(peer.send({'t': 'ops', 'ops': [for (final o in mine) o.toJson()]}).then((_) {}, onError: (Object _) {}));
        hub.setParticipants(m['peers']);
        final pdf = PdfTransfer.from(m['pdf']);
        hub.setState(SessionState.live);
        hub.retryHeldPictures();
        hub.readings.sendOwnCheck();
        hub.onWelcome?.call(Welcome(headless, pdf));
      case 'wet':
        if (hub.state == SessionState.live && hub.lanes.wet.take(m, self: site)) hub.lanes.pumpSoon(); // (which also takes away lines that stop)
      case 'ops':
        if (hub.state == SessionState.live) hub.holder.takeRemote(m);
      case 'peers':
        hub.setParticipants(m['peers']);
      case 'pages':
        if (hub.state == SessionState.live) await hub.pdfs.takePages(m['a']);
      case 'renumber':
        if (hub.state == SessionState.live) await hub.pdfs.takeRenumber(m['id'], m['a']);
      case 'pdf':
        if (hub.state == SessionState.live) await hub.pdfs.takePdf(m['f']);
      case 'layout':
        if (hub.state == SessionState.live) await hub.pdfs.takeLayout(m['c']);
      case 'inkread':
        hub.readings.takeReadings(m);
      case 'checker':
        hub.readings.takeChecker(m);
      case 'inkreader':
        hub.readings.takeInkReader(m);
      case 'at':
        hub.presence.takePage(m['site'] is String ? m['site'] as String : null, m['page'], m['sheet'], m['q']);
      case 'bye':
        hub.hostLeft(contentTr('The host ended the session'));
        await peer.channel.close();
    }
  }

  void _hostGone(SessionPeer peer) {
    hub.heartbeat.countDrop(peer);
    if (!identical(peer, hub.hostPeer) || hub.state == SessionState.ended) return; // an old link
    if (_reconnecting && hub.state == SessionState.live) {
      // The welcome that made the session live and the loss of this link can come one right after the other, before the loop that made
      // the link has seen that it worked: starting another one is refused, and the loop then ends content with a link that is gone.
      _lostAgain = true;
      return;
    }
    if (hub.state == SessionState.live && _token != null && joinTransport != null) {
      unawaited(_reconnect());
    } else if (hub.state != SessionState.reconnecting) {
      hub.hostLeft(contentTr('The connection to the host was lost'));
    }
  }

  Future<void> _reconnect() async {
    if (_reconnecting) return;
    _reconnecting = true;
    hub.setState(SessionState.reconnecting);
    // between a person's own devices a new session is arranged, so there is no use in waiting for ten minutes
    final deadline = DateTime.now().add(hub.onHostLost != null ? CollabSession.giveUpOnHostAfter : CollabSession.reconnectFor);
    // (a quick second try for a hiccup, then slower; the random part keeps the guests of one host from all coming at the same moment)
    final backoff = Backoff(base: const Duration(seconds: 1), max: const Duration(seconds: 10));
    while (hub.state == SessionState.reconnecting && DateTime.now().isBefore(deadline)) {
      _resumed = Completer<void>();
      PeerChannel? channel;
      try {
        channel = await joinTransport!.connect();
        if (hub.state != SessionState.reconnecting) {
          await channel.close();
          break;
        }
        await connect(channel);
        await Future.any([_resumed!.future, channel.closed,]).timeout(const Duration(seconds: 45));
        if (hub.state == SessionState.live) break;
      } catch (_) {
        // not there yet
      }
      if (hub.state != SessionState.reconnecting) break;
      // a link that came up but never got us back in is not left open behind the next try
      if (channel != null) unawaited(channel.close().then((_) {}, onError: (Object _) {}));
      _nudge = Completer<void>();
      final nudge = _nudge!;
      await Future.any([Future<void>.delayed(backoff.next()), nudge.future]);
      if (nudge.isCompleted) backoff.reset(); // (the app is back in front, or the network changed: the way may be there now)
    }
    _reconnecting = false;
    if (hub.state == SessionState.reconnecting) {
      hub.hostLeft(contentTr('The connection to the host was lost'));
    } else if (hub.state == SessionState.live && _lostAgain) {
      _lostAgain = false;
      unawaited(_reconnect()); // back in, and the link is gone again already
    }
  }
}
