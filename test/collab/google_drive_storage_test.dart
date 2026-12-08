import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/cloud_folder.dart';
import 'package:notes/collab/defaults.dart';
import 'package:notes/collab/google_drive_storage.dart';
import 'package:notes/collab/loopback_redirect.dart';
import 'package:notes/sync/caldav_service.dart';

import 'fake_google_drive.dart';

class _Secret implements SecretStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

class _Listener implements RedirectListener {
  final _c = Completer<Uri>();
  @override
  final int port = 4242;
  @override
  Future<Uri> get redirect => _c.future;
  void answer(Uri u) => _c.complete(u);
  @override
  Future<void> close() async {}
}

Uint8List bytes(List<int> l) => Uint8List.fromList(l);

void main() {
  late FakeGoogleDrive drive;
  late GoogleDriveStorage storage;
  late List<Duration> slept;

  GoogleDriveStorage make({String clientId = '123-abc.apps.googleusercontent.com', String secret = '', bool loopback = false, Future<RedirectListener> Function()? listen}) {
    final dio = Dio(BaseOptions(validateStatus: (s) => s != null && s < 500))..httpClientAdapter = drive;
    return GoogleDriveStorage(
      clientId: clientId,
      clientSecret: secret,
      store: _Secret(),
      dio: dio,
      tokenUrl: 'https://oauth2.test/token',
      revokeUrl: 'https://oauth2.test/revoke',
      apiHost: 'https://drive.test',
      loopback: loopback,
      listen: listen,
      sleep: (d) async => slept.add(d),
    );
  }

  setUp(() async {
    drive = FakeGoogleDrive();
    slept = [];
    storage = make();
    await storage.oauth.adopt('RT1');
    drive.validToken = 'AT2'; // the first token asked for is AT2: the refresh that follows adopt
  });

  CloudFolder folder([String name = 'sync']) => storage.folderFor(name);

  group('folders and ids', () {
    test('nested paths are made once below Notation/<name>, and remembered by id', () async {
      final f = folder();
      await f.write('a/b/one.bin', bytes([1, 2, 3]));
      expect(drive.at('Notation/sync/a/b/one.bin')!.bytes, bytes([1, 2, 3]));
      expect(drive.at('Notation/sync/a/b')!.mime, FakeGoogleDrive.folder);
      final folderLists = drive.log.where((l) => l == 'GET /drive/v3/files').length;
      await f.write('a/b/two.bin', bytes([4]));
      await f.write('a/b/three.bin', bytes([5]));
      // the folders are not looked for again: only the lookup of each new file by name, and the look again after it was made
      expect(drive.log.where((l) => l == 'GET /drive/v3/files').length - folderLists, 4);
      expect(drive.files.values.where((x) => x.mime == FakeGoogleDrive.folder).length, 4); // Notation, sync, a, b
      expect((await f.list('a/b')).toSet(), {'one.bin', 'two.bin', 'three.bin'});
      expect(await f.list('a'), isEmpty); // only files are listed, and a has none
      expect(await f.list('nothing/here'), isEmpty);
      expect(await f.read('a/b/two.bin'), bytes([4]));
      expect(await f.read('a/b/missing'), isNull);
      expect(await f.read('nothing/here'), isNull);
    });

    test('names with quotes, backslashes and non-ASCII letters work', () async {
      final f = folder("it's \\ ü");
      await f.write("d'ir/Nöte 'x'.bin", bytes([7]));
      expect(await f.read("d'ir/Nöte 'x'.bin"), bytes([7]));
      expect(await f.list("d'ir"), ["Nöte 'x'.bin"]);
    });

    test('with duplicate folder names the oldest is used by everyone, and nothing new is made', () async {
      final top = drive.add('Notation', isFolder: true, created: '2026-01-01T00:00:00.000Z');
      final young = drive.add('sync', parent: top.id, isFolder: true, created: '2026-01-02T00:00:00.000Z');
      final old = drive.add('sync', parent: top.id, isFolder: true, created: '2026-01-01T00:00:00.000Z');
      final before = drive.files.length;
      await folder().write('x.bin', bytes([1]));
      expect(drive.files.length, before + 1);
      expect(drive.files.values.firstWhere((f) => f.name == 'x.bin').parent, old.id);
      expect(drive.files.values.where((f) => f.parent == young.id), isEmpty);
    });

    test('with duplicate files the oldest is read, written and every one is deleted', () async {
      final top = drive.add('Notation', isFolder: true);
      final dir = drive.add('sync', parent: top.id, isFolder: true);
      drive.add('m', parent: dir.id, bytes: bytes([9]), created: '2026-01-05T00:00:00.000Z');
      final first = drive.add('m', parent: dir.id, bytes: bytes([1]), created: '2026-01-01T00:00:00.000Z');
      final f = folder();
      expect(await f.read('m'), bytes([1]));
      expect(await f.list(''), ['m']);
      await f.write('m', bytes([2, 2]));
      expect(first.bytes, bytes([2, 2]));
      await f.delete('m');
      expect(drive.named('m'), isEmpty);
      // (into the Drive's bin, where it can be brought back, not deleted for good)
      expect([for (final b in drive.bin.values) b.name], ['m', 'm']);
    });

    test('two devices creating the same folder at the same moment end up with one: the oldest, and the younger is deleted', () async {
      drive.onCreate = (made) {
        // another device made "Notation" a moment earlier, before this one's was listed again
        if (made.name == 'Notation' && drive.named('Notation').length == 1) drive.add('Notation', isFolder: true, created: '2025-12-31T00:00:00.000Z');
      };
      await folder().write('x.bin', bytes([1]));
      final tops = drive.named('Notation');
      expect(tops.length, 1);
      expect(tops.first.created, '2025-12-31T00:00:00.000Z');
      expect(drive.at('Notation/sync/x.bin'), isNotNull);
    });

    test('two files made at the same moment: one stays, with the content of this write', () async {
      await folder().write('seed', bytes([0])); // makes the folders
      drive.onCreate = (made) {
        if (made.name == 'y.bin' && drive.named('y.bin').length == 1) drive.add('y.bin', parent: made.parent, bytes: bytes([5]), created: '2025-12-31T00:00:00.000Z');
      };
      await folder().write('y.bin', bytes([8, 8]));
      final ys = drive.named('y.bin');
      expect(ys.length, 1);
      expect(ys.first.created, '2025-12-31T00:00:00.000Z');
      expect(ys.first.bytes, bytes([8, 8]));
    });

    test('a folder removed in the Drive behind our back is made again (the remembered id is dropped on the 404)', () async {
      final f = folder();
      await f.write('d/one.bin', bytes([1]));
      final dir = drive.at('Notation/sync/d')!;
      drive.files.remove(dir.id);
      drive.files.removeWhere((_, x) => x.parent == dir.id);
      // the remembered id of d is gone: listing it by id finds nothing (a 404 would come from a folder that was never ours)
      await f.write('d/two.bin', bytes([2]));
      expect(await f.read('d/two.bin'), bytes([2]));
    });

    test('subfolders lists the folders of the app folder', () async {
      final f = folder();
      await f.write('x/a', bytes([1]));
      await f.write('y/a', bytes([1]));
      final b = f as BrowsableFolder;
      expect(await b.subfolders(''), ['sync']);
      expect(await b.subfolders('sync'), ['x', 'y']);
    });
  });

  group('listing', () {
    test('goes through all the pages', () async {
      drive.pageCap = 2;
      final f = folder();
      for (var i = 0; i < 5; i++) {
        await f.write('p/f$i', bytes([i]));
      }
      drive.log.clear();
      expect((await f.list('p')).toSet(), {for (var i = 0; i < 5; i++) 'f$i'});
      expect(drive.log.where((l) => l == 'GET /drive/v3/files').length, 3);
    });
  });

  group('upload and download', () {
    test('a small file goes up in one multipart request; an existing one is updated in place (same id)', () async {
      final f = folder();
      await f.write('s.bin', bytes(List.generate(1000, (i) => i % 251)));
      expect(drive.log.where((l) => l == 'POST /upload/drive/v3/files?uploadType=multipart').length, 1);
      final id = drive.at('Notation/sync/s.bin')!.id;
      await f.write('s.bin', bytes([1, 2]));
      expect(drive.log.where((l) => l == 'PATCH /upload/drive/v3/files/$id?uploadType=multipart').length, 1);
      expect(drive.named('s.bin').length, 1);
      expect(drive.named('s.bin').first.id, id);
      expect(await f.read('s.bin'), bytes([1, 2]));
    });

    test('a big file goes up in a resumable session, in parts, and comes back whole', () async {
      final big = Uint8List.fromList(List.generate(20 * 1024 * 1024 + 123, (i) => (i * 7919 + (i >> 9)) & 255));
      final f = folder();
      await f.write('big.pdf', big);
      expect(drive.log.where((l) => l == 'POST /upload/drive/v3/files?uploadType=resumable').length, 1);
      final c = GoogleDriveStorage.chunk;
      expect(drive.ranges, ['bytes 0-${c - 1}/${big.length}', 'bytes $c-${2 * c - 1}/${big.length}', 'bytes ${2 * c}-${big.length - 1}/${big.length}']);
      final back = (await f.read('big.pdf'))!;
      expect(back.length, big.length);
      expect(listEquals(back, big), isTrue); // (not expect(equals): that is slow on 20 million elements)
      // and a bigger replacement of an existing file is a resumable PATCH of the same file
      final id = drive.at('Notation/sync/big.pdf')!.id;
      await f.write('big.pdf', bytes(List.filled(GoogleDriveStorage.multipartMax + 1, 3)));
      expect(drive.log, contains('PATCH /upload/drive/v3/files/$id?uploadType=resumable'));
      expect((await f.read('big.pdf'))!.length, GoogleDriveStorage.multipartMax + 1);
    });

    test('a part whose answer was lost is not sent twice: the session is asked how far it got', () async {
      final big = Uint8List.fromList(List.generate(GoogleDriveStorage.chunk + 1000, (i) => i & 255));
      drive.dropAnswerOnce = 503;
      await folder().write('big.bin', big);
      expect(drive.ranges.where((r) => r.startsWith('bytes */')).length, 1);
      expect(listEquals(drive.at('Notation/sync/big.bin')!.bytes, big), isTrue);
      expect(slept, isNotEmpty);
    });

    test('a missing file reads as null, and deleting what is not there does nothing', () async {
      final f = folder();
      await f.write('here', bytes([1]));
      expect(await f.read('gone'), isNull);
      await f.delete('gone');
      await f.delete('nodir/gone');
      expect(await f.read('here'), bytes([1]));
    });
  });

  group('errors', () {
    test('429 with Retry-After waits as told, then succeeds', () async {
      final f = folder();
      await f.write('a', bytes([1]));
      drive.failNext('GET /drive/v3/files', 429, {'Retry-After': '7'});
      expect(await f.list(''), ['a']);
      expect(slept, [const Duration(seconds: 7)]);
    });

    test('a 403 for a rate limit is a "slow down" too; without Retry-After the wait grows; it gives up after three', () async {
      final f = folder();
      await f.write('a', bytes([1]));
      drive.failNext('GET /drive/v3/files', 403);
      drive.failNext('GET /drive/v3/files', 503);
      expect(await f.list(''), ['a']);
      expect(slept, [const Duration(seconds: 1), const Duration(seconds: 2)]);
      for (var i = 0; i < 6; i++) {
        drive.failNext('GET /drive/v3/files', 429);
      }
      await expectLater(f.list(''), throwsA(isA<CloudFolderException>().having((e) => e.transient, 'transient', isTrue)));
    });

    test('a Retry-After is held to a minute', () async {
      final f = folder();
      await f.write('a', bytes([1]));
      slept.clear();
      drive.failNext('GET /drive/v3/files', 429, {'Retry-After': '9999'});
      await f.list('');
      expect(slept, [const Duration(seconds: 60)]);
    });

    test('a 401 renews the token once and tries again', () async {
      final f = folder();
      // the token of the first refresh (AT2) is not accepted any more: the 401 asks for a new one, AT3
      drive.validToken = 'AT3';
      expect(await f.read('x'), isNull);
      expect(drive.refreshCalls, 2);
      expect(drive.tokenForms.last['grant_type'], 'refresh_token');
      // a refresh token that Google no longer knows is an error, not a loop
      drive.validToken = 'never';
      await expectLater(f.read('x'), throwsA(anything));
    });

    test('other errors become words for the person', () async {
      final f = folder();
      drive.failNext('GET /drive/v3/files', 500);
      await expectLater(f.list(''), throwsA(isA<CloudFolderException>().having((e) => e.status, 'status', 500)));
    });
  });

  group('signing in', () {
    test('without a client id Google Drive is not set up: not configured, not available, with a reason', () async {
      final none = make(clientId: '');
      expect(none.configured, isFalse);
      expect(none.available, isFalse);
      expect(none.unavailableReason, isNotNull);
      expect(none.setupHint, contains('not set up in this build'));
      expect(none.label, 'Google Drive');
      // and the build as it is committed has no registration for any kind of device
      expect(googleDriveRegistration().id, isEmpty);
      expect(googleDriveDesktopClientId + googleDriveAndroidClientId + googleDriveIosClientId, isEmpty);
    });

    test('a phone returns to the scheme of the client, asks for offline access and consent, and trades the code with PKCE', () async {
      final s = make(); // starts signed out below
      await s.oauth.disconnect();
      final page = await s.beginSignIn();
      final q = page.queryParameters;
      expect(page.host, 'accounts.google.com');
      expect(q['scope'], GoogleDriveStorage.scope);
      expect(q['access_type'], 'offline');
      expect(q['prompt'], 'consent');
      expect(q['client_id'], '123-abc.apps.googleusercontent.com');
      expect(q['redirect_uri'], 'com.googleusercontent.apps.123-abc:/oauth2redirect');
      expect(q['code_challenge_method'], 'S256');
      final back = Uri.parse('com.googleusercontent.apps.123-abc:/oauth2redirect?code=GOOD&state=${q['state']}');
      expect(await s.handleRedirect(back), isTrue);
      expect(s.available, isTrue);
      final form = drive.tokenForms.last;
      expect(form['grant_type'], 'authorization_code');
      expect(form['redirect_uri'], 'com.googleusercontent.apps.123-abc:/oauth2redirect');
      expect(form.containsKey('client_secret'), isFalse);
      final challenge = base64Url.encode(sha256.convert(utf8.encode(form['code_verifier']!)).bytes).replaceAll('=', '');
      expect(challenge, q['code_challenge']);
      expect(s.oauth.refreshToken, 'RT1');
      expect(s.oauth.grantedScopes, {GoogleDriveStorage.scope});
      // not the answer to a sign-in started here
      expect(await s.handleRedirect(Uri.parse('com.googleusercontent.apps.other:/oauth2redirect?code=x&state=y')), isFalse);
    });

    test('a computer returns to a loopback address with the secret of its client', () async {
      final listener = _Listener();
      final s = make(clientId: 'desk.apps.googleusercontent.com', secret: 'S3CRET', loopback: true, listen: () async => listener);
      final page = await s.beginSignIn();
      expect(page.queryParameters['redirect_uri'], 'http://127.0.0.1:4242');
      listener.answer(Uri.parse('http://127.0.0.1:4242/?code=GOOD&state=${page.queryParameters['state']}&scope=x'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(s.available, isTrue);
      expect(s.signInProblem, isNull);
      expect(drive.tokenForms.last['client_secret'], 'S3CRET');
      expect(drive.tokenForms.last['redirect_uri'], 'http://127.0.0.1:4242');
      // the secret goes with every renewal too
      await s.oauth.expireAccess();
      await s.oauth.accessToken();
      expect(drive.tokenForms.last['client_secret'], 'S3CRET');
    });

    test('an answer that is not the one to this sign-in is a problem, not a connection', () async {
      final listener = _Listener();
      final s = make(loopback: true, listen: () async => listener);
      await s.oauth.disconnect();
      await s.beginSignIn();
      listener.answer(Uri.parse('http://127.0.0.1:4242/?code=GOOD&state=forged'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(s.available, isFalse);
      expect(s.signInProblem, isNotNull);
    });

    test('a client the person enters (id and secret) replaces the build\'s, signs out, and is what other devices get', () async {
      expect(storage.customClientId, isFalse);
      await storage.setClientId('mine.apps.googleusercontent.com SEC');
      expect(storage.available, isFalse);
      expect(storage.oauth.clientId, 'mine.apps.googleusercontent.com');
      expect(storage.oauth.tokenParams, {'client_secret': 'SEC'});
      expect(storage.customClientId, isTrue);
      expect(storage.clientIdEntry, 'mine.apps.googleusercontent.com SEC');
      await storage.setClientId('');
      expect(storage.oauth.clientId, '123-abc.apps.googleusercontent.com');
      expect(storage.customClientId, isFalse);
    });

    test('signing out voids the sign-in at Google', () async {
      expect(storage.available, isTrue);
      await storage.signOut();
      expect(storage.available, isFalse);
      expect(drive.revoked, ['RT1']);
    });

    test('the loopback listener recognises a return of a sign-in and nothing else', () {
      expect(LoopbackRedirect.isReturn(Uri.parse('/?code=a&state=b')), isTrue);
      expect(LoopbackRedirect.isReturn(Uri.parse('/?error=access_denied&state=b')), isTrue);
      expect(LoopbackRedirect.isReturn(Uri.parse('/favicon.ico')), isFalse);
      expect(LoopbackRedirect.isReturn(Uri.parse('/?code=a')), isFalse); // no state: not ours
      expect(LoopbackRedirect.isReturn(Uri.parse('/other?code=a&state=b')), isFalse);
    });
  });

  group('sealed copies', () {
    test('a copy is stored in Notation/shared, readable by anyone with the link, replaced in place, and old ones are deleted', () async {
      final stored = await storage.store(bytes([1, 2, 3]));
      final file = drive.files[stored.ref]!;
      expect(drive.at('Notation/shared/${file.name}'), same(file));
      expect(file.name, endsWith('.notation.enc'));
      expect(drive.permissions[file.id], [
        {'role': 'reader', 'type': 'anyone', 'allowFileDiscovery': false},
      ]);
      expect(stored.url.host, 'drive.usercontent.google.com');
      expect(stored.url.queryParameters['id'], file.id);
      expect(stored.url.queryParameters['confirm'], 't');
      await storage.replace(stored.ref, bytes([9, 9]));
      expect(file.bytes, bytes([9, 9]));
      expect(storage.keeps, const Duration(days: 30));
      expect(storage.canReplace, isTrue);
      expect(storage.hasInbox, isFalse);
    });
  });
}
