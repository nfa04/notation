import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/audio/sound_marks.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/audio_repository.dart';
import 'package:notation_content/data/file_digest.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/core/hlc.dart';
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

  Future<void> setUpDevices({bool audioOnB = true, bool bBeforeAudioSync = false}) async {
    root = await Directory.systemTemp.createTemp('audiosync_');
    secret = SyncSecret.create(Random(7));
    room = (await secret.roomKeys()).room;
    a = (await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa')).withAudio();
    b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa', hideAudioSync: bBeforeAudioSync);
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

  Future<void> runCloud(MemoryCloudFolder cloud, Device d, {bool encrypted = true}) async {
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

  Future<void> bothWays() async {
    await meet();
    await meet();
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

  for (final layout in FolderLayout.values) {
  for (final encrypted in [true, false]) {
    test('recordings and marks go through a cloud folder (${encrypted ? 'sealed' : 'plain'}, ${layout.name} layout)', () async {
      final cloud = MemoryCloudFolder();
      Future<void> run(Device d) async {
        final r = await FolderSync(
          layout: layout,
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
    expect(rows, isEmpty, reason: 'marks must not be written when transfer fails verification');
    expect(await b.library.audio.applyDeletions({'nonsense': 1, '../x/y': 2}), 0);
  });

  test('interrupted audio transfer preserves tombstone and writes zero orphan marks; verified transfer applies both', () async {
    final m = await b.note('Open', 'y');
    final data = sound(9, 3000);
    final sha = await sha256Of(data);
    final tombAt = 1000;
    final newerHlc = Hlc.fromMs(5000);
    await b.db.insert('sync_tombstones', {
      'kind': AudioRepository.tombKind,
      'id': AudioRepository.tombId(m, 'r2'),
      'deleted_at': tombAt,
    });
    final payload = {
      'rec': [
        {'id': 'r2', 't': 'Restored', 'd': 1000, 'b': data.length, 'c': 5000, 'h': newerHlc, 'mh': newerHlc, 'sha': sha},
      ],
      'marks': [
        ['r2', 'e1', 0, 120],
        ['r2', 'e2', 1, 240],
      ],
    };

    // 1. Interrupted / abandoned transfer: meta() alone must not touch tombstone or audio_marks
    final interrupted = b.library.audio.intake();
    expect(await interrupted.meta(m, payload), ['r2']);
    expect(await b.db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: [AudioRepository.tombKind, AudioRepository.tombId(m, 'r2')]), hasLength(1));
    expect(await b.db.query('audio_marks', where: 'note_id = ?', whereArgs: [m]), isEmpty);
    await interrupted.abandon(m, 'r2');
    await interrupted.close();
    expect(await b.db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: [AudioRepository.tombKind, AudioRepository.tombId(m, 'r2')]), hasLength(1));
    expect(await b.db.query('audio_marks', where: 'note_id = ?', whereArgs: [m]), isEmpty);

    // 2. Completed verified transfer: tombstone deleted and marks written only after piece() succeeds
    final complete = b.library.audio.intake();
    expect(await complete.meta(m, payload), ['r2']);
    expect(await b.db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: [AudioRepository.tombKind, AudioRepository.tombId(m, 'r2')]), hasLength(1));
    expect(await b.db.query('audio_marks', where: 'note_id = ?', whereArgs: [m]), isEmpty);
    expect(await complete.piece(m, 'r2', data, last: true), isTrue);
    await complete.close();
    expect(await b.db.query('sync_tombstones', where: 'kind = ? AND id = ?', whereArgs: [AudioRepository.tombKind, AudioRepository.tombId(m, 'r2')]), isEmpty);
    final marks = await b.db.query('audio_marks', where: 'note_id = ? AND audio_id = ?', whereArgs: [m, 'r2'], orderBy: 'element_id');
    expect(marks.map((r) => (r['element_id'], r['page_index'], r['offset_ms'])).toList(), [('e1', 0, 120), ('e2', 1, 240)]);
    expect((await b.audio!.list(m)).single.title, 'Restored');
  });

  test('a rename made on the other device after it took the recording over comes back, and the later of two renames wins on both', () async {
    final n = await a.note('Lecture', 'text');
    await bothWays();
    final rec = await a.audio!.add(n, sound(1, 2000), title: 'Monday', duration: const Duration(seconds: 2));
    await bothWays();
    expect((await b.audio!.list(n)).single.title, 'Monday');

    await b.audio!.rename((await b.audio!.list(n)).single, 'Algebra');
    await bothWays();
    expect((await a.audio!.list(n)).single.title, 'Algebra');
    expect((await a.library.manifest()).audio, (await b.library.manifest()).audio);

    // both rename; the one made later wins on both
    await a.audio!.rename((await a.audio!.list(n)).single, 'From the laptop');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await b.audio!.rename((await b.audio!.list(n)).single, 'From the tablet');
    await bothWays();
    for (final d in [a, b]) {
      expect((await d.audio!.list(n)).single.title, 'From the tablet', reason: d.name);
      expect((await d.audio!.list(n)).single.id, rec.id);
    }
    expect((await a.library.manifest()).audio, (await b.library.manifest()).audio);
  });

  test('a mark that was left out when the marks were saved again does not come back from the other device, both ways', () async {
    final n = await a.note('Lecture', 'text');
    final rec = await a.audio!.add(n, sound(1, 2000), title: 'x', duration: const Duration(seconds: 2));
    await a.audio!.saveMarks(n, rec.id, const [SoundMark('s1', 0, 1000), SoundMark('s2', 0, 2000), SoundMark('s3', 0, 3000)]);
    await bothWays();
    expect((await b.audio!.marksOf(n)).keys.toSet(), {'s1', 's2', 's3'});

    // the laptop saves a smaller set: it replaces the other everywhere
    await a.audio!.saveMarks(n, rec.id, const [SoundMark('s1', 0, 1000)]);
    await bothWays();
    for (final d in [a, b]) {
      expect((await d.audio!.marksOf(n)).keys.toSet(), {'s1'}, reason: d.name);
    }
    // and the other way: the tablet saves a set of its own, with a mark the laptop never had
    await b.audio!.saveMarks(n, rec.id, const [SoundMark('s1', 0, 1500), SoundMark('s9', 1, 9000)]);
    await bothWays();
    for (final d in [a, b]) {
      final marks = await d.audio!.marksOf(n);
      expect(marks.keys.toSet(), {'s1', 's9'}, reason: d.name);
      expect(marks['s1']!.offsetMs, 1500, reason: d.name);
    }
    expect((await a.library.manifest()).audio, (await b.library.manifest()).audio);
  });

  test('two devices that record into one note at once keep both recordings, each with its own marks', () async {
    final n = await a.note('Lecture', 'text');
    await bothWays();
    final ra = await a.audio!.add(n, sound(1, 3000), title: 'Laptop', duration: const Duration(seconds: 3));
    await a.audio!.saveMarks(n, ra.id, const [SoundMark('a1', 0, 100), SoundMark('a2', 0, 200)]);
    final rb = await b.audio!.add(n, sound(2, 4000), title: 'Tablet', duration: const Duration(seconds: 4));
    await b.audio!.saveMarks(n, rb.id, const [SoundMark('b1', 0, 300)]);
    await bothWays();
    for (final d in [a, b]) {
      expect((await d.audio!.list(n)).map((r) => r.title).toSet(), {'Laptop', 'Tablet'}, reason: d.name);
      final marks = await d.audio!.marksOf(n);
      expect({for (final e in marks.entries) e.key: e.value.audioId}, {'a1': ra.id, 'a2': ra.id, 'b1': rb.id}, reason: d.name);
    }
    expect((await a.library.manifest()).audio, (await b.library.manifest()).audio);
  });

  // (noise: it does not shrink when sealed, so a piece is as big in the folder as it is)
  Uint8List wavBytes(int length) {
    final out = Uint8List(length);
    final words = out.buffer.asUint32List(0, length ~/ 4);
    var x = 2463534242;
    for (var i = 0; i < words.length; i++) {
      x ^= (x << 13) & 0xffffffff;
      x ^= x >> 17;
      x ^= (x << 5) & 0xffffffff;
      words[i] = x;
    }
    return out;
  }

  for (final encrypted in [true, false]) {
    test('a recording of 40 MB goes through a cloud folder in pieces that are never all in memory (${encrypted ? 'sealed' : 'plain'})', () async {
      final cloud = MemoryCloudFolder();
      // (both devices have said they sync recordings before the sound is there: the note files then do not hold it)
      final n = await a.note('Lecture', 'text');
      for (final d in [a, b, a, b]) {
        await runCloud(cloud, d, encrypted: encrypted);
      }
      final bytes = wavBytes(40 * 1024 * 1024);
      final rec = await a.audio!.add(n, bytes, title: 'Long', duration: const Duration(minutes: 40));
      await a.audio!.saveMarks(n, rec.id, const [SoundMark('s1', 0, 1000)]);
      await a.edit(n, 'edited while recording'); // (a new version of the note file, which must not carry the sound)
      cloud.maxPayload = 0;
      cloud.maxPayloadBy.clear();
      for (final d in [a, b, a, b]) {
        await runCloud(cloud, d, encrypted: encrypted);
      }
      final onB = (await b.audio!.list(n)).single;
      expect((onB.id, onB.title, onB.bytes), (rec.id, 'Long', bytes.length));
      expect(await sha256OfFile((await b.audio!.fileOf(onB))!.path), await sha256OfFile((await a.audio!.fileOf(rec))!.path));
      expect((await b.audio!.marksOf(n)).keys, ['s1']);
      expect(await b.text(n), 'edited while recording');
      expect(await Directory('${b.dir.path}/audio').list(recursive: true).where((e) => e.path.endsWith('.part')).isEmpty, isTrue);

      // the biggest file that crossed the folder, up or down: one piece (with its seal), whatever the folder (the note files and big files
      // of notes included: the sound is in none of them)
      expect(cloud.recordingFiles.length, 11, reason: '40 MB in 10 pieces of 4 MB and the marker, up there once for the two devices');
      expect(cloud.writeLog.where((w) => MemoryCloudFolder.isRecordingFile(w.path)).length, 11, reason: 'the second device found a whole copy and wrote nothing');
      expect(cloud.maxPayload, lessThan(FolderSync.audioPieceBytes + 64 * 1024), reason: 'peak buffered: ${cloud.maxPayload} bytes, by folder ${cloud.maxPayloadBy}');
      // ignore: avoid_print
      print('peak bytes of one request: ${cloud.maxPayload} (piece size ${FolderSync.audioPieceBytes}), by folder ${cloud.maxPayloadBy}');
      expect(cloud.maxInFlight, lessThanOrEqualTo(4));

      // taking the recording away takes its pieces from the folder
      await a.audio!.remove(rec);
      for (final d in [a, b, a, b]) {
        await runCloud(cloud, d, encrypted: encrypted);
      }
      expect(await b.audio!.list(n), isEmpty);
      expect(cloud.recordingFiles, isEmpty);
    });
  }

  test('between devices that sync recordings the note file has none, and the receiver keeps what it has', () async {
    final n = await a.note('Lecture', 'text');
    await bothWays();
    final rec = await a.audio!.add(n, sound(1, 3000), title: 'x', duration: const Duration(seconds: 2));
    await bothWays();
    expect(await b.audio!.list(n), hasLength(1));

    ParsedNoteFile parse(Uint8List? bytes) => decodeNoteFile(bytes!);
    expect(parse(await a.library.noteBytes(n)).audio, isEmpty);
    expect(parse(await a.library.noteBytes(n, withRecordings: true)).audio.map((s) => s.id), [rec.id]);
    // (an export, a share or a backup is the note file as ever)
    expect(parse(await a.files.exportBytes(n)).audio.map((s) => s.id), [rec.id]);
    // (the sound of a note read aloud is not a recording: it goes in the note file)
    final spoken = await a.audio!.add(n, sound(5, 500), kind: AudioKind.speech, title: 'read', duration: const Duration(seconds: 1));
    expect(parse(await a.library.noteBytes(n)).audio.map((s) => s.id), [spoken.id]);

    // a note file without the recording does not take it away
    await b.files.restoreInto(n, (await a.library.noteBytes(n))!);
    expect((await b.audio!.list(n)).where((r) => r.kind == AudioKind.recording).map((r) => r.id), [rec.id]);
    await a.edit(n, 'more text');
    await bothWays();
    expect(await b.text(n), 'more text');
    expect((await b.audio!.list(n)).where((r) => r.kind == AudioKind.recording), hasLength(1));
    expect(await b.audio!.bytesOf((await b.audio!.list(n)).firstWhere((r) => r.id == rec.id)), sound(1, 3000));
  });

  test('a device of the version before recordings were synced still gets the sound inside the note file', () async {
    await closeDevices();
    await setUpDevices(bBeforeAudioSync: true);
    final n = await a.note('Lecture', 'text');
    final bytes = sound(1, 700 * 1024);
    final rec = await a.audio!.add(n, bytes, title: 'Monday', duration: const Duration(seconds: 2));
    expect((await b.library.manifest()).audio, isNull);
    await bothWays();
    final onB = (await b.audio!.list(n)).single;
    expect((onB.id, onB.title), (rec.id, 'Monday'));
    expect(await b.audio!.bytesOf(onB), bytes);
    // (nothing of the new kind goes to it, nor comes from it)
    await b.edit(n, 'edited');
    await bothWays();
    expect(await a.text(n), 'edited');
    expect((await a.audio!.list(n)).single.id, rec.id);
  });

  test('through a cloud folder the note files keep the sound while a device of the folder does not sync recordings, and drop it when all do', () async {
    final rnd = Random(3);
    final big = Uint8List.fromList([for (var i = 0; i < 1500 * 1024; i++) rnd.nextInt(256)]); // (does not shrink in the note file)
    for (final oldDevice in [true, false]) {
      await closeDevices();
      await setUpDevices(bBeforeAudioSync: oldDevice);
      final cloud = MemoryCloudFolder();
      final n = await a.note('Lecture', 'text');
      for (final d in [a, b, a, b]) {
        await runCloud(cloud, d);
      }
      await a.audio!.add(n, big, title: 'x', duration: const Duration(seconds: 2));
      await a.edit(n, 'edited');
      for (final d in [a, b, a, b]) {
        await runCloud(cloud, d);
      }
      final inNotes = [for (final e in cloud.files.entries) if (e.key.contains('/n/') || e.key.contains('/b/')) e.value.length];
      expect(inNotes.any((l) => l >= big.length), oldDevice, reason: oldDevice ? 'the note file (or its big file) holds the sound' : 'the sound is only in the recordings');
      expect(await b.text(n), 'edited');
      expect(await b.audio!.list(n), hasLength(1), reason: 'oldDevice=$oldDevice');
    }
  });

  test('a note file put in on purpose brings back a recording that was removed here, and the other device takes it again; a sync does not', () async {
    final n = await a.note('Lecture', 'text');
    await bothWays();
    final rec = await a.audio!.add(n, sound(1, 3000), title: 'Monday', duration: const Duration(seconds: 2));
    await bothWays();
    final file = (await a.files.exportBytes(n))!;
    expect(await b.audio!.list(n), hasLength(1));

    await Future<void>.delayed(const Duration(milliseconds: 5));
    await a.audio!.remove((await a.audio!.list(n)).single);
    await bothWays();
    expect(await b.audio!.list(n), isEmpty);
    // a note file of the sync that brings it back is swept (as before)
    await a.files.restoreInto(n, file);
    expect(await a.audio!.list(n), hasLength(1));
    expect(await a.library.audio.sweep(), 1);
    expect(await a.audio!.list(n), isEmpty);

    // a person puts the file in: it stays
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await a.files.restoreDeliberately(n, file);
    expect(await a.library.audio.sweep(), 0);
    expect((await a.audio!.list(n)).single.id, rec.id);
    expect(await a.db.query('sync_tombstones', where: "kind = 'audio'"), isEmpty);
    await bothWays();
    for (final d in [a, b]) {
      expect((await d.audio!.list(n)).single.id, rec.id, reason: d.name);
      expect(await d.audio!.bytesOf((await d.audio!.list(n)).single), sound(1, 3000), reason: d.name);
    }
    expect((await a.library.manifest()).audio, (await b.library.manifest()).audio);
    await bothWays();
    expect(await b.audio!.list(n), hasLength(1));
  });

  // ---- one copy of a recording in a cloud folder

  Future<FolderSyncResult> runCloudAt(MemoryCloudFolder cloud, Device d, {DateTime? at, bool encrypted = true}) => FolderSync(
        folder: cloud,
        library: d.library,
        book: d.book,
        settings: d.settings,
        deviceId: d.identity.id,
        deviceName: d.name,
        key: secret.cloudKey,
        encrypted: encrypted,
        clock: () => at ?? DateTime.now(),
      ).run();

  Iterable<({String path, int bytes})> recordingWrites(MemoryCloudFolder cloud) => cloud.writeLog.where((w) => MemoryCloudFolder.isRecordingFile(w.path));

  for (final encrypted in [true, false]) {
    test('two devices that hold the same recording put it in the folder once, and removing it takes the one copy away (${encrypted ? 'sealed' : 'plain'})', () async {
      final cloud = MemoryCloudFolder();
      final n = await a.note('Lecture', 'text');
      for (final d in [a, b, a, b]) {
        await runCloud(cloud, d, encrypted: encrypted);
      }
      final bytes = sound(3, 9 * 1024 * 1024); // (three pieces of 4 MB)
      final rec = await a.audio!.add(n, bytes, title: 'Long', duration: const Duration(minutes: 9));
      await bothWays(); // (both hold it before either has been to the folder)
      expect((await b.audio!.list(n)).single.id, rec.id);
      cloud.writeLog.clear();
      // the tablet is first to the folder and puts it up; the laptop finds a whole copy and writes none
      for (final d in [b, a, b, a]) {
        await runCloud(cloud, d, encrypted: encrypted);
      }
      expect(recordingWrites(cloud).length, 4, reason: 'three pieces and the marker, once');
      expect(cloud.recordingFiles.length, 4);
      expect(recordingWrites(cloud).fold<int>(0, (s, w) => s + w.bytes), lessThan(bytes.length + 4096), reason: 'one copy of the bytes, plus the seals');
      // removing it takes the copy away, and only then
      expect(cloud.deleteLog.where(MemoryCloudFolder.isRecordingFile), isEmpty, reason: 'nothing was let go of until now');
      await a.audio!.remove((await a.audio!.list(n)).single);
      for (final d in [a, b, a, b]) {
        await runCloud(cloud, d, encrypted: encrypted);
      }
      expect(await b.audio!.list(n), isEmpty);
      expect(cloud.recordingFiles, isEmpty);
    });
  }

  test('an upload that was cut is never read, and what it left is taken away after the grace period', () async {
    final cloud = MemoryCloudFolder();
    final n = await a.note('Lecture', 'text');
    for (final d in [a, b, a, b]) {
      await runCloud(cloud, d);
    }
    final rec = await a.audio!.add(n, sound(4, 9 * 1024 * 1024), title: 'Long', duration: const Duration(minutes: 9));
    final t0 = DateTime(2030, 1, 1);
    cloud.failWriteAfter = 1; // (the first piece goes up, the second does not)
    final cut = await runCloudAt(cloud, a, at: t0);
    expect(cut.problems, isNotEmpty);
    expect(cloud.recordingFiles.length, 1);
    expect(cloud.recordingFiles.single, endsWith('.0'));
    // the other device does not take half a recording
    expect((await runCloudAt(cloud, b, at: t0)).problems, isEmpty);
    expect(await b.audio!.list(n), isEmpty);
    // the laptop gives the recording up (removed) and writes something else: the pieces are noted, not taken yet
    await a.audio!.remove(rec);
    await a.edit(n, 'one');
    await runCloudAt(cloud, a, at: t0.add(const Duration(hours: 1)));
    expect(cloud.recordingFiles.length, 1);
    await a.edit(n, 'two');
    await runCloudAt(cloud, a, at: t0.add(const Duration(hours: 23)));
    expect(cloud.recordingFiles.length, 1, reason: 'still inside the grace period');
    await a.edit(n, 'three');
    await runCloudAt(cloud, a, at: t0.add(const Duration(hours: 25)));
    expect(cloud.recordingFiles, isEmpty);
  });

  test('a marker that does not say what the description says is not a copy', () async {
    final cloud = MemoryCloudFolder();
    final n = await a.note('Lecture', 'text');
    await a.audio!.add(n, sound(6, 700 * 1024), title: 'x', duration: const Duration(seconds: 2));
    for (final d in [a, b, a, b]) {
      await runCloud(cloud, d, encrypted: false);
    }
    expect(await b.audio!.list(n), hasLength(1));
    final marker = cloud.recordingFiles.firstWhere((k) => k.endsWith('.i'));
    expect(utf8.decode(cloud.files[marker]!), contains('"n":1'));
    // (a second note's recording, with its marker spoiled before the other device reads: it is not taken)
    final n2 = await a.note('Other', 'text');
    await a.audio!.add(n2, sound(7, 700 * 1024), title: 'y', duration: const Duration(seconds: 2));
    await runCloud(cloud, a, encrypted: false);
    final second = cloud.recordingFiles.firstWhere((k) => k.endsWith('.i') && k != marker);
    cloud.files[second] = Uint8List.fromList(utf8.encode('{"v":1,"sha":"${'0' * 64}","b":1,"n":1}'));
    final r = await FolderSync(folder: cloud, library: b.library, book: b.book, settings: b.settings, deviceId: b.identity.id, deviceName: b.name, key: secret.cloudKey, encrypted: false).run();
    expect(r.problems, isEmpty);
    expect(await b.audio!.list(n2), isEmpty);
  });

  // ---- a recording added to a note that did not change

  Future<void> older() async {
    await closeDevices();
    await setUpDevices(bBeforeAudioSync: true);
  }

  test('a recording added to a note that did not change reaches an older device in a meeting, and the time of editing stays', () async {
    await older();
    final n = await a.note('Lecture', 'text');
    await bothWays();
    final edited = (await a.repo.noteTimes(n))!.edited;
    final before = (await a.library.manifest()).notes.single.version;
    final bytes = sound(1, 700 * 1024);
    final rec = await a.audio!.add(n, bytes, title: 'Monday', duration: const Duration(seconds: 2));
    await bothWays();
    expect((await a.library.manifest()).notes.single.version, greaterThan(before), reason: 'the note file is a new version for a device that gets the sound in it');
    expect((await a.repo.noteTimes(n))!.edited, edited);
    final onB = (await b.audio!.list(n)).single;
    expect((onB.id, onB.title), (rec.id, 'Monday'));
    expect(await b.audio!.bytesOf(onB), bytes);
    expect(await b.text(n), 'text');
    // a rename is a new version of the note file as well (what the older device does with the title in it is its own business: the copy
    // of the test keeps the title it has), and so is a removal
    final named = (await a.library.manifest()).notes.single.version;
    await a.audio!.rename((await a.audio!.list(n)).single, 'Tuesday');
    expect((await a.library.manifest()).notes.single.version, greaterThan(named));
    await bothWays();
    // and nothing is sent again when nothing changed
    final settled = (await a.library.manifest()).notes.single.version;
    await bothWays();
    expect((await a.library.manifest()).notes.single.version, settled);
  });

  test('a recording added to a note that did not change reaches an older device through a cloud folder', () async {
    await older();
    final cloud = MemoryCloudFolder();
    final n = await a.note('Lecture', 'text');
    for (final d in [a, b, a, b]) {
      await runCloud(cloud, d);
    }
    final bytes = sound(2, 700 * 1024);
    final rec = await a.audio!.add(n, bytes, title: 'Monday', duration: const Duration(seconds: 2));
    for (final d in [a, b, a, b]) {
      await runCloud(cloud, d);
    }
    final onB = (await b.audio!.list(n)).single;
    expect((onB.id, onB.title), (rec.id, 'Monday'));
    expect(await b.audio!.bytesOf(onB), bytes);
    expect(await b.text(n), 'text');
  });

  test('between two devices that sync recordings a recording added to an unchanged note sends no note file', () async {
    final n = await a.note('Lecture', 'text');
    await bothWays(); // (each has now said it syncs recordings)
    final before = (await a.library.manifest()).notes.single.version;
    await a.audio!.add(n, sound(1, 700 * 1024), title: 'Monday', duration: const Duration(seconds: 2));
    await a.audio!.rename((await a.audio!.list(n)).single, 'Tuesday');
    await bothWays();
    expect((await a.library.manifest()).notes.single.version, before);
    expect((await b.library.manifest()).notes.single.version, before);
    expect((await b.audio!.list(n)).single.title, 'Tuesday');

    final cloud = MemoryCloudFolder();
    for (final d in [a, b, a, b]) {
      await runCloud(cloud, d);
    }
    cloud.writeLog.clear();
    await a.audio!.add(n, sound(2, 700 * 1024), title: 'Wednesday', duration: const Duration(seconds: 2));
    for (final d in [a, b, a, b]) {
      await runCloud(cloud, d);
    }
    expect(cloud.writeLog.where((w) => w.path.contains('/n/')), isEmpty, reason: 'no note file written for a recording');
    expect(await b.audio!.list(n), hasLength(2));
  });

  test('a database of schema 73 gets the version columns and keeps its sounds, with the time they were made as their version', () async {
    final dir = await Directory.systemTemp.createTemp('audiomig_');
    addTearDown(() => deleteTree(dir));
    final path = '${dir.path}/n.db';
    var db = await AppDatabase.open(path: path);
    final notes = NoteRepository(db);
    final n = await notes.createNote();
    var repo = AudioRepository(db, root: () async => Directory('${dir.path}/audio'));
    final rec = await repo.add(n, sound(1, 2000), title: 'Old', duration: const Duration(seconds: 1));
    await db.execute('ALTER TABLE note_audio DROP COLUMN hlc');
    await db.execute('ALTER TABLE note_audio DROP COLUMN marks_hlc');
    await db.execute('PRAGMA user_version = 73');
    await db.close();

    db = await AppDatabase.open(path: path);
    repo = AudioRepository(db, root: () async => Directory('${dir.path}/audio'));
    final again = (await repo.list(n)).single;
    expect((again.id, again.title, again.hlc, again.marksHlc), (rec.id, 'Old', Hlc.fromMs(rec.createdAt.millisecondsSinceEpoch), 0));
    await repo.rename(again, 'New');
    expect((await repo.list(n)).single.hlc, greaterThan(again.hlc));
    await db.close();
  });
}
