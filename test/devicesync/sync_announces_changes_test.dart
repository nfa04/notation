import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/repo_changes.dart';

import '../support/temp_dir.dart';
import 'harness.dart';

/// What the sync writes straight into the library reaches the lists on screen: it is announced on the repository hub.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Device x, b;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('syncannounce_');
    x = await Device.create('Laptop', root);
    b = await Device.create('Tablet', root);
  });
  tearDown(() async {
    for (final d in [x, b]) {
      await d.db.close();
    }
    await deleteTree(root);
  });

  test('taking a note over announces it', () async {
    final id = await x.note('Shared', 'text');
    final info = (await x.library.noteInfo(id))!;
    final seen = <RepoChange>[];
    final sub = RepoChanges.shared.stream.listen(seen.add);
    await b.library.applyNote(x.identity.id, info, await x.library.noteBytes(id), data: true, meta: true);
    await sub.cancel();
    expect(seen.where((c) => c.kind == RepoKind.note && c.ids.contains(id)), isNotEmpty);
  });
}
