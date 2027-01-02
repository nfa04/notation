// Two versions of the app sync with each other: this file runs at the same time in two checkouts (this one and the one of an earlier release),
// as two processes that meet over a socket (the direct sync of devices) or in a folder on disk (the sync through a cloud folder).
// tool/cross_version/run.sh copies it into the other checkout and starts both; .github/workflows/cross-version-sync.yml runs that.
//
// So this file must compile in both versions: only what the earlier release has may be named here. What is new is reached through [_isNew]
// and plain SQL or `dynamic`. A problem does not stop the run: all of them are listed at the end, one line each.
//
// KNOWN in the log: what cannot work between these versions and is no failure. A note locked by 0.3.0 or later has a lock (Argon2id) that
// 0.2.2 cannot read: 0.2.2 leaves it out without a word, and a note it had already stays readable there until it is updated.
//
// XV_DIR: a folder both processes use. XV_ROLE: `a` (offers the link) or `b`; `updated` for the second part. XV_PAIR: a name for the log.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/core/spaced_repetition.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notation_content/collab/transport.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/learning_repository.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/devicesync/sync_session.dart';
import 'package:notes/lock/note_lock_service.dart';
import 'package:notation_content/models/canvas_models.dart';

import '../cloudsync/directory_cloud_folder.dart';
import '../devicesync/harness.dart';

final bool _isNew = File('lib/devicesync/history_sync.dart').existsSync();

class _Vault implements PassphraseVault {
  final Map<String, String> kept = {};
  @override
  Future<String?> read(String id) async => kept[id];
  @override
  Future<void> write(String id, String s) async => kept[id] = s;
  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class _NoDevice implements DeviceAuth {
  @override
  Future<bool> available() async => false;
  @override
  Future<bool> authenticate(String reason) async => false;
}

/// A link over a socket: each message goes after its length (4 bytes).
class _SocketChannel implements PeerChannel {
  final Socket socket;
  final _messages = StreamController<Uint8List>();
  final _closed = Completer<void>();
  final _buffer = BytesBuilder();

  _SocketChannel(this.socket) {
    socket.listen((data) {
      _buffer.add(data);
      var all = _buffer.takeBytes();
      while (all.length >= 4) {
        final n = ByteData.sublistView(all).getUint32(0);
        if (all.length < 4 + n) break;
        _messages.add(Uint8List.fromList(all.sublist(4, 4 + n)));
        all = all.sublist(4 + n);
      }
      _buffer.add(all);
    }, onDone: _gone, onError: (Object _) => _gone());
  }

  void _gone() {
    if (_closed.isCompleted) return;
    _closed.complete();
    unawaited(_messages.close());
  }

  @override
  Stream<Uint8List> get messages => _messages.stream;

  @override
  Future<void> send(Uint8List message) async {
    if (_closed.isCompleted) throw StateError('the link is closed');
    socket.add((ByteData(4)..setUint32(0, message.length)).buffer.asUint8List());
    socket.add(message);
    await socket.flush();
  }

  @override
  Future<String> binding() async => '';

  @override
  Future<void> get closed => _closed.future;

