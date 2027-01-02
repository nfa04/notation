import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// The note content (the model, the files, the live-session host) has to stay free of the editor and of the app's services, so that it
/// can run in a program that has no Flutter widgets (a server). This test follows the imports from the files that make up that core
/// and fails when one of them reaches the editor, the screens, the widgets, the spelling, the languages or Flutter's widget library.
///
/// The data model itself lives in `packages/notation_content` (the files under `lib/` that are in it only export it); that package has no
/// Flutter at all, see the second test.
///
/// The whole live-session engine (the host's door, the guests' link, the merging, the sealing) is in that package too: only the links
/// themselves (WebRTC, the signalling server) and what the screens show of a session stay in the app.
const _entries = [
  'packages/notation_content/lib/collab/replica.dart',
  'packages/notation_content/lib/collab/text_crdt.dart',
  'packages/notation_content/lib/collab/host_desk.dart',
  'packages/notation_content/lib/collab/session.dart',
  'packages/notation_content/lib/collab/session_hub.dart',
  'packages/notation_content/lib/collab/session_peer.dart',
  'packages/notation_content/lib/collab/session_roster.dart',
  'packages/notation_content/lib/collab/roster.dart',
  'packages/notation_content/lib/collab/session_keys.dart',
  'packages/notation_content/lib/collab/session_types.dart',
  'packages/notation_content/lib/collab/transport.dart',
  'packages/notation_content/lib/collab/guest_link.dart',
  'packages/notation_content/lib/collab/note_holder.dart',
  'packages/notation_content/lib/collab/pdf_transfer.dart',
  'packages/notation_content/lib/collab/text_collector.dart',
  'packages/notation_content/lib/collab/wet_ink.dart',
  'packages/notation_content/lib/collab/wet_ink_lanes.dart',
  'packages/notation_content/lib/collab/secure_box.dart',
  'packages/notation_content/lib/collab/compression.dart',
  'packages/notation_content/lib/collab/warm_links.dart',
  'packages/notation_content/lib/collab/invite.dart',
  'packages/notation_content/lib/data/file_digest.dart',
  'packages/notation_content/lib/data/note_file.dart',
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
      } else if (uri.startsWith('package:notation_content/')) {
        files.add('packages/notation_content/lib/${uri.substring('package:notation_content/'.length)}');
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

  test('the content package imports neither Flutter nor dart:ui (only the shim for the real types does)', () {
    final problems = <String>[];
    var count = 0;
    for (final e in Directory('packages/notation_content/lib').listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      count++;
      final source = e.readAsStringSync();
      final slashPath = e.path.replaceAll(r'\', '/');
      final isShim = slashPath.endsWith('lib/src/ui_types_flutter.dart') || slashPath.endsWith('lib/src/notifier_flutter.dart');
      for (final m in RegExp(r'^\s*(?:import|export|part)\s+([^;]*);', multiLine: true).allMatches(source)) {
        for (final u in RegExp('''['"]([^'"]+)['"]''').allMatches(m.group(1)!)) {
          final uri = u.group(1)!;
          if ((uri.startsWith('package:flutter') && !isShim) || uri.startsWith('package:notes/') || uri.startsWith('package:flutter_') || (uri == 'dart:ui' && !isShim)) {
            problems.add('${e.path} imports $uri');
          }
          if (!uri.startsWith('dart:') && !uri.startsWith('package:') && uri.contains('../../')) {
            // (a relative path that leaves the package)
            final target = p.posix.normalize(p.posix.join(p.posix.dirname(e.path.replaceAll(r'\', '/')), uri));
            if (!target.startsWith('packages/notation_content/')) problems.add('${e.path} reaches out of the package with $uri');
          }
        }
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
    expect(count, greaterThan(60));
    // the pubspec has no Flutter either
    final pubspec = File('packages/notation_content/pubspec.yaml').readAsStringSync();
    expect(pubspec.contains('flutter'), isFalse);
  });
}
