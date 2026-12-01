import 'dart:async';

import 'package:flutter/foundation.dart';

import 'replica.dart';
import 'session_hub.dart';
import 'session_types.dart';

/// Collects what was deleted from the texts (see [TextCrdt.collect]): a guest tells the host now and then where its texts are, and the
/// host collects when every guest is where it is.
class TextCollector {
  final SessionHub hub;
  TextCollector(this.hub);

  SessionRole get role => hub.role;
  Replica get replica => hub.replica;

  Timer? _timer;

  /// A guest's: what the host was told last of the texts here.
  Map<String, int>? _seenSent;

  /// Starts the rounds, when the session has gone live.
  void start() {
    if (!hub.disposed) _timer ??= Timer.periodic(hub.timings.collectEvery, (_) => tick());
  }

  void stop() => _timer?.cancel();

  /// A host (maybe another one) knows nothing yet of what was told.
  void resetSeen() => _seenSent = null;

  void tick() {
    if (hub.state != SessionState.live || hub.disposed) return;
    if (role == SessionRole.host) {
      tryCollect();
    } else if (hub.hostPv >= 2 && replica.mergesTexts) {
      final seen = replica.reportTexts();
      if (seen.isEmpty || mapEquals(seen, _seenSent)) return;
      _seenSent = seen;
      unawaited(hub.hostPeer?.send({'t': 'seen', 'd': seen}).then((_) {}, onError: (Object _) {}));
    }
  }

  /// The host collects what was deleted from the texts that every guest (of a version that merges texts) says it is where the host is
  /// (see [TextCrdt.collect]); the texts go to all of them, whole, with what was collected.
  void tryCollect() {
    if (role != SessionRole.host || hub.state != SessionState.live || !replica.mergesTexts) return;
    hub.flushAny(); // (nothing of its own may be unsent)
    final guests = [for (final p in hub.peers) if (p.admitted && p.pv >= 2) p];
    if (replica.collectTexts([for (final p in guests) p.seen]).isEmpty) return;
    for (final p in guests) {
      p.seen = const {}; // (of before the collection)
    }
    hub.flushAny();
  }
}
