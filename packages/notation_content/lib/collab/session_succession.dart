import 'dart:async';

import '../notifier.dart';
import '../src/list_equals.dart';

import 'link_stats.dart';
import 'session_hub.dart';
import 'session_types.dart';
import 'succession.dart';

/// Who takes over when the host is gone (see [Succession]): the host chooses the successors from what it and the guests measured, signs
/// them into the roster, and listens to the guests that say they should not take over now.
class SuccessionKeeper {
  final SessionHub hub;
  SuccessionKeeper(this.hub);

  SessionRole get role => hub.role;
  String get site => hub.site;
  CollabTimings get timings => hub.timings;

  /// The host's choice of who takes over.
  late final Succession _succession = Succession(hold: timings.successionHold);

  /// The host's: what the guests measured on their links to the successors, by successor and then by who measured it.
  final Map<String, Map<String, Observation>> _observed = {};
  Timer? _timer;

  /// A guest's: whether it should not take over now, and why (see `DeviceBudget`), and what the host was told last.
  ValueListenable<String?>? budget;
  String? vetoSent;

  /// The host looks at the list now and then, also without news.
  void watch() => _timer ??= Timer.periodic(_tick, (_) => reconsider());

  void stop() => _timer?.cancel();

  /// The successors in the roster this device holds, in order (empty until there are any).
  List<String> get list => List.unmodifiable(hub.rosters.roster?.succession ?? const <String>[]);

  /// The host's: how [site] is judged as a successor, from what the host and the guests measured on their links to it.
  Score scoreOf(String site) {
    final now = DateTime.now();
    final here = {for (final p in hub.peers) ?p.site};
    final own = hub.heartbeat.guestStats[site];
    return Succession.scoreOf([
      if (own != null && here.contains(site)) Observation(own.band(now), relayed: own.relayed),
      for (final e in (_observed[site] ?? const <String, Observation>{}).entries)
        if (here.contains(e.key)) e.value,
    ]);
  }

  /// How often the host looks at the list again (also without news: one on it that stays poor goes after a while).
  Duration get _tick {
    final d = timings.successionHold ~/ 10;
    return d < const Duration(milliseconds: 100) ? const Duration(milliseconds: 100) : d;
  }

  /// The list as chosen, of those that the roster has (with a key).
  List<String> now() => [
        for (final s in _succession.current)
          if (hub.rosters.members.any((m) => m.site == s && m.key != null)) s,
      ];

  /// What a guest measured on its links to the successors. What it says of itself is not taken; of devices that are not members, neither.
  void takeObservations(String? from, Object? o) {
    if (from == null || o is! Map) return;
    for (final e in o.entries) {
      final c = e.key, v = e.value;
      if (c is! String || c == from || c == site || v is! Map || !hub.rosters.members.any((x) => x.site == c)) continue;
      final band = LinkBand.values.where((x) => x.name == v['b']).firstOrNull ?? LinkBand.unknown;
      (_observed[c] ??= {})[from] = Observation(band, relayed: v['r'] == 1);
    }
    for (final e in _observed.entries) {
      if (!o.containsKey(e.key)) e.value.remove(from); // (it has no link to that one any more)
    }
    reconsider();
  }

  /// The host chooses the successors again, and signs a new roster when they changed.
  void reconsider() {
    if (role != SessionRole.host || hub.state != SessionState.live || hub.rosters.roster == null || hub.disposed) return;
    final here = {for (final p in hub.peers) ?p.site};
    final before = hub.rosters.roster!.succession;
    _succession.choose(
        members: List.of(hub.rosters.members),
        present: here,
        scores: {for (final m in hub.rosters.members) m.site: scoreOf(m.site)},
        now: DateTime.now(),
        vetoed: {
          for (final p in hub.peers)
            if (p.admitted && p.veto != null) ?p.site,
        });
    if (listEquals(before, now())) return;
    hub.rosters.resignSuccession();
  }

  /// The host's: why the guest [site] said it should not take over ('battery', 'metered'), or null.
  String? vetoOf(String site) => hub.peers.where((p) => p.site == site && p.admitted).firstOrNull?.veto;

  /// What a device says of why it should not take over: any short word counts as "not now" (an unknown one is kept as 'other').
  static String? vetoFrom(Object? why) => why is! String || why.isEmpty ? null : (why == 'battery' || why == 'metered' ? why : 'other');

  /// A guest tells the host when it should (not) take over changed.
  void reportVeto() {
    final host = hub.hostPeer;
    if (role != SessionRole.guest || host == null || !hub.guestLink.welcomed || hub.state == SessionState.ended || hub.disposed) return;
    final veto = budget?.value;
    if (veto == vetoSent) return;
    vetoSent = veto;
    unawaited(host.send({'t': 'veto', 'why': ?veto}).then((_) {}, onError: (Object _) {}));
  }
}
