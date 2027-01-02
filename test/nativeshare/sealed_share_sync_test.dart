import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/cloud_folder.dart' show CloudCapabilities;
import 'package:notation_content/collab/invite.dart';
import 'package:notes/collab/notation_server_account.dart';
import 'package:notes/collab/notation_server_storage.dart' show NotationServerStorage;
import 'package:notation_content/collab/session.dart';
import 'package:notes/collab/share_crypto.dart' as share_crypto;
import 'package:notes/collab/share_crypto.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/nativeshare/native_share_provider.dart';
import 'package:notes/nativeshare/native_share_service.dart';
import 'package:notes/nativeshare/share_model.dart';
import 'package:notes/nativeshare/shared_folder_sync.dart';

import '../collab/fake_blind_server.dart';
import '../collab/flaky_network.dart';
import '../devicesync/harness.dart';
import '../support/temp_dir.dart';
import 'fake_share_provider.dart';

class _SealedFakeHub extends FakeShareHub {
  final Map<String, Uint8List> profileSecrets;
  final Map<String, String> wrappedKeys = {};

  _SealedFakeHub(this.profileSecrets);

  @override
  _SealedFakeProvider as(String user) => _SealedFakeProvider(this, user);
}

class _SealedFakeProvider extends FakeShareProvider {
  _SealedFakeHub get sealedHub => hub as _SealedFakeHub;

  _SealedFakeProvider(super.hub, super.user);

  @override
  String get id => 'notation-server';

  @override
  bool get sealsShares => true;

  @override
  CloudCapabilities get capabilities => NotationServerStorage.capabilities;

  @override
  Future<ProviderShare> share(String place, SharePerson person, ShareRole role, {Uint8List? shareKey}) async {
    final s = await super.share(place, person, role, shareKey: shareKey);
    if (shareKey != null) {
      final pub = await deriveAccountSharePublicKey(sealedHub.profileSecrets[person.id]!);
      sealedHub.wrappedKeys[s.id] = b64u(await wrapShareKey(pub, shareKey));
    }
    return s;
  }

  @override
  Future<List<IncomingShare>> incoming() async {
    final list = await super.incoming();
    return [
      for (final s in list)
        IncomingShare(
          id: s.id,
          name: s.name,
          owner: s.owner,
          role: s.role,
          pending: s.pending,
          roleKnown: s.roleKnown,
          place: s.place,
          wrappedKey: sealedHub.wrappedKeys[s.id],
          sealed: sealedHub.wrappedKeys.containsKey(s.id),
        ),
    ];
  }

  @override
  Future<IncomingShare> accept(IncomingShare share) async {
    final s = await super.accept(share);
    return IncomingShare(
      id: s.id,
      name: s.name,
      owner: s.owner,
      role: s.role,
      pending: s.pending,
      roleKnown: s.roleKnown,
      place: s.place,
      wrappedKey: sealedHub.wrappedKeys[s.id] ?? share.wrappedKey,
      sealed: sealedHub.wrappedKeys.containsKey(s.id) || share.sealed,
    );
  }

