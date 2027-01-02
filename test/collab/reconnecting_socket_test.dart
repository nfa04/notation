import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/backoff.dart';
import 'package:notes/collab/reconnecting_socket.dart';

/// A server that is told what to do with each connection: answer pings (or stop doing so without closing), and let a test send frames.
class ScriptedServer {
  late HttpServer http;
  final List<WebSocket> sockets = [];
  bool mute = false;
  bool answerPing = true;
  int connections = 0;

  Future<void> start([int port = 0]) async {
    http = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    http.listen((req) async {
      final ws = await WebSocketTransformer.upgrade(req);
      connections++;
      sockets.add(ws);
      ws.listen((data) {
        // (a socket being closed can still get a ping in: on Windows the close takes a while)
        if (data == 'ping' && answerPing && !mute && ws.closeCode == null) {
          try {
            ws.add('pong');
          } on StateError {
            // closed meanwhile
          }
        }
      }, onError: (_) {}, onDone: () => sockets.remove(ws));
    });
  }

  int get port => http.port;

  /// The one socket that is open (the client has its answer to the upgrade a moment before the server has put the socket in the list).
  Future<WebSocket> one() async {
    for (var i = 0; i < 300 && sockets.length != 1; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return sockets.single;
  }

  Future<void> stop() async {
    for (final s in List.of(sockets)) {
      await s.close();
    }
    await http.close(force: true);
  }
}

void main() {
  group('Backoff', () {
    test('waits longer after each failure, never longer than the most, always at least half of what it is meant to', () {
      final b = Backoff(base: const Duration(seconds: 1), max: const Duration(seconds: 8), random: Random(1));
      final caps = [1, 2, 4, 8, 8, 8];
      for (final cap in caps) {
        final d = b.next();
        expect(d.inMilliseconds, inInclusiveRange(cap * 500, cap * 1000));
      }
      expect(b.failures, 6);
      b.reset();
      expect(b.next().inMilliseconds, lessThanOrEqualTo(1000));
    });

    test('devices that failed together do not wait the same time', () {
      final waits = {for (var i = 0; i < 20; i++) (Backoff(random: Random(i))..next()).next().inMilliseconds};
      expect(waits.length, greaterThan(10));
    });
  });

  group('ReconnectingSocket', () {
    late ScriptedServer server;
    final made = <ReconnectingSocket>[];

    setUp(() async {
      server = ScriptedServer();
      await server.start();
    });
    tearDown(() async {
      for (final s in made) {
        await s.close();
      }
      made.clear();
      await server.stop();
    });

    ReconnectingSocket socketFor(int port,
        {Future<Uri> Function()? address, bool persistent = true, bool handshake = false, void Function(SocketLink, String)? onFrame, void Function()? onUp, void Function(bool)? onDown, Duration pingEvery = const Duration(milliseconds: 50), Duration deadAfter = const Duration(milliseconds: 200)}) {
      final s = ReconnectingSocket(
        address: address ?? () async => Uri.parse('ws://127.0.0.1:$port/x'),
        persistent: persistent,
        handshake: handshake,
        refusal: 'refused',
        onFrame: onFrame ?? (_, _) {},
        onUp: onUp,
        onDown: onDown,
        pingEvery: pingEvery,
        deadAfter: deadAfter,
        backoff: Backoff(base: const Duration(milliseconds: 20), max: const Duration(milliseconds: 100), random: Random(1)),
      );
      made.add(s);
      return s;
    }

    // (on Windows a connection to a port nobody listens on is refused only after about two seconds, so a server that comes back is
    // found much later than elsewhere)
    Future<void> until(bool Function() ok, {int? ms}) async {
      ms ??= Platform.isWindows ? 20000 : 3000;
      final end = DateTime.now().add(Duration(milliseconds: ms));
      while (!ok() && DateTime.now().isBefore(end)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(ok(), isTrue, reason: 'did not come about in $ms ms');
    }

    test('frames come in, and what is sent goes out; a ping is not a frame', () async {
      final got = <String>[];
      final s = socketFor(server.port, onFrame: (_, f) => got.add(f));
      await s.connect();
      expect(s.isUp, isTrue);
      expect(s.send('hello'), isTrue);
      (await server.one()).add('from the server');
      await until(() => got.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 300)); // (it pings meanwhile, and the server answers)
      expect(got, ['from the server']);
    });

    test('a connection that the server drops is made again, with the app told', () async {
      var ups = 0;
      final downs = <bool>[];
      final s = socketFor(server.port, onUp: () => ups++, onDown: downs.add);
      await s.connect();
      await (await server.one()).close();
      await until(() => ups == 2);
      expect(downs, [true]);
      expect(s.isUp, isTrue);
    });

    test('a server that was away is waited for, and found when it is back', () async {
      var ups = 0;
      var port = server.port;
      // (what the socket does, with the time, so that a run that fails says where it got stuck)
      final started = DateTime.now();
      final log = <String>[];
      void note(String what) => log.add('${DateTime.now().difference(started).inMilliseconds} ms: $what');
      final s = socketFor(server.port, onUp: () {
        ups++;
        note('up ($ups)');
      }, onDown: (retrying) => note('down, retrying $retrying'), address: () async {
        note('asks for the address: port $port');
        return Uri.parse('ws://127.0.0.1:$port/x');
      });
      await s.connect();
      // (a link that has never heard a pong is not given up for silence, see the test of a server that never answers: so it is
      // known that this server answers before it goes. On Windows the close of the server's sockets does not always reach the
      // device, and then the silence is what tells it, as with a server that is switched off)
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final first = server.port;
      await server.stop();
      note('server stopped');
      try {
        await until(() => !s.isUp);
      } catch (_) {
        fail('the device did not see the server go\n${log.join('\n')}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 150)); // (it tries, and fails)
      // (a count of exactly two would miss a connection that was made again once more before, or just after, the server came back
      // on a slow machine: what counts is that a connection is made to the new server, and is up)
      final before = ups;
      server = ScriptedServer();
      // (on Windows the port of the server that was stopped is not taken again: the socket is told where the new one is, which it
      // asks for at every connection, as it does for a room that changed. Elsewhere the very same address is bound again.)
      await server.start(Platform.isWindows ? 0 : first);
      port = server.port;
      note('new server on port $port');
      try {
        await until(() => ups > before && server.connections >= 1 && s.isUp);
      } catch (_) {
        fail('${log.join('\n')}\nups $ups (before $before), connections ${server.connections}, isUp ${s.isUp}');
      }
    });

    test('a connection that is not to be made again stays gone, and says so', () async {
      final downs = <bool>[];
      final s = socketFor(server.port, persistent: false, onDown: downs.add);
      await s.connect();
      await (await server.one()).close();
      await until(() => downs.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(downs, [false]);
      expect(server.connections, 1);
      expect(s.isUp, isFalse);
    });

    test('a connection that went silent without closing is noticed and replaced', () async {
      var ups = 0;
      final s = socketFor(server.port, onUp: () => ups++);
      await s.connect();
      await Future<void>.delayed(const Duration(milliseconds: 200)); // (it is known that the server answers pings)
      server.mute = true; // dead, but nothing says so
      // (the device has the server's answer to the upgrade a moment before the server counts the connection: wait for both)
      await until(() => ups >= 2 && server.connections >= 2, ms: Platform.isWindows ? 20000 : 4000);
    });

    test('a server that never answers a ping is not taken for dead', () async {
      server.answerPing = false;
      var ups = 0;
      final s = socketFor(server.port, onUp: () => ups++);
      await s.connect();
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(ups, 1);
    });

    test('coming back to the front makes a fresh connection at once', () async {
      var ups = 0;
      final s = socketFor(server.port, onUp: () => ups++, pingEvery: const Duration(seconds: 20), deadAfter: const Duration(seconds: 45));
      await s.connect();
      s.wake();
      await until(() => ups == 2);
      expect(server.connections, 2);
    });

    test('a connection that is closed by its user is not made again', () async {
      var ups = 0;
      final s = socketFor(server.port, onUp: () => ups++);
      await s.connect();
      await s.close();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(ups, 1);
      expect(server.connections, 1);
      await expectLater(s.connect(), throwsA(isA<StateError>()));
    });

    test('with a handshake the connection is up when the server has said so, and not before', () async {
      SocketLink? link;
      final s = socketFor(server.port, handshake: true, onFrame: (l, f) {
        link = l;
        if (f == 'ready') l.ready();
      });
      final connecting = s.connect();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(s.isUp, isFalse);
      (await server.one()).add('challenge');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(link!.isReady, isFalse);
      (await server.one()).add('ready');
      await connecting;
      expect(s.isUp, isTrue);
      expect(link!.isReady, isTrue);
    });

    test('a server that closes the connection during the handshake refuses the device, and a silent one times out', () async {
      final s = socketFor(server.port, handshake: true);
      final refused = s.connect();
      // (the answer is looked at from the start: the refusal can come before anything else here has finished, and an error that nobody
      // is listening to yet fails the test)
      final refusal = expectLater(refused, throwsA(predicate((e) => '$e'.contains('refused'))));
      await until(() => server.sockets.isNotEmpty);
      await (await server.one()).close();
      await refusal;

      final silent = socketFor(server.port, handshake: true);
      await expectLater(silent.connect(timeout: const Duration(milliseconds: 200)), throwsA(isA<TimeoutException>()));
      expect(silent.isUp, isFalse);
    });

    test('a server that cannot be reached fails the first connection, which closes nothing it did not open', () async {
      final port = server.port;
      await server.stop();
      final s = socketFor(port);
      await expectLater(s.connect(timeout: const Duration(milliseconds: 500)), throwsA(anything));
      expect(s.isUp, isFalse);
      server = ScriptedServer();
      await server.start();
    });
  });
}
