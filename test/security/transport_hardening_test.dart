import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/ai/ai_prompt.dart';
import 'package:notes/ai/openai_provider.dart';
import 'package:notes/ai/text_provider.dart';
import 'package:notes/cloudsync/cloud_folder.dart';
import 'package:notes/collab/google_drive_storage.dart';
import 'package:notes/collab/notation_server_account.dart';
import 'package:notes/collab/notation_server_storage.dart';
import 'package:notes/collab/reconnecting_socket.dart';
import 'package:notation_content/collab/secure_box.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/devicesync/sync_session.dart';
import 'package:notes/sync/caldav_connect.dart';
import 'package:notes/sync/caldav_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../cloudsync/memory_cloud_folder.dart';
import '../devicesync/harness.dart';
import '../support/temp_dir.dart';

class _MemSecret implements SecretStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

class _StubAdapter implements HttpClientAdapter {
  ResponseBody Function(RequestOptions options) handler;
  _StubAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async => handler(options);

  @override
  void close({bool force = false}) {}
}

class _FlakyRetryFolder extends MemoryCloudFolder {
  int failures;
  final Object error;
  _FlakyRetryFolder(this.failures, this.error);

  @override
  Future<Uint8List?> read(String path) async {
    if (failures > 0) {
      failures--;
      throw error;
    }
    return super.read(path);
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);

  group('NotationServerStorage tokenFor & ServerFolder resilience', () {
    test('tokenFor refuses ws:// when account address is https://, and matches wss:// vs ws:// strictly', () async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      addTearDown(db.close);
      final settings = SettingsRepository(db);
      final storage = NotationServerStorage(settings, secret: _MemSecret());
      await storage.save(
        'https://notes.example.org',
        const ServerSession(token: 'secret-tok', deviceId: 'd1', accountId: 'a1', username: 'alice', mode: 'blind', isAdmin: false),
      );

      expect(storage.tokenFor(Uri.parse('wss://notes.example.org/api/sync/room')), 'secret-tok');
      expect(storage.tokenFor(Uri.parse('wss://notes.example.org:443/api/sync/room')), 'secret-tok');
      expect(storage.tokenFor(Uri.parse('ws://notes.example.org/api/sync/room')), isNull);
      expect(storage.tokenFor(Uri.parse('ws://notes.example.org:443/api/sync/room')), isNull);
      expect(storage.tokenFor(Uri.parse('https://notes.example.org/api/sync/room')), isNull);
      expect(storage.tokenFor(Uri.parse('wss://evil.example.org/api/sync/room')), isNull);

      await storage.save(
        'http://127.0.0.1:8080',
        const ServerSession(token: 'local-tok', deviceId: 'd1', accountId: 'a1', username: 'alice', mode: 'blind', isAdmin: false),
      );
      expect(storage.tokenFor(Uri.parse('ws://127.0.0.1:8080/api/sync/room')), 'local-tok');
      expect(storage.tokenFor(Uri.parse('wss://127.0.0.1:8080/api/sync/room')), isNull);
    });

    test('ServerFolder throws CloudFolderException on HTTP 200 captive-portal HTML and malformed JSON', () async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      addTearDown(db.close);
      final settings = SettingsRepository(db);
      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((_) => ResponseBody.fromString(
              '<html><body>Captive Portal Login</body></html>',
              200,
              headers: {Headers.contentTypeHeader: ['text/html']},
            ));
      final storage = NotationServerStorage(settings, secret: _MemSecret(), dio: dio);
      await storage.save(
        'https://notes.example.org',
        const ServerSession(token: 'tok', deviceId: 'd1', accountId: 'a1', username: 'alice', mode: 'blind', isAdmin: false),
      );
      final folder = storage.folderFor('sync');

      await expectLater(folder.list(''), throwsA(isA<CloudFolderException>()));
      await expectLater(folder.stamps(''), throwsA(isA<CloudFolderException>()));

      dio.httpClientAdapter = _StubAdapter((_) => ResponseBody.fromString(
            jsonEncode({'entries': 'not-a-list', 'stamps': ['not-a-map']}),
            200,
            headers: {Headers.contentTypeHeader: ['application/json']},
          ));
      await expectLater(folder.list(''), throwsA(isA<CloudFolderException>()));
      await expectLater(folder.stamps(''), throwsA(isA<CloudFolderException>()));
    });

