import '../graph/graph_model.dart';
import 'mastery.dart';
import 'study_material.dart';
import 'study_practice.dart';

/// A kept graph that could be read: its number (the tab), the picture and which topic has what in it.
typedef KeptGraph = ({int id, KnowledgeGraph graph, TopicPlaces places});

/// The graph to open for the part [u] of a plan: the one whose topics cover most of the part's places. Ties go to a graph of facts before a
/// graph of notes, then to [preferred] (the graph the person has in front), then to the newest (the highest number). Null: no graph has
/// anything inside [u]. The one place that chooses, so that the topic named on a row and the graph that opens from it are the same.
KeptGraph? bestGraphFor(Iterable<KeptGraph> graphs, StudyUnit u, {int? preferred}) {
  KeptGraph? best;
  var bestCount = 0;
  for (final g in graphs) {
    final n = g.places.placesCovered(u);
    if (n == 0) continue;
    if (best == null || n > bestCount || (n == bestCount && _beats(g, best, preferred))) {
      best = g;
      bestCount = n;
    }
  }
  return best;
}

bool _beats(KeptGraph a, KeptGraph b, int? preferred) {
  final aFacts = a.graph.mode == 'facts', bFacts = b.graph.mode == 'facts';
  if (aFacts != bFacts) return aFacts;
  if ((a.id == preferred) != (b.id == preferred)) return a.id == preferred;
  return a.id > b.id;
}

/// A place a topic rests on: a note, the page in it (null: the note as a whole) and the topic's nodes from there.
typedef CitedSpot = ({String noteId, int? page, List<GraphNode> nodes});

/// The places topic [cluster] of [g] cites, each once, ordered by the title of the note ([titles]) and the page. They are its facts' places,
/// or in a graph of notes its notes. What was added by hand has no note and is not listed.
List<CitedSpot> citedSpotsOf(KnowledgeGraph g, int cluster, Map<String, String> titles) {
  final kind = g.mode == 'facts' ? GraphNodeKind.fact : GraphNodeKind.note;
  final found = <Place, List<GraphNode>>{};
  for (final n in g.nodes) {
    if (n.cluster == cluster && n.kind == kind && n.noteId != null) (found[Place(n.noteId!, kind == GraphNodeKind.fact ? n.page : null)] ??= []).add(n);
  }
  String title(Place p) => (titles[p.noteId] ?? '').toLowerCase();
  final places = found.keys.toList()
    ..sort((a, b) {
      final byTitle = title(a).compareTo(title(b));
      if (byTitle != 0) return byTitle;
      final byNote = a.noteId.compareTo(b.noteId);
      return byNote != 0 ? byNote : (a.page ?? -1).compareTo(b.page ?? -1);
    });
  return [for (final p in places) (noteId: p.noteId, page: p.page, nodes: found[p]!)];
}

/// The first page after [page] that facts of note [noteId] are filed under, or null. A fact is filed under the first page of the stretch
/// of the note that was read for it, so it was taken from [page] up to this one.
int? nextFactPage(KnowledgeGraph g, String noteId, int page) {
  int? next;
  for (final n in g.nodes) {
    final p = n.page;
    if (n.kind == GraphNodeKind.fact && n.noteId == noteId && p != null && p > page && (next == null || p < next)) next = p;
  }
  return next;
}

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

  /// How many places inside [u] the topics of this graph have between them (a place that several topics have counts once).
  int placesCovered(StudyUnit u) {
    final seen = <Place>{};
    for (final c in clusters) {
      for (final p in placesOf(c.id)) {
        if (_facts ? inUnitPlace(u, p) : p.noteId == u.noteId) seen.add(p);
      }
    }
    return seen.length;
  }

  /// The topics that have something inside [u].
  List<int> topicsIn(StudyUnit u) => [for (final c in clusters) if (has(c.id, u)) c.id];

  /// The topics that have something inside any of [units] (the included parts of a plan, say).
  Set<int> topicsInAny(Iterable<StudyUnit> units) => {for (final c in clusters) if (units.any((u) => has(c.id, u))) c.id};

  /// The parts among [units] that [cluster] has something in.
  List<StudyUnit> unitsOf(int cluster, Iterable<StudyUnit> units) => [for (final u in units) if (has(cluster, u)) u];

  static bool inUnitPlace(StudyUnit u, Place p) => inUnit(u, p.noteId, p.page);
}
