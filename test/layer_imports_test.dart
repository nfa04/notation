import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../tool/import_graph.dart';

/// What each of the lower layers of `lib/` must not import (see docs/architecture.md, "The layers").
const _above = {
  'core': {'ai', 'app', 'automations', 'cloudsync', 'data', 'devicesync', 'export', 'lock', 'mcp', 'nativeshare', 'review', 'screens', 'transcript', 'widgets'},
  'data': {'ai', 'app', 'automations', 'cloudsync', 'devicesync', 'export', 'lock', 'mcp', 'nativeshare', 'review', 'screens', 'transcript', 'widgets'},
  'export': {'screens'},
  'widgets': {'screens'},
  'editor': {'screens'},
  'margin': {'screens'},
};

/// The imports that go against it still. This list may only get shorter: when one is gone, its line is taken out; none is added.
const _still = <String>{};

void main() {
  test('the lower layers do not import what is built on them', () {
    final found = <String>{};
    var files = 0;
    for (final layer in _above.entries) {
      for (final e in Directory('lib/${layer.key}').listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        files++;
        final file = e.path.replaceAll(r'\', '/');
        for (final m in RegExp(r'^\s*(?:import|export)\s+([^;]*);', multiLine: true).allMatches(e.readAsStringSync())) {
          for (final u in RegExp('''['"]([^'"]+)['"]''').allMatches(m.group(1)!)) {
            final uri = u.group(1)!;
            final String to;
            if (uri.startsWith('package:notes/')) {
              to = uri.substring('package:notes/'.length);
            } else if (uri.contains(':')) {
              continue;
            } else {
              to = p.posix.normalize(p.posix.join(p.posix.dirname(file), uri)).substring('lib/'.length);
            }
            if (layer.value.contains(to.split('/').first)) found.add('${file.substring('lib/'.length)} -> $to');
          }
        }
      }
    }
    expect(files, greaterThan(100), reason: 'the walk found too few files');
    expect(found.difference(_still), isEmpty, reason: 'new imports upwards: put what is shared in a lower layer (lib/core, lib/util, lib/data)');
    expect(_still.difference(found), isEmpty, reason: 'these are gone: take them out of the list');
  });

  test('no directory of lib/ imports one it did not import before', () {
    final found = layerEdges();
    final allowed = readBaseline();
    expect(found.length, greaterThan(100), reason: 'the walk found too few edges');
    final added = [for (final e in found.keys.toSet().difference(allowed.edges)) '$e (${found[e]!.join(', ')})']..sort();
    expect(added, isEmpty,
        reason: 'new edges between directories of lib/. Move what both sides need into a directory both already import (lib/models, lib/core, lib/util), '
            'or pass it in from above (a callback, an interface in the lower directory). If the edge is meant to be: dart run tool/layer_edges.dart --allow-new-edges');
    expect(allowed.edges.difference(found.keys.toSet()), isEmpty, reason: 'these edges are gone, take them out of $baselinePath: dart run tool/layer_edges.dart');
  });

  test('the largest import cycle does not grow', () {
    final cycle = largestCycle(layerEdges().keys);
    final allowed = readBaseline().cycle;
    printOnFailure('largest import cycle: $cycle directories of lib/');
    expect(cycle, lessThanOrEqualTo(allowed), reason: 'the largest import cycle grew from $allowed to $cycle directories: take the new import out again');
    expect(cycle, allowed, reason: 'the largest import cycle shrank from $allowed to $cycle directories: record it with dart run tool/layer_edges.dart');
  });
}