  @override
  Future<void> close() async {
    try {
      await socket.flush();
    } catch (_) {}
    await socket.close().catchError((Object _) {});
    _gone();
  }
}

void main() {
  final base = Platform.environment['XV_DIR'];
  final role = Platform.environment['XV_ROLE'] ?? 'a';
  final updated = role == 'updated'; // (the second part: one process, both devices)
  setUpAll(AppDatabase.initFfi);

  // (direct: device to device; sealed and plain: through a cloud folder, with and without encryption)
  for (final way in ['direct', 'sealed', 'plain']) {
  test('two versions sync: $way', () async {
    final isA = role == 'a';
    final other = isA ? 'b' : 'a';
    final dir = await Directory('${base!}/$way').create(recursive: true);
    final problems = <String>[];
    void say(String s) => debugPrint('XV ${Platform.environment['XV_PAIR'] ?? ''} $way $role(${_isNew ? 'new' : 'old'}): $s');
    void check(bool ok, String what) {
      say('${ok ? 'ok     ' : 'PROBLEM'} $what');
      if (!ok) problems.add(what);
    }

    /// Like [check], for what the other version is known not to do ([limited]: this run is with such a version).
    void checkOrKnown(bool ok, String what, {required bool limited}) => ok || !limited ? check(ok, what) : say('KNOWN   $what');

    // ---- the two processes and what they tell each other
    void put(String name, Object? value) {
      final f = File('${dir.path}/$name.part')..writeAsStringSync(jsonEncode({'v': value}), flush: true);
      f.renameSync('${dir.path}/$name');
    }

    Future<Object?> get(String name) async {
      final f = File('${dir.path}/$name');
      final end = DateTime.now().add(const Duration(seconds: 100));
      while (!f.existsSync()) {
        if (File('${dir.path}/$other.failed').existsSync()) throw StateError('the other side failed');
        if (DateTime.now().isAfter(end)) throw StateError('no $name from the other side');
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      return (jsonDecode(f.readAsStringSync()) as Map)['v'];
    }

    /// Gives [mine] to the other side and takes what it gives at the same place.
    Future<Object?> swap(String name, [Object? mine]) async {
      put('$name.$role', mine);
      return get('$name.$other');
    }

    final d = await Device.create(isA ? 'Laptop' : 'Tablet', await Directory('${dir.path}/dev_$role').create(), profileId: isA ? 'aaaaaaaaaaaaaaaa' : 'bbbbbbbbbbbbbbbb');
    d.withAudio();
    if (_isNew) (d as dynamic).withHistory();
    final locks = _isNew
        ? NoteLockService(d.repo, d.files, deviceAuth: _NoDevice(), vault: _Vault()) // (as the app makes it)
        : NoteLockService(d.repo, d.files, deviceAuth: _NoDevice(), vault: _Vault(), iterations: 1000); // (the format of the release, made quickly)
    final cards = CardRepository(d.db);
    final learning = LearningRepository(d.db);
    try {
      final SyncSecret secret;
      if (isA) {
        secret = SyncSecret.create();
        put('secret', base64.encode(secret.bytes));
      } else {
        secret = SyncSecret(base64.decode(await get('secret') as String));
      }
      final room = (await secret.roomKeys()).room;
      final them = await swap('identity', {'id': d.identity.id, 'key': base64.encode(d.identity.publicKey), 'name': d.name, 'new': _isNew}) as Map;
      final mixed = them['new'] != _isNew; // (one of the two cannot read the locks of the other)
      final cannotRead = mixed && !_isNew, notRead = mixed && _isNew;
      check(true, 'the other side is there: ${them['name']}');

      // ---- a sync
      var n = 0;
      final folder = DirectoryCloudFolder(Directory('${dir.path}/cloud'));
      Future<int> cloudRun() async {
        final r = await FolderSync(
          folder: folder,
          library: d.library,
          book: d.book,
          settings: d.settings,
          deviceId: d.identity.id,
          deviceName: d.name,
          key: secret.cloudKey,
          encrypted: way == 'sealed',
          place: 'test/folder',
          layout: FolderLayout.shared,
        ).run();
        for (final p in r.problems) {
          check(false, 'cloud sync $n: $p');
        }
        return r.taken;
      }

      /// One meeting, or a run of each side on the folder (and one more of the first, so that both have seen the other). How much came in here.
      Future<int> sync({bool pairing = false}) async {
        final at = 'sync${n++}';
        await Future<void>.delayed(const Duration(milliseconds: 5));
        if (way != 'direct') {
          await swap('$at.start');
          var taken = 0;
          if (isA) {
            taken += await cloudRun();
            put('$at.1', 0);
            await get('$at.2');
            taken += await cloudRun();
            put('$at.3', 0);
          } else {
            await get('$at.1');
            taken += await cloudRun();
            put('$at.2', 0);
            await get('$at.3');
          }
          await swap('$at.end');
          return taken;
        }
        // ignore: close_sinks (the channel closes it)
        final Socket socket;
        if (isA) {
          final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
          put('$at.port', server.port);
          socket = await server.first.timeout(const Duration(seconds: 60));
        } else {
          socket = await Socket.connect(InternetAddress.loopbackIPv4, await get('$at.port') as int);
        }
        final codes = <String>[];
        final r = await d
            .session(_SocketChannel(socket), secret, room,
                offer: pairing && isA ? PairingOffer((name, code) async {
                  codes.add(code);
                  return true;
                }) : null,
                join: pairing && !isA ? PairingJoin((code) async {
                  codes.add(code);
                  return true;
                }, (id, name) async => d.profile.adopt(id, name)) : null)
            .run();
        check(r.ok, 'meeting $n ends well ${r.problem ?? ''}');
        if (pairing) {
          final theirs = await swap('$at.code', codes) as List;
          check(codes.length == 1 && theirs.length == 1 && codes.single == theirs.single, 'both show the same pairing code');
          check(r.paired, 'the new device is let in');
        }
        await swap('$at.end');
        return r.changes;
      }

      Future<Map<String, Object?>> state() async {
        final folders = {for (final f in await d.repo.listFolders()) f.id: f};
        final notes = <String, Object?>{};
        for (final row in await d.db.query('notes', orderBy: 'id')) {
          final id = row['id'] as String;
          if (row['lock_mode'] != 0) {
            notes[id] = {'locked': row['lock_mode'], 'folder': row['folder_id']};
            continue;
          }
          final x = (await d.repo.loadNote(id))!;
          notes[id] = {
            'title': x.title,
            'text': x.documentText,
            'folder': row['folder_id'],
            'fav': row['favorite'],
            'trash': row['deleted_at'] != null,
            'ink': [for (final s in x.strokes[0] ?? const <DrawingStroke>[]) s.points.length]..sort(),
            'boxes': [for (final b in x.textBoxes[0] ?? const <TextBoxWidgetModel>[]) b.text]..sort(),
          };
        }
        final media = await d.library.cards.pictureIds();
        return {
          'folders': {for (final f in folders.values) f.id: [f.name, f.parentId]},
          'notes': notes,
          'cards': [for (final c in await cards.all()) [c.card.front, c.card.back, c.schedule.reps]]..sort((x, y) => '$x'.compareTo('$y')),
          'pictures': media.toList()..sort(),
          'learn': {for (final g in await learning.groups()) g: [for (final i in await learning.list(g)) [i.id, i.data]]},
          'audio': [for (final r in await d.db.query('note_audio', columns: ['id', 'note_id', 'title'], orderBy: 'id')) '${r['note_id']}/${r['id']}/${r['title']}'],
          'settings': {for (final k in ['app_accent', 'study_plan:p1', 'course:c1', 'spell_personal']) k: await d.settings.get(k)},
        };
      }

      /// Syncs until both are done, looks that both hold the same, and that nothing more goes over afterwards.
      Future<void> settle(String what) async {
        await sync();
        await sync();
        final mine = jsonDecode(jsonEncode(await state())) as Map, theirs = await swap('state$n', mine) as Map;
        if (mixed) {
          final a = mine['notes'] as Map, b = theirs['notes'] as Map;
          for (final id in {...a.keys, ...b.keys}) {
            if ((a.containsKey(id) && b.containsKey(id)) || '${a[id] ?? b[id]}'.contains('locked:') != true) continue;
            say('KNOWN   $what: the locked note $id is on one side only');
            a.remove(id);
            b.remove(id);
          }
        }
        for (final part in mine.keys) {
          final same = jsonEncode(mine[part]) == jsonEncode(theirs[part]);
          check(same, '$what: $part the same on both${same ? '' : '\n    here:  ${jsonEncode(mine[part])}\n    there: ${jsonEncode(theirs[part])}'}');
        }
        final again = await sync();
        // (a lock that cannot be read is asked for, and counted, at every run on the folder)
        checkOrKnown(again == 0, '$what: a sync with nothing new changes nothing (changed $again)', limited: cannotRead && way != 'direct' && again <= 2);
      }

      Future<void> change(String id, void Function(dynamic note) f) async {
        final x = (await d.repo.loadNote(id))!;
        f(x);
        await d.repo.saveNote(x);
      }

      DrawingStroke line(int points) => DrawingStroke(color: Colors.black, width: 2, points: [for (var i = 0; i < points; i++) Offset(40 + i * 4.0, 40 + points + i * 2.0)]);

      // ---- 1. two libraries that never met
      final own = await d.repo.createFolder('Folder $role');
      final inner = await d.repo.createFolder('Inner $role', parentId: own);
      final note = await d.note('Note $role', '# From $role\n\nfirst line\n\nsecond line\n');
      await d.repo.moveNote(note, inner);
      await d.repo.setFavorite(note, true);
      await change(note, (x) {
        x.strokes = {0: [line(isA ? 5 : 6)]};
        x.textBoxes = {0: [TextBoxWidgetModel(id: 'box$role', position: const Offset(100, 300), initialText: 'box of $role')]};
      });
      final secretNote = await d.note('Diary $role', 'plain words of $role');
      final fresh = await d.note('Never seen $role', 'locked before the first sync');
      final trashed = await d.note('Trashed $role', 'in the trash');
      await d.repo.trashNote(trashed);
      final gone = await d.note('Gone $role', 'to be deleted');
      await d.audio!.add(note, Uint8List.fromList([...ascii.encode('RIFF'), 0, 0, 0, 0, ...ascii.encode('WAVE'), for (var i = 0; i < 400; i++) i & 255]), title: 'Lecture $role', duration: const Duration(seconds: 3));
      await cards.addAll(note, [Flashcard('Q1 $role', 'A1'), Flashcard('Q2 $role', 'A2')]);
      await cards.addAll('anki:deck', [Flashcard('Deck card $role', 'x')]);
      await cards.review((await cards.all()).first, Recall.good);
      final item = await learning.put('q:$note', 'attempt', {'score': isA ? 7 : 8, 'of': 10});
      await d.settings.set(isA ? 'study_plan:p1' : 'course:c1', jsonEncode({'id': isA ? 'p1' : 'c1', 'title': 'From $role'}));
      if (isA) await d.settings.set('app_accent', '4280391411');
      await locks.lockEncrypted(fresh, 'pass $role');
      final ids = await swap('ids', {'note': note, 'secret': secretNote, 'fresh': fresh, 'gone': gone, 'folder': own, 'item': item.id}) as Map;

      if (way == 'direct') {
        await sync(pairing: true);
        check(d.profile.id == 'aaaaaaaaaaaaaaaa', 'one profile after the pairing');
      } else {
        d.profile.id = 'aaaaaaaaaaaaaaaa';
        await d.book.add(PairedDevice(id: d.identity.id, name: d.name, publicKey: d.identity.publicKey, addedAt: 1));
        await d.book.add(PairedDevice(id: them['id'] as String, name: them['name'] as String, publicKey: base64.decode(them['key'] as String), addedAt: 1));
      }
      await settle('first sync');
      if (File('lib/devicesync/sync_library.dart').readAsStringSync().contains('peerLocks')) {
        // (0.2.2 leaves out the note that was locked here; 0.3.0 has it. Through a folder neither says what it reads.)
        final known = ((d.library as dynamic).peerLocks.value as Map)[them['id']];
        final right = mixed ? (way == 'direct' ? known == false : known is int && known > 0) : (known == true || (way != 'direct' && known == 0));
        check(right, 'this device knows whether the other one reads its locks (it says: $known)');
      }

      Future<int> lockOf(String id) async => ((await d.db.query('notes', columns: ['lock_mode'], where: 'id = ?', whereArgs: [id])).firstOrNull?['lock_mode'] as int?) ?? -1;
      checkOrKnown(await lockOf(ids['fresh'] as String) == 2, 'a note the other side had locked before the first sync is here, locked', limited: cannotRead);

      // ---- 2. each changes what the other made
      await change(ids['note'] as String, (x) {
        x.documentText = '${x.documentText}\nadded by $role\n';
        x.strokes[0].add(line(9));
      });
      await d.repo.renameFolder(ids['folder'] as String, 'Renamed by $role');
      await d.repo.deleteNote(ids['gone'] as String);
      await learning.update(ids['item'] as String, {'seen': role});
      for (final c in (await cards.all()).where((c) => c.card.front == 'Q2 $other')) {
        await cards.review(c, Recall.easy);
      }
      await settle('changes to each other');
      check((await d.text(note)).contains('added by $other'), 'the edit of the other side came back');
      check(await d.repo.loadNote(gone) == null, 'a note the other side deleted is gone here');

      // ---- 3. both change one note at the same time, in different places
      final shared = isA ? note : ids['note'] as String;
      await change(shared, (x) {
        x.documentText = isA ? x.documentText.replaceFirst('first line', 'first line, changed by a') : x.documentText.replaceFirst('second line', 'second line, changed by b');
        x.strokes[0].add(line(isA ? 11 : 13));
      });
      Future<int> versionOf(String id) async => (await d.db.query('notes', columns: ['hlc'], where: 'id = ?', whereArgs: [id])).single['hlc'] as int;
      final v = await versionOf(shared), theirV = await swap('both changed', v) as int;
      say('the versions of the two changes: $v and $theirV');
      if (v == theirV) {
        // Two changes in the same millisecond have the same version, and the sync takes them for the same note: each side would keep its own.
        // Two people cannot do that, two processes in step can: one side changes it once more.
        say('KNOWN   both changes were made in the same millisecond and have the same version');
        if (!isA) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await change(shared, (x) => x.title = '${x.title}.');
        }
        await swap('changed again');
      }
      await settle('one note changed on both');
      final texts = [for (final r in await d.db.query('notes', where: 'lock_mode = 0')) r['document_text'] as String].join('\n====\n');
      check(texts.contains('changed by a') && texts.contains('changed by b'), 'what both wrote is still there');
      // (the written document is one piece: two versions of it are both kept, the other one as a copy; ink and boxes are put together)
      await change(shared, (x) => isA ? x.strokes[0].add(line(17)) : x.textBoxes[0].first.text = 'box changed by b');
      if (!isA) await Future<void>.delayed(const Duration(milliseconds: 20));
      if (!isA) await change(shared, (x) => x.textBoxes[0].first.text = 'box changed by b!');
      await swap('ink and box changed');
      final copies = (await d.repo.listNotes()).length;
      await settle('ink changed on one side, a box on the other');
      final both = (await d.repo.loadNote(shared))!;
      check(both.strokes[0]!.any((s) => s.points.length == 17) && both.textBoxes[0]!.any((b) => b.text == 'box changed by b!'), 'both changes are in the one note');
      check((await d.repo.listNotes()).length == copies, 'and no copy was made');

      // ---- 4. handwriting shown as text (0.3.0 only) in a note that the earlier version then edits
      final looks = await d.note('Looks $role', 'typed');
      await change(looks, (x) => x.strokes = {0: [line(7)]});
      if (_isNew) {
        final ink = (await d.repo.loadNote(looks))!.strokes[0]!.single.id;
        await d.db.update('notes', {'ink_looks': jsonEncode([{'ids': [ink], 'print': 'p', 'text': 'read text', 'at': 5}])}, where: 'id = ?', whereArgs: [looks]);
        await change(looks, (x) => x.documentText = 'typed, with a look');
      }
      final theirLooks = await swap('looks', looks) as String;
      await settle('a note with handwriting shown as text');
      await change(theirLooks, (x) => x.documentText = '${x.documentText}, edited by $role');
      await settle('that note edited by the other side');
      if (_isNew) {
        final row = (await d.db.query('notes', columns: ['ink_looks', 'document_text'], where: 'id = ?', whereArgs: [looks])).single;
        check('${row['ink_looks']}'.contains('read text'), 'the handwriting is still shown as text after the other side edited the note');
        check('${row['document_text']}'.endsWith('edited by $other'), 'and that edit is there');
      }

      // ---- a page put into a notebook on the new side while the old one writes on the last page
      // Only a version that aligns pages keeps the writing on its page. Which side merges is the one that changed its note first (it
      // takes the later one): both orders, a notebook each. With the old side merging the writing ends up one page early, and nothing
      // can do anything about that here; what has to hold is that both end with the same note and everything is in it.
      if (mixed) {
        Future<String> notebook(String title) async {
          final id = await d.repo.createNote(title: title);
          await change(id, (x) => x.strokes = {0: [line(21)], 1: [line(22)], 2: [line(23)]});
          return id;
        }

        final mine = isA ? [await notebook('Old merges'), await notebook('New merges')] : <String>[];
        final theirs = await swap('notebooks', mine) as List;
        final ids = isA ? mine : theirs.cast<String>();
        await settle('two notebooks of three pages');
        Future<Map<int, int>> pages(String id) async =>
            {for (final e in (await d.repo.loadNote(id))!.strokes.entries) for (final s in e.value) s.points.length: e.key};
        Future<void> putPageIn(String id) => change(id, (x) {
              x.strokes[3] = x.strokes[2];
              x.strokes[2] = x.strokes.remove(1);
            });
        Future<void> writeOnLast(String id) => change(id, (x) => x.strokes[2].add(line(24)));
        // first changes: the old side writes in the first notebook, the new side puts a page into the second; then the other way round
        await (_isNew ? putPageIn(ids[1]) : writeOnLast(ids[0]));
        await swap('notebooks changed');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await (_isNew ? putPageIn(ids[0]) : writeOnLast(ids[1]));
        await swap('notebooks changed again');
        await settle('a page put in and writing on the last page');
        final early = await pages(ids[0]), right = await pages(ids[1]);
        check(early.length == 4 && early[21] == 0 && early[22] == 2 && early[23] == 3 && early[24] == 2, 'the old side merged: all four strokes, the new one on page ${early[24]} (2)');
        check(right.length == 4 && right[21] == 0 && right[22] == 2 && right[23] == 3 && right[24] == 3, 'the new side merged: all four strokes, the new one on the page it was written on ($right)');
        final twice = [for (final n in await d.repo.listNotes()) if (n.title.startsWith('Old merges') || n.title.startsWith('New merges')) n.title];
        check(twice.length == 2, 'and no copy of a notebook was made ($twice)');
      }

      // ---- 5. a note both have is locked on one side
      await locks.lockEncrypted(secretNote, 'pass $role');
      await sync();
      await sync();
      final theirSecret = ids['secret'] as String;
      checkOrKnown(await lockOf(theirSecret) == 2, 'a note that was locked on the other side is locked here', limited: cannotRead);
      final raw = (await d.db.query('notes', columns: ['document_text'], where: 'id = ?', whereArgs: [theirSecret])).firstOrNull?['document_text'];
      checkOrKnown(raw == null || !'$raw'.contains('plain words'), 'and its words cannot be read here any more', limited: cannotRead);
      if (await lockOf(theirSecret) == 2) {
        final opened = await locks.unlock(theirSecret, 'pass $other');
        check(opened && (await d.text(theirSecret)) == 'plain words of $other', 'it opens here with its passphrase');
        // (an edit under the lock goes back to the side that made the lock)
        await change(theirSecret, (x) => x.documentText = 'edited under the lock by $role');
        await locks.seal(theirSecret);
      }
      await swap('edited under the lock');
      await sync();
      await sync();
      final back = await locks.unlock(secretNote, 'pass $role');
      final now = back ? await d.text(secretNote) : '';
      check(back, 'the lock made here still opens here');
      // (the new side makes the lock of the old one again in its own way when it opens it: the old one cannot take the edit)
      checkOrKnown(now == 'edited under the lock by $other', 'the edit under the lock came back (it says: "$now")', limited: cannotRead || notRead);
      if (back) await locks.seal(secretNote);
      final last = await sync();
      checkOrKnown(last == 0, 'the locked notes do not go back and forth (changed $last)', limited: cannotRead);
      await swap('done');
    } catch (e, stack) {
      problems.add('stopped: $e');
      say('PROBLEM stopped: $e\n$stack');
      File('${dir.path}/$role.failed').writeAsStringSync('$e');
    } finally {
      await d.db.close();
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  }, skip: base == null || updated ? 'started by tool/cross_version/run.sh' : false, timeout: const Timeout(Duration(minutes: 6)));

  // Then both devices have this version (the earlier one was updated, with the database it had) and sync again: what the earlier version
  // could not take has to come in now.
  test('after the update of both: $way', () async {
    // (compiled by the earlier versions too, which never run this part)
    final dir = Directory('${base!}/$way');
    final problems = <String>[];
    void say(String s) => debugPrint('XV ${Platform.environment['XV_PAIR'] ?? ''} $way updated: $s');
    void check(bool ok, String what) {
      say('${ok ? 'ok     ' : 'PROBLEM'} $what');
      if (!ok) problems.add(what);
    }

    Object? read(String name) => (jsonDecode(File('${dir.path}/$name').readAsStringSync()) as Map)['v'];
    final secret = SyncSecret(base64.decode(read('secret') as String));
    final room = (await secret.roomKeys()).room;
    final devices = <String, Device>{}, locks = <String, NoteLockService>{};
    for (final role in ['a', 'b']) {
      final d = devices[role] = await Device.create(role == 'a' ? 'Laptop' : 'Tablet', Directory('${dir.path}/dev_$role'), profileId: 'aaaaaaaaaaaaaaaa');
      d.withAudio();
      if (_isNew) (d as dynamic).withHistory();
      check(d.identity.id == (read('identity.$role') as Map)['id'], 'device $role is the one it was');
      locks[role] = NoteLockService(d.repo, d.files, deviceAuth: _NoDevice(), vault: _Vault());
    }
    final a = devices['a']!, b = devices['b']!;
    addTearDown(a.db.close);
    addTearDown(b.db.close);
    for (final d in [a, b]) {
      for (final o in [a, b]) {
        await d.book.add(PairedDevice(id: o.identity.id, name: o.name, publicKey: o.identity.publicKey, addedAt: 1));
      }
    }
    Future<void> sync() async {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      if (way == 'direct') {
        final (c1, c2) = await pipe();
        final r = await Future.wait([a.session(c1, secret, room).run(), b.session(c2, secret, room).run()]);
        check(r.every((x) => x.ok), 'the meeting ends well ${r[0].problem ?? ''} ${r[1].problem ?? ''}');
        return;
      }
      for (final d in [a, b, a]) {
        final r = await FolderSync(folder: DirectoryCloudFolder(Directory('${dir.path}/cloud')), library: d.library, book: d.book, settings: d.settings, deviceId: d.identity.id, deviceName: d.name, key: secret.cloudKey, encrypted: way == 'sealed', place: 'test/folder', layout: FolderLayout.shared).run();
        check(r.problems.isEmpty, 'the run on the folder ends well ${r.problems}');
      }
    }

    await sync();
    await sync();
    Future<int> lockedOn(Device d) async => (await d.db.query('notes', columns: ['id'], where: 'lock_mode != 0')).length;
    final early = [await lockedOn(a), await lockedOn(b)];
    // (devices that sync directly tell each other only what is new; the update makes them ask for all of it once, see migration 88)
    check(early.every((n) => n >= 4), 'every lock comes in at the first sync after the update (a has ${early[0]} of 4, b ${early[1]})');
    for (final (d, other) in [(a, b), (b, a)]) {
      final known = (d.library as dynamic).peerLocks.value as Map;
      check(known[other.identity.id] == true, '${d.name} knows that ${other.name} reads its locks ($known)');
    }
    for (final maker in ['a', 'b']) {
      final ids = read('ids.$maker') as Map;
      for (final what in ['fresh', 'secret']) {
        final id = ids[what] as String;
        for (final role in ['a', 'b']) {
          final d = devices[role]!;
          final row = (await d.db.query('notes', columns: ['lock_mode', 'document_text'], where: 'id = ?', whereArgs: [id])).firstOrNull;
          check(row?['lock_mode'] == 2 && row?['document_text'] == '', 'the $what note that $maker locked is locked on $role (${row == null ? 'not there' : 'lock ${row['lock_mode']}, text "${row['document_text']}"'})');
          if (row?['lock_mode'] != 2) continue;
          final opens = await locks[role]!.unlock(id, 'pass $maker');
          final text = opens ? await d.text(id) : null;
          final expected = what == 'fresh' ? 'locked before the first sync' : 'edited under the lock by ${maker == 'a' ? 'b' : 'a'}';
          final plain = what == 'secret' && text == 'plain words of $maker'; // (the other side could not read the lock, and made no edit)
          check(opens && (text == expected || plain), 'and opens there with its passphrase (it says: "$text")');
          await locks[role]!.seal(id);
        }
      }
    }

    // Two changes with the very same version (made in the same millisecond, or counted up from the same version on two clocks that are
    // behind it): what happens to them. Written down, not judged.
    final id = await a.note('Same', 'start');
    await sync();
    await a.edit(id, 'by a');
    await b.edit(id, 'by b');
    final v = (await a.db.query('notes', columns: ['hlc'], where: 'id = ?', whereArgs: [id])).single['hlc'];
    await b.db.update('notes', {'hlc': v}, where: 'id = ?', whereArgs: [id]);
    await sync();
    await sync();
    say('KNOWN   two changes with the same version: a has "${await a.text(id)}", b has "${await b.text(id)}"');
    await a.edit(id, 'by a, again');
    await sync();
    await sync();
    Future<List<String>> all(Device d) async => [for (final r in await d.db.query('notes', where: "title LIKE 'Same%'")) '${r['document_text']}'];
    say('KNOWN   and after another change on a: a has ${await all(a)}, b has ${await all(b)}');
    expect(problems, isEmpty, reason: problems.join('\n'));
  }, skip: base == null || !updated ? 'started by tool/cross_version/run.sh' : false, timeout: const Timeout(Duration(minutes: 3)));
  }
}
