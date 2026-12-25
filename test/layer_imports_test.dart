import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// What each of the lower layers of `lib/` must not import (see docs/architecture.md, "The layers").
const _above = {
  'core': {'ai', 'automations', 'cloudsync', 'data', 'devicesync', 'export', 'lock', 'mcp', 'nativeshare', 'review', 'screens', 'transcript', 'widgets'},
  'data': {'ai', 'automations', 'cloudsync', 'devicesync', 'export', 'lock', 'mcp', 'nativeshare', 'review', 'screens', 'transcript', 'widgets'},
  'export': {'screens'},
  'widgets': {'screens'},
  'editor': {'screens'},
  'margin': {'screens'},
};

/// The imports that go against it still. This list may only get shorter: when one is gone, its line is taken out; none is added.
const _still = {
  'data/audio_repository.dart -> transcript/recording_transcript.dart',
  'data/audio_repository.dart -> transcript/said_around.dart',
  'data/audio_repository.dart -> transcript/spoken.dart',
  'data/card_repository.dart -> ai/flashcards.dart',
  'data/card_repository.dart -> review/study_plan.dart',
  'data/hidden_text.dart -> lock/lock_crypto.dart',
  'data/learning_repository.dart -> review/mastery_repository.dart',
  'data/locked_study.dart -> devicesync/card_sync.dart',
  'data/locked_study.dart -> devicesync/learning_sync.dart',
  'data/note_file_service.dart -> cloudsync/cloud_folder.dart',
  'data/note_file_service.dart -> export/backup_zip.dart',
  'data/note_file_service.dart -> transcript/recording_transcript.dart',
  'data/note_repository.dart -> review/mastery_repository.dart',
  'widgets/note_properties_strip.dart -> screens/note_picker_dialog.dart',
};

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
}
