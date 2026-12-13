import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../core/content_text.dart';
import 'compression.dart';
import 'keep_alive.dart';
import 'link_stats.dart';
import 'secure_box.dart';
import 'transport.dart';
import 'wet_ink.dart';

/// A random nonce (hex), for the proofs of a join and of a link to a successor.
String newNonce() {
  final r = Random.secure();
  return List.generate(8, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

/// One link of a session (to a guest, to the host, or to a successor) with what the session knows of the device at its other end.
class SessionPeer {
  final PeerChannel channel;
  final SecureBox box;
  String? site;
  String? name;
  String? uid;

  /// The signing key this device proved it holds when it asked to join (null: none, or the proof did not check).
  String? key;

  /// The device said it is a web page (see [RosterMember.web]).
  bool web = false;

  /// The device said it should not take over now, and why ('battery', 'metered'; see `DeviceBudget`); null: it did not.
  String? veto;

  /// On a link to or from a successor (see [WarmNet]): the nonce of the device that connected, and the binding of the link.
  String? linkNonce, linkBinding;

  /// Told when what is measured on this link changes (by default [Heartbeat.bandCheck]).
  void Function(LinkStats stats)? onBand;
  bool admitted = false;
  String? pendingId;

  /// The version the device said it speaks (see [CollabSession.protocolVersion]), and what it said last of where its texts are.
  int pv = 1;
  Map<String, int> seen = const {};

  /// What this link was sent of the lines being drawn (on the host: the link to one guest).
  WetLane? wetLane;

  /// Watches this link (a question every few seconds; see [Heartbeat.start]) and what it measured.
  KeepAlive? alive;
  LinkStats? stats;

  /// What the link measures of itself, when it watches itself (see [WatchedChannel]).
  StreamSubscription<Duration?>? watch;

  /// Whether the link is watched, one way or the other.
  bool watched = false;

  /// No more watching of this link.
  void unwatch() {
    alive?.stop();
    unawaited(watch?.cancel());
    watch = null;
  }

  /// The guest said goodbye: its link going is no drop; and a drop that was counted is not counted twice.
  bool leaving = false, counted = false;
  Future<void> _chain = Future.value();
  Future<void> _inbox = Future.value();

  /// Messages are handled one after the other, in the order they came: opening a big one takes longer than a small one, and the small
  /// one must not be acted on first (an `ops` that overtook the `welcome` before it would be dropped).
  /// Runs [then] once the messages that came before have been handled (a link that is gone is told of after what it said last).
  void afterMessages(void Function() then) {
    _inbox = _inbox.then((_) => then()).catchError((Object e) {
      contentLog('[live] $e');
    });
  }

  /// Opens a message of this link: null when it was not sealed with this session's key, or is garbled (not from a member).
  Future<Map<String, Object?>?> open(Uint8List data) async {
    try {
      final plain = await unpackMessage(await box.open(data));
      final m = (jsonDecode(utf8.decode(plain)) as Map).cast<String, Object?>();
      if (m['z'] == 1) unpacks = true;
      return m;
    } catch (_) {
      return null;
    }
  }

  void receive(Uint8List data, Future<void> Function(SessionPeer peer, Uint8List data) handle) {
    _inbox = _inbox.then((_) => handle(this, data)).catchError((Object e) {
      contentLog('[live] a message could not be handled: $e');
    });
  }

  SessionPeer(this.channel, this.box);

  /// Whether the other side reads compressed messages: it said so (`z`) in what it sent first. An older app does not.
  bool unpacks = false;

  /// Messages go out in the order they were given, though sealing takes a moment.
  Future<void> send(Map<String, Object?> message) {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(message)));
    final done = _chain.then((_) async => channel.send(await box.seal(unpacks ? await packMessage(bytes) : bytes)));
    _chain = done.then((_) {}, onError: (Object _) {});
    return done;
  }
}
