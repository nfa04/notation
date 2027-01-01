import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/collab/blind_frame.dart';
import 'package:notes/collab/collab_service.dart';
import 'package:notes/collab/invite.dart';
import 'package:notes/collab/notation_server_account.dart';
import 'package:notes/collab/notation_server_storage.dart';
import 'package:notes/collab/server_room.dart';
import 'package:notes/collab/session.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/models/canvas_models.dart';
import 'package:notes/sync/caldav_service.dart' show SecretStore;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../support/fake_notation_server.dart';
import '../support/temp_dir.dart';
import 'fake_blind_server.dart';
import 'flaky_network.dart';

class _MemSecret implements SecretStore {
  String? _v;
  @override
  Future<void> delete() async => _v = null;
  @override
  Future<String?> read() async => _v;
  @override
  Future<void> write(String value) async => _v = value;
}

class _FakeWsSink implements WebSocketSink {
  final _FakeWsSocket _s;
  _FakeWsSink(this._s);
  @override
  void add(dynamic data) {
    if (data is Uint8List) _s.onSend?.call(data);
  }
  @override
  void addError(Object error, [StackTrace? stackTrace]) {}
  @override
  Future<dynamic> addStream(Stream<dynamic> stream) => stream.forEach(add);
  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    _s.onClose?.call();
    if (!_s.incoming.isClosed) await _s.incoming.close();
  }
  @override
  Future<void> get done => _s.incoming.done;
}