  @override
  Future<Uint8List?> unwrapShareKey(IncomingShare share) async {
    final wk = share.wrappedKey;
    if (!share.sealed || wk == null) return null;
    final pair = await deriveAccountShareKeyPair(sealedHub.profileSecrets[user]!);
    return share_crypto.unwrapShareKey(pair, unb64u(wk));
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Device aliceDev, bobDev;
  late _SealedFakeHub hub;
  late NativeShareService alice, bob;

  NativeShareService serviceOf(Device d, String user) => NativeShareService(
        db: d.db,
        settings: d.settings,
        library: d.library,
        providers: [hub.as(user)],
        deviceId: () => d.identity.id,
        deviceName: () => d.name,
        identity: () => d.identity,
        every: const Duration(hours: 1),
        afterChange: const Duration(hours: 1),
        lookEvery: Duration.zero,
        retryDelays: const [],
      );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sealed_share_sync_');
    aliceDev = await Device.create('alice-laptop', root);
    bobDev = await Device.create('bob-laptop', root);
    hub = _SealedFakeHub({
      'alice': Uint8List.fromList(List.generate(32, (i) => i + 10)),
      'bob': Uint8List.fromList(List.generate(32, (i) => i + 90)),
    });
    alice = serviceOf(aliceDev, 'alice');
    bob = serviceOf(bobDev, 'bob');
    await alice.load();
    await bob.load();
  });

  tearDown(() async {
    alice.dispose();
    bob.dispose();
    await aliceDev.db.close();
    await bobDev.db.close();
    await deleteTree(root);
  });

  const bobP = SharePerson('bob', 'Bob');

  test('sealed share encrypts descriptor, participants, and files while syncing both ways', () async {
    final noteId = await aliceDev.note('TopSecretTitle', 'confidential equation E=mc^2');
    final share = await alice.shareNote(noteId, alice.usable.single, bobP, ShareRole.editor);

    expect(share.isSealed, isTrue);
    expect(share.shareKey, isNotNull);
    expect(alice.isShared(ShareKind.note, noteId), isTrue);

    // Every stored file in the shared folder must be opaque ciphertext (no plaintext title, body, or plain ShareDescriptor).
    final storedFiles = hub.folderOf('alice', share.place).files;
    expect(storedFiles.containsKey(ShareDescriptor.fileName), isTrue);
    expect(ShareDescriptor.decode(storedFiles[ShareDescriptor.fileName]), isNull);
    for (final entry in storedFiles.entries) {
      final asText = utf8.decode(entry.value, allowMalformed: true);
      expect(asText, isNot(contains('TopSecretTitle')));
      expect(asText, isNot(contains('confidential equation')));
      expect(asText, isNot(contains('alice-laptop')));
    }

    // Bob discovers, unwraps the key, accepts, and syncs down the note.
    await bob.refreshIncoming();
    expect(bob.pending.single.share.sealed, isTrue);
    final bobShare = await bob.accept(bob.pending.single);
    expect(bobShare.isSealed, isTrue);
    expect(bobShare.shareKey, share.shareKey);
    await bob.syncShare(bobShare.id);
    expect(bob.statusOf(bobShare.id).problem, isNull);
    expect(await bobDev.text(noteId), 'confidential equation E=mc^2');

    // Both Alice and Bob resolve the same relative blind room path via serverShareForNote.
    final aliceTarget = await alice.serverShareForNote(noteId);
    final bobTarget = await bob.serverShareForNote(noteId);
    expect(aliceTarget?.relPath, 'blind/$noteId');
    expect(bobTarget?.relPath, 'blind/$noteId');

    // Bob edits and syncs back; Alice sees the edit.
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await bobDev.edit(noteId, 'updated sealed note');
    await bob.syncNow();
    await alice.syncNow();
    expect(await aliceDev.text(noteId), 'updated sealed note');
  });

  test('owner and grantee converge live in a shared blind room using deriveSharedBlindRoomKey', () async {
    final shareKey = randomShareKey();
    final roomSecret = await deriveSharedBlindRoomKey(shareKey, 'note-42');
    final server = FakeBlindServer(snapshotIntervalOps: 4);
    final invite = SessionInvite('ws://localhost:1', roomSecret);
    final dir = Directory.systemTemp.createTempSync('sealed_live_room_');
    addTearDown(() => deleteTreeSync(dir));

    Future<(CollabSession, Screen)> joinPeer(String name) async {
      final link = BlindClientLink(server, Random(1));
      final screen = Screen(dir);
      final welcomed = Completer<Welcome>();
      final session = await CollabSession.joinBlind(
        invite,
        link,
        name: name,
        onWelcome: welcomed.complete,
        imageSaver: screen.binding.saveImage,
      );
      final w = await welcomed.future.timeout(const Duration(seconds: 5));
      screen.note
        ..title = w.note.title
        ..strokes = w.note.strokes
        ..textBoxes = w.note.textBoxes;
      session.attach(screen.binding);
      await waitUntil(() => session.state == SessionState.live, '$name live');
      return (session, screen);
    }

    final (a, sa) = await joinPeer('Alice');
    final (b, sb) = await joinPeer('Bob');
    addTearDown(() async {
      await a.end();
      a.dispose();
      await b.end();
      b.dispose();
    });

    final s1 = sa.draw('Alice', 0, y: 12);
    a.localChanged();
    await waitUntil(() => sb.strokeIds.contains(s1), 'Bob receives Alice stroke');

    final s2 = sb.draw('Bob', 0, y: 24);
    b.localChanged();
    await waitUntil(() => sa.strokeIds.contains(s2), 'Alice receives Bob stroke');

    expect(sa.strokeIds, containsAll([s1, s2]));
    expect(sb.strokeIds, containsAll([s1, s2]));
  });
}
