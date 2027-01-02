import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/secure_box.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/devicesync/device_trust.dart';
import 'package:notes/core/hlc.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/devicesync/sync_library.dart';
import 'package:notes/devicesync/sync_session.dart';

import '../support/temp_dir.dart';
import 'harness.dart';

/// Step 3.7: who may be on the list of devices (approvals), the new secret when a device is taken out, the question before big
/// deletions, and the check against a manifest that is older than one seen before.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late SyncSecret secret;
  late String room;
  late Device a, b, c;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('devicetrust_');
    secret = SyncSecret.create(Random(5));
    room = (await secret.roomKeys()).room;
    a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    b = await Device.create('Tablet', root, profileId: 'bbbbbbbbbbbbbbbb');
    c = await Device.create('Phone', root, profileId: 'cccccccccccccccc');
  });
  tearDown(() async {
    await a.db.close();
    await b.db.close();
    await c.db.close();
    await deleteTree(root);
  });

  PairedDevice entry(DeviceIdentity d, String name, {int addedAt = 100}) => PairedDevice(id: d.id, name: name, publicKey: d.publicKey, addedAt: addedAt);

  /// [x] and [y] know each other from before approvals existed.
  Future<void> know(Device x, Device y) async {
    for (final d in [x, y]) {
      for (final o in [x, y]) {
        await d.book.add(entry(o.identity, o.name, addedAt: 1));
      }
    }
  }

  Future<(SyncOutcome, SyncOutcome)> meet(Device x, Device y, {bool pairing = false, Map<String, dynamic>? xArgs, Map<String, dynamic>? yArgs}) async {
    final (c1, c2) = await pipe();
    final sx = x.session(c1, secret, room,
        offer: pairing ? PairingOffer((n, code) async => true) : null,
        confirmBulkDelete: xArgs?['bulk'] as Future<bool> Function(int, String)?,
        rotationFor: xArgs?['rotationFor'] as Uint8List? Function(String)?,
        rotationDelivered: xArgs?['delivered'] as Future<void> Function(String)?);
    final sy = y.session(c2, secret, room,
        join: pairing
            ? PairingJoin((code) async => true, (id, name) async {
                y.profile
                  ..id = id
                  ..name = name;
              })
            : null,
        confirmBulkDelete: yArgs?['bulk'] as Future<bool> Function(int, String)?,
        onRotation: yArgs?['onRotation'] as Future<void> Function(Uint8List, String)?);
    final r = await Future.wait([sx.run(), sy.run()]);
    return (r[0], r[1]);
  }

  group('approval of a new device', () {
    test('a device that a peer merely lists is not taken in; one that a device on the list approved is', () async {
      await know(a, b);
      final e = await DeviceIdentity.create(random: Random(9));
      await a.book.add(entry(e, 'Stranger')); // listed by the laptop, nobody said yes
      var (ra, rb) = await meet(a, b);
      expect(ra.ok && rb.ok, isTrue, reason: '${ra.problem} ${rb.problem}');
      expect(b.book.find(e.id), isNull, reason: 'listed without an approval');

      await a.book.add(await entry(e, 'Stranger').approvedWith(a.identity));
      (ra, rb) = await meet(a, b);
      expect(b.book.find(e.id)?.name, 'Stranger');
      expect(b.book.find(e.id)!.approvedBy, a.identity.id);
    });

    test('an approval from a device that is not on the list, or for another key, or made up, is not one', () async {
      await know(a, b);
      final stranger = await DeviceIdentity.create(random: Random(11));
      final e = await DeviceIdentity.create(random: Random(12));
      final other = await DeviceIdentity.create(random: Random(13));
      // approved by a device b does not know
      await a.book.add(await entry(e, 'One').approvedWith(stranger));
      // an approval signed for another key
      final forThat = await entry(other, 'Two').approvedWith(a.identity);
      await a.book.add(PairedDevice(id: e.id.replaceRange(0, 2, 'ff'), name: 'Three', publicKey: e.publicKey, addedAt: 100, approvedBy: a.identity.id, approval: forThat.approval));
      // an approval that says the device approved itself
      final self = await DeviceIdentity.create(random: Random(14));
      await a.book.add(await entry(self, 'Four').approvedWith(self));
      await meet(a, b);
      expect(b.book.all.map((d) => d.name).toSet(), {'Laptop', 'Tablet'});
    });

    test('the yes of a pairing is signed, so a third device takes the new one in from the second without anyone asking', () async {
      await meet(a, b, pairing: true); // the tablet is let in by the laptop
      await meet(a, c, pairing: true); // and the phone
      expect(a.book.find(c.identity.id)!.approvedBy, a.identity.id);
      expect(b.book.find(c.identity.id), isNull, reason: 'the tablet has not heard of the phone yet');
      final (ra, rb) = await meet(a, b);
      expect(ra.ok && rb.ok, isTrue, reason: '${ra.problem} ${rb.problem}');
      expect(b.book.find(c.identity.id)?.name, 'Phone');
    });

    test('a device that joins through the tablet, which was only listed by a peer, is refused by the others', () async {
      await meet(a, b, pairing: true);
      // the tablet lists a device that nobody let in (it put it on its own list by hand) and hands the list to the laptop
      final e = await DeviceIdentity.create(random: Random(21));
      await b.book.add(entry(e, 'Sneaky'));
      final (ra, rb) = await meet(a, b);
      expect(ra.ok && rb.ok, isTrue, reason: '${ra.problem} ${rb.problem}');
      expect(a.book.find(e.id), isNull);
    });
  });

  group('a device that was taken out', () {
    test('is told so when it meets a device that knows, and takes itself out', () async {
      await meet(a, b, pairing: true);
      await a.book.remove(b.identity.id, DateTime.now().millisecondsSinceEpoch + 10);
      final (ra, rb) = await meet(a, b);
      expect(ra.end, SyncEnd.refused);
      expect(rb.removedSelf, isTrue);
    });
  });

  group('a device that was added with one that was taken out', () {
    const day = 24 * 3600 * 1000;
    late int now;
    late DeviceIdentity planted;

    /// The three know each other; the phone (which is lost) had let the laptop and the tablet in.
    setUp(() async {
      now = DateTime.now().millisecondsSinceEpoch;
      planted = await DeviceIdentity.create(random: Random(51));
      for (final d in [a, b, c]) {
        await d.book.add(entry(c.identity, 'Phone', addedAt: now - 10 * day));
        await d.book.add(await entry(a.identity, 'Laptop', addedAt: now - 9 * day).approvedWith(c.identity));
        await d.book.add(await entry(b.identity, 'Tablet', addedAt: now - 8 * day).approvedWith(c.identity));
      }
    });

    /// What `DeviceSyncService.removeDevice` does with the list.
    Future<void> takeOut(Device on, Device gone) async {
      await on.book.remove(gone.identity.id, DateTime.now().millisecondsSinceEpoch);
      await on.book.vouchFor(gone.identity.id, on.identity);
    }

    /// The tablet hears of a device from the phone, before it knows that the phone was taken out.
    Future<void> plant() async {
      final list = [for (final d in c.book.published) d, await entry(planted, 'Planted', addedAt: now).approvedWith(c.identity)];
      await b.book.merge(list, from: c.identity.id, self: b.identity.id);
      expect(b.book.find(planted.id), isNotNull, reason: 'the phone is still on the list of the tablet');
    }

    Future<void> ok(Device x, Device y) async {
      final (rx, ry) = await meet(x, y);
      expect(rx.ok && ry.ok, isTrue, reason: '${rx.problem} ${ry.problem}');
    }

    test('is held once the removal is heard: not active, not told to others, and it stays so after a restart', () async {
      await plant();
      await takeOut(a, c);
      await ok(a, b);
      expect(b.book.find(c.identity.id), isNull);
      expect(b.book.find(planted.id), isNull);
      expect(b.book.active.map((d) => d.name).toSet(), {'Laptop', 'Tablet'});
      expect(b.book.held.map((d) => d.name), ['Planted']);
      expect(b.book.published.any((d) => d.id == planted.id), isFalse);
      expect(a.book.all.any((d) => d.id == planted.id), isFalse);

      final again = DeviceBook((k) async => b.store[k], (k, v) async => b.store[k] = v);
      await again.load();
      expect(again.find(planted.id), isNull);
      expect(again.held.single.id, planted.id);
    });

    test('is held too when it was the one that told of the removal, and whatever it let in itself', () async {
      await plant();
      final second = await DeviceIdentity.create(random: Random(52));
      await takeOut(a, c);
      final gone = a.book.all.firstWhere((d) => d.id == c.identity.id);
      // it says so itself, and brings another one along
      await b.book.merge([gone, b.book.find(a.identity.id)!, b.book.find(b.identity.id)!, b.book.find(planted.id)!, await entry(second, 'Second', addedAt: now).approvedWith(planted)], from: planted.id, self: b.identity.id);
      expect(b.book.find(second.id), isNotNull);
      await ok(a, b);
      expect(b.book.held.map((d) => d.name).toSet(), {'Planted', 'Second'});
    });

    test('is held also when it and another one approved each other', () async {
      await plant();
      final second = await DeviceIdentity.create(random: Random(53));
      await b.book.merge([await entry(second, 'Second', addedAt: now).approvedWith(planted)], from: planted.id, self: b.identity.id);
      await b.book.merge([await entry(planted, 'Planted', addedAt: now + 1).approvedWith(second), b.book.find(second.id)!], from: second.id, self: b.identity.id);
      expect(b.book.find(planted.id)!.approvedBy, second.id);
      await takeOut(a, c);
      await ok(a, b);
      expect(b.book.held.map((d) => d.name).toSet(), {'Planted', 'Second'});
    });

    test('is not held when the device that did the removal has it on its list: it signs for it, also for one that hears of both at once', () async {
      final desktop = await DeviceIdentity.create(random: Random(54));
      final line = await entry(desktop, 'Desktop', addedAt: now - day).approvedWith(c.identity);
      await a.book.add(line);
      await takeOut(a, c);
      expect(a.book.find(desktop.id)!.approvedBy, a.identity.id);
      await ok(a, b); // (the tablet had never heard of the desktop)
      expect(b.book.find(desktop.id)?.name, 'Desktop');
      expect(b.book.held, isEmpty);
      expect(a.book.active.map((d) => d.name).toSet(), {'Laptop', 'Tablet', 'Desktop'});
    });

    test('is not held on the word of an older version that does not sign for it, as it lists it', () async {
      final desktop = await DeviceIdentity.create(random: Random(55));
      final line = await entry(desktop, 'Desktop', addedAt: now - day).approvedWith(c.identity);
      await a.book.add(line);
      await b.book.add(line);
      await a.book.remove(c.identity.id, DateTime.now().millisecondsSinceEpoch); // (no `vouchFor`)
      await ok(a, b);
      expect(b.book.find(desktop.id)?.name, 'Desktop');
      expect(b.book.held, isEmpty);
    });

    test('is not held by a device that has not heard of the removal', () async {
      await plant();
      await b.book.remove(c.identity.id, DateTime.now().millisecondsSinceEpoch);
      await b.book.merge(a.book.published, from: a.identity.id, self: b.identity.id);
      expect(b.book.held, isEmpty);
    });

    test('comes in with the yes of a person, which the others follow; taking it out is told to them', () async {
      await plant();
      await takeOut(a, c);
      await ok(a, b);
      expect(await b.book.approve(planted.id, b.identity), isTrue);
      expect(b.book.held, isEmpty);
      await ok(a, b);
      expect(a.book.find(planted.id)?.name, 'Planted');
      expect(b.book.find(planted.id)?.name, 'Planted', reason: 'it is not held again');
      await ok(a, b);
      expect(b.book.held, isEmpty);

      await b.book.remove(planted.id, DateTime.now().millisecondsSinceEpoch + 5);
      await ok(a, b);
      expect(a.book.find(planted.id), isNull);
    });

    test('that is held gets nothing in a meeting', () async {
      await plant();
      await takeOut(a, c);
      await ok(a, b);
      await b.note('Private', 'secret notes');
      final (c1, c2) = await pipe();
      final x = await Device.create('Planted', root);
      addTearDown(x.db.close);
      await x.book.add(entry(b.identity, 'Tablet', addedAt: 1));
      await x.book.add(entry(planted, 'Planted', addedAt: 1));
      final r = await Future.wait([
        b.session(c1, secret, room).run(),
        SyncSession(channel: c2, secret: secret, roomName: room, identity: planted, deviceName: 'Planted', book: x.book, profile: x.profile, library: x.library).run(),
      ]);
      expect(r[0].end, SyncEnd.refused);
      expect(await x.repo.listNotes(), isEmpty);
    });
  });

  group('the new secret', () {
    test('goes over the proven line instead of a sync; the other device takes it and says so', () async {
      await know(a, b);
      await a.note('Not synced in this meeting', 'x');
      final fresh = SyncSecret.create(Random(31)).bytes;
      final delivered = <String>[];
      Uint8List? got;
      String? from;
      final (ra, rb) = await meet(a, b,
          xArgs: {'rotationFor': (String who) => who == b.identity.id ? fresh : null, 'delivered': (String who) async => delivered.add(who)},
          yArgs: {'onRotation': (Uint8List s, String who) async {
            got = s;
            from = who;
          }});
      expect(ra.ok && rb.ok, isTrue, reason: '${ra.problem} ${rb.problem}');
      expect(ra.rotated && rb.rotated, isTrue);
      expect(got, fresh);
      expect(from, a.identity.id);
      expect(delivered, [b.identity.id]);
      expect(await b.repo.listNotes(), isEmpty, reason: 'it was not a sync');
    });

    test('a device that does not take new secrets ends the meeting instead of ignoring it', () async {
      await know(a, b);
      final fresh = SyncSecret.create(Random(32)).bytes;
      final (ra, rb) = await meet(a, b, xArgs: {'rotationFor': (String who) => fresh});
      expect(rb.ok, isFalse);
      expect(ra.rotated, isFalse);
    });

    test('what is sealed with the new secret cannot be read with the old one', () async {
      final old = SyncSecret.create(Random(41)), fresh = SyncSecret.create(Random(42));
      expect(fresh.messageKey, isNot(old.messageKey));
      expect(fresh.cloudKey, isNot(old.cloudKey));
      expect((await fresh.roomKeys()).room, isNot((await old.roomKeys()).room));
      final sealed = await SecureBox(fresh.messageKey).seal(Uint8List.fromList([1, 2, 3]));
      await expectLater(SecureBox(old.messageKey).open(sealed), throwsA(anything));
    });
  });

  group('deletions in bulk', () {
    Future<List<String>> setUpBulk(int n) async {
      await know(a, b);
      final ids = [for (var i = 0; i < n; i++) await a.note('Note $i', 'text $i')];
      final (ra, rb) = await meet(a, b);
      expect(ra.ok && rb.ok, isTrue, reason: '${ra.problem} ${rb.problem}');
      expect(await b.repo.listNotes(), hasLength(n));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      for (final id in ids) {
        await a.repo.deleteNote(id);
      }
      return ids;
    }

    test('up to the limit they are applied without a question', () async {
      await setUpBulk(bulkDeleteLimit);
      var asked = false;
      final (ra, rb) = await meet(a, b, yArgs: {'bulk': (int n, String from) async {
        asked = true;
        return false;
      }});
      expect(ra.ok && rb.ok, isTrue);
      expect(asked, isFalse);
      expect(await b.repo.listNotes(), isEmpty);
    });

    test('more than the limit ask first; yes deletes them', () async {
      await setUpBulk(bulkDeleteLimit + 1);
      int? count;
      String? from;
      final (ra, rb) = await meet(a, b, yArgs: {'bulk': (int n, String who) async {
        count = n;
        from = who;
        return true;
      }});
      expect(ra.ok && rb.ok, isTrue, reason: '${ra.problem} ${rb.problem}');
      expect(count, bulkDeleteLimit + 1);
      expect(from, 'Laptop');
      expect(await b.repo.listNotes(), isEmpty);
      expect(rb.heldDeletions, 0);
    });

    test('no deletes nothing, and the next sync asks again', () async {
      await setUpBulk(bulkDeleteLimit + 1);
      var asked = 0;
      Future<bool> no(int n, String from) async {
        asked++;
        return false;
      }

      var (ra, rb) = await meet(a, b, yArgs: {'bulk': no});
      expect(ra.ok && rb.ok, isTrue);
      expect(rb.heldDeletions, bulkDeleteLimit + 1);
      expect(await b.repo.listNotes(), hasLength(bulkDeleteLimit + 1));
      (ra, rb) = await meet(a, b, yArgs: {'bulk': no});
      expect(asked, 2);
      expect(await b.repo.listNotes(), hasLength(bulkDeleteLimit + 1));
      (ra, rb) = await meet(a, b, yArgs: {'bulk': (int n, String from) async => true});
      expect(await b.repo.listNotes(), isEmpty);
    });

    test('with no screen to ask on nothing is deleted and a notice is kept; with one the person is asked', () async {
      final guard = BulkDeleteGuard(patience: const Duration(seconds: 2));
      expect(await guard.allow(bulkDeleteLimit, 'Laptop'), isTrue);
      expect(await guard.allow(bulkDeleteLimit + 1, 'Laptop'), isFalse);
      expect(guard.held, (count: bulkDeleteLimit + 1, from: 'Laptop'));

      guard.attach();
      final answer = guard.allow(bulkDeleteLimit + 5, 'Laptop');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(guard.requests, hasLength(1));
      expect(guard.requests.single.count, bulkDeleteLimit + 5);
      guard.answer(guard.requests.single, true);
      expect(await answer, isTrue);
      expect(guard.held, isNull);
      expect(guard.requests, isEmpty);

      // nobody answers: it counts as no
      expect(await guard.allow(bulkDeleteLimit + 2, 'Phone'), isFalse);
      expect(guard.held?.from, 'Phone');
    });
  });

  group('a manifest older than one seen before', () {
    SyncManifest manifestAt(int ms) => SyncManifest(const [], [SyncNote('n', Hlc.fromMs(ms), 1, null, false, null)], const [], const []);

    ManifestWatermarks marks(Map<String, String> store) => ManifestWatermarks((k) async => store[k], (k, v) async => store[k] = v);

    test('is refused with a warning; a newer or the same one is taken, and the newest seen is remembered', () async {
      final store = <String, String>{};
      final now = DateTime.now().millisecondsSinceEpoch;
      await marks(store).check('d1', 'Laptop', manifestAt(now));
      await marks(store).check('d1', 'Laptop', manifestAt(now)); // the same
      await marks(store).check('d1', 'Laptop', manifestAt(now + 1000)); // newer
      await expectLater(marks(store).check('d1', 'Laptop', manifestAt(now - 3 * 3600 * 1000)), throwsA(isA<StateError>().having((e) => e.message, 'message', contains('Laptop'))));
      await marks(store).check('d2', 'Tablet', manifestAt(now - 3 * 3600 * 1000)); // another device has its own mark
      await marks(store).forget('d1');
      await marks(store).check('d1', 'Laptop', manifestAt(now - 3 * 3600 * 1000));
    });

    test('a manifest a little older (a thing deleted for good, a clock that was set back) still passes', () async {
      final store = <String, String>{};
      final now = DateTime.now().millisecondsSinceEpoch;
      await marks(store).check('d1', 'Laptop', manifestAt(now));
      await marks(store).check('d1', 'Laptop', manifestAt(now - 10 * 60 * 1000));
    });

    test('a version from a clock that is days ahead counts as a day ahead at most, so the next change made here is not older', () async {
      final store = <String, String>{};
      final now = DateTime.now().millisecondsSinceEpoch;
      await marks(store).check('d1', 'Laptop', manifestAt(now + 5 * 24 * 3600 * 1000));
      await marks(store).check('d1', 'Laptop', manifestAt(now + 24 * 3600 * 1000));
    });
  });
}
