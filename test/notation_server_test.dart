import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/cloud_folder.dart';
import 'package:notes/collab/notation_server_account.dart';
import 'package:notes/collab/notation_server_storage.dart';
import 'package:notes/sync/caldav_service.dart' show SecretStore;

import 'support/fake_notation_server.dart';

class _Secret implements SecretStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

Uint8List b(String s) => Uint8List.fromList(utf8.encode(s));

const cheap = ServerKdf(memoryKiB: 64, iterations: 1);

void main() {
  late FakeNotationServer server;
  late NotationServerStorage storage;
  late _Secret secret;
  const address = 'https://notes.example.org';

  Future<ServerLogin> signUp({String name = 'alice', Uint8List? profileSecret}) async {
    final login = await storage.account.register(
        address: address, invite: 'good-invite', username: name, password: 'pw', mode: 'blind', deviceName: 'Pixel', profileSecret: profileSecret);
    await storage.save(address, login.session);
    return login;
  }

  setUp(() {
    server = FakeNotationServer();
    final dio = Dio()..httpClientAdapter = server;
    secret = _Secret();
    storage = NotationServerStorage(null, secret: secret, dio: dio, account: NotationServerAccount(dio: dio, kdf: cheap));
  });

  group('key derivation', () {
    test('address and user name are normalised before they go into the salt', () {
      expect(normalizeServerAddress('Notes.Example.ORG/'), 'https://notes.example.org');
      expect(normalizeServerAddress(' https://Notes.Example.org:443/a/ '), 'https://notes.example.org/a');
      expect(normalizeServerAddress('https://x.org:8443'), 'https://x.org:8443');
      expect(normalizeServerAddress('http://example.org'), isNull);
      expect(normalizeServerAddress('http://localhost:8080'), 'http://localhost:8080');
      expect(normalizeServerAddress(''), isNull);
      expect(serverSalt('https://a.org', 'alice'), serverSalt('https://a.org', 'alice'));
      expect(serverSalt('https://a.org', 'alice'), isNot(serverSalt('https://b.org', 'alice')));
      expect(serverSalt('https://a.org', 'alice'), isNot(serverSalt('https://a.org', 'bob')));
    });

    test('the same password gives the same keys (also for another spelling of address and name); the two keys differ', () async {
      final a = await deriveServerKeys('pw', 'Notes.Example.org/', 'Alice', kdf: cheap);
      final c = await deriveServerKeys('pw', 'https://notes.example.org', 'alice', kdf: cheap);
      final other = await deriveServerKeys('pw2', 'https://notes.example.org', 'alice', kdf: cheap);
      expect(a.authKey, c.authKey);
      expect(a.keybagKey, c.keybagKey);
      expect(a.authKey, isNot(a.keybagKey));
      expect(a.authKey, isNot(other.authKey));
      expect(a.authKeyText.length, 43);
      expect(a.authKeyText.contains('='), isFalse);
    });

    test('with the salt of the server, the keys do not depend on the address (localhost, tunnel, domain), but do on the server and the user', () async {
      final local = await deriveServerKeys('pw', 'http://127.0.0.1:8790', 'alice', kdf: cheap, kdfSalt: 'abc');
      final tunnel = await deriveServerKeys('pw', 'https://x-8790.devtunnels.ms', 'Alice', kdf: cheap, kdfSalt: 'abc');
      final otherServer = await deriveServerKeys('pw', 'http://127.0.0.1:8790', 'alice', kdf: cheap, kdfSalt: 'abd');
      final otherUser = await deriveServerKeys('pw', 'http://127.0.0.1:8790', 'bob', kdf: cheap, kdfSalt: 'abc');
      expect(local.authKey, tunnel.authKey);
      expect(local.authKey, isNot(otherServer.authKey));
      expect(local.authKey, isNot(otherUser.authKey));
    });

    test('a keybag opens with its key and name only', () async {
      final keys = await deriveServerKeys('pw', address, 'alice', kdf: cheap);
      final sealed = await ServerKeybag.seal(keys.keybagKey, 'alice', Uint8List.fromList(List.generate(32, (i) => i)));
      expect(await ServerKeybag.open(keys.keybagKey, 'alice', sealed), List.generate(32, (i) => i));
      await expectLater(ServerKeybag.open(keys.keybagKey, 'bob', sealed), throwsA(anything));
      await expectLater(ServerKeybag.open(keys.authKey, 'alice', sealed), throwsA(anything));
      expect(await ServerKeybag.open(keys.keybagKey, 'alice', Uint8List(0)), isNull);
    });
  });

  group('account', () {
    test('info checks that it is a Notation Server', () async {
      final i = await storage.account.info(address);
      expect(i.isNotationServer, isTrue);
      expect(i.registration, 'invite');
    });

    test('register, then login from a second device gets the profile secret out of the keybag; the password is never sent', () async {
      final ps = Uint8List.fromList(List.generate(32, (i) => 255 - i));
      final made = await signUp(profileSecret: ps);
      expect(made.session.username, 'alice');
      expect(storage.available, isTrue);
      expect(secret.value, made.session.token);
      final login = await storage.account.login(address: address, username: 'ALICE', password: 'pw', deviceName: 'Laptop');
      expect(login.profileSecret, ps);
      expect(login.session.token, isNot(made.session.token));
      for (final r in server.log) {
        expect(jsonEncode(r.data), isNot(contains('"pw"')));
      }
      final reg = server.users['alice']!;
      expect((reg['auth_key'] as String).length, 43);
    });

    test('an empty keybag (an account the admin made) is filled at the first sign-in, and the next device gets that secret', () async {
      await signUp(); // (no profile secret: an empty keybag)
      final ps = Uint8List.fromList(List.generate(32, (i) => i * 3));
      final first = await storage.account.login(address: address, username: 'alice', password: 'pw', deviceName: 'Laptop', fillEmptyKeybag: () async => ps);
      expect(first.profileSecret, ps);
      var asked = false;
      final second = await storage.account.login(address: address, username: 'alice', password: 'pw', deviceName: 'Phone', fillEmptyKeybag: () async {
        asked = true;
        return Uint8List(32);
      });
      expect(second.profileSecret, ps);
      expect(asked, isFalse, reason: 'a keybag that holds a secret is never overwritten');
    });

    test('wrong password, bad invite, taken name', () async {
      await signUp();
      await expectLater(storage.account.login(address: address, username: 'alice', password: 'nope', deviceName: 'x'),
          throwsA(isA<ServerException>().having((e) => e.status, 'status', 401).having((e) => e.message, 'message', contains('password'))));
      await expectLater(
          storage.account.register(address: address, invite: 'bad', username: 'bob', password: 'p', mode: 'blind', deviceName: 'x'),
          throwsA(isA<ServerException>().having((e) => e.status, 'status', 403)));
      server.invites.add('again');
      await expectLater(
          storage.account.register(address: address, invite: 'again', username: 'alice', password: 'p', mode: 'blind', deviceName: 'x'),
          throwsA(isA<ServerException>().having((e) => e.code, 'code', 'username_taken')));
    });

    test('devices list and revoke; sign out revokes the token and forgets the account', () async {
      final first = await signUp();
      final second = await storage.account.login(address: address, username: 'alice', password: 'pw', deviceName: 'Laptop');
      final list = await storage.account.devices(address, first.session.token);
      expect(list.length, 2);
      expect(list.where((d) => d.current).single.id, first.session.deviceId);
      await storage.account.revokeDevice(address, first.session.token, second.session.deviceId);
      expect((await storage.account.devices(address, first.session.token)).length, 1);
      await storage.signOut();
      expect(storage.available, isFalse);
      expect(secret.value, isNull);
      expect(server.tokens.containsKey(first.session.token), isFalse);
    });
  });

  group('store folder', () {
    late CloudFolder f;
    setUp(() async {
      await signUp();
      f = storage.folderFor('Notation Sync');
    });

    test('write, read, list, stamps, delete', () async {
      expect(await f.read('a/x.txt'), isNull);
      await f.write('a/x.txt', b('one'));
      await f.write('a/y z/é.txt', b('two'));
      expect(await f.read('a/x.txt'), b('one'));
      expect(await f.read('a/y z/é.txt'), b('two'));
      expect(await f.list('a'), ['x.txt'], reason: 'the files directly in it, not the directories');
      expect(await f.list('nothing'), isEmpty);
      final s = (await f.stamps('a'))!;
      expect(s.keys.toSet(), {'', 'x.txt', 'y z'});
      expect(s['x.txt'], FakeNotationServer.etagOf(b('one')));
      expect(await f.stamps('nothing'), isEmpty);
      await f.delete('a/x.txt');
      await f.delete('a/x.txt'); // (nothing there: no error)
      expect(await f.read('a/x.txt'), isNull);
      expect(server.files.keys, contains('Notation Sync/a/y z/é.txt'));
    });

    test('the stamp of a directory changes when something below it does', () async {
      await f.write('d/x', b('1'));
      final before = (await f.stamps(''))!['d'];
      await f.write('d/x', b('2'));
      expect((await f.stamps(''))!['d'], isNot(before));
    });

    test('writeIfMatch writes on the seen etag and throws CloudWriteConflict otherwise', () async {
      await f.write('n.txt', b('v1'));
      final etag = (await f.stamps(''))!['n.txt']!;
      await (f as ConditionalFolder).writeIfMatch('n.txt', b('v2'), etag);
      expect(await f.read('n.txt'), b('v2'));
      await expectLater((f as ConditionalFolder).writeIfMatch('n.txt', b('v3'), etag), throwsA(isA<CloudWriteConflict>()));
      expect(await f.read('n.txt'), b('v2'));
      await expectLater((f as ConditionalFolder).writeIfMatch('missing.txt', b('v'), etag), throwsA(isA<CloudWriteConflict>()));
    });

    test('deleteIfMatch removes a file or a directory only when it is still the one seen', () async {
      await f.write('d/x', b('1'));
      final dirTag = (await f.stamps(''))!['d']!;
      await f.write('d/y', b('2'));
      await expectLater((f as ConditionalFolder).deleteIfMatch('d', dirTag), throwsA(isA<CloudWriteConflict>()));
      expect(await f.read('d/y'), b('2'));
      final fresh = (await f.stamps(''))!['d']!;
      await (f as ConditionalFolder).deleteIfMatch('d', fresh);
      expect(await f.list('d'), isEmpty);
      await expectLater((f as ConditionalFolder).deleteIfMatch('gone', 'abc'), throwsA(isA<CloudWriteConflict>()));
    });

    test('move renames a file, moves a directory, replaces the target, and is quiet when the source is gone', () async {
      await f.write('a/x', b('1'));
      await f.write('a/sub/y', b('2'));
      await f.write('t/old', b('3'));
      await f.move('a/x', 'b/x2');
      expect(await f.read('b/x2'), b('1'));
      expect(await f.read('a/x'), isNull);
      await f.move('a', 't');
      expect(await f.read('t/sub/y'), b('2'));
      expect(await f.read('t/old'), isNull);
      await f.move('nothing/here', 'else/where');
      expect(await f.read('else/where'), isNull);
      await expectLater(f.move('t', 't/inside'), throwsA(isA<CloudFolderException>().having((e) => e.status, 'status', 400)));
    });

    test('errors have plain words and the transient flag follows the status', () async {
      server.maxFile = 3;
      await expectLater(f.write('big', b('toolong')), throwsA(isA<CloudFolderException>().having((e) => e.status, 'status', 413).having((e) => e.transient, 't', false)));
      server.maxFile = 1 << 20;
      for (final (status, text, transient) in [(401, 'signed in', false), (429, 'busy', true), (507, 'full', false), (503, 'problem', true)]) {
        server.forceStatus = status;
        server.forceRetryAfter = status == 429 ? '7' : null;
        await expectLater(
            f.read('x'),
            throwsA(isA<CloudFolderException>()
                .having((e) => e.status, 'status', status)
                .having((e) => e.message, 'message', contains(text))
                .having((e) => e.transient, 'transient', transient)),
            reason: '$status');
      }
      server.forceStatus = 429;
      server.forceRetryAfter = '7';
      await expectLater(f.list(''), throwsA(isA<CloudFolderException>().having((e) => e.message, 'message', contains('7'))));
    });

    test('a folder of a device that is not signed in says so (CloudAccountMissing)', () async {
      await storage.remove();
      await expectLater(f.read('x'), throwsA(isA<CloudAccountMissing>()));
    });

    test('the bearer token is sent and the request path is encoded', () async {
      await f.write('a b/c#d', b('1'));
      final r = server.log.last;
      expect(r.headers['Authorization'], 'Bearer ${storage.token}');
      expect(r.uri.path, '/api/store/file/Notation%20Sync/a%20b/c%23d');
    });
  });
}