    test('ServerFolder parses Retry-After header onto CloudFolderException', () async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      addTearDown(db.close);
      final settings = SettingsRepository(db);
      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((_) => ResponseBody.fromString(
              jsonEncode({'error': 'rate_limited'}),
              429,
              headers: {
                Headers.contentTypeHeader: ['application/json'],
                'retry-after': ['15'],
              },
            ));
      final storage = NotationServerStorage(settings, secret: _MemSecret(), dio: dio);
      await storage.save(
        'https://notes.example.org',
        const ServerSession(token: 'tok', deviceId: 'd1', accountId: 'a1', username: 'alice', mode: 'blind', isAdmin: false),
      );
      final folder = storage.folderFor('sync');

      await expectLater(
        folder.read('a.txt'),
        throwsA(isA<CloudFolderException>().having((e) => e.status, 'status', 429).having((e) => e.retryAfter, 'retryAfter', const Duration(seconds: 15))),
      );
    });
  });

  group('RetryingFolder jitter & Retry-After cap', () {
    test('honors Retry-After capped at 60s and applies equal jitter to default delays', () async {
      final slept = <Duration>[];
      final f1 = _FlakyRetryFolder(1, const CloudFolderException('slow', 429, Duration(seconds: 120)));
      final r1 = RetryingFolder(f1, sleep: (d) async => slept.add(d));
      expect(await r1.read('missing'), isNull);
      expect(slept, [const Duration(seconds: 60)]);

      slept.clear();
      final f2 = _FlakyRetryFolder(3, const CloudFolderException('busy', 503));
      final r2 = RetryingFolder(f2, random: Random(42), sleep: (d) async => slept.add(d));
      expect(await r2.read('missing'), isNull);
      expect(slept, hasLength(3));
      expect(slept[0].inMilliseconds, inInclusiveRange(500, 1000));
      expect(slept[1].inMilliseconds, inInclusiveRange(2000, 4000));
      expect(slept[2].inMilliseconds, inInclusiveRange(5000, 10000));
    });
  });

  group('OpenAiProvider TLS enforcement & immediate cancel', () {
    test('rejects non-HTTPS remote URLs and allows HTTPS + loopback HTTP', () async {
      expect(OpenAiConfig.isAllowedUrl(Uri.parse('https://api.openai.com/v1')), isTrue);
      expect(OpenAiConfig.isAllowedUrl(Uri.parse('http://localhost:11434/v1')), isTrue);
      expect(OpenAiConfig.isAllowedUrl(Uri.parse('http://127.0.0.1:8080/v1')), isTrue);
      expect(OpenAiConfig.isAllowedUrl(Uri.parse('http://[::1]:8080/v1')), isTrue);
      expect(OpenAiConfig.isAllowedUrl(Uri.parse('http://api.openai.com/v1')), isFalse);
      expect(OpenAiConfig.isAllowedUrl(Uri.parse('ftp://api.openai.com/v1')), isFalse);

      final provider = OpenAiProvider(secret: _MemSecret());
      await expectLater(provider.listModelsAt('http://remote.example.com/v1', 'sk-secret'), throwsStateError);

      await provider.save(const OpenAiConfig(baseUrl: 'http://remote.example.com/v1', model: 'gpt-4o'), 'sk-secret');
      await expectLater(provider.complete(const AiPrompt(system: 'S', user: 'Hi')), throwsStateError);

      // Even with a custom transport, API keys are never handed over for a remote HTTP endpoint
      final leaked = <String>[];
      final fakeProvider = OpenAiProvider(
        secret: _MemSecret(),
        transport: (url, headers, _, _) {
          leaked.add('${headers['Authorization']}');
          return const Stream.empty();
        },
      );
      await fakeProvider.save(const OpenAiConfig(baseUrl: 'http://remote.example.com/v1', model: 'gpt-4o'), 'sk-secret');
      await expectLater(fakeProvider.complete(const AiPrompt(system: 'S', user: 'Hi')), throwsStateError);
      expect(leaked, isEmpty);
    });

    test('AiCancel aborts an in-flight HTTP request before the first token arrives', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final reqArrived = Completer<void>();
      final sub = server.listen((req) {
        if (!reqArrived.isCompleted) reqArrived.complete();
        // Keep the response open without sending headers/body until cancelled
      });
      addTearDown(() async {
        await sub.cancel();
        await server.close(force: true);
      });

      final provider = OpenAiProvider(secret: _MemSecret());
      await provider.save(OpenAiConfig(baseUrl: 'http://127.0.0.1:${server.port}/v1', model: 'm'), '');
      final cancel = AiCancel();
      final future = provider.complete(const AiPrompt(system: 'S', user: 'Hello'), cancel: cancel);
      await reqArrived.future.timeout(const Duration(seconds: 2));
      cancel.cancel();

      final result = await future.timeout(const Duration(seconds: 2));
      expect(result, '');
    });
  });

  group('GoogleDriveStorage SecretStore for clientSecret', () {
    test('stores custom clientSecret in SecretStore rather than SettingsRepository, and migrates legacy entries', () async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      addTearDown(db.close);
      final settings = SettingsRepository(db);
      final tokenStore = _MemSecret();
      final clientSecretStore = _MemSecret();

      final storage = GoogleDriveStorage(
        settings: settings,
        store: tokenStore,
        clientSecretStore: clientSecretStore,
        loopback: false,
      );

      await storage.setClientId('123-abc.apps.googleusercontent.com TOPSECRET');
      expect(await settings.get('googledrive_client_id'), '123-abc.apps.googleusercontent.com');
      expect(await settings.get('googledrive_client_id'), isNot(contains('TOPSECRET')));
      expect(clientSecretStore.value, 'TOPSECRET');

      final reloaded = GoogleDriveStorage(
        settings: settings,
        store: _MemSecret(),
        clientSecretStore: clientSecretStore,
        loopback: false,
      );
      await reloaded.loadClientId();
      expect(reloaded.oauth.clientId, '123-abc.apps.googleusercontent.com');
      expect(reloaded.oauth.tokenParams, {'client_secret': 'TOPSECRET'});

      // Legacy JSON migration from SettingsRepository
      final legacySecretStore = _MemSecret();
      await settings.set('googledrive_client_id', jsonEncode({'id': 'legacy.apps.googleusercontent.com', 'secret': 'LEGACYSEC'}));
      final migrated = GoogleDriveStorage(
        settings: settings,
        store: _MemSecret(),
        clientSecretStore: legacySecretStore,
        loopback: false,
      );
      await migrated.loadClientId();
      expect(migrated.oauth.clientId, 'legacy.apps.googleusercontent.com');
      expect(migrated.oauth.tokenParams, {'client_secret': 'LEGACYSEC'});
      expect(legacySecretStore.value, 'LEGACYSEC');
      expect(await settings.get('googledrive_client_id'), 'legacy.apps.googleusercontent.com');
    });
  });

  group('SyncSession malformed want validation', () {
    test('rejects malformed peer want shapes with SyncEnd.failed instead of TypeError', () async {
      final root = await Directory.systemTemp.createTemp('want_shape_');
      addTearDown(() => deleteTree(root));
      final secret = SyncSecret.create(Random(21));
      final room = (await secret.roomKeys()).room;
      final a = await Device.create('Host', root, profileId: 'aaaaaaaaaaaaaaaa');
      final peer = await DeviceIdentity.create(random: Random(22));
      await a.book.add(PairedDevice(id: a.identity.id, name: a.name, publicKey: a.identity.publicKey, addedAt: 1));
      await a.book.add(PairedDevice(id: peer.id, name: 'Peer', publicKey: peer.publicKey, addedAt: 1));
      addTearDown(a.db.close);

      for (final badWant in <Map<String, Object?>>[
        {'t': 'want', 'folders': 'not-a-list', 'notes': {}, 'settings': []},
        {'t': 'want', 'folders': [123], 'notes': {}, 'settings': []},
        {'t': 'want', 'folders': [], 'notes': 'not-a-map', 'settings': []},
        {'t': 'want', 'folders': [], 'notes': {'n1': 'not-a-map'}, 'settings': []},
        {'t': 'want', 'folders': [], 'notes': {}, 'settings': [42]},
        {'t': 'want', 'folders': [], 'notes': {}, 'settings': [], 'graphs': 'not-a-list'},
      ]) {
        final (c1, c2) = await pipe();
        final box = SecureBox(secret.messageKey);
        final peerQueue = <Map<String, Object?>>[];
        final peerSub = c2.messages.listen((raw) async {
          final dec = jsonDecode(utf8.decode(await box.open(raw))) as Map<String, Object?>;
          peerQueue.add(dec);
        });
        Future<Map<String, Object?>> nextPeer(String t) async {
          final deadline = DateTime.now().add(const Duration(seconds: 3));
          while (peerQueue.isEmpty || peerQueue.first['t'] != t) {
            if (DateTime.now().isAfter(deadline)) {
              throw TimeoutException('Timed out waiting for $t (queue: $peerQueue)');
            }
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          return peerQueue.removeAt(0);
        }
        Future<void> say(Map<String, Object?> m) async => c2.send(await box.seal(Uint8List.fromList(utf8.encode(jsonEncode(m)))));

        final running = a.session(c1, secret, room, step: const Duration(seconds: 2)).run();
        const myNonce = 'n1';
        final myKey = base64.encode(peer.publicKey);
        final hi = await nextPeer('hi');
        final aId = hi['id'] as String;
        await say({'t': 'hi', 'v': SyncSession.protocol, 'id': peer.id, 'name': 'Peer', 'commit': _commit(peer.id, myNonce, myKey)});
        final reveal = await nextPeer('reveal');
        final aNonce = reveal['nonce'] as String;
        await say({'t': 'reveal', 'nonce': myNonce, 'key': myKey});
        final binding = await c2.binding();
        await nextPeer('auth');
        await say({
          't': 'auth',
          'sig': base64.encode(await peer.sign(DeviceIdentity.meeting(room: room, signerId: peer.id, idA: aId, nonceA: aNonce, idB: peer.id, nonceB: myNonce, binding: binding))),
        });
        await nextPeer('devices');
        await say({'t': 'devices', 'list': []});
        await nextPeer('manifest');
        await say({'t': 'manifest', 'm': {'folders': [], 'notes': [], 'settings': [], 'tombs': []}});
        await nextPeer('want');
        await say(badWant);

        final outcome = await running;
        await peerSub.cancel();
        await c2.close();
        expect(outcome.end, SyncEnd.failed);
        expect(outcome.problem, isNot(contains('TypeError')));
      }
    });
  });

  group('ReconnectingSocket onError & CalDav timeouts', () {
    test('ReconnectingSocket forwards frame errors and reconnect errors to onError', () async {
      final errors = <Object>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        final ws = await WebSocketTransformer.upgrade(req);
        ws.add('boom');
        addTearDown(() => ws.close());
      });

      final sock = ReconnectingSocket(
        address: () async => Uri.parse('ws://127.0.0.1:${server.port}/ws'),
        onFrame: (_, _) => throw StateError('bad frame'),
        onError: (e, _) => errors.add(e),
        persistent: false,
      );
      await sock.connect();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await sock.close();
      expect(errors.any((e) => e is StateError && e.message == 'bad frame'), isTrue);

      final closedPort = server.port;
      await server.close(force: true);
      final reconnectErrors = <Object>[];
      final sock2 = ReconnectingSocket(
        address: () async => Uri.parse('ws://127.0.0.1:$closedPort/ws'),
        onFrame: (_, _) {},
        onError: (e, _) => reconnectErrors.add(e),
        connector: (_, _) => throw StateError('connect failed'),
      );
      sock2.check();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await sock2.close();
      expect(reconnectErrors.any((e) => e is StateError), isTrue);
    });

    test('calDavDio configures sendTimeout', () {
      final dio = calDavDio('https://cloud.example/remote.php/dav', 'u', 'p');
      expect(dio.options.sendTimeout, const Duration(seconds: 30));
      expect(dio.options.connectTimeout, const Duration(seconds: 20));
      expect(dio.options.receiveTimeout, const Duration(seconds: 30));
      dio.close();
    });
  });
}

String _commit(String id, String nonce, String key) =>
    base64.encode(sha256.convert(utf8.encode('notation-commit-v1|$id|$nonce|$key')).bytes);
