import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/devicesync/sync_library.dart';
import 'package:notes/review/mastery_repository.dart';

import '../cloudsync/memory_cloud_folder.dart';
import '../support/temp_dir.dart';
import 'harness.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late SyncSecret secret;
  late String room;
  late Device a, b;
  final t0 = DateTime(2026, 12, 1, 9);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('masterysync_');
    secret = SyncSecret.create(Random(7));
    room = (await secret.roomKeys()).room;
    a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa');
    for (final d in [a, b]) {
      for (final other in [a, b]) {
        await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
      }
    }
  });
  tearDown(() async {
    await a.db.close();
    await b.db.close();
    await deleteTree(root);
  });

  Future<void> meet() async {
    final (c1, c2) = await pipe();
    final r = await Future.wait([a.session(c1, secret, room).run(), b.session(c2, secret, room).run()]);
    expect(r[0].ok && r[1].ok, isTrue, reason: '${r[0].problem} ${r[1].problem}');
  }

  Future<Set<String>> ids(Device d) async => {for (final e in await MasteryRepository(d.db).all()) e.id};

  /// What two devices do with the evidence, whichever way they meet.
  Future<void> story(Future<void> Function() sync) async {
    final ma = MasteryRepository(a.db), mb = MasteryRepository(b.db);
    final n1 = await a.note('One', 'text'), n2 = await a.note('Two', 'text');
    await sync();
    expect(await b.repo.loadNote(n1), isNotNull);

    final e1 = MasteryEntry.now(n1, 0.9, page: 2, at: t0), e2 = MasteryEntry.now(n1, 0.2, at: t0.add(const Duration(minutes: 1)), kind: MasteryEntry.mock, ref: 'exam1');
    await ma.addAll([e1, e2]);
    await mb.add(MasteryEntry.now(n2, 1, page: 0, at: t0));
    await sync();
    await sync();
    expect(await ids(a), await ids(b));
    expect(await ids(a), hasLength(3));
    final back = (await mb.inNotes({n1})).firstWhere((e) => e.id == e2.id);
    expect((back.page, back.score, back.kind, back.ref, back.at), (null, 0.2, 'mock', 'exam1', e2.at));
    expect((await a.library.manifest()).mastery, (await b.library.manifest()).mastery);

    // more rows on both while apart: the union, and nothing twice
    await ma.add(MasteryEntry.now(n1, 0.5, page: 2, at: t0.add(const Duration(days: 1))));
    await mb.add(MasteryEntry.now(n1, 0.7, page: 3, at: t0.add(const Duration(days: 2))));
    await sync();
    await sync();
    expect(await ids(a), await ids(b));
    expect(await ids(a), hasLength(5));

    // the note is deleted on the tablet: its rows go there, and are not brought back by the laptop
    await b.repo.deleteNote(n1);
    expect((await mb.inNotes({n1})), isEmpty);
    expect((await b.db.query('sync_tombstones', where: "kind = 'note' AND id = ?", whereArgs: [n1])), hasLength(1));
    await sync();
    await sync();
    expect(await ma.inNotes({n1}), isEmpty);
    expect(await mb.inNotes({n1}), isEmpty);
    expect(await ids(a), await ids(b));
    expect(await ids(a), hasLength(1));
    expect((await a.library.manifest()).mastery, (await b.library.manifest()).mastery);
  }

  test('evidence goes between two devices that meet: added on both, then its note deleted', () async {
    await story(meet);
  });

  for (final encrypted in [true, false]) {
    test('evidence goes through a cloud folder (${encrypted ? 'sealed' : 'plain'})', () async {
      final cloud = MemoryCloudFolder();
      Future<void> run(Device d) async {
        final r = await FolderSync(
          folder: cloud,
          library: d.library,
          book: d.book,
          settings: d.settings,
          deviceId: d.identity.id,
          deviceName: d.name,
          key: secret.cloudKey,
          encrypted: encrypted,
        ).run();
        expect(r.problems, isEmpty);
      }

      await story(() async {
        await run(a);
        await run(b);
        await run(a);
        await run(b);
      });
    });
  }

  test('a device that does not sync evidence is sent none, and its manifest says so', () async {
    expect(SyncManifest.fromJson(const {}).mastery, isNull, reason: 'an older device says nothing of evidence');
    final plan = await a.library.plan('x', a.identity.id, SyncManifest.fromJson(const {}));
    expect(plan.masteryNotes, isEmpty);
    final n = await b.note('One', 'x');
    await MasteryRepository(b.db).add(MasteryEntry.now(n, 1, page: 1));
    final theirs = await b.library.manifest();
    expect(theirs.mastery, hasLength(1));
    expect(SyncManifest.fromJson(theirs.toJson()).mastery, theirs.mastery);
    expect(SyncManifest.fromJson({...theirs.toJson()}..remove('mastery')).mastery, isNull);
    expect((await a.library.plan(b.identity.id, a.identity.id, theirs)).masteryNotes, [n]);
    // an empty device still says it syncs them
    expect((await a.library.manifest()).mastery, isEmpty);
    expect(SyncManifest.fromJson((await a.library.manifest()).toJson()).mastery, isNotNull);
  });

  test('rows for a note deleted here are not asked for, and not taken in; rows that are not of the shape are left out', () async {
    final n = await b.note('One', 'x');
    await MasteryRepository(b.db).add(MasteryEntry.now(n, 1, page: 1));
    final theirs = await b.library.manifest();
    await a.repo.deleteNote(n);
    expect((await a.library.plan(b.identity.id, a.identity.id, theirs)).masteryNotes, isEmpty);
    expect(await a.library.mastery.applyRows(n, await b.library.mastery.rows(n)), 0);

    final m = await a.note('Two', 'x');
    final good = ['id1', 3, 1000, 0.5, 'quiz', null];
    final taken = await a.library.mastery.applyRows(m, [
      good,
      ['id2', -1, 1000, 0.5, 'quiz', null], // page below 0
      ['id3', 1, 1000, 0.5, 'other', null], // kind
      ['id4', 1, 'x', 0.5, 'quiz', null], // time
      ['id5', 1, 1000, double.nan, 'quiz', null], // score
      ['id6', 1, 1000, 7, 'mock', 'r'], // score clamped
      'rubbish',
      ['id1', 4, 2000, 0.1, 'quiz', null], // same id: left as it is
    ]);
    expect(taken, 2);
    final rows = await MasteryRepository(a.db).inNotes({m});
    expect(rows.map((e) => e.id).toSet(), {'id1', 'id6'});
    expect(rows.firstWhere((e) => e.id == 'id1').page, 3);
    expect(rows.firstWhere((e) => e.id == 'id6').score, 1);
  });
}
