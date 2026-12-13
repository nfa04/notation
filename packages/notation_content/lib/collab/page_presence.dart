import 'dart:async';

import 'session_hub.dart';
import 'session_peer.dart';
import 'session_types.dart';

/// Which page (and sheet) of the note each person in the session has in view.
class PagePresence {
  final SessionHub hub;
  PagePresence(this.hub);

  String get site => hub.site;

  /// The page (zero-based) each participant ([Participant.site]) has in view, for those who have told.
  final Map<String, int> viewing = {};

  /// Which sheet of the page in [viewing] each participant has in view, for a page shown as several sheets (a written document longer
  /// than a page); 0 when not told (older versions do not say).
  final Map<String, int> sheets = {};

  /// The message that says [from] has [page] (and its [sheet]) in view; [seq] is the number its sender gave it (see [takePage]).
  static Map<String, Object?> atMessage(String? from, Object? page, Object? sheet, {Object? seq}) => {
    't': 'at',
    'site': from,
    'page': page,
    if (sheet is int && sheet > 0) 'sheet': sheet,
    if (seq is int) 'q': seq,
  };

  /// The number of the last page this device told the others about (each one gets the next).
  int _atSeq = 0;

  /// The highest number of a page message taken from each site. A message with a lower one is older than what is known and is not taken:
  /// messages of one device can come by different ways (an old link whose backlog is still being worked through, and the new one), and
  /// the page is not a thing with versions that a later state would put right. Kept after somebody left, for what of theirs is still on
  /// the way. Messages of an older app have no number and are taken as they come.
  final Map<String, int> _atSeen = {};

  /// Tells the others which page this device has in view, and which [sheet] of it when the page is shown as several.
  void announcePage(int page, {int sheet = 0}) {
    if (viewing[site] != page || (sheets[site] ?? 0) != sheet) {
      viewing[site] = page;
      sheets[site] = sheet;
      hub.changed();
    }
    if (hub.state != SessionState.live) return;
    hub.tell(atMessage(site, page, sheet, seq: ++_atSeq));
  }

  /// The number to give the page message of [who] sent to somebody who joins (this device's own, or the last taken from that site).
  Object? seqOf(String who) => who == site ? _atSeq : _atSeen[who];

  /// Gives a guest that was just let in the pages everybody has in view (a copy of who, and what is current when each is sent: while
  /// this waits for the link, others come and go and announce pages - the page read before the wait would arrive after the newer one that
  /// was broadcast meanwhile, and stay).
  Future<void> sendAllTo(SessionPeer peer) async {
    for (final who in viewing.keys.toList()) {
      final page = viewing[who];
      if (page == null) continue;
      await peer.send(atMessage(who, page, sheets[who], seq: seqOf(who)));
    }
  }

  /// Takes in that [from] has [page] in view. False when it is not taken (not somebody here, about this device, or older than what is
  /// known): then it is not passed on either.
  bool takePage(String? from, Object? page, Object? sheet, [Object? seq]) {
    if (from == null || page is! int || page < 0 || !hub.people.any((p) => p.site == from)) return false;
    // what is in view here is known here: a host that tells it back (from before the link broke) is behind
    if (from == site) return false;
    if (seq is int) {
      final seen = _atSeen[from];
      if (seen != null && seq <= seen) return false;
      _atSeen[from] = seq;
    }
    final s = sheet is int && sheet > 0 ? sheet : 0;
    if (viewing[from] == page && (sheets[from] ?? 0) == s) return true;
    viewing[from] = page;
    sheets[from] = s;
    hub.changed();
    return true;
  }

  /// Forgets the pages of those who are not in the session any more.
  void pruneViewing() {
    viewing.removeWhere((site, _) => !hub.people.any((p) => p.site == site));
    sheets.removeWhere((site, _) => !viewing.containsKey(site));
  }

  /// Tells the host again which page is in view here: a host that lost the link forgot it (and one started again never knew), and the
  /// screen only says so when the page or the number of people changes.
  void sendOwn() {
    final page = viewing[site];
    if (page == null) return;
    unawaited(hub.hostPeer?.send(atMessage(site, page, sheets[site], seq: ++_atSeq)).then((_) {}, onError: (Object _) {}));
  }
}
