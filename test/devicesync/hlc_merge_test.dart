import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/data/app_database.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notes/core/hlc.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/devicesync/sync_library.dart';
import 'package:notation_content/models/canvas_models.dart';

import '../cloudsync/memory_cloud_folder.dart';
import '../support/temp_dir.dart';
import 'harness.dart';

/// Version 3.1 of the sync: versions are hybrid logical clocks, and a note changed on two devices is put together from what each changed.
void main() {
  setUpAll(AppDatabase.initFfi);

  group('the clock', () {
    test('a change is later than what the thing was, also when the clock of the device was set back', () {
      final t = Hlc.fromMs(1000000);
      expect(Hlc.tick(null, now: 1000000), t);
      expect(Hlc.tick(t, now: 1000000), t + 1, reason: 'the same millisecond counts up');
      expect(Hlc.tick(t, now: 500000), t + 1, reason: 'a clock that went back does not make a change older');
      expect(Hlc.tick(t, now: 1000001), Hlc.fromMs(1000001));
      expect(Hlc.ms(t + 5), 1000000);
      expect(Hlc.counter(t + 5), 5);
      expect(Hlc.receive(t, t + 9), t + 9);
      expect(Hlc.receive(t + 9, t), t + 9);
    });

    test('a version far ahead of the clock is not built on: a change counts from 24 hours ahead at most, and it is told', () {
      final logged = <String>[];
      final was = Hlc.log;
      Hlc.log = logged.add;
      addTearDown(() => Hlc.log = was);
      const now = 2000000000000;
      final stray = Hlc.fromMs(now + const Duration(days: 5).inMilliseconds);
      final next = Hlc.tick(stray, now: now);
      expect(Hlc.ms(next), lessThanOrEqualTo(now + const Duration(hours: 24).inMilliseconds + 1));
      expect(logged, isNotEmpty);
      // and when two such versions are compared they are cut at the same place
      expect(Hlc.compare(stray, stray + 1000, now: now), 0);
      expect(Hlc.compare(Hlc.fromMs(now), stray, now: now), lessThan(0));
    });

    test('a version stays whole in a JavaScript web build (below 2^53) until 2109, and a full counter carries into the next millisecond', () {
      const jsSafe = 9007199254740991; // 2^53 - 1
      final y2109 = DateTime.utc(2109).millisecondsSinceEpoch;
      expect(Hlc.fromMs(y2109) + Hlc.counterMax, lessThanOrEqualTo(jsSafe));
      expect(Hlc.tick(null, now: y2109 + Duration(days: 1).inMilliseconds), lessThanOrEqualTo(jsSafe));
      final now = DateTime.utc(2026, 12, 1).millisecondsSinceEpoch;
      final full = Hlc.fromMs(now) + Hlc.counterMax;
      final next = Hlc.tick(full, now: now);
      expect(next, greaterThan(full));
      expect(Hlc.ms(next), now + 1);
      expect(Hlc.counter(next), 0);
    });

    test('times kept before the clock existed are read as versions', () {
      expect(Hlc.norm(1700000000000), Hlc.fromMs(1700000000000));
      expect(Hlc.norm(Hlc.fromMs(1700000000000) + 3), Hlc.fromMs(1700000000000) + 3);
      expect(Hlc.norm(0), 0);
    });

    test('the row clock (the trigger) does what the Dart clock does', () async {
      final root = await Directory.systemTemp.createTemp('hlc_trigger_');
      final d = await Device.create('Laptop', root);
      addTearDown(() async {
        await d.db.close();
        await deleteTree(root);
      });
      final id = await d.repo.createNote(title: 'T');
      Future<int> hlc() async => (await d.db.query('notes', columns: ['hlc'], where: 'id = ?', whereArgs: [id])).single['hlc'] as int;
      final first = await hlc();
      expect(Hlc.counter(first), 0);
      final now = DateTime.now().millisecondsSinceEpoch;
      await d.db.update('notes', {'updated_at': now - 5000}, where: 'id = ?', whereArgs: [id]);
      expect(await hlc(), inInclusiveRange(first + 1, first + Hlc.apart), reason: 'a time that is not ahead counts up, by a random part');
      final stray = now + const Duration(days: 5).inMilliseconds;
      await d.db.update('notes', {'updated_at': stray}, where: 'id = ?', whereArgs: [id]);
      expect(await hlc(), inInclusiveRange(Hlc.fromMs(stray), Hlc.fromMs(stray) + Hlc.apart - 1));
      await d.db.update('notes', {'updated_at': now}, where: 'id = ?', whereArgs: [id]);
      expect(Hlc.ms(await hlc()), lessThanOrEqualTo(now + const Duration(hours: 24).inMilliseconds + 1), reason: 'built on at most 24 h ahead');
    });

    test('notes changed in the same millisecond get versions of their own, and a note deleted in it stays deleted', () async {
      final root = await Directory.systemTemp.createTemp('hlc_apart_');
      final d = await Device.create('Laptop', root);
      addTearDown(() async {
        await d.db.close();
        await deleteTree(root);
      });
      final at = DateTime.now().millisecondsSinceEpoch + 60000;
      final versions = <int>{};
      for (var i = 0; i < 40; i++) {
        final id = await d.repo.createNote(title: 'T$i');
        await d.db.update('notes', {'updated_at': at}, where: 'id = ?', whereArgs: [id]);
        final v = (await d.db.query('notes', columns: ['hlc'], where: 'id = ?', whereArgs: [id])).single['hlc'] as int;
        expect(Hlc.ms(v), at);
        versions.add(v);
      }
      expect(versions.length, greaterThan(30));
      expect({for (var i = 0; i < 40; i++) Hlc.tickApart(null, now: at)}.length, greaterThan(30));

      for (var i = 0; i < 20; i++) {
        final id = await d.repo.createNote(title: 'gone');
        await d.db.update('notes', {'updated_at': DateTime.now().millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [id]);
        final v = (await d.db.query('notes', columns: ['hlc'], where: 'id = ?', whereArgs: [id])).single['hlc'] as int;
        await d.repo.deleteNote(id);
        final tomb = (await d.db.query('sync_tombstones', columns: ['deleted_at'], where: 'id = ?', whereArgs: [id])).single['deleted_at'] as int;
        expect(Hlc.fromMs(tomb), greaterThanOrEqualTo(v));
      }
    });
  });

  group('the manifest', () {
    test('a line carries the clock and, for older devices, the times; a line from an older device is read as times', () {
      final v = Hlc.fromMs(1700000000000) + 7;
      final n = SyncNote('n', v, 5, null, false, null, marks: {'p': (version: v - 1, meta: 'm')}, ancestors: [v - 2]);
      final json = n.toJson();
      expect(json['v'], 1700000000000);
      expect(json['h'], v);
      expect((json['b'] as Map)['p'], [1700000000000, 'm']);
      expect(json['a'], [1700000000000]);
      final back = SyncNote.fromJson(jsonDecode(jsonEncode(json)) as Map);
      expect(back.version, v);
      expect(back.legacy, isFalse);
      expect(back.marks['p']!.version, v - 1);
      expect(back.ancestors, [v - 2]);
      final old = SyncNote.fromJson({'id': 'n', 'v': 1700000000000, 'c': 1, 'f': null, 'star': false, 'del': null, 'b': {'p': [1700000000000, 'm']}, 'a': [1699999999999]});
      expect(old.legacy, isTrue);
      expect(old.version, Hlc.fromMs(1700000000000), reason: 'a missing clock is the time as a version, never 0');
      expect(old.marks['p']!.version, Hlc.fromMs(1700000000000));
      expect(old.ancestors, [Hlc.fromMs(1699999999999)]);
      expect(SyncFolder.fromJson({'id': 'f', 'parent': null, 'name': 'F', 'color': null, 'sort': 0, 'at': 1700000000000}).hlc, Hlc.fromMs(1700000000000));
      expect(SyncSettingValue.fromJson({'k': 'app_accent', 'v': 'x', 'at': 1700000000000}).hlc, Hlc.fromMs(1700000000000));
    });
  });

  group('three ways', () {
    late Directory root;
    late Device a, b;
    late MemoryCloudFolder cloud;
    late SyncSecret secret;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('hlc_merge_');
      secret = SyncSecret.create(Random(9));
      cloud = MemoryCloudFolder();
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

    Future<void> run(Device d) async {
      final r = await FolderSync(
        folder: cloud,
        library: d.library,
        book: d.book,
        settings: d.settings,
        deviceId: d.identity.id,
        deviceName: d.name,
        key: secret.cloudKey,
        encrypted: true,
      ).run();
      expect(r.problems, isEmpty);
    }

    Future<void> rounds() async {
      for (var i = 0; i < 3; i++) {
        await run(a);
        await run(b);
      }
    }

    Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 3));

    DrawingStroke stroke(String id, double y, {Color color = Colors.black}) =>
        DrawingStroke(id: id, color: color, width: 3, points: [for (var i = 0; i < 6; i++) Offset(10.0 + i * 5, y + i)]);

    Future<void> change(Device d, String id, void Function(NoteData n) f) async {
      await tick();
      final n = (await d.repo.loadNote(id))!;
      f(n);
      await d.repo.saveNote(n);
    }

    Future<NoteData> read(Device d, String id) async => (await d.repo.loadNote(id))!;

    Future<int> copies(Device d) async => (await d.repo.listNotes()).where((n) => n.title.contains('from before the sync')).length;

    Future<String> drawn(Device d) async {
      final id = await d.repo.createNote(title: 'Drawn');
      final n = await read(d, id);
      n.strokes = {
        0: [stroke('s1', 10), stroke('s2', 60)],
      };
      n.textBoxes = {
        0: [TextBoxWidgetModel(id: 'b1', position: const Offset(100, 200), initialText: 'one two three four five six')],
      };
      await d.repo.saveNote(n);
      return id;
    }

    test('different strokes and boxes changed on the two devices are put together: no copy', () async {
      final id = await drawn(a);
      await rounds();
      expect((await read(b, id)).strokes[0], hasLength(2));
      await change(a, id, (n) {
        n.strokes[0]!.add(stroke('from-a', 120));
        n.strokes[0]!.removeWhere((s) => s.id == 's1');
        n.textBoxes[0]![0].position = const Offset(150, 250);
      });
      await change(b, id, (n) {
        n.strokes[0]!.add(stroke('from-b', 180));
        n.strokes[0]!.firstWhere((s) => s.id == 's2').color = Colors.red;
        n.textBoxes[0]!.add(TextBoxWidgetModel(id: 'b2', position: const Offset(10, 300), initialText: 'second box'));
      });
      await rounds();
      for (final d in [a, b]) {
        final n = await read(d, id);
        expect({for (final s in n.strokes[0]!) s.id}, {'s2', 'from-a', 'from-b'}, reason: 'on ${d.name}');
        expect(n.strokes[0]!.firstWhere((s) => s.id == 's2').color.toARGB32(), Colors.red.toARGB32());
        expect({for (final x in n.textBoxes[0]!) x.id}, {'b1', 'b2'});
        expect(n.textBoxes[0]!.firstWhere((x) => x.id == 'b1').position, const Offset(150, 250));
        expect(await copies(d), 0, reason: 'a copy was kept on ${d.name}');
        expect(await d.repo.listNotes(), hasLength(1));
      }
    });

    test('the same stroke changed in two ways: one copy, the newer way in the note', () async {
      final id = await drawn(a);
      await rounds();
      await change(a, id, (n) => n.strokes[0]!.firstWhere((s) => s.id == 's1').color = Colors.blue);
      await change(a, id, (n) => n.strokes[0]!.add(stroke('only-a', 200)));
      await change(b, id, (n) => n.strokes[0]!.firstWhere((s) => s.id == 's1').color = Colors.green);
      await rounds();
      for (final d in [a, b]) {
        expect(await copies(d), 1, reason: 'one conflict, one copy (which travels to both)');
        expect(await d.repo.listNotes(), hasLength(2));
      }
      final main = await read(b, id);
      expect(main.strokes[0]!.firstWhere((s) => s.id == 's1').color.toARGB32(), Colors.green.toARGB32(), reason: 'the newer change');
      expect({for (final s in main.strokes[0]!) s.id}.contains('only-a'), isTrue, reason: 'what did not clash came along');
    });

    test('a box whose text was edited in different places on both devices has both edits', () async {
      final id = await drawn(a);
      await rounds();
      await change(a, id, (n) => n.textBoxes[0]![0].text = 'ONE two three four five six');
      await change(b, id, (n) => n.textBoxes[0]![0].text = 'one two three four five SIX and more');
      await rounds();
      for (final d in [a, b]) {
        expect((await read(d, id)).textBoxes[0]![0].text, 'ONE two three four five SIX and more', reason: 'on ${d.name}');
        expect(await copies(d), 0);
      }
    });

    test('the same words edited in two ways on both devices: one copy', () async {
      final id = await drawn(a);
      await rounds();
      await change(a, id, (n) => n.textBoxes[0]![0].text = 'one TWO three four five six');
      await change(b, id, (n) => n.textBoxes[0]![0].text = 'one 2 three four five six');
      await rounds();
      for (final d in [a, b]) {
        expect(await copies(d), 1);
      }
      expect((await read(a, id)).textBoxes[0]![0].text, (await read(b, id)).textBoxes[0]![0].text);
    });

    test('without a base (a mark of an older version) the newer note wins and the other is kept, as before', () async {
      final id = await drawn(a);
      await rounds();
      await a.db.update('sync_marks', {'base': null});
      await b.db.update('sync_marks', {'base': null});
      await a.db.delete('sync_bases');
      await b.db.delete('sync_bases');
      await change(a, id, (n) => n.strokes[0]!.add(stroke('from-a', 120)));
      await change(b, id, (n) => n.strokes[0]!.add(stroke('from-b', 180)));
      await rounds();
      for (final d in [a, b]) {
        expect(await copies(d), 1);
      }
      final ids = {for (final s in (await read(a, id)).strokes[0]!) s.id};
      expect(ids.contains('from-b'), isTrue);
      expect(ids.contains('from-a'), isFalse, reason: 'the newer note replaced the other, which is the copy');
    });

    test('a device whose clock is an hour fast does not win against a later edit made here after it took the note in', () async {
      final id = await drawn(a);
      await rounds();
      // the tablet edits "now" by a clock that is an hour fast
      await change(b, id, (n) => n.strokes[0]!.add(stroke('fast', 120)));
      await b.db.update('notes', {'updated_at': DateTime.now().millisecondsSinceEpoch + const Duration(hours: 1).inMilliseconds}, where: 'id = ?', whereArgs: [id]);
      await rounds();
      expect({for (final s in (await read(a, id)).strokes[0]!) s.id}.contains('fast'), isTrue);
      // the laptop edits later, by its right clock: that is later than what it took in, though its time is an hour behind the tablet's
      await change(a, id, (n) => n.strokes[0]!.add(stroke('later', 240)));
      await rounds();
      for (final d in [a, b]) {
        expect({for (final s in (await read(d, id)).strokes[0]!) s.id}, {'s1', 's2', 'fast', 'later'}, reason: 'on ${d.name}');
        expect(await copies(d), 0);
      }
      final va = (await a.library.noteInfo(id))!.version, vb = (await b.library.noteInfo(id))!.version;
      expect(va, vb);
    });

    test('a device whose clock is days ahead: the version a change made here has is built on 24 hours ahead at most, and still wins as the later change', () async {
      final logged = <String>[];
      final was = Hlc.log;
      Hlc.log = logged.add;
      addTearDown(() => Hlc.log = was);
      final id = await drawn(a);
      await rounds();
      final stray = DateTime.now().millisecondsSinceEpoch + const Duration(days: 5).inMilliseconds;
      await change(b, id, (n) => n.strokes[0]!.add(stroke('stray', 120)));
      await b.db.update('notes', {'updated_at': stray}, where: 'id = ?', whereArgs: [id]);
      await rounds();
      await change(a, id, (n) => n.strokes[0]!.add(stroke('after', 240)));
      final v = (await a.library.noteInfo(id))!.version;
      // the trigger does what Hlc.tick does: the version is no more than 24 h ahead of the time written (its own time here)
      expect(Hlc.ms(v), lessThanOrEqualTo(DateTime.now().millisecondsSinceEpoch + const Duration(hours: 24).inMilliseconds + 5000));
      await rounds();
      for (final d in [a, b]) {
        expect({for (final s in (await read(d, id)).strokes[0]!) s.id}, {'s1', 's2', 'stray', 'after'});
        expect(await copies(d), 0);
      }
    });

    test('bases: one per note is kept for the devices that agreed, and goes when no mark points to it', () async {
      final id = await drawn(a);
      await rounds();
      Future<int> bases(Device d) async => (await d.db.query('sync_bases')).length;
      expect(await bases(a), 1);
      expect(await bases(b), 1);
      final marked = await a.db.query('sync_marks', columns: ['base']);
      expect(marked.single['base'], isNotNull);
      // the note moves on: the base moves with the agreement
      await change(a, id, (n) => n.strokes[0]!.add(stroke('more', 120)));
      await rounds();
      expect(await bases(a), 1, reason: 'the old one is collected');
      expect(await bases(b), 1);
      final now = (await a.db.query('sync_marks', columns: ['base'])).single['base'];
      expect(now, isNot(marked.single['base']));
      // forgetting the device: no mark points to the base now; the newest of the note is still kept for the next agreement
      await a.library.forgetMarks(b.identity.id);
      expect(await a.db.query('sync_marks'), isEmpty);
      expect(await bases(a), 1);
      // and when the note is gone, nothing of it is left
      await a.library.deleteNote(id);
      await a.library.collectBases();
      expect(await bases(a), 0);
    });

    test('a setting: the later change by the clock of the sync wins, not the later time on the wall', () async {
      await a.settings.set('app_accent', 'teal');
      await rounds();
      expect(await b.settings.get('app_accent'), 'teal');
      // the tablet's clock is an hour fast when it sets the value
      final fast = DateTime.now().millisecondsSinceEpoch + const Duration(hours: 1).inMilliseconds;
      await b.db.rawInsert("INSERT OR REPLACE INTO settings (key, value, changed_at, hlc) VALUES ('app_accent', 'red', ?, ?)", [fast, Hlc.tick(null, now: fast)]);
      await rounds();
      expect(await a.settings.get('app_accent'), 'red');
      await tick();
      await a.settings.set('app_accent', 'blue'); // later, as the laptop took 'red' in first
      await rounds();
      expect(await a.settings.get('app_accent'), 'blue');
      expect(await b.settings.get('app_accent'), 'blue');
    });

    test('a course edited on both devices keeps both edits', () async {
      Future<void> save(Device d, Map<String, Object?> course) => d.settings.set('course:f', jsonEncode({'folder': 'f', ...course}));
      await save(a, {'term': 'one'});
      await rounds();
      await save(a, {'term': 'two'});
      await tick();
      await save(b, {'term': 'one', 'teacher': 'x'});
      await rounds();
      final kept = (await a.settings.get('course:f'))!;
      expect(jsonDecode(kept), containsPair('term', 'two'));
      expect(jsonDecode(kept), containsPair('teacher', 'x'));
      expect(await b.settings.get('course:f'), kept);
    });

    test('an edit saved while a value from the other device is being taken is kept', () async {
      Future<void> save(Device d, Map<String, Object?> course) => d.settings.set('course:f', jsonEncode({'folder': 'f', ...course}));
      await save(a, {'term': 'one'});
      await b.library.applySetting((await a.library.settingValue('course:f'))!);
      await tick();
      await save(b, {'term': 'one', 'teacher': 'x'});
      final theirs = (await b.library.settingValue('course:f'))!;
      // asked for after the value here was read and before the merged one is written
      await Future.wait([a.library.applySetting(theirs), save(a, {'term': 'two'})]);
      final kept = jsonDecode((await a.settings.get('course:f'))!);
      expect(kept, containsPair('term', 'two'));
      expect(kept, containsPair('teacher', 'x'));

      // a value taken as a whole: what was saved here meanwhile is the later one and stays
      await b.settings.set('app_accent', 'green');
      final accent = (await b.library.settingValue('app_accent'))!;
      await tick();
      await Future.wait([a.library.applySetting(accent), a.settings.set('app_accent', 'red')]);
      expect(await a.settings.get('app_accent'), 'red');
      expect((await a.settings.versioned('app_accent'))!.value, 'red');
    });

    test('a folder: the later version wins on both devices', () async {
      final f = await a.repo.createFolder('Old name');
      await rounds();
      await tick();
      await a.db.update('folders', {'name': 'New name', 'updated_at': DateTime.now().millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [f]);
      await rounds();
      expect((await b.db.query('folders', where: 'id = ?', whereArgs: [f])).single['name'], 'New name');
    });

    test('concurrent edits with clocks far ahead (clamped to the same HLC) converge deterministically', () async {
      final id = await drawn(a);
      await rounds();
      final now = DateTime.now().millisecondsSinceEpoch;
      final fastA = now + const Duration(days: 3).inMilliseconds;
      final fastB = now + const Duration(days: 5).inMilliseconds;
      await change(a, id, (n) => n.strokes[0]!.add(stroke('clamped-a', 120)));
      await a.db.update('notes', {'updated_at': fastA, 'hlc': Hlc.fromMs(fastA)}, where: 'id = ?', whereArgs: [id]);
      await change(b, id, (n) => n.strokes[0]!.add(stroke('clamped-b', 180)));
      await b.db.update('notes', {'updated_at': fastB, 'hlc': Hlc.fromMs(fastB)}, where: 'id = ?', whereArgs: [id]);

      // Neither has a higher clamped HLC, yet tie-breaking converges both devices without silent divergence.
      await rounds();
      for (final d in [a, b]) {
        expect({for (final s in (await read(d, id)).strokes[0]!) s.id}, {'s1', 's2', 'clamped-a', 'clamped-b'}, reason: 'on ${d.name}');
        expect(await copies(d), 0);
      }
      expect((await a.library.noteInfo(id))!.version, (await b.library.noteInfo(id))!.version);
    });

    test('tombstones compare cleanly across legacy ms and HLC-encoded timestamps (including clamped clocks)', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final noteId = await a.note('Clamped', 'text');
      // A note version clamped at > 24h ahead is still deleted by a tombstone at +2 days (HLC-encoded or ms)
      final stray = now + const Duration(days: 5).inMilliseconds;
      await a.db.update('notes', {'updated_at': stray, 'hlc': Hlc.fromMs(stray)}, where: 'id = ?', whereArgs: [noteId]);

      final hlcTomb = SyncManifest(const [], const [], const [], [SyncTomb('note', noteId, Hlc.fromMs(now + const Duration(days: 2).inMilliseconds))]);
      final planHlc = await a.library.plan(b.identity.id, a.identity.id, hlcTomb);
      expect(planHlc.deleteNotes, [noteId]);

      final msTomb = SyncManifest(const [], const [], const [], [SyncTomb('note', noteId, now + const Duration(days: 2).inMilliseconds)]);
      final planMs = await a.library.plan(b.identity.id, a.identity.id, msTomb);
      expect(planMs.deleteNotes, [noteId]);

      // A newer local edit after an older HLC-encoded tombstone is not deleted
      await a.db.insert('sync_tombstones', {'kind': 'note', 'id': 'reborn', 'deleted_at': Hlc.fromMs(now - 5000)});
      final incoming = SyncManifest(const [], [SyncNote('reborn', Hlc.fromMs(now), now, null, false, null)], const [], const []);
      final planReborn = await a.library.plan(b.identity.id, a.identity.id, incoming);
      expect(planReborn.notes.containsKey('reborn'), isTrue);
    });
  });

  group('an older device', () {
    late Directory root;
    late Device a, b;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('hlc_old_');
      a = await Device.create('Laptop', root);
      b = await Device.create('Old tablet', root);
    });
    tearDown(() async {
      await a.db.close();
      await b.db.close();
      await deleteTree(root);
    });

    /// [m] as a device of an older version sends it: only the times.
    SyncManifest asOld(SyncManifest m) {
      final json = jsonDecode(jsonEncode(m.toJson())) as Map<String, Object?>;
      void strip(Object? list) {
        for (final e in (list as List).cast<Map>()) {
          e..remove('h')..remove('hb')..remove('ha');
        }
      }

      strip(json['notes']);
      strip(json['folders']);
      strip(json['settings']);
      strip(json['graphs'] ?? const []);
      return SyncManifest.fromJson(json);
    }

    test('what it sends is compared by time, as before; nothing is taken for version 0 and nothing is deleted on its account', () async {
      final id = await b.note('From the old one', 'text');
      final oldList = asOld(await b.library.manifest());
      expect(oldList.notes.single.legacy, isTrue);
      expect(oldList.notes.single.version, isNot(0));
      var plan = await a.library.plan(b.identity.id, a.identity.id, oldList);
      expect(plan.notes[id], (data: true, meta: true));
      final bytes = await b.library.noteBytes(id);
      await a.library.applyNote(b.identity.id, oldList.notes.single, bytes, data: true, meta: true);
      expect(await a.text(id), 'text');
      // the same again: nothing to take; and its list without the note does not delete it here
      plan = await a.library.plan(b.identity.id, a.identity.id, oldList);
      expect(plan.isEmpty, isTrue);
      final empty = asOld(SyncManifest(const [], const [], const [], const []));
      plan = await a.library.plan(b.identity.id, a.identity.id, empty);
      expect(plan.deleteNotes, isEmpty);
      // a newer edit here is not replaced by the older one
      await Future<void>.delayed(const Duration(milliseconds: 4));
      await a.edit(id, 'edited here');
      plan = await a.library.plan(b.identity.id, a.identity.id, oldList);
      expect(plan.notes, isEmpty);
      // what this device tells an older one has the times it reads
      final told = jsonDecode(jsonEncode((await a.library.manifest()).toJson())) as Map;
      final line = (told['notes'] as List).single as Map;
      expect(line['v'], isA<int>());
      expect(line['v'], Hlc.ms(line['h'] as int));
    });

    test('changed on both sides, the older device\'s note comes without a base merge: the newer is kept and the other is a copy', () async {
      final id = await b.note('Shared', 'one');
      var theirs = asOld(await b.library.manifest());
      await a.library.applyNote(b.identity.id, theirs.notes.single, await b.library.noteBytes(id), data: true, meta: true);
      await a.library.markAgreed(b.identity.id, theirs);
      await Future<void>.delayed(const Duration(milliseconds: 4));
      await a.edit(id, 'laptop');
      await Future<void>.delayed(const Duration(milliseconds: 4));
      await b.edit(id, 'old tablet, later');
      theirs = asOld(await b.library.manifest());
      final plan = await a.library.plan(b.identity.id, a.identity.id, theirs);
      expect(plan.notes[id]!.data, isTrue);
      await a.library.applyNote(b.identity.id, theirs.notes.single, await b.library.noteBytes(id), data: true, meta: false);
      expect(await a.text(id), 'old tablet, later');
      final copies = (await a.repo.listNotes()).where((n) => n.title.contains('from before the sync')).toList();
      expect(copies, hasLength(1));
      expect(await a.text(copies.single.id), 'laptop');
    });
  });
}
