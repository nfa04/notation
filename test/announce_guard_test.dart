import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What changed in the library is told by the write itself (`db.write` and `db.writeRow`, see lib/data/repo_write.dart): after the
/// commit, and not at all after a rollback. These are the places that tell it by hand instead, with how often each does: changes of
/// several steps that are not one transaction, news of writes made elsewhere, and a few that cannot use the wrapper yet. A new write
/// uses the wrapper; this list only gets shorter.
const _byHand = {
  'lib/data/audio_repository.dart': 1, // (to be moved: announces after its own writes)
  'lib/data/card_repository.dart': 1,
  'lib/data/lock_repository.dart': 2,
  'lib/data/locked_graphs.dart': 1,
  'lib/data/note_repository.dart': 2,
  'lib/data/synced_collection.dart': 1,
  'lib/devicesync/sync_library.dart': 5,
  'lib/export/library_backup.dart': 1,
  'lib/screens/main_shell.dart': 1,
};

final _telling = RegExp(r'RepoChanges(\.shared|\(\))?\s*\.\s*announce(All)?\b|\.tellWritten\(');

void main() {
  test('no new place tells by hand what changed', () {
    final found = <String, int>{};
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final path = f.path.replaceAll(r'\', '/');
      if (path == 'lib/data/repo_write.dart' || path == 'lib/data/repo_changes.dart') continue;
      final count = f.readAsLinesSync().where((l) => !l.trimLeft().startsWith('//') && _telling.hasMatch(l)).length;
      if (count > 0) found[path] = count;
    }
    expect(found, _byHand, reason: 'use db.write or db.writeRow; when a place was moved to them, take it off the list');
  });
}
