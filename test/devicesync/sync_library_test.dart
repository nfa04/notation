import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/core/hlc.dart';
import 'package:notes/devicesync/sync_library.dart';

import '../support/temp_dir.dart';
import 'harness.dart';

/// The library as the syncs see it: what it says of a note, and taking notes in when two syncs bring them at once.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Device x, b, c;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('synclib_');
    x = await Device.create('Laptop', root);
    b = await Device.create('Tablet', root);
    c = await Device.create('Phone', root);
  });
  tearDown(() async {
    for (final d in [x, b, c]) {
      await d.db.close();
    }
    await deleteTree(root);
  });

  /// [to] takes in the note [id] as [from] has it, with the version it has there.
  Future<void> give(Device from, Device to, String id) async {
    final info = (await from.library.noteInfo(id))!;
    await to.library.applyNote(from.identity.id, info, await from.library.noteBytes(id), data: true, meta: true);
  }

  test('what it says of one note is what the whole manifest says of it', () async {
    final n = await x.note('One', 'text');
    await x.note('Two', 'more');
    final whole = (await x.library.manifest()).notes.singleWhere((e) => e.id == n);
    final one = (await x.library.noteInfo(n))!;
    expect(one.toJson(), whole.toJson());
    expect(await x.library.noteInfo('no such note'), isNull);
  });

  test('two devices that changed the same note on their own, taken in at the same moment: one wins, the other is kept as a copy', () async {
    final n = await x.note('Shared', 'v1');
    await give(x, b, n);
    await give(x, c, n);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await b.edit(n, 'from the tablet');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await c.edit(n, 'from the phone');
    // the folder brings one, a direct sync the other, at once
    await Future.wait([give(b, x, n), give(c, x, n)]);
    final texts = [for (final e in await x.repo.listNotes()) await x.text(e.id)];
    expect(texts, containsAll(['from the tablet', 'from the phone']), reason: 'a version was lost: $texts');
  });

  test('a setting is told as it is, and one that does not travel is not told', () async {
    await x.settings.set('app_accent', 'teal');
    await x.settings.set('sync_server', 'wss://example');
    expect((await x.library.settingValue('app_accent'))?.value, 'teal');
    expect(await x.library.settingValue('sync_server'), isNull);
  });

  test('a >24h future-skewed agreed mark still detects a subsequent clamped local edit as changed', () async {
    final prevWall = Hlc.wall;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    Hlc.wall = () => nowMs;
    addTearDown(() => Hlc.wall = prevWall);

    final n = await x.note('Skewed', 'base');
    final skewed = Hlc.fromMs(nowMs + const Duration(hours: 48).inMilliseconds);
    await x.db.update('notes', {'updated_at': Hlc.ms(skewed), 'hlc': skewed}, where: 'id = ?', whereArgs: [n]);
    await give(x, b, n);
    // Record agreement on the >24h future-skewed version on x.
    final skewedInfo = (await b.library.noteInfo(n))!;
    expect(skewedInfo.version, skewed);
    await x.db.delete('sync_marks', where: 'peer = ? AND kind = ? AND id = ?', whereArgs: [b.identity.id, 'note', n]);
    await x.db.insert('sync_marks', {'peer': b.identity.id, 'kind': 'note', 'id': n, 'version': skewed, 'meta': skewedInfo.meta, 'base': null});

    // Local edit on x clamps OLD.hlc from +48h down to +24h under notes_hlc_tick.
    await x.edit(n, 'local edit after skew');
    final localVersion = (await x.library.noteInfo(n))!.version;
    expect(localVersion, lessThan(skewed));

    // Remote edit from b on a different version that does NOT know localVersion.
    await b.edit(n, 'remote edit');
    final remoteInfo = (await b.library.noteInfo(n))!;
    final remoteBytes = await b.library.noteBytes(n);
    final remoteWithoutLocalAnc = SyncNote(
      remoteInfo.id,
      remoteInfo.version,
      remoteInfo.created,
      remoteInfo.folderId,
      remoteInfo.favorite,
      remoteInfo.deletedAt,
      ancestors: const [],
    );
    await x.library.applyNote(b.identity.id, remoteWithoutLocalAnc, remoteBytes, data: true, meta: true);

    final texts = [for (final e in await x.repo.listNotes()) await x.text(e.id)];
    expect(texts, containsAll(['local edit after skew', 'remote edit']),
        reason: 'clamped local edit must not be silently dropped as older than skewed b.version: $texts');
  });
}
