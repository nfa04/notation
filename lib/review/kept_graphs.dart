import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/repo_changes.dart';
import '../graph/graph_service.dart';
import 'topic_places.dart';

/// The kept graphs of a [GraphService], decoded, with which topic has what in them. One copy per service (see [of]), shared by everything that
/// shows topics (the Learning hub, a plan's page), so that a graph is decoded once and again only when it changed.
///
/// Reacts only to a change of the list of kept graphs (a graph kept, renamed, made again, edited, removed, or arriving from another device), never to
/// the steps of a graph being made: the service reports each of those, and decoding every graph again for each would fill the memory. Loads
/// never overlap: a change during a load makes exactly one more load after it.
class KeptGraphs extends ChangeNotifier {
  static final Expando<KeptGraphs> _shared = Expando('KeptGraphs');

  /// The one of [service].
  static KeptGraphs of(GraphService service) => _shared[service] ??= KeptGraphs._(service);

  final GraphService service;
  KeptGraphs._(this.service);

  List<KeptGraph> _graphs = const [];
  bool _loaded = false;

  /// The kept graphs that could be read.
  List<KeptGraph> get graphs => _graphs;

  /// Whether a load has finished at least once.
  bool get loaded => _loaded;

  final Map<int, ({String key, KeptGraph kept})> _cache = {};
  String? _seen;
  Timer? _soon;
  bool _force = false;
  bool _again = false;
  Future<void>? _running;
  StreamSubscription<RepoChange>? _changes;
  bool _attached = false;

  /// How many graphs were decoded in all (for the tests).
  @visibleForTesting
  int decoded = 0;

  /// What tells that the list of kept graphs changed (not the progress of a run, which is not in it).
  String _signature() => '${service.finished}|${[for (final g in service.graphs) '${g.id}/${g.uid}/${g.updatedAt}/${g.hlc}/${g.name}/${service.editRevision(g.uid)}'].join(',')}';

  void _attach() {
    if (_attached) return;
    _attached = true;
    _seen = _signature();
    service.addListener(_serviceChanged);
    _changes = RepoChanges.shared.stream.where((c) => c.kind == RepoKind.graph).listen((_) {
      _force = true;
      _schedule();
    });
  }

  void _detach() {
    if (!_attached) return;
    _attached = false;
    service.removeListener(_serviceChanged);
    _changes?.cancel();
    _changes = null;
    _soon?.cancel();
  }

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _attach();
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) _detach();
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  void _serviceChanged() {
    final s = _signature();
    if (s == _seen) return;
    _seen = s;
    _schedule();
  }

  /// A moment after the last change (a graph is kept and its list read in several steps).
  void _schedule() {
    _soon?.cancel();
    _soon = Timer(const Duration(milliseconds: 300), () => unawaited(reload()));
  }

  /// Reads the list again (from the database when [force]) and decodes the graphs that are new or changed. Only one runs at a time; asked
  /// during one, it runs once more when that is done.
  Future<void> reload({bool force = false}) {
    _force |= force;
    final running = _running;
    if (running != null) {
      _again = true;
      return running;
    }
    return _running = () async {
      try {
        do {
          _again = false;
          final f = _force;
          _force = false;
          await _once(f);
        } while (_again);
      } finally {
        _running = null;
      }
    }();
  }

  Future<void> _once(bool force) async {
    final out = <KeptGraph>[];
    var changed = !_loaded;
    try {
      await service.refresh(force: force);
      _seen = _signature();
      final keep = <int>{};
      for (final g in [...service.graphs]) {
        keep.add(g.id);
        final key = '${g.uid}/${g.updatedAt}/${g.hlc}/${service.editRevision(g.uid)}';
        final hit = _cache[g.id];
        if (hit != null && hit.key == key) {
          out.add(hit.kept);
          continue;
        }
        final graph = await service.load(g.id);
        if (graph == null) {
          _cache.remove(g.id);
          continue;
        }
        decoded++;
        final kept = (id: g.id, graph: graph, places: TopicPlaces(graph));
        _cache[g.id] = (key: key, kept: kept);
        out.add(kept);
      }
      _cache.removeWhere((id, _) => !keep.contains(id));
    } catch (_) {
      // (graphs that cannot be read: no topics shown)
    }
    if (out.length != _graphs.length) changed = true;
    for (var i = 0; !changed && i < out.length; i++) {
      if (!identical(out[i], _graphs[i])) changed = true;
    }
    _loaded = true;
    _graphs = out;
    if (changed) notifyListeners();
  }
}
