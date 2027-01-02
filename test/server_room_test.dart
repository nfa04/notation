import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/cloud_folder.dart';
import 'package:notes/collab/collab_service.dart';
import 'package:notation_content/collab/invite.dart';
import 'package:notes/collab/notation_server_account.dart';
import 'package:notes/collab/notation_server_storage.dart';
import 'package:notes/collab/reconnecting_socket.dart';
import 'package:notes/collab/server_room.dart';
import 'package:notation_content/collab/session.dart';
import 'package:notation_content/collab/transport.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/devicesync/server_profile_adoption.dart';
import 'package:notes/sync/caldav_service.dart' show SecretStore;
// ignore: depend_on_referenced_packages
import 'package:stream_channel/stream_channel.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'collab/flaky_network.dart' show Screen, waitUntil;
import 'support/fake_notation_server.dart';
import 'support/temp_dir.dart';

/// A WebSocket that is a pair of controllers: what the test pushes arrives as the server's frames, what the app sends is kept.
class FakeSocket extends StreamChannelMixin<dynamic> implements WebSocketChannel {
  final incoming = StreamController<dynamic>();
  final sent = <dynamic>[];
  final _ready = Completer<void>();
  @override
  String? protocol;
  @override
  int? closeCode;
  @override
  String? closeReason;
  void Function(Uint8List data)? onSend;
  void Function()? onClose;
  int? closedByClient;
  late final WebSocketSink _sink = _Sink(this);

  @override
  Future<void> get ready => _ready.future;
  void open() => _ready.complete();
  void refuse(Object e) => _ready.completeError(e);

  @override
  Stream<dynamic> get stream => incoming.stream;

  @override
  WebSocketSink get sink => _sink;

  void serverClose(int code) {
    closeCode = code;
    onClose?.call();
    if (!incoming.isClosed) incoming.close();
  }

  Future<void> close() => _sink.close();
}

class _Sink implements WebSocketSink {
  final FakeSocket s;
  _Sink(this.s);
  @override
  void add(dynamic data) {
    s.sent.add(data);
    if (data is List<int>) s.onSend?.call(Uint8List.fromList(data));
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}
  @override
  Future<void> addStream(Stream<dynamic> stream) => stream.forEach(add);
  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    s.closedByClient = closeCode;
    s.onClose?.call();
    if (!s.incoming.isClosed) await s.incoming.close();
  }

  @override
  Future<void> get done => Future.value();
}

const cheap = ServerKdf(memoryKiB: 64, iterations: 1);

class _Secret implements SecretStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

