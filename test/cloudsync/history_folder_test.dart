// The histories of notes through a cloud folder: between two devices that are never on at the same time.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/cloudsync/history_folder.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notation_content/models/canvas_models.dart';

import '../devicesync/harness.dart';
import '../support/temp_dir.dart';
import 'memory_cloud_folder.dart';

class _Vault implements PassphraseVault {
  final Map<String, String> kept = {};
  @override
  Future<String?> read(String id) async => kept[id];
  @override
  Future<void> write(String id, String s) async => kept[id] = s;
  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class _Device implements DeviceAuth {
  @override
  Future<bool> available() async => true;
  @override
  Future<bool> authenticate(String reason) async => true;
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Device a, b;
  late MemoryCloudFolder cloud;
  late SyncSecret secret;
  var now = DateTime(2026, 12, 1);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('historyfolder_');
    secret = SyncSecret.create(Random(5));
    cloud = MemoryCloudFolder();
    a = (await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa')).withHistory();
    b = (await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa')).withHistory();
    for (final d in [a, b]) {
      for (final other in [a, b]) {
        await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
      }
    }
    now = DateTime(2026, 12, 1);
  });
  tearDown(() async {
    await a.db.close();
    await b.db.close();
    await deleteTree(root);
  });

  CloudHistory historyOf(Device d, {int mostBytes = 200 << 20}) => CloudHistory(
      mostBytes: mostBytes,
      folder: cloud,
      history: d.history!,
      library: d.library,
      book: d.book,
      settings: d.settings,
      deviceId: d.identity.id,
      key: secret.cloudKey,
      clock: () => now);

  /// One run of a device, as the app does it: the notes, then their histories.
  Future<void> run(Device d, {bool encrypted = true}) async {
    final r = await FolderSync(
      folder: cloud,
      library: d.library,
      book: d.book,
      settings: d.settings,
      deviceId: d.identity.id,
      deviceName: d.name,
      key: secret.cloudKey,
      encrypted: encrypted,
      allowPlainFallback: !encrypted,
    ).run();
    expect(r.problems, isEmpty);
    await historyOf(d).run();
  }

  DrawingStroke line(String id, double y) =>
      DrawingStroke(id: id, color: const Color(0xFF000000), width: 3, points: [for (var i = 0; i < 6; i++) Offset(100.0 + i * 5, y + i)]);

  /// Puts exactly these strokes in the note and makes a version of it.
  Future<void> draw(Device d, String id, Map<String, double> strokes) async {
    final n = (await d.repo.loadNote(id))!;
    n.strokes = {0: [for (final s in strokes.entries) line(s.key, s.value)]};
    await d.repo.saveNote(n);
    await d.history!.snapshot(id);
  }

  Future<Set<String>> commits(Device d, String id) async => {for (final v in await d.history!.list(id)) v.commit ?? v.id};
  Iterable<String> get0() => cloud.files.keys.where((p) => p.contains('/_history/'));

  test('every version arrives at a device that was off when it was made, and nothing readable is in the folder', () async {
    final id = await a.note('Plan', '');
    await draw(a, id, {'secretstroke': 10});
    await draw(a, id, {'kept': 40});
    await a.history!.addTag((await a.history!.list(id)).first, 'mytagname');
    await run(a, encrypted: false);
    for (final e in cloud.files.entries.where((e) => e.key.contains('history') || e.key.contains('/h/'))) {
      final text = latin1.decode(e.value);
      for (final word in ['secretstroke', 'mytagname', id]) {
        expect(text.contains(word), isFalse, reason: '$word in ${e.key}');
      }
      expect(text.startsWith('PK'), isFalse, reason: e.key);
    }
    await run(b, encrypted: false);
    expect(await commits(b, id), await commits(a, id));
    expect((await b.history!.tags(id)).values.single, ['mytagname']);
    // nothing changed: nothing more is written
    await run(a, encrypted: false);
    await run(b, encrypted: false);
    await run(a, encrypted: false);
    final before = cloud.writeLog.length;
    await historyOf(a).run();
    await historyOf(b).run();
    await historyOf(a).run();
    expect(cloud.writeLog.skip(before).where((w) => w.path.contains('history') || w.path.contains('/h/')), isEmpty);
  });

  test('both go on apart: each ends with both lines and the same versions', () async {
    final id = await a.note('Both', '');
    await draw(a, id, {'first': 10});
    await run(a);
    await run(b);
    await draw(a, id, {'first': 10, 'laptop': 100});
    await draw(b, id, {'first': 10, 'tablet': 200});
    for (var i = 0; i < 4; i++) {
      await run(a);
      await run(b);
    }
    expect(await commits(a, id), await commits(b, id));
    final strokes = {for (final s in (await a.repo.loadNote(id))!.strokes[0]!) s.id};
    expect(strokes, containsAll(['first']));
    final everywhere = <String>{...strokes};
    for (final branch in await a.history!.branches(id)) {
      final head = (await a.history!.head(id, branch.name))!;
      everywhere.addAll([for (final s in (await a.history!.read(head)).note.strokes[0]!) s.id]);
    }
    expect(everywhere, containsAll(['laptop', 'tablet']));
  });

  test('an upload cut short is finished by the next run', () async {
    final id = await a.note('Cut', '');
    await draw(a, id, {'one': 10});
    await draw(a, id, {'two': 40});
    await run(a);
    await draw(a, id, {'three': 70});
    cloud.failWriteAfter = 1;
    await expectLater(historyOf(a).run(), throwsA(anything));
    await run(b);
    await run(a);
    await run(b);
    expect(await commits(b, id), await commits(a, id));
  });

  test('a lost file is put back by the device that has it', () async {
    final id = await a.note('Lost', '');
    await draw(a, id, {'one': 10});
    await run(a);
    cloud.files.removeWhere((p, _) => p.contains('/_history/p/'));
    await run(b);
    expect(await commits(b, id), isEmpty);
    now = now.add(const Duration(days: 2)); // (the device that has them looks what is there once a day)
    await run(a);
    await run(b);
    expect(await commits(b, id), await commits(a, id));
  });

  test('a new version with a picture uploads its own files only', () async {
    final id = await a.note('Grow', '');
    for (var i = 0; i < 5; i++) {
      await draw(a, id, {'s$i': 10.0 + i * 30});
    }
    await run(a);
    final before = cloud.writeLog.length;
    final picture = File('${a.dir.path}/p.png')..writeAsBytesSync(List.generate(500, (i) => i % 251));
    final n = (await a.repo.loadNote(id))!;
    n.images = {0: [ImageItem(id: 'pic', path: picture.path, position: Offset.zero, size: const Size(20, 20))]};
    await a.repo.saveNote(n);
    await a.history!.snapshot(id);
    await historyOf(a).run();
    final sent = cloud.writeLog.skip(before).map((w) => w.path);
    expect(sent.where((p) => p.contains('/_history/p/')), hasLength(1));
    expect(sent.where((p) => p.contains('/_history/b/')), hasLength(1));
  });

  test('an upload far bigger than one run may send gets there over several', () async {
    final id = await a.note('Big', '');
    for (var i = 0; i < 6; i++) {
      await draw(a, id, {'s$i': 10.0 + i * 30});
    }
    await run(a);
    cloud.files.removeWhere((p, _) => p.contains('history') || p.contains('/h/'));
    await a.settings.set('cloud_history', '');
    var runs = 0;
    while (runs < 20) {
      final sync = historyOf(a, mostBytes: 1);
      await sync.run();
      runs++;
      if (sync.complete) break;
    }
    expect(runs, inInclusiveRange(2, 19));
    await run(b);
    expect(await commits(b, id), await commits(a, id));
  });

  test('a note pulled when it is opened brings its history, and writing in it goes on from there', () async {
    final id = await a.note('Open', '');
    await draw(a, id, {'one': 10});
    await run(a);
    await run(b);
    await draw(a, id, {'one': 10, 'two': 40});
    await run(a);
    final pulled = await FolderSync(folder: cloud, library: b.library, book: b.book, settings: b.settings, deviceId: b.identity.id, deviceName: b.name, key: secret.cloudKey, encrypted: true).pullNote(id);
    expect(pulled, isTrue);
    await historyOf(b).takeNote(id);
    await draw(b, id, {'one': 10, 'two': 40, 'three': 70});
    await run(b);
    await run(a);
    for (final d in [a, b]) {
      expect((await d.history!.branches(id)).map((x) => x.name), ['main'], reason: d.name);
    }
    expect(await commits(a, id), await commits(b, id));
  });

  for (final encrypt in [false, true]) {
    test('locking a note (${encrypt ? 'encrypted' : 'passcode'}) takes its history out of the folder and off the other device', () async {
      final id = await a.note('Secret', '');
      await draw(a, id, {'one': 10});
      final other = await a.note('Other', '');
      await draw(a, other, {'x': 10});
      await run(a);
      await run(b);
      expect(await commits(b, id), isNotEmpty);
      final before = get0().length;
      final locks = NoteLockService(a.repo, a.files, deviceAuth: _Device(), vault: _Vault(), iterations: 1000);
      if (encrypt) {
        await locks.lockEncrypted(id, 'open sesame');
        await locks.seal(id);
      } else {
        await locks.lockWithPasscode(id, '1234');
      }
      await run(a);
      expect(get0().length, lessThan(before));
      expect(get0(), isNotEmpty); // the other note's stays
      await run(b);
      await run(a);
      expect(await b.history!.list(id), isEmpty);
      final written = cloud.writeLog.length;
      await run(b);
      await run(a);
      expect(cloud.writeLog.skip(written).where((w) => w.path.contains('/_history/')), isEmpty);
      expect(await commits(b, other), await commits(a, other));
    });
  }

  // (both ways round: the devices are read in one order, and which of them clashes must not matter)
  for (final thirdClashes in [true, false]) {
    test('one device merges another cleanly and clashes with a third (${thirdClashes ? 'read last' : 'read first'}): nothing of either is left out', () async {
      final c = (await Device.create('Phone', root, profileId: 'aaaaaaaaaaaaaaaa')).withHistory();
      addTearDown(() => c.db.close());
      for (final d in [a, b, c]) {
        for (final other in [a, b, c]) {
          await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
        }
      }
      final id = await a.note('Three', '');
      await draw(a, id, {'first': 10});
      for (final d in [a, b, c, a, b, c]) {
        await run(d);
      }
      await draw(a, id, {'first': 300});
      await draw(thirdClashes ? b : c, id, {'first': 10, 'bee': 100});
      await draw(thirdClashes ? c : b, id, {'first': 500});
      await run(b);
      await run(c);
      for (final d in [a, a, b, c, a]) {
        await run(d);
      }
      // (what each device holds, for when this fails)
      final dump = StringBuffer();
      for (final d in [a, b, c]) {
        String short(Object? v) => v == null ? '-' : '$v'.substring(max(0, '$v'.length - 4));
        String what(Object? strokes) => [for (final s in strokes as List<DrawingStroke>) '${s.id}@${s.points.first.dy}'].join(' ');
        dump.writeln('== ${d.name}: note ${what((await d.repo.loadNote(id))!.strokes[0] ?? <DrawingStroke>[])}');
        for (final r in await d.db.query('note_branches', where: 'note_id = ?', whereArgs: [id])) {
          dump.writeln('  branch ${r['name']} head ${short(r['head'])} deleted ${r['deleted']}');
        }
        for (final v in (await d.history!.list(id)).reversed) {
          dump.writeln('  ${short(v.id)} from ${short(v.parent)} ${short(v.mergeParent)} ${v.reason.name} ${what((await d.history!.read(v, lenient: true)).note.strokes[0] ?? <DrawingStroke>[])}');
        }
      }
      final starts = <double>{}, strokes = <String>{};
      for (final branch in await a.history!.branches(id)) {
        final head = (await a.history!.head(id, branch.name))!;
        for (final s in (await a.history!.read(head)).note.strokes[0]!) {
          strokes.add(s.id);
          if (s.id == 'first') starts.add(s.points.first.dy);
        }
      }
      expect(strokes, contains('bee'));
      expect(starts, containsAll([300.0, 500.0]), reason: dump.toString());
    });
  }

  test('a deleted note leaves after the grace time, not before', () async {
    final id = await a.note('Gone', '');
    await draw(a, id, {'one': 10});
    await run(a);
    expect(get0(), isNotEmpty);
    await a.repo.deleteNote(id);
    await a.history!.forgetNote(id);
    await historyOf(a).run();
    expect(get0(), isNotEmpty);
    now = now.add(const Duration(days: 8));
    await historyOf(a).run();
    expect(get0(), isEmpty);
  });
}