class _FakeWsSocket implements WebSocketChannel {
  final StreamController<dynamic> incoming = StreamController<dynamic>();
  final Completer<void> _ready = Completer<void>()..complete();
  void Function(Uint8List data)? onSend;
  void Function()? onClose;
  @override
  late final WebSocketSink sink = _FakeWsSink(this);
  @override
  Stream<dynamic> get stream => incoming.stream;
  @override
  Future<void> get ready => _ready.future;
  @override
  int? get closeCode => null;
  Future<void> close() async {
    await sink.close();
    if (!incoming.isClosed) await incoming.close();
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  test('BlindFrame codec round-trips and rejects malformed frames', () {
    final encoded = encodeBlindFrame({'t': 'op', 'seq': 3}, Uint8List.fromList([1, 2, 3, 4]));
    final decoded = decodeBlindFrame(encoded);
    expect(decoded, isNotNull);
    expect(decoded!.header['t'], 'op');
    expect(decoded.header['seq'], 3);
    expect(decoded.payload, Uint8List.fromList([1, 2, 3, 4]));

    expect(decodeBlindFrame(Uint8List(2)), isNull);
    expect(decodeBlindFrame(Uint8List.fromList([0, 0, 0, 0])), isNull);
    expect(decodeBlindFrame(Uint8List.fromList([0, 0, 0, 10, 123, 125])), isNull);
    expect(decodeBlindFrame(Uint8List.fromList([0, 1, 0, 1, 123, 125])), isNull);
  });

  group('Blind guest mode protocol', () {
    late Directory dir;
    late FakeBlindServer server;
    late SessionInvite invite;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('blind_room_');
      server = FakeBlindServer(snapshotIntervalOps: 4);
      invite = SessionInvite.create('ws://localhost:1', random: Random(7));
    });

    tearDown(() => deleteTreeSync(dir));

    Future<(CollabSession, Screen, BlindClientLink)> joinPeer(String name, {int snapshotEvery = 4}) async {
      final link = BlindClientLink(server, Random(1));
      final screen = Screen(dir);
      final welcomed = Completer<Welcome>();
      final session = await CollabSession.joinBlind(
        invite,
        link,
        name: name,
        onWelcome: welcomed.complete,
        imageSaver: screen.binding.saveImage,
        timings: CollabTimings(collectTextsAfter: 5, snapshotEveryOps: snapshotEvery),
      );
      final w = await welcomed.future.timeout(const Duration(seconds: 5));
      screen.note
        ..title = w.note.title
        ..strokes = w.note.strokes
        ..textBoxes = w.note.textBoxes;
      session.attach(screen.binding);
      await waitUntil(() => session.state == SessionState.live, '$name live');
      return (session, screen, link);
    }

    test('server sees only opaque ciphertext, snapshots prune op log, and resume recovers both incrementally and post-prune', () async {
      final (a, sa, la) = await joinPeer('Alice');
      final (b, sb, lb) = await joinPeer('Bob');
      addTearDown(() async {
        await a.end();
        a.dispose();
        await b.end();
        b.dispose();
      });

      final s1 = sa.draw('Alice', 0, y: 10);
      a.localChanged();
      await waitUntil(() => sb.strokeIds.contains(s1), 's1 on Bob');

      // Server wire frames never reveal stroke ids in plaintext.
      expect(server.allWireFrames.any((f) => utf8.decode(f, allowMalformed: true).contains(s1)), isFalse);

      // Bob drops, Alice emits one op -> incremental resume catches up without snapshot.
      final seqAtDrop = b.blindLink.lastSeq;
      lb.down = true;
      await lb.cut();
      await waitUntil(() => a.participants.length == 1, 'Alice sees Bob leave');

      final s2 = sa.draw('Alice', 0, y: 20);
      a.localChanged();
      await waitUntil(() => server.currentSeq > seqAtDrop, 's2 sequenced');
      final seqBeforePrune = server.currentSeq;

      lb.down = false;
      b.wake();
      await waitUntil(() => b.state == SessionState.live && sb.strokeIds.contains(s2), 'Bob resumed incrementally');
      expect(server.snapshotSeq, lessThan(seqBeforePrune));

      // Now Bob drops again while Alice draws enough ops to trigger snapshot + op-log prune.
      lb.down = true;
      await lb.cut();
      await waitUntil(() => a.participants.length == 1, 'Alice sees Bob leave again');

      final expected = <String>{s1, s2};
      for (var i = 0; i < 6; i++) {
        expected.add(sa.draw('Alice', 0, y: 30.0 + i * 5));
        a.localChanged();
        await Future<void>.delayed(const Duration(milliseconds: 140));
      }
      await waitUntil(() => server.snapshotSeq > 0 && server.opLog.every((o) => o.seq > server.snapshotSeq), 'snapshot pruned log');

      lb.down = false;
      b.wake();
      await waitUntil(() => b.state == SessionState.live && sb.strokeIds.containsAll(expected), 'Bob caught up post-prune');
      expect(sb.strokeIds, expected);
    });

    group('changes the server left out (its queue for a peer was full)', () {
      late CollabSession a, b;
      late Screen sa, sb;
      setUp(() async {
        (a, sa, _) = await joinPeer('Alice', snapshotEvery: 100);
        (b, sb, _) = await joinPeer('Bob', snapshotEvery: 100);
        // each sends a change of its own after it came in: those are over before any is left out
        final first = sa.draw('Alice', 0);
        a.localChanged();
        await waitUntil(() => sb.strokeIds.contains(first), 'Bob has the first line');
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await waitUntil(() => a.blindLink.lastSeq == server.currentSeq && b.blindLink.lastSeq == server.currentSeq, 'both have everything');
      });
      tearDown(() async {
        await a.end();
        a.dispose();
        await b.end();
        b.dispose();
      });

      /// Alice draws a line of its own change on the server.
      Future<String> draw() async {
        final before = server.currentSeq;
        final id = sa.draw('Alice', 0);
        a.localChanged();
        await waitUntil(() => server.currentSeq > before, 'the line is on the server');
        return id;
      }

      test('are asked for again when a later change comes', () async {
        server.leaveOut[b.site] = 2;
        final all = {await draw(), await draw(), await draw()};
        await waitUntil(() => sb.strokeIds.containsAll(all), () => 'Bob has all lines, not only ${sb.strokeIds}');
        await waitUntil(() => b.state == SessionState.live && b.blindLink.lastSeq == server.currentSeq, 'Bob is back');
        final after = await draw();
        await waitUntil(() => sb.strokeIds.contains(after), 'and gets what comes next');
      });

      test('are asked for again when the server takes a change made here', () async {
        server.leaveOut[b.site] = 1;
        final missed = await draw();
        final own = sb.draw('Bob', 0);
        b.localChanged();
        await waitUntil(() => sb.strokeIds.contains(missed), "Bob has Alice's line");
        await waitUntil(() => sa.strokeIds.contains(own), "Alice has Bob's");
      });

      test('and that it does not have any more are asked for once: the session goes on', () async {
        server
          ..keepsSnapshots = false // (the line would come back with one)
          ..leaveOut[b.site] = 1;
        final lost = await draw();
        server.opLog.removeWhere((o) => o.seq == server.currentSeq);
        final next = await draw();
        await waitUntil(() => b.state == SessionState.live && sb.strokeIds.contains(next), 'Bob has the next line');
        final channel = b.blindLink.channel;
        final last = await draw();
        await waitUntil(() => sb.strokeIds.contains(last), 'and the one after it');
        expect(sb.strokeIds, isNot(contains(lost)));
        expect(b.blindLink.channel, same(channel), reason: 'the link is not made again and again');
      });
    });

    test('watermark-driven text CRDT collection frees deleted tombstones across all peers', () async {
      final (a, sa, _) = await joinPeer('Alice', snapshotEvery: 100);
      final (b, sb, _) = await joinPeer('Bob', snapshotEvery: 100);
      addTearDown(() async {
        await a.end();
        a.dispose();
        await b.end();
        b.dispose();
      });

      final box = TextBoxWidgetModel(id: 't1', position: Offset.zero, initialText: 'abcdefghij');
      sa.note.textBoxes[0] = [box];
      a.localChanged();
      await waitUntil(() => (sb.note.textBoxes[0]?.length ?? 0) == 1, 'box arrives at Bob');

      // Delete characters so deletedInTexts exceeds collectTextsAfter (5).
      box.text = 'ab';
      a.localChanged();

      await waitUntil(
        () => a.replica.textCollections > 0 && b.replica.textCollections > 0,
        'watermark triggered text collection on both peers',
      );
      expect(a.replica.deletedInTexts, 0);
      expect(b.replica.deletedInTexts, 0);
      expect(sa.note.textBoxes[0]!.first.text, 'ab');
      expect(sb.note.textBoxes[0]!.first.text, 'ab');
    });
  });

  group('NotationServerStorage + CollabService blind & fallback', () {
    const cheap = ServerKdf(memoryKiB: 64, iterations: 1, parallelism: 1);
    const address = 'https://notes.example.org';

    test('blind account derives key locally and transparent fallback uses server secret on /api/blind-room', () async {
      final server = FakeNotationServer();
      final dio = Dio()..httpClientAdapter = server;
      final storage = NotationServerStorage(null, secret: _MemSecret(), dio: dio, account: NotationServerAccount(dio: dio, kdf: cheap));
      final supportDir = Directory.systemTemp.createTempSync('blind_srv_support_');
      addTearDown(() => deleteTreeSync(supportDir));
      final db = await AppDatabase.open(path: ':memory:');
      addTearDown(db.close);
      final service = CollabService(NoteRepository(db), builtInServer: '', supportDirectory: () async => supportDir);
      addTearDown(service.dispose);

      // 1. Blind account
      final lBlind = await storage.account.register(address: address, invite: 'good-invite', username: 'alice', password: 'pw', mode: 'blind', deviceName: 'Phone');
      await storage.save(address, lBlind.session);
      final cloudKey = Uint8List.fromList(List.generate(32, (i) => i + 50));
      final blindServer = FakeBlindServer();
      Uri? seenUri;
      final attempt1 = await service.joinServerRoom(
        storage,
        'blind/n1',
        blindKey: cloudKey,
        opener: (u, _) {
          seenUri = u;
          final ws = _FakeWsSocket();
          final ch = blindServer.acceptConnection();
          ws.onSend = (d) => unawaited(ch.send(d));
          ws.onClose = () => unawaited(ch.close());
          ch.messages.listen((m) {
            if (!ws.incoming.isClosed) ws.incoming.add(m);
          });
          return ws;
        },
      );
      await waitUntil(() => attempt1.noteId != null, 'blind server room joined');
      expect(seenUri.toString(), 'wss://notes.example.org/api/blind-room/blind/n1');
      expect(attempt1.invite.secret, await deriveBlindRoomKey(cloudKey, 'blind/n1'));
      expect(attempt1.session!.isBlind, isTrue);
      await attempt1.session!.end();
      attempt1.session!.dispose();

      // 2. Transparent account falling back to blind mode on worker mismatch
      await storage.remove();
      server.invites.add('good-invite');
      server.fallbackReason = 'version_mismatch';
      final lTrans = await storage.account.register(address: address, invite: 'good-invite', username: 'bob', password: 'pw', mode: 'transparent', deviceName: 'Laptop');
      await storage.save(address, lTrans.session);

      final inv = await storage.account.roomInvite(address, storage.token!, 'notes/a.uninote');
      expect(inv.mode, 'blind');
      expect(inv.fallback, isTrue);
      expect(inv.fallbackReason, 'version_mismatch');
      expect(inv.roomPath, '/api/blind-room/notes/a.uninote');
      expect(inv.secret, server.roomSecret);

      Uri? fallbackUri;
      final attempt2 = await service.joinServerRoom(
        storage,
        'notes/a.uninote',
        opener: (u, _) {
          fallbackUri = u;
          final ws = _FakeWsSocket();
          final ch = blindServer.acceptConnection();
          ws.onSend = (d) => unawaited(ch.send(d));
          ws.onClose = () => unawaited(ch.close());
          ch.messages.listen((m) {
            if (!ws.incoming.isClosed) ws.incoming.add(m);
          });
          return ws;
        },
      );
      await waitUntil(() => attempt2.noteId != null, 'fallback blind room joined');
      expect(fallbackUri.toString(), 'wss://notes.example.org/api/blind-room/notes/a.uninote');
      expect(attempt2.invite.secret, server.roomSecret);
      expect(attempt2.session!.isBlind, isTrue);
      await attempt2.session!.end();
      attempt2.session!.dispose();
    });
  });
}
