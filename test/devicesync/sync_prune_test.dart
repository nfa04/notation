import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/compression.dart';
import 'package:notation_content/collab/secure_box.dart';
import 'package:notation_content/collab/transport.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/devicesync/sync_peers.dart';

import '../support/temp_dir.dart';
import 'harness.dart';

/// Step 3.3: the sync keeps what it needs and no more (tombstones, lineage), and sends a device only what changed since it last acknowledged.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late SyncSecret secret;
  late String room;
  late Device a, b;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('syncprune_');
    secret = SyncSecret.create(Random(5));
    room = (await secret.roomKeys()).room;
    a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa');
    for (final d in [a, b]) {
      for (final o in [a, b]) {
        await d.book.add(PairedDevice(id: o.identity.id, name: o.name, publicKey: o.identity.publicKey, addedAt: 1));
      }
    }
  });
  tearDown(() async {
    await a.db.close();
    await b.db.close();
    await deleteTree(root);
  });

  /// One meeting of [x] and [y]; the manifests each sent are returned.
  Future<({List<Map<String, Object?>> fromX, List<Map<String, Object?>> fromY})> meet(Device x, Device y) async {
    final (c1, c2) = await pipe();
    final rx = _Recording(c1), ry = _Recording(c2);
    final r = await Future.wait([x.session(rx, secret, room).run(), y.session(ry, secret, room).run()]);
    expect(r[0].ok && r[1].ok, isTrue, reason: '${r[0].problem} ${r[1].problem}');
    Future<List<Map<String, Object?>>> manifests(_Recording c) async {
      final box = SecureBox(secret.messageKey);
      final out = <Map<String, Object?>>[];
      for (final f in c.frames) {
        final opened = await box.open(f);
        final json = jsonDecode(utf8.decode(opened.first == 0x7B ? opened : unpackMessageSync(opened))) as Map<String, Object?>;
        if (json['t'] == 'manifest') out.add((json['m'] as Map).cast<String, Object?>());
      }
      return out;
    }

    return (fromX: await manifests(rx), fromY: await manifests(ry));
  }

  Future<int> tombs(Device d) async => (await d.db.query('sync_tombstones')).length;
  List<Object?> ids(Map<String, Object?> m) => [for (final n in m['notes'] as List) (n as Map)['id']];

  test('tombstone growth stays bounded over 1,000 delete cycles while the devices keep meeting', () async {
    var most = 0;
    for (var cycle = 0; cycle < 1000; cycle++) {
      final id = await a.repo.createNote(title: 'n$cycle');
      await a.library.deleteNote(id);
      most = max(most, await tombs(a));
      if (cycle % 100 == 99) {
        await meet(a, b); // (the devices meet from time to time, as they do)
        await meet(a, b);
        await a.library.pruneSyncData([b.identity.id], force: true);
        await b.library.pruneSyncData([a.identity.id], force: true);
        expect(await tombs(a), 0, reason: 'what b acknowledged is no longer kept (cycle $cycle)');
        expect(await tombs(b), 0);
      }
    }
    expect(most, lessThanOrEqualTo(100), reason: 'never more than what was deleted since the last meeting');
    expect(await a.db.query('sync_lineage', where: 'id NOT IN (SELECT id FROM notes)'), isEmpty, reason: 'the lineage of the notes that are gone goes too');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a device that never acknowledged (not met, an older version or a folder reader) holds the tombstones back, until 180 days', () async {
    final id = await a.note('Gone', 'text');
    await meet(a, b);
    await a.library.deleteNote(id);
    await meet(a, b);
    final now = DateTime.now().millisecondsSinceEpoch;
    // a third device of the profile that was never met
    await a.library.pruneSyncData([b.identity.id, 'cccccccccccccccc'], force: true);
    expect(await tombs(a), 1);
    // a peer that is known but did not acknowledge (it read the folder): its row has no told lines
    await a.db.insert('sync_peers', {'peer': 'cccccccccccccccc', 'seen_at': now});
    await a.library.pruneSyncData([b.identity.id, 'cccccccccccccccc'], force: true);
    expect(await tombs(a), 1);
    // the 180 days: the tombstone goes whoever did not hear
    await a.library.pruneSyncData([b.identity.id, 'cccccccccccccccc'], force: true, now: now + const Duration(days: 181).inMilliseconds);
    expect(await tombs(a), 0);
  });

  test('a device silent for more than 180 days is forgotten and gets everything again; a note deleted meanwhile comes back as a note, nothing is lost', () async {
    final keep = await a.note('Keep', 'kept');
    final gone = await a.note('Gone', 'will be deleted');
    await meet(a, b);
    expect(await b.text(gone), 'will be deleted');
    // b is away; a deletes a note, and half a year passes
    await a.library.deleteNote(gone);
    final later = DateTime.now().millisecondsSinceEpoch + const Duration(days: 200).inMilliseconds;
    await a.library.pruneSyncData([b.identity.id], force: true, now: later);
    expect(await tombs(a), 0, reason: 'older than 180 days');
    expect(await a.db.query('sync_peers', where: 'peer = ?', whereArgs: [b.identity.id]), isEmpty, reason: 'b is forgotten');
    expect(await a.db.query('sync_marks', where: 'peer = ?', whereArgs: [b.identity.id]), isEmpty);
    // b comes back: a full manifest, and its copy of the deleted note is taken (as a note: the deletion is not known any more)
    final back = await meet(a, b);
    expect(back.fromX.first['inc'], isNull, reason: 'a full manifest');
    expect(await a.text(gone), 'will be deleted', reason: 'resurrected, not lost');
    expect(await a.text(keep), 'kept');
    expect(await b.text(keep), 'kept');
  });

  test('an incremental manifest holds only the lines changed since the other device acknowledged; what it leaves out is not deleted', () async {
    final notes = [for (var i = 0; i < 60; i++) await a.note('Note $i', 'text $i')];
    final first = await meet(a, b);
    expect(first.fromX.first['inc'], isNull, reason: 'first contact: full');
    expect(first.fromX.first['notes'] as List, hasLength(60));
    expect(first.fromX.first['w'], isNotNull);
    expect(await a.db.query('sync_told', where: 'peer = ?', whereArgs: [b.identity.id]), isNotEmpty);

    await a.edit(notes[7], 'changed');
    final folder = await a.repo.createFolder('Uni');
    final second = await meet(a, b);
    final m = second.fromX.first;
    expect(m['inc'], 1);
    expect(ids(m), [notes[7]]);
    expect(m['folders'] as List, hasLength(1));
    expect(((m['folders'] as List).single as Map)['id'], folder);
    expect(jsonEncode(m).length, lessThan(jsonEncode(first.fromX.first).length / 10), reason: 'a fraction of the full one');
    expect(await b.text(notes[7]), 'changed');
    expect(await b.repo.listNotes(), hasLength(60), reason: 'a line that is not listed is no deletion');
    // nothing changed (but what was agreed, which is told with the daily full manifest): an empty list
    final third = await meet(a, b);
    expect(ids(third.fromX.first), isEmpty);
    expect(third.fromX.first['inc'], 1);
    // the other direction works as well (b's manifest is incremental too)
    await b.edit(notes[3], 'from the tablet');
    final fourth = await meet(a, b);
    expect(ids(fourth.fromY.first), contains(notes[3]));
    expect(ids(fourth.fromY.first), hasLength(lessThan(5)));
    expect(await a.text(notes[3]), 'from the tablet');
  });

  test('a full manifest goes out on first contact, when the other device did not acknowledge it, after a day, and to a device that cannot read incremental ones', () async {
    await a.note('One', 'x');
    final peer = b.identity.id;
    Future<OutgoingManifest> out({bool inc = true, int? got, int? now}) async =>
        a.library.peers.outgoingFor(await a.library.manifest(), peer, canIncremental: inc, theyGot: got, now: now);
    expect((await out(got: 0)).incremental, isFalse, reason: 'first contact');
    await meet(a, b);
    final acked = (await a.db.query('sync_peers', where: 'peer = ?', whereArgs: [peer])).single['acked_hlc'] as int;
    expect(acked, isNot(0));
    expect((await out(got: acked)).incremental, isTrue);
    expect((await out(got: acked + 1)).incremental, isFalse, reason: 'the other device holds something else than was acknowledged (a restored database)');
    expect((await out(got: null)).incremental, isFalse);
    expect((await out(got: acked, now: DateTime.now().millisecondsSinceEpoch + const Duration(days: 2).inMilliseconds)).incremental, isFalse, reason: 'once a day');
    final old = await out(inc: false, got: acked);
    expect(old.incremental, isFalse, reason: 'an older device is sent the whole manifest, as before');
    expect(old.manifest.toJson().containsKey('w'), isFalse);
    expect(old.manifest.notes, hasLength(1));
  });

  test('a note that was open on the other device is not acknowledged and is sent again', () async {
    final id = await a.note('Open', 'v1');
    await meet(a, b);
    await a.edit(id, 'v2');
    b.busy = {id};
    await meet(a, b);
    expect(await b.text(id), 'v1', reason: 'left alone while it is open');
    b.busy = {};
    final again = await meet(a, b);
    expect(ids(again.fromX.first), [id], reason: 'still listed');
    expect(await b.text(id), 'v2');
    final after = await meet(a, b);
    expect(after.fromX.first['notes'], isEmpty);
  });

  test('a cut meeting acknowledges nothing: the next one sends the lines again', () async {
    final id = await a.note('Cut', 'v1');
    await meet(a, b);
    await a.edit(id, 'v2');
    final (c1, c2) = await pipe();
    final cut = CuttingChannel(c1, 4);
    await Future.wait([a.session(cut, secret, room).run(), b.session(c2, secret, room).run()]);
    final again = await meet(a, b);
    expect(ids(again.fromX.first), contains(id));
    expect(await b.text(id), 'v2');
  });

  test('the lineage of a note every known device has is cut down; one a device still lacks is kept', () async {
    final id = await a.note('Lines', 'v1');
    await a.edit(id, 'v2');
    await a.library.manifest(); // (the lineage is made when the manifest is built)
    await meet(a, b);
    await a.edit(id, 'v3');
    await a.library.manifest();
    Future<String> anc() async => (await a.db.query('sync_lineage', where: 'id = ?', whereArgs: [id])).single['anc'] as String;
    expect(await anc(), isNot('[]'));
    await a.library.pruneSyncData([b.identity.id], force: true);
    expect(await anc(), isNot('[]'), reason: 'b has not seen this version');
    await meet(a, b);
    await meet(a, b); // (a device counts as having a version when it says so, at the meeting after it took it)
    await a.library.pruneSyncData([b.identity.id], force: true);
    expect(await anc(), '[]', reason: 'every known device has it');
    // and an old one goes whoever has it
    await a.edit(id, 'v4');
    await a.library.manifest();
    expect(await anc(), isNot('[]'));
    await a.library.pruneSyncData([b.identity.id, 'dddddddddddddddd'], force: true, now: DateTime.now().millisecondsSinceEpoch + const Duration(days: 200).inMilliseconds);
    expect(await anc(), '[]');
  });

  test('the migration step 67 makes the tables it needs and knows the devices that have marks', () async {
    await a.note('Marked', 'x');
    await meet(a, b);
    await meet(a, b);
    await a.db.execute('DROP TABLE sync_peers');
    await a.db.execute('DROP TABLE sync_told');
    await a.db.execute('PRAGMA user_version = 67');
    await a.db.close();
    final reopened = await AppDatabase.open(path: '${a.dir.path}/n.db');
    addTearDown(reopened.close);
    expect([for (final r in await reopened.query('sync_peers')) r['peer']], [b.identity.id]);
    expect(await reopened.query('sync_told'), isEmpty);
  });
}

class _Recording implements PeerChannel {
  final PeerChannel inner;
  final List<Uint8List> frames = [];
  _Recording(this.inner);

  @override
  Future<String> binding() => inner.binding();

  @override
  Stream<Uint8List> get messages => inner.messages;

  @override
  Future<void> send(Uint8List message) {
    frames.add(message);
    return inner.send(message);
  }

  @override
  Future<void> get closed => inner.closed;

  @override
  Future<void> close() => inner.close();
}
