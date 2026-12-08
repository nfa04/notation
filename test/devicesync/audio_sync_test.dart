import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/audio/sound_marks.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/devicesync/sync_library.dart';

import '../cloudsync/memory_cloud_folder.dart';
import '../support/temp_dir.dart';
import 'harness.dart';

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late SyncSecret secret;
  late String room;
  late Device a, b;

  Future<void> closeDevices() async {
    await a.db.close();
    await b.db.close();
    await deleteTree(root);
  }

  Future<void> setUpDevices({bool audioOnB = true}) async {
    root = await Directory.systemTemp.createTemp('audiosync_');
    secret = SyncSecret.create(Random(7));
    room = (await secret.roomKeys()).room;
    a = (await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa')).withAudio();
    b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa');
    if (audioOnB) b.withAudio();
    for (final d in [a, b]) {
      for (final other in [a, b]) {
        await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
      }
    }
  }

  setUp(setUpDevices);
  tearDown(closeDevices);

  Future<void> meet() async {
    final (c1, c2) = await pipe();
    final r = await Future.wait([a.session(c1, secret, room).run(), b.session(c2, secret, room).run()]);
    expect(r[0].ok && r[1].ok, isTrue, reason: '${r[0].problem} ${r[1].problem}');
  }

  // more than two pieces of the line (256 KB each), never a real WAV: the sync does not read it
  Uint8List sound(int seed, [int length = 600 * 1024]) => Uint8List.fromList([for (var i = 0; i < length; i++) (i * 31 + seed) & 255]);

  Future<void> story(Future<void> Function() sync) async {
    final n1 = await a.note('Lecture', 'text'), n2 = await a.note('Other', 'x');
    await sync();
    expect(await b.repo.loadNote(n1), isNotNull);

    final bytes = sound(1);
    final rec = await a.audio!.add(n1, bytes, title: 'Monday', duration: const Duration(minutes: 3));
    await a.audio!.saveMarks(n1, rec.id, const [SoundMark('s1', 0, 1000), SoundMark('s2', 0, 9000), SoundMark('t1', 1, 40000)]);
    await a.audio!.add(n2, sound(2, 1000), title: 'Short', duration: const Duration(seconds: 1));
    await sync();
    await sync();

    // the recording is the same on the other device: id, title, length, bytes; and the marks work as a timeline
    final onB = (await b.audio!.list(n1)).single;
    expect((onB.id, onB.title, onB.duration, onB.bytes, onB.createdAt.millisecondsSinceEpoch), (rec.id, 'Monday', const Duration(minutes: 3), bytes.length, rec.createdAt.millisecondsSinceEpoch));
    expect(await b.audio!.bytesOf(onB), bytes);
    final marks = await b.audio!.marksOf(n1);
    expect(marks.keys.toSet(), {'s1', 's2', 't1'});
    final line = SoundTimeline(rec.id, marks);
    expect(line.idsAt(const Duration(seconds: 1)), {'s1'});
    expect(line.idsAt(const Duration(seconds: 40)), {'t1'});
    expect(line.startFor('s2'), const Duration(seconds: 7));
    expect(await b.audio!.counts(), {n1: 1, n2: 1});
    expect((await a.library.manifest()).audio, (await b.library.manifest()).audio);
    expect((await a.library.manifest()).audio, hasLength(2));
    expect(await Directory('${b.dir.path}/audio').list(recursive: true).where((e) => e.path.endsWith('.part')).isEmpty, isTrue);

    // a recording made on the tablet comes to the laptop, with its mark
    final rec2 = await b.audio!.add(n1, sound(3, 5000), title: 'Tuesday', duration: const Duration(seconds: 5));
    await b.audio!.saveMarks(n1, rec2.id, const [SoundMark('s3', 0, 2000)]);
    await sync();
    await sync();
    expect((await a.audio!.list(n1)).map((r) => r.id).toSet(), {rec.id, rec2.id});
    expect((await a.audio!.marksOf(n1))['s3']!.audioId, rec2.id);
    expect((await a.library.manifest()).audio, (await b.library.manifest()).audio);

    // removed on the tablet: gone on the laptop, file too, and nothing brings it back
    await b.audio!.remove(onB);
    expect(await b.db.query('sync_tombstones', where: "kind = 'audio'"), hasLength(1));
    // (the laptop changes the note meanwhile, so that its note file - which holds the sound - goes to the tablet)
    await a.edit(n1, 'edited on the laptop');
    await sync();
    await sync();
    for (final d in [a, b]) {
      expect((await d.audio!.list(n1)).map((r) => r.id).toList(), [rec2.id], reason: d.name);
      expect((await d.audio!.marksOf(n1)).keys.toList(), ['s3'], reason: d.name);
    }
    expect(await File('${a.dir.path}/audio/$n1/${rec.id}.wav').exists(), isFalse);
    expect((await a.library.manifest()).audio, (await b.library.manifest()).audio);
  }

  test('recordings and marks go between two devices that meet: made on both, then one removed', () async {
    await story(meet);
  });

  for (final encrypted in [true, false]) {
    test('recordings and marks go through a cloud folder (${encrypted ? 'sealed' : 'plain'})', () async {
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

  test('a device without recordings in its manifest (an older one) is sent none, and the rest still syncs', () async {
    expect(SyncManifest.fromJson(const {}).audio, isNull);
    final n = await a.note('Lecture', 'text');
    await a.audio!.add(n, sound(4, 2000), title: 'x', duration: const Duration(seconds: 1));
    final theirs = await a.library.manifest();
    expect(theirs.audio, hasLength(1));
    expect(SyncManifest.fromJson(theirs.toJson()).audio, theirs.audio);
    final old = SyncManifest.fromJson({...theirs.toJson()}..remove('audio'));
    expect(old.audio, isNull);
    expect((await b.library.plan(a.identity.id, b.identity.id, old)).audioNotes, isEmpty);
    // (a device that keeps no sound says nothing of it; the other side sends it no sound message, and the notes arrive)
    await closeDevices();
    await setUpDevices(audioOnB: false);
    final m = await a.note('Plain', 'hello');
    await a.audio!.add(m, sound(5, 2000), title: 'x', duration: const Duration(seconds: 1));
    expect((await b.library.manifest()).audio, isNull);
    await meet();
    await meet();
    expect(await b.text(m), 'hello');
    expect(await a.audio!.list(m), hasLength(1));
  });

  test('a locked note leaves its recordings out; pieces that are not what they say are not taken', () async {
    final n = await a.note('Secret', 'x');
    await a.audio!.add(n, sound(6, 2000), title: 'x', duration: const Duration(seconds: 1));
    expect((await a.library.manifest()).audio, hasLength(1));
    await a.db.update('notes', {'lock_mode': 1}, where: 'id = ?', whereArgs: [n]);
    expect((await a.library.manifest()).audio, isEmpty);
    expect(await a.library.audio.meta(n), isNull);

    final m = await b.note('Open', 'y');
    final intake = b.library.audio.intake();
    final data = sound(7, 3000);
    // (the hash is of other bytes)
    final need = await intake.meta(m, {
      'rec': [
        {'id': 'r1', 't': 'x', 'd': 1000, 'b': data.length, 'c': 5, 'sha': '0' * 64},
        {'id': '../bad', 't': 'x', 'd': 1000, 'b': 10, 'c': 5, 'sha': '0' * 64},
        'rubbish',
      ],
      'marks': [
        ['r1', 'e1', 0, 100],
        ['r1', 'e1', 0, 50], // the earlier moment is kept
        ['zz', 'e2', 0, 100], // a recording nobody knows
        ['r1', '', 0, 1],
        ['r1', 'e3', -1, 1],
      ],
    });
    expect(need, ['r1']);
    expect(await intake.piece(m, 'r1', data, last: true), isFalse);
    expect(await b.audio!.list(m), isEmpty);
    await intake.close();
    expect((await b.audio!.marksOf(m)), isEmpty, reason: 'marks only count with their recording');
    final rows = await b.db.query('audio_marks', where: 'note_id = ?', whereArgs: [m]);
    expect(rows.map((r) => (r['element_id'], r['offset_ms'])).toList(), [('e1', 50)]);
    expect(await b.library.audio.applyDeletions({'nonsense': 1, '../x/y': 2}), 0);
  });
}
