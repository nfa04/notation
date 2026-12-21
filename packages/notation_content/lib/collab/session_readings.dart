import 'dart:async';

import '../core/content_text.dart';

import 'session_hub.dart';
import 'session_peer.dart';
import 'session_types.dart';

/// Who reads the handwriting and checks the maths: the host does it for the guests (and tells them whether it can), and a guest that
/// checks the maths asks the host to read by lines for it.
class ReadingsShare {
  final SessionHub hub;
  ReadingsShare(this.hub);

  SessionRole get role => hub.role;

  /// Whether this device is the one that reads the handwriting of the note in the background: the host (or a note not in a session). A
  /// guest does not - reading the same strokes on every device was the same work N times - and takes what the host read
  /// ([announceReadings]). A guest whose link broke reads for itself until it is back, and so does a guest whose host is gone.
  /// When the host cannot read (its handwriting reader is switched off or not installed) it says so, and the guests read for
  /// themselves.
  bool get readsInk => role == SessionRole.host || hub.isBlind || hub.state != SessionState.live || !_hostReadsInk;

  /// On the host: whether it can read the handwriting for the guests ([offerInkReading]). On a guest: whether the host said it can.
  /// True until a host says otherwise (an older app never says anything, and reads as it always did).
  bool _hostReadsInk = true;

  /// On the host: whether the handwriting can be read here for the guests. Told to the guests, which read for themselves when it cannot.
  void offerInkReading(bool can) {
    if (role != SessionRole.host || can == _hostReadsInk) return;
    _hostReadsInk = can;
    if (hub.state == SessionState.live) unawaited(hub.broadcast({'t': 'inkreader', 'ok': can}));
  }

  /// The host tells the guests what it read of the handwriting ([readings]: texts, unsure words and formulas by the key of the strokes
  /// they were read from, which is the same on every device). Nothing is sent by a guest, and nothing is sent to guests that do not
  /// know the message (an older app ignores it).
  void announceReadings(Map<String, Object?> readings) {
    if (role != SessionRole.host || hub.state != SessionState.live) return;
    unawaited(hub.broadcast({'t': 'inkread', 'r': readings}));
  }

  /// A guest: the person corrected what the handwriting says ([readings]: `texts` and `corrected` by the key of the strokes). Only the
  /// host takes it, keeps it with the note and tells the others (their next reading message carries it). An older host ignores it.
  void sendReadingFix(Map<String, Object?> readings) {
    if (hub.isBlind || role != SessionRole.guest || hub.state != SessionState.live) return;
    unawaited(hub.hostPeer?.send({'t': 'inkfix', 'r': readings}).then((_) {}, onError: (Object _) {}));
  }

  /// The host: a guest corrected a reading. It is taken as if it had been corrected here.
  void takeReadingFix(SessionPeer peer, Map<String, Object?> m) {
    final r = m['r'];
    if (!peer.admitted || role != SessionRole.host || hub.state != SessionState.live || r is! Map) return;
    try {
      hub.holder.binding?.onReadings?.call({for (final e in r.entries) '${e.key}': e.value});
    } catch (e) {
      contentLog('[live] a correction of a reading could not be taken: $e');
    }
  }

  // ---- who checks the maths

  /// Whether the person here has the maths check on (see [wantMathCheck]); told to the host on every welcome.
  bool _ownCheck = false;

  /// On the host: the guests (by site) that have the maths check on. The host then reads the writing line by line, with the formula
  /// reader, as the check needs it, and the guests take the formulas from it instead of reading them each on their own.
  final Set<String> _checkers = {};

  /// On the host: whether it can read formulas for the guests ([offerMathReading]). On a guest: whether the host said it can. Until a
  /// host says so (an older app never does) a guest that checks the maths reads for itself.
  bool _hostReadsMaths = false;

  /// The maths check was switched on or off here. A guest tells the host, which reads by lines for it from then on.
  void wantMathCheck(bool on) {
    if (on == _ownCheck) return;
    _ownCheck = on;
    if (role == SessionRole.guest) sendOwnCheck();
  }

  void sendOwnCheck() {
    if (hub.isBlind || role != SessionRole.guest || hub.state != SessionState.live) return;
    unawaited(hub.hostPeer?.send({'t': 'check', 'on': _ownCheck}).then((_) {}, onError: (Object _) {}));
  }

  /// On the host: whether one of the guests checks the maths (the writing is then read line by line here for them).
  bool get othersCheckMaths => role == SessionRole.host && _checkers.any((s) => hub.people.any((p) => p.site == s));

  /// On the host: whether it can read formulas for the guests that check the maths (the formula reader is there). Told to the guests.
  void offerMathReading(bool can) {
    if (role != SessionRole.host || can == _hostReadsMaths) return;
    _hostReadsMaths = can;
    if (hub.state == SessionState.live) unawaited(hub.broadcast({'t': 'checker', 'ok': can}));
  }

  /// On a guest: whether the host reads the formulas for the maths check. When it does not, the check reads here.
  bool get hostReadsMaths => !hub.isBlind && role == SessionRole.guest && hub.state == SessionState.live && _hostReadsMaths;

  /// The guest [site] left: it does not check the maths any more.
  void dropGuest(String? site) => _checkers.remove(site);

  /// A guest said it checks the maths (or not) any more: the host reads by lines for it (or not).
  void takeCheck(SessionPeer peer, Map<String, Object?> m) {
    if (!peer.admitted || peer.site == null) return;
    if (m['on'] == true ? _checkers.add(peer.site!) : _checkers.remove(peer.site!)) hub.changed();
  }

  /// A guest: the host says whether it reads the formulas for the maths check.
  void takeChecker(Map<String, Object?> m) {
    final ok = m['ok'] == true;
    if (ok != _hostReadsMaths) {
      _hostReadsMaths = ok;
      hub.changed();
    }
  }

  /// A guest: the host says whether it reads the handwriting (an older host says nothing, and does).
  void takeInkReader(Map<String, Object?> m) {
    final ok = m['ok'] != false;
    if (ok != _hostReadsInk) {
      _hostReadsInk = ok;
      hub.changed(); // (the editor starts reading here, or stops)
    }
  }

  /// A guest: what the host read of the handwriting (only the host speaks for the readings: a guest talks to nobody else).
  void takeReadings(Map<String, Object?> m) {
    final r = m['r'];
    if (hub.state == SessionState.live && r is Map) {
      try {
        hub.holder.binding?.onReadings?.call({for (final e in r.entries) '${e.key}': e.value});
      } catch (e) {
        contentLog('[live] readings of the handwriting could not be taken: $e');
      }
    }
  }

  /// The host tells a guest that was just let in what it can read.
  Future<void> sendFlagsTo(SessionPeer peer) async {
    await peer.send({'t': 'checker', 'ok': _hostReadsMaths});
    await peer.send({'t': 'inkreader', 'ok': _hostReadsInk});
  }
}
