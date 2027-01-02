// Which directory under lib/ imports which. Read by test/layer_imports_test.dart (the allow list in test/layer_edges.txt)
// and written by tool/layer_edges.dart. Plain Dart: no Flutter.
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

/// The checked-in edges that are allowed.
const baselinePath = 'test/layer_edges.txt';

/// The name of the files that lie directly in lib/.
const rootGroup = '(lib)';

final _directive = RegExp(r'^\s*(?:import|export|part(?!\s+of\b))\s+([^;]*);', multiLine: true);
final _quoted = RegExp('''['"]([^'"]+)['"]''');

/// The directory of lib/ that [path] (relative to lib/) is in: the first part of it only.
String groupOf(String path) => path.contains('/') ? path.substring(0, path.indexOf('/')) : rootGroup;

/// Every edge between two directories of lib/ as `a -> b`, with the imports that make it (`file -> file`).
/// Imports, exports, parts and both sides of conditional imports count; other packages do not.
Map<String, List<String>> layerEdges([String root = '.']) {
  final edges = <String, List<String>>{};
  final lib = p.join(root, 'lib');
  for (final e in Directory(lib).listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    final file = p.relative(e.path, from: lib).replaceAll(r'\', '/');
    for (final m in _directive.allMatches(e.readAsStringSync())) {
      for (final u in _quoted.allMatches(m.group(1)!)) {
        final uri = u.group(1)!;
        final String to;
        if (uri.startsWith('package:notes/')) {
          to = uri.substring('package:notes/'.length);
        } else if (uri.contains(':') || !uri.endsWith('.dart')) {
          continue;
        } else {
          to = p.posix.normalize(p.posix.join(p.posix.dirname(file), uri));
        }
        // (a line of code kept in a string, as in a template, leads to no file)
        if (to.startsWith('../') || !File(p.join(lib, to)).existsSync()) continue;
        final a = groupOf(file), b = groupOf(to);
        if (a != b) (edges['$a -> $b'] ??= []).add('$file -> $to');
      }
    }
  }
  for (final files in edges.values) {
    files.sort();
  }
  return edges;
}

/// How many directories the largest import cycle of [edges] holds (the largest strongly connected component).
int largestCycle(Iterable<String> edges) {
  final graph = <String, List<String>>{};
  for (final edge in edges) {
    final [a, b] = edge.split(' -> ');
    (graph[a] ??= []).add(b);
    graph[b] ??= [];
  }
  final index = <String, int>{}, low = <String, int>{};
  final stack = <String>[];
  final on = <String>{};
  var largest = 0;
  void visit(String x) {
    index[x] = low[x] = index.length;
    stack.add(x);
    on.add(x);
    for (final y in graph[x]!) {
      if (!index.containsKey(y)) {
        visit(y);
        low[x] = math.min(low[x]!, low[y]!);
      } else if (on.contains(y)) {
        low[x] = math.min(low[x]!, index[y]!);
      }
    }
    if (low[x] != index[x]) return;
    var size = 0;
    String y;
    do {
      y = stack.removeLast();
      on.remove(y);
      size++;
    } while (y != x);
    largest = math.max(largest, size);
  }

  for (final x in graph.keys) {
    if (!index.containsKey(x)) visit(x);
  }
  return largest;
}

/// What test/layer_edges.txt says.
({int cycle, Set<String> edges}) readBaseline([String root = '.']) {
  var cycle = 0;
  final edges = <String>{};
  for (final line in File(p.join(root, baselinePath)).readAsLinesSync()) {
    final text = line.trim();
    if (text.startsWith('largest cycle:')) {
      cycle = int.parse(text.substring('largest cycle:'.length).trim());
    } else if (text.isNotEmpty && !text.startsWith('#')) {
      edges.add(text);
    }
  }
  return (cycle: cycle, edges: edges);
}

/// The text of test/layer_edges.txt.
String baselineText(int cycle, Set<String> edges) => [
      '# Which directory of lib/ may import which: today\'s edges, checked by test/layer_imports_test.dart. The list may only get shorter.',
      '# Written by `dart run tool/layer_edges.dart`; "$rootGroup" is the files directly in lib/.',
      'largest cycle: $cycle',
      ...(edges.toList()..sort()),
      '',
    ].join('\n');
