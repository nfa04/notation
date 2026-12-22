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
