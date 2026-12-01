import 'dart:async';

import '../models/canvas_models.dart';
import 'link_stats.dart';
import 'replica.dart';
import 'session_hub.dart';
import 'session_peer.dart';
import 'session_types.dart';
import 'wet_ink.dart';

/// The lines being drawn right now ([WetBook]) and what goes out of them: to each guest (the host) or to the host (a guest), at most every
/// [CollabTimings.wetEvery] and less often over a slow link (see [WetLane]).
class WetInkLanes {
  final SessionHub hub;
  WetInkLanes(this.hub);

  SessionRole get role => hub.role;
  String get site => hub.site;
  CollabTimings get timings => hub.timings;
  Replica get replica => hub.replica;

  // ---- lines being drawn (wet ink)

  /// The lines that are being drawn right now, here and by the others (see [WetBook]); the screen shows the others' with
  /// [WetBook.on].
  late final WetBook wet = WetBook(staleAfter: timings.wetStaleAfter, endedFor: timings.wetEndedFor, abandonedAfter: timings.wetAbandonedAfter);

  Timer? _timer;
  final WetLane _hostLane = WetLane();
  SessionPeer? _hostLaneOf;

  /// The person here draws [stroke] on [page] (call it when the pen goes down and as it moves; it is cheap): the others see it grow.
  /// It is not a change of the note until [drawingEnded].
  void drawing(int page, DrawingStroke stroke) {
    if (hub.state == SessionState.ended) return;
    replica.holdBack.add(stroke.id);
    wet.drawing(site, page, stroke);
    pumpSoon();
  }

  /// The pen was lifted from the line [id]. [kept]: it is a line of the note now (and goes as a change of it), or it was not kept
  /// (a tap, a dot that was turned into something else).
  void drawingEnded(String id, {required bool kept}) {
    replica.holdBack.remove(id);
    wet.ended(id, kept: kept);
    pumpSoon();
    if (kept) hub.localChanged();
  }

  void pumpSoon() {
    if (_timer != null || hub.state == SessionState.ended || hub.disposed) return;
    _timer = Timer(timings.wetEvery, _pump);
  }

  Duration _gap(String? site) => switch (site == null ? LinkBand.unknown : hub.heartbeat.bandOf(site)) {
        LinkBand.fair => const Duration(milliseconds: 120),
        LinkBand.poor => const Duration(milliseconds: 350),
        _ => Duration.zero,
      };

  void _pump() {
    _timer = null;
    if (hub.state == SessionState.ended || hub.disposed) return;
    for (final id in wet.expire(site)) {
      replica.holdBack.remove(id);
      hub.localChanged();
    }
    if (hub.state == SessionState.live) {
      if (role == SessionRole.host) {
        for (final p in List.of(hub.peers)) {
          if (!p.admitted || p.pv < 2) continue; // (an older app does not know lines being drawn)
          final lane = p.wetLane ??= WetLane();
          lane.gap = _gap(p.site);
          _send(lane, p, except: p.site);
        }
      } else {
        final h = hub.hostPeer;
        if (h != null && hub.hostPv >= 2) {
          if (!identical(h, _hostLaneOf)) {
            _hostLane.reset(); // (a new link has nothing yet)
            _hostLaneOf = h;
          }
          _hostLane.gap = _gap(site);
          _send(_hostLane, h, only: site);
        }
      }
    }
    if (!wet.isEmpty) pumpSoon();
  }

  void _send(WetLane lane, SessionPeer peer, {String? except, String? only}) {
    final m = lane.batch(wet, except: except, only: only);
    if (m == null) return;
    lane.busy = true;
    peer.send(m).then((_) {}, onError: (Object _) {}).whenComplete(() {
      lane.busy = false;
      if (!wet.isEmpty) pumpSoon();
    });
  }

  /// No more lines go out.
  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    _timer?.cancel();
    wet.dispose();
  }
}
