import '../graph/graph_model.dart';
import 'mastery.dart';
import 'study_material.dart';
import 'study_practice.dart';

/// Which topics (graph clusters) of a graph have something inside the parts of a plan: one of their facts from the pages of the part, or,
/// in a graph of notes, the part's note. Made once for a graph, then asked.
class TopicPlaces {
  final bool _facts;
  final Map<int, List<Place>> _places;
  final List<GraphCluster> clusters;

  TopicPlaces(KnowledgeGraph g)
      : _facts = g.mode == 'facts',
        clusters = g.clusters,
        _places = {for (final c in g.clusters) c.id: MasteryIndex.placesOfTopic(g, c.id)};

  /// The places of topic [cluster].
  List<Place> placesOf(int cluster) => _places[cluster] ?? const [];

  /// Whether [cluster] has something inside [u].
  bool has(int cluster, StudyUnit u) => placesOf(cluster).any((p) => _facts ? inUnitPlace(u, p) : p.noteId == u.noteId);

  /// The topics that have something inside [u].
  List<int> topicsIn(StudyUnit u) => [for (final c in clusters) if (has(c.id, u)) c.id];

  /// The topics that have something inside any of [units] (the included parts of a plan, say).
  Set<int> topicsInAny(Iterable<StudyUnit> units) => {for (final c in clusters) if (units.any((u) => has(c.id, u))) c.id};

  /// The parts among [units] that [cluster] has something in.
  List<StudyUnit> unitsOf(int cluster, Iterable<StudyUnit> units) => [for (final u in units) if (has(cluster, u)) u];

  static bool inUnitPlace(StudyUnit u, Place p) => inUnit(u, p.noteId, p.page);
}
