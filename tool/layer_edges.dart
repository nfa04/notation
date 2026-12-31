// Writes test/layer_edges.txt, the allow list of imports between the directories of lib/ (see tool/import_graph.dart).
//
//   dart run tool/layer_edges.dart                        take out the edges that are gone; adds nothing
//   dart run tool/layer_edges.dart --allow-new-edges      also add new edges (say why in the commit)
//   dart run tool/layer_edges.dart --allow-bigger-cycle   with it, when the new edges make the largest cycle grow
import 'dart:io';

import 'import_graph.dart';

void main(List<String> args) {
  final unknown = args.where((a) => a != '--allow-new-edges' && a != '--allow-bigger-cycle');
  if (unknown.isNotEmpty) {
    stderr.writeln('unknown argument: ${unknown.join(' ')}');
    exit(64);
  }
  final found = layerEdges();
  // (the first run has no list yet, and writes what there is)
  final first = !File(baselinePath).existsSync();
  final old = first ? (cycle: largestCycle(found.keys), edges: found.keys.toSet()) : readBaseline();
  final added = found.keys.toSet().difference(old.edges).toList()..sort();
  final gone = old.edges.difference(found.keys.toSet());

  var edges = found.keys.toSet();
  var refused = false;
  if (added.isNotEmpty && !args.contains('--allow-new-edges')) {
    stderr.writeln('Not added (new edges; move what is shared to a lower directory, or pass --allow-new-edges):');
    for (final edge in added) {
      stderr.writeln('  $edge   (${found[edge]!.first})');
    }
    edges = edges.intersection(old.edges);
    refused = true;
  }
  var cycle = largestCycle(edges);
  if (cycle > old.cycle && !args.contains('--allow-bigger-cycle')) {
    stderr.writeln('Nothing written: the largest cycle would grow from ${old.cycle} to $cycle directories (--allow-bigger-cycle).');
    exit(1);
  }
  File(baselinePath).writeAsStringSync(baselineText(cycle, edges));
  stdout.writeln('${edges.length} edges, ${gone.length} removed, ${refused ? 0 : added.length} added; largest cycle: $cycle directories.');
  if (refused) exit(1);
}
