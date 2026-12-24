/// The graph of the versions of a note: each version ("commit") names the one or two it was made from. Everything here is plain data in,
/// plain data out, so that it can be tested alone and used by whatever keeps the versions.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Who each commit was made from, by id: none for the first, two for a merge (the line it was made on comes first).
typedef Parents = Map<String, List<String>>;

/// The name of a commit for every device that holds it: of what it was made from, the content ([tree], the checksum of the version
/// file), who made it, when and why. None of these change afterwards (a name given to a version is not part of it).
String commitHash({required List<String> parents, required String tree, required String author, required int time, required String reason}) =>
    sha256.convert(utf8.encode(jsonEncode([parents, tree, author, time, reason]))).toString();

/// [id] and everything it was made from. (A link that goes in a circle, which only a damaged database has, is followed once.)
Set<String> ancestorsOf(Parents parents, String id) {
  final seen = <String>{id};
  final todo = [id];
  while (todo.isNotEmpty) {
    for (final p in parents[todo.removeLast()] ?? const <String>[]) {
      if (seen.add(p)) todo.add(p);
    }
  }
  return seen;
}

/// Whether [id] is [of] or something [of] was made from.
bool isAncestor(Parents parents, String id, {required String of}) => ancestorsOf(parents, of).contains(id);

/// The version two lines of versions last had in common: of those both were made from, the ones that none of the others was made from,
/// and of several of those (two lines that were merged into each other both ways) the latest. Null: they share nothing.
String? mergeBase(Parents parents, Map<String, int> times, String a, String b) {
  final common = ancestorsOf(parents, a).intersection(ancestorsOf(parents, b));
  if (common.isEmpty) return null;
  final older = <String>{
    for (final c in common)
      for (final p in parents[c] ?? const <String>[]) ...ancestorsOf(parents, p),
  };
  final best = common.difference(older);
  String? out;
  for (final c in best.isEmpty ? common : best) {
    final later = out == null || (times[c] ?? 0) > (times[out] ?? 0) || ((times[c] ?? 0) == (times[out] ?? 0) && c.compareTo(out) > 0);
    if (later) out = c;
  }
  return out;
}

/// The line that leads to [head], oldest first: at a merge it goes on with the line the merge was made on.
List<String> firstParentLine(Parents parents, String head) {
  final line = <String>[head];
  final seen = <String>{head};
  var at = head;
  while (true) {
    final next = parents[at]?.firstOrNull;
    if (next == null || !seen.add(next)) break;
    line.add(next);
    at = next;
  }
  return line.reversed.toList();
}

/// The ids, every one before what it was made from; of those that could come next, the latest first.
List<String> newestFirst(Parents parents, Map<String, int> times) {
  final children = <String, int>{for (final id in parents.keys) id: 0};
  for (final list in parents.values) {
    for (final p in list) {
      if (children.containsKey(p)) children[p] = children[p]! + 1;
    }
  }
  final ready = [for (final e in children.entries) if (e.value == 0) e.key];
  final out = <String>[];
  while (ready.isNotEmpty) {
    ready.sort((a, b) {
      final t = (times[a] ?? 0).compareTo(times[b] ?? 0);
      return t != 0 ? t : a.compareTo(b);
    });
    final id = ready.removeLast();
    out.add(id);
    for (final p in parents[id] ?? const <String>[]) {
      if (children.containsKey(p) && (children[p] = children[p]! - 1) == 0) ready.add(p);
    }
  }
  return out;
}

/// The runs of versions that say little on their own and can be shown as one: each of [plain] with one version made from it, joined
/// with the one it was made from while that is the same kind. [order] is [newestFirst]; a run is named by its newest version.
Map<String, List<String>> foldRuns(List<String> order, Parents parents, bool Function(String id) plain) {
  final children = <String, int>{};
  for (final list in parents.values) {
    for (final p in list) {
      children[p] = (children[p] ?? 0) + 1;
    }
  }
  bool fold(String id) => plain(id) && (parents[id]?.length ?? 0) <= 1 && children[id] == 1;
  final runs = <String, List<String>>{};
  final taken = <String>{};
  for (final id in order) {
    if (taken.contains(id) || !fold(id)) continue;
    final run = [id];
    var at = parents[id]?.firstOrNull;
    while (at != null && fold(at) && !taken.contains(at) && !run.contains(at)) {
      run.add(at);
      at = parents[at]?.firstOrNull;
    }
    if (run.length > 1) {
      runs[id] = run;
      taken.addAll(run);
    }
  }
  return runs;
}

/// Where one version of the graph is drawn: its lane, the lanes that come down into it, those that pass it by and those that go on
/// from it.
class GraphRow {
  final String id;
  final int lane;
  final List<int> above, through, below;

  const GraphRow(this.id, this.lane, this.above, this.through, this.below);
}

/// The lanes of the graph, for versions listed as [newestFirst] has them.
List<GraphRow> layoutLanes(List<String> order, Parents parents) {
  final lanes = <String?>[]; // what each lane goes on to
  final rows = <GraphRow>[];
  int free() {
    final i = lanes.indexOf(null);
    if (i >= 0) return i;
    lanes.add(null);
    return lanes.length - 1;
  }

  for (final id in order) {
    final above = [for (var i = 0; i < lanes.length; i++) if (lanes[i] == id) i];
    final lane = above.isEmpty ? free() : above.first;
    final through = [for (var i = 0; i < lanes.length; i++) if (lanes[i] != null && lanes[i] != id) i];
    for (final i in above) {
      lanes[i] = null;
    }
    final below = <int>[];
    for (final p in parents[id] ?? const <String>[]) {
      // (the first parent carries straight on in this lane, even if another goes to it too: they join where it is, so a line of
      // work keeps its place; a merged line comes in from the lane that already goes to it)
      var at = below.isEmpty ? lane : lanes.indexOf(p);
      if (at < 0) at = free();
      lanes[at] = p;
      below.add(at);
    }
    rows.add(GraphRow(id, lane, above, through, below));
  }
  return rows;
}
