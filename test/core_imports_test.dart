import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// The note content (the model, the files, the live-session host) has to stay free of the editor and of the app's services, so that it
/// can run in a program that has no Flutter widgets (a server). This test follows the imports from the files that make up that core
/// and fails when one of them reaches the editor, the screens, the widgets, the spelling, the languages or Flutter's widget library.
///
/// `dart:ui`, `flutter/foundation` and `flutter/services` are still allowed (they are put behind small interfaces in a later step).
const _entries = [
  'lib/collab/replica.dart',
  'lib/collab/text_crdt.dart',
  'lib/collab/host_desk.dart',
  'lib/collab/note_holder.dart',
  'lib/collab/pdf_transfer.dart',
  'lib/data/note_file.dart',
];

/// What the core must not reach (files and directories under `lib/`).
const _forbiddenPaths = [
  'lib/markdown/live_markdown.dart',
  'lib/spelling/',
  'lib/l10n/',
  'lib/screens/',
  'lib/widgets/',
  'lib/editor/',
  'lib/block_editor/',
];

/// Packages (and libraries of Flutter) the core must not import.
const _forbiddenImports = [
  'package:flutter/material.dart',
  'package:flutter/widgets.dart',
  'package:flutter/cupertino.dart',
  'package:material_symbols_icons/',
];

/// The files the imports of [file] lead to, by their path under `lib/`, and the imports that are not files of the app.
({List<String> files, List<String> others}) _importsOf(String file, String source) {
  final files = <String>[], others = <String>[];
  // (a conditional import names every branch: all of them count)
  for (final m in RegExp(r'^\s*(?:import|export|part)\s+([^;]*);', multiLine: true).allMatches(source)) {
    for (final u in RegExp('''['"]([^'"]+)['"]''').allMatches(m.group(1)!)) {
      final uri = u.group(1)!;
      if (uri.startsWith('dart:')) continue;
      if (uri.startsWith('package:notes/')) {
        files.add('lib/${uri.substring('package:notes/'.length)}');
      } else if (uri.startsWith('package:')) {
        others.add(uri);
      } else {
        files.add(p.posix.normalize(p.posix.join(p.posix.dirname(file), uri)));
      }
    }
  }
  return (files: files, others: others);
}

void main() {
  test('the note content does not reach the editor, the screens or the widget library', () {
    final seen = <String, int>{};
    final reachedBy = <String, String>{};
    final problems = <String>[];
    final todo = [..._entries];
    for (final e in _entries) {
      reachedBy[e] = '(entry)';
    }
    while (todo.isNotEmpty) {
      final file = todo.removeLast();
      if (seen.containsKey(file)) continue;
      final f = File(file);
      if (!f.existsSync()) {
        problems.add('$file does not exist (imported by ${reachedBy[file]})');
        continue;
      }
      final source = f.readAsStringSync();
      seen[file] = '\n'.allMatches(source).length;
      if (_forbiddenPaths.any(file.startsWith)) problems.add('$file is reached (by ${reachedBy[file]})');
      final imports = _importsOf(file, source);
      for (final o in imports.others) {
        if (_forbiddenImports.any(o.startsWith)) problems.add('$file imports $o');
      }
      for (final next in imports.files) {
        reachedBy.putIfAbsent(next, () => file);
        if (!seen.containsKey(next)) todo.add(next);
      }
    }
    // ignore: avoid_print
    print('note content closure: ${seen.length} files, ${seen.values.fold(0, (a, b) => a + b)} lines');
    expect(problems, isEmpty, reason: problems.join('\n'));
    expect(seen.length, greaterThan(40), reason: 'the walk found too few files: the import reading is broken');
  });
}
