import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Parts of the app that are plain logic: no Flutter widgets, and no packages but those named here. This is what making packages of them
/// would have had the compiler check (docs/decisions/0018-directories-with-an-allow-list-not-packages.md). A listed file imports only
/// listed files, so the list is all that these parts reach.
const _pure = {
  // all of lib/core
  'lib/core/app_version.dart',
  'lib/core/argon2_native_io.dart',
  'lib/core/argon2_native_web.dart',
  'lib/core/card_stats.dart',
  'lib/core/cloze.dart',
  'lib/core/content_text.dart',
  'lib/core/data_plot_blocks.dart',
  'lib/core/deck_keys.dart',
  'lib/core/field_merge.dart',
  'lib/core/fsrs.dart',
  'lib/core/hlc.dart',
  'lib/core/lock_crypto.dart',
  'lib/core/native_crypto.dart',
  'lib/core/new_id.dart',
  'lib/core/page_moves.dart',
  'lib/core/pbkdf2_native_io.dart',
  'lib/core/pbkdf2_native_web.dart',
  'lib/core/profile_keys.dart',
  'lib/core/quote_keys.dart',
  'lib/core/setting_policy.dart',
  'lib/core/setting_registry.dart',
  'lib/core/spaced_repetition.dart',
  'lib/core/text_source.dart',
  // lib/algebra without what shows or words things for the screen (math_hint, data_plot, mistake_card, text_equation)
  'lib/algebra/calculator.dart',
  'lib/algebra/calculus.dart',
  'lib/algebra/checker.dart',
  'lib/algebra/checker_logic.dart',
  'lib/algebra/checker_matrix.dart',
  'lib/algebra/checker_relations.dart',
  'lib/algebra/checker_units.dart',
  'lib/algebra/chemistry.dart',
  'lib/algebra/equation_solver.dart',
  'lib/algebra/expr.dart',
  'lib/algebra/fit.dart',
  'lib/algebra/latex_parser.dart',
  'lib/algebra/logic.dart',
  'lib/algebra/matrix.dart',
  'lib/algebra/plot.dart',
  'lib/algebra/plot_style.dart',
  'lib/algebra/statistics.dart',
  'lib/algebra/truth_table.dart',
  'lib/algebra/uncertain.dart',
  'lib/algebra/units.dart',
  // all of lib/diagram
  'lib/diagram/advanced.dart',
  'lib/diagram/automaton.dart',
  'lib/diagram/automaton_layout.dart',
  'lib/diagram/diagram.dart',
  'lib/diagram/diagram_layout.dart',
  'lib/diagram/diagram_source.dart',
  'lib/diagram/graph.dart',
  'lib/diagram/graph_layout.dart',
  'lib/diagram/ink_diagram.dart',
  'lib/diagram/node_link.dart',
  'lib/diagram/place_layout.dart',
  'lib/diagram/tree.dart',
  'lib/diagram/tree_layout.dart',
  // what the above reach: the geometry of ink and the model of a drawing
  'lib/ink/ink_clusters.dart',
  'lib/ink/ink_grouping.dart',
  'lib/models/brush.dart',
  'lib/models/brush_build.dart',
  'lib/models/brush_desc.dart',
  'lib/models/brush_effects.dart',
  'lib/models/brush_ids.dart',
  'lib/models/canvas_models.dart',
  'lib/models/outline.dart',
  'lib/models/rich_text.dart',
  'lib/models/stroke_bounds.dart',
};

/// The directories whose every file must be listed, so that a new one is covered.
const _whole = ['lib/core', 'lib/diagram'];

/// What a listed file may import from outside lib/ (and every `dart:` library, `dart:ui` for its points and colours).
const _packages = [
  'package:notation_content/',
  'package:flutter/foundation.dart', // (no widgets in it)
  'package:crypto/',
  'package:cryptography/',
  'package:cryptography_flutter/',
  'package:sodium/',
  'package:ffi/',
];

/// The imports that are let through all the same, each with its reason. This list may only get shorter.
const _exceptions = {
  'lib/algebra/chemistry.dart -> lib/l10n/language.dart': 'what is wrong with an equation is told in the language of the person',
  'lib/models/brush.dart -> package:flutter/material.dart': 'a brush has the icon and the colour type its button shows',
  'lib/models/brush.dart -> package:material_symbols_icons/symbols.dart': 'the icons of the brushes',
  'lib/models/brush_build.dart -> package:material_symbols_icons/symbols.dart': 'the icons of the brushes the person makes',
};

void main() {
  test('the plain parts of lib/ import no widgets and only the listed packages', () {
    final bad = <String>[], used = <String>{};
    for (final file in _pure) {
      // (both sides of a conditional import count)
      for (final m in RegExp(r'^\s*(?:import|export)\s+([^;]*);', multiLine: true).allMatches(File(file).readAsStringSync())) {
        for (final u in RegExp('''['"]([^'"]+)['"]''').allMatches(m.group(1)!)) {
          final uri = u.group(1)!;
          if (uri.startsWith('dart:')) continue;
          final String to;
          if (uri.startsWith('package:notes/')) {
            to = 'lib/${uri.substring('package:notes/'.length)}';
          } else if (uri.startsWith('package:')) {
            to = uri;
          } else {
            to = p.posix.normalize(p.posix.join(p.posix.dirname(file), uri));
          }
          if (to.startsWith('lib/') ? _pure.contains(to) : _packages.any(to.startsWith)) continue;
          final edge = '$file -> $to';
          _exceptions.containsKey(edge) ? used.add(edge) : bad.add(edge);
        }
      }
    }
    expect(bad, isEmpty, reason: 'keep these parts plain: pass in what is needed, or list the file (or, with its reason, the import)');
    expect(_exceptions.keys.toSet().difference(used), isEmpty, reason: 'these are gone: take them out of the list');
  });

  test('every file of the plain directories is listed', () {
    for (final dir in _whole) {
      final files = [for (final e in Directory(dir).listSync(recursive: true)) if (e is File && e.path.endsWith('.dart')) e.path.replaceAll(r'\', '/')];
      expect(files.toSet().difference(_pure), isEmpty, reason: 'add them to the list in this test');
    }
  });
}