void main() {
  setUpAll(AppDatabase.initFfi);
  final uri = Uri.parse('wss://notes.example.org/api/room/notes/a.uninote');

  group('ServerRoomChannel', () {
    test('frames go both ways unchanged, the token is the subprotocol, a text frame is dropped', () async {
      final sock = FakeSocket();
      Uri? seenUri;
      Iterable<String>? seenProtocols;
      final opening = ServerRoomChannel.open(uri, 'tok1', opener: (u, p) {
        seenUri = u;
        seenProtocols = p.toList();
        return sock;
      });
      sock.open();
      final ch = await opening;
      expect(seenUri, uri);
      expect(seenProtocols, ['notation-token.tok1']);
      final got = <Uint8List>[];
      ch.messages.listen(got.add);
      final bytes = Uint8List.fromList([0, 1, 2, 255, 254]);
      await ch.send(bytes);
      expect(sock.sent.single, bytes);
      sock.incoming.add(Uint8List.fromList([9, 8, 7]));
      sock.incoming.add(<int>[1, 2]);
      sock.incoming.add('a text frame');
      await Future<void>.delayed(Duration.zero);
      expect(got, [Uint8List.fromList([9, 8, 7]), Uint8List.fromList([1, 2])]);
      await ch.close();
      expect(sock.closedByClient, 1000);
      await ch.closed;
      await expectLater(ch.send(bytes), throwsStateError);
    });

    test('a close with 1013 is told as "try again"; the refusals of the upgrade get words', () async {
      final sock = FakeSocket();
      final f = ServerRoomChannel.open(uri, 't', opener: (_, _) => sock);
      sock.open();
      final ch = await f;
      sock.serverClose(1013);
      await ch.closed;
      expect(ch.serverAskedToRetry, isTrue);

      for (final (status, retry, code) in [(409, false, 'blind_account'), (503, true, null), (401, false, null), (404, false, null), (429, true, null)]) {
        final s = FakeSocket()..refuse(WebSocketChannelException('WebSocketChannelException: WebSocketException: Connection to \'$uri\' was not upgraded to websocket, HTTP status code: $status'));
        await expectLater(
            ServerRoomChannel.open(uri, 't', opener: (_, _) => s),
            throwsA(isA<ServerRoomException>().having((e) => e.status, 'status', status).having((e) => e.retry, 'retry', retry).having((e) => e.code, 'code', code)));
      }
    });
  });

  group('ServerRoomJoin', () {
    test('a link that ended with 1013 is made again only after the restart wait; "service unavailable" is tried again', () async {
      final sockets = <FakeSocket>[];
      var calls = 0;
      final join = ServerRoomJoin(uri, () => 'tok', restartWait: const Duration(milliseconds: 150), attempts: 3, opener: (_, _) {
        final s = FakeSocket();
        sockets.add(s);
        calls++;
        if (calls == 2 || calls == 3) {
          s.refuse(WebSocketChannelException('HTTP status code: 503'));
        } else {
          s.open();
        }
        return s;
      });
      final a = await join.connect() as ServerRoomChannel;
      sockets.first.serverClose(1013);
      await a.closed;
      final t = Stopwatch()..start();
      final b = await join.connect();
      expect(t.elapsedMilliseconds, greaterThanOrEqualTo(140)); // (the wait, then two 503s with their own short waits)
      expect(calls, 4);
      await b.close();
    });

    test('no token: asks to sign in; a refusal that will not change is not tried again', () async {
      var calls = 0;
      await expectLater(ServerRoomJoin(uri, () => null, opener: (_, _) => FakeSocket()).connect(), throwsA(isA<ServerRoomException>().having((e) => e.status, 'status', 401)));
      final j = ServerRoomJoin(uri, () => 't', opener: (_, _) {
        calls++;
        return FakeSocket()..refuse(WebSocketChannelException('HTTP status code: 409'));
      });
      await expectLater(j.connect(), throwsA(isA<ServerRoomException>().having((e) => e.code, 'code', 'blind_account')));
      expect(calls, 1);
    });
  });

  group('a guest through the channel to the real host', () {
    // The "server": every socket the guest opens is wired to a new in-process pipe to the real HostDesk of a CollabSession host.
    late LoopbackHub hub;
    late SessionInvite invite;
    late Screen hostScreen, guestScreen;
    late CollabSession host;
    late List<FakeSocket> sockets;
    late List<Uint8List> onWire;
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('server_room_');
      hub = LoopbackHub();
      invite = SessionInvite.create('wss://notes.example.org');
      hostScreen = Screen(dir);
      guestScreen = Screen(dir);
      host = CollabSession.host(invite, hub.host, hostScreen.binding, name: 'Anna')..trust = (_) => true; // (the server lets its owner's devices in)
      sockets = [];
      onWire = [];
    });
    tearDown(() async {
      await host.end();
      host.dispose();
      deleteTreeSync(dir);
    });

    RoomSocketOpener opener() => (u, p) {
          final s = FakeSocket();
          sockets.add(s);
          hub.guest.connect().then((pipe) {
            pipe.messages.listen((m) {
              onWire.add(m);
              if (!s.incoming.isClosed) s.incoming.add(m);
            });
            s.onSend = (d) {
              onWire.add(d);
              pipe.send(d);
            };
            s.onClose = () => pipe.close();
            pipe.closed.then((_) {
              if (!s.incoming.isClosed) s.incoming.close();
            });
            s.open();
          });
          return s;
        };

    test('joins, the strokes go both ways, and after a close with 1013 it comes back by itself and gets what it missed', () async {
      final welcomed = Completer<Welcome>();
      final transport = ServerRoomJoin(uri, () => 'tok', opener: opener(), restartWait: const Duration(milliseconds: 20));
      final guest = await CollabSession.join(invite, transport, name: 'Anna (phone)', onWelcome: welcomed.complete, imageSaver: guestScreen.binding.saveImage);
      addTearDown(() async {
        await guest.end();
        guest.dispose();
      });
      final w = await welcomed.future.timeout(const Duration(seconds: 5));
      guestScreen.note
        ..title = w.note.title
        ..strokes = w.note.strokes;
      guest.attach(guestScreen.binding);
      await waitUntil(() => guest.state == SessionState.live, 'live');

      final a = hostScreen.draw('host', 0);
      host.localChanged();
      await waitUntil(() => guestScreen.strokeIds.contains(a), 'the host stroke arrives');
      final b = guestScreen.draw('guest', 0, y: 40);
      guest.localChanged();
      await waitUntil(() => hostScreen.strokeIds.contains(b), 'the guest stroke arrives');
      expect(onWire, isNotEmpty);
      // (what went over the sockets are the sealed session frames: nothing in the clear)
      expect(onWire.any((m) => utf8.decode(m, allowMalformed: true).contains('guest-')), isFalse);

      // the worker restarts: the server closes with 1013
      final c = hostScreen.draw('host', 0, y: 80);
      sockets.first.serverClose(1013);
      host.localChanged();
      await waitUntil(() => sockets.length >= 2 && guest.state == SessionState.live && guestScreen.strokeIds.contains(c), 'back in and caught up', timeout: const Duration(seconds: 30));
      expect(guestScreen.strokeIds, hostScreen.strokeIds);
    });
  });

  group('CollabService.joinServerRoom and the account', () {
    late FakeNotationServer server;
    late NotationServerStorage storage;
    late _Secret secret;
    const address = 'https://notes.example.org';

    setUp(() {
      server = FakeNotationServer();
      final dio = Dio()..httpClientAdapter = server;
      secret = _Secret();
      storage = NotationServerStorage(null, secret: secret, dio: dio, account: NotationServerAccount(dio: dio, kdf: cheap));
    });

    Future<ServerLogin> signUp(String mode, {Uint8List? profileSecret}) async {
      final l = await storage.account.register(
          address: address, invite: 'good-invite', username: 'alice', password: 'pw', mode: mode, deviceName: 'Pixel', profileSecret: profileSecret);
      await storage.save(address, l.session);
      return l;
    }

    test('offered to a signed-in account when the server lists transparent_rooms or blind_rooms', () async {
      expect(storage.roomsPossible, isFalse);
      await signUp('blind');
      expect(storage.roomsPossible, isTrue);
      await storage.requireRooms();
      await storage.remove();
      server.invites.add('good-invite');
      server.users.clear();
      await signUp('transparent');
      expect(storage.roomsPossible, isTrue);
      await storage.requireRooms();
      server.features = ['accounts', 'store'];
      await expectLater(storage.requireRooms(), throwsA(isA<ServerException>()));
    });

    test('joinServerRoom asks the invite, builds the room address and sends the token as subprotocol', () async {
      await signUp('transparent');
      final db = await AppDatabase.open(path: ':memory:');
      addTearDown(db.close);
      final service = CollabService(NoteRepository(db), builtInServer: '');
      addTearDown(service.dispose);
      Uri? seen;
      Iterable<String>? protocols;
      final attempt = await service.joinServerRoom(storage, '/notes/a.uninote', opener: (u, p) {
        seen = u;
        protocols = p.toList();
        return FakeSocket()..refuse(WebSocketChannelException('HTTP status code: 404'));
      });
      await attempt.finished;
      expect(seen.toString(), 'wss://notes.example.org/api/room/notes/a.uninote');
      expect(protocols, ['notation-token.${storage.token}']);
      expect(attempt.invite.secret, server.roomSecret);
      expect(attempt.error, isNotNull); // (no such note: the words of the refusal)
    });

    test('a sealed account needs a blindKey and derives its room secret locally for /api/blind-room', () async {
      await signUp('blind');
      final db = await AppDatabase.open(path: ':memory:');
      addTearDown(db.close);
      final service = CollabService(NoteRepository(db), builtInServer: '');
      addTearDown(service.dispose);
      await expectLater(service.joinServerRoom(storage, 'blind/n1'), throwsA(isA<ServerException>()));

      final cloudKey = Uint8List.fromList(List.generate(32, (i) => i + 10));
      Uri? seen;
      final attempt = await service.joinServerRoom(storage, 'blind/n1', blindKey: cloudKey, opener: (u, p) {
        seen = u;
        return FakeSocket()..refuse(WebSocketChannelException('HTTP status code: 404'));
      });
      await attempt.finished;
      expect(seen.toString(), 'wss://notes.example.org/api/blind-room/blind/n1');
      expect(attempt.invite.secret, await deriveBlindRoomKey(cloudKey, 'blind/n1'));
    });

    test('login FAILS when the keybag cannot be opened, and the new token is revoked again', () async {
      await signUp('blind', profileSecret: Uint8List.fromList(List.generate(32, (i) => i)));
      final before = server.tokens.length;
      server.keybagFails = true;
      await expectLater(storage.account.login(address: address, username: 'alice', password: 'pw', deviceName: 'Laptop'), throwsA(isA<ServerException>()));
      expect(server.tokens.length, before); // (the token made for the failed login is gone)
      server.keybagFails = false;
      // a keybag sealed with another password's key does not open either
      server.users['alice']!['keybag'] = base64Url.encode(List.generate(60, (i) => i)).replaceAll('=', '');
      await expectLater(storage.account.login(address: address, username: 'alice', password: 'pw', deviceName: 'Laptop'), throwsA(isA<ServerException>()));
      // an empty keybag (made by the admin) is fine: no secret yet
      server.users['alice']!['keybag'] = '';
      expect((await storage.account.login(address: address, username: 'alice', password: 'pw', deviceName: 'Laptop')).profileSecret, isNull);
    });

    test('the device token is only for the own server and only for /api', () async {
      await signUp('blind');
      final t = storage.token;
      expect(storage.tokenFor(Uri.parse('wss://notes.example.org/api/sync/abc')), t);
      expect(storage.tokenFor(Uri.parse('wss://notes.example.org/live/abc')), isNull);
      expect(storage.tokenFor(Uri.parse('wss://evil.example.com/api/sync/abc')), isNull);
      expect(storage.signalAddress, 'wss://notes.example.org/api');
      expect(storage.isSignalAddress('wss://notes.example.org/api/'), isTrue);
      expect(storage.isSignalAddress('wss://other.org'), isFalse);
    });
  });

  group('the sync room connects with the token', () {
    test('ReconnectingSocket sends notation-token.<token> to the own server and nothing to another', () async {
      final opened = <(Uri, Iterable<String>?)>[];
      ReconnectingSocket.tokenFor = (u) => u.host == 'notes.example.org' ? 'abc' : null;
      addTearDown(() => ReconnectingSocket.tokenFor = null);
      Future<void> tryServer(String url) async {
        final s = ReconnectingSocket(
          address: () async => Uri.parse(url),
          persistent: false,
          onFrame: (_, _) {},
          connector: (u, p) {
            opened.add((u, p?.toList()));
            return FakeSocket()..open();
          },
        );
        await s.connect();
        await s.close();
      }

      await tryServer('wss://notes.example.org/api/sync/00ff');
      await tryServer('wss://other.example.org/sync/00ff');
      expect(opened[0].$2, ['notation-token.abc']);
      expect(opened[1].$2, isNull);
    });
  });

  group('adopting the profile secret of the keybag', () {
    final mine = Uint8List.fromList(List.generate(32, (i) => i));
    final theirs = Uint8List.fromList(List.generate(32, (i) => 100 + i));

    Future<(ProfileAdoption, List<String>)> run(Uint8List? secret, Uint8List? current, {bool yes = true}) async {
      final log = <String>[];
      final r = await adoptServerProfile(
        secret: secret,
        current: current,
        confirmReplace: () async {
          log.add('ask');
          return yes;
        },
        leave: () async => log.add('leave'),
        join: (s) async => log.add('join'),
      );
      return (r, log);
    }

    test('no profile here: joined without asking; the same one: nothing; none in the keybag: nothing', () async {
      var r = await run(theirs, null);
      expect(r.$1, ProfileAdoption.joined);
      expect(r.$2, ['join']);
      r = await run(mine, Uint8List.fromList(mine));
      expect(r.$1, ProfileAdoption.same);
      expect(r.$2, isEmpty);
      r = await run(null, mine);
      expect(r.$1, ProfileAdoption.none);
      expect(r.$2, isEmpty);
    });

    test('another profile here: the person is asked; yes leaves and joins, no changes nothing', () async {
      var r = await run(theirs, mine);
      expect(r.$1, ProfileAdoption.replaced);
      expect(r.$2, ['ask', 'leave', 'join']);
      r = await run(theirs, mine, yes: false);
      expect(r.$1, ProfileAdoption.kept);
      expect(r.$2, ['ask']);
    });
  });

  test('a failed sign-in is a CloudFolderException with words (the form shows it)', () {
    expect(const ServerRoomException('x'), isA<CloudFolderException>());
  });
}
