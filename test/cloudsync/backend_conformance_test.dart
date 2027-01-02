import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/cloud_folder.dart';
import 'package:notes/collab/dropbox_storage.dart';
import 'package:notes/collab/google_drive_storage.dart';
import 'package:notes/collab/nextcloud_storage.dart';
import 'package:notes/collab/notation_server_account.dart';
import 'package:notes/collab/notation_server_storage.dart';
import 'package:notes/collab/onedrive_storage.dart';
import 'package:notes/collab/s3_storage.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/nativeshare/dropbox_shares.dart';
import 'package:notes/nativeshare/native_share_provider.dart';
import 'package:notes/nativeshare/nextcloud_shares.dart';
import 'package:notes/nativeshare/notation_server_shares.dart';
import 'package:notes/nativeshare/onedrive_shares.dart';
import 'package:notes/sync/caldav_service.dart';

import '../collab/fake_google_drive.dart';
import '../collab/fake_nextcloud.dart';
import '../nativeshare/fake_graph.dart';
import '../support/fake_notation_server.dart';
import '../support/temp_dir.dart';
import 'fake_drive.dart';
import 'fake_s3.dart';
import 'faulty_adapter.dart';
import 'move_contract.dart';

// One set of cases for every folder a sync or a share writes into, each against a fake of its service. A new backend or sharing
// provider is added to [_backends] and has to pass all of them.

class _Secret implements SecretStore {
  String? value;
  _Secret([this.value]);
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

const _signedIn = '{"access":"AT","refresh":"RT","expires":9999999999999}';
const _place = 'Notation Shares/Physics (Notation 3fa9c1)';

/// A backend that is set up and signed in.
class _Subject {
  final CloudFolder folder;

  /// What the backend says it can do.
  final CloudCapabilities capabilities;

  /// The same folder on a device that has no account for it.
  final Future<CloudFolder> Function() signedOut;

  final FaultyAdapter net;

  /// Told when the account is accepted again after it was turned away.
  final void Function()? accepted;

  _Subject(this.folder, this.capabilities, this.signedOut, this.net, {this.accepted});
}

class _World {
  final Directory dir;
  final _closers = <Future<void> Function()>[];
  var _n = 0;
  _World(this.dir);

  void closeLater(Future<void> Function() close) => _closers.add(close);

  Future<SettingsRepository> settings() async {
    final db = await AppDatabase.open(path: '${dir.path}/${_n++}.db');
    closeLater(db.close);
    return SettingsRepository(db);
  }

  Future<CalDavService> caldav(String? address) async {
    final db = await AppDatabase.open(path: '${dir.path}/${_n++}.db');
    closeLater(db.close);
    final caldav = CalDavService(SettingsRepository(db), TaskRepository(db), secret: _Secret());
    if (address != null) await caldav.save('$address/remote.php/dav', 'alice', 'app-pw', taskCalendar: null, eventCalendars: {});
    return caldav;
  }

  Future<void> close() async {
    for (final c in _closers.reversed) {
      await c();
    }
  }
}

Dio _dio(FaultyAdapter net) => Dio(BaseOptions(validateStatus: (s) => s != null && s < 500))..httpClientAdapter = net;

Future<_Subject> _nextcloud(_World w, {bool asShare = false}) async {
  final fake = FakeNextcloud()
    ..etags = true
    ..depthOne = true;
  await fake.start();
  w.closeLater(fake.stop);
  final net = FaultyAdapter();
  final storage = NextcloudStorage(await w.caldav(fake.address), dio: _dio(net));
  CloudFolder of(NextcloudStorage s) => asShare ? NextcloudShares(s).folderAt(_place) : s.folderFor('Notation Sync');
  return _Subject(of(storage), asShare ? NextcloudShares(storage).capabilities : NextcloudStorage.capabilities,
      () async => of(NextcloudStorage(await w.caldav(null), dio: _dio(net))), net);
}

Future<_Subject> _s3(_World w) async {
  final fake = FakeS3();
  await fake.start();
  w.closeLater(fake.stop);
  final net = FaultyAdapter();
  final storage = S3Storage(await w.settings(), secret: _Secret(), dio: _dio(net));
  await storage.save(S3Config(endpoint: 'http://127.0.0.1:${fake.server.port}', region: 'auto', bucket: 'bucket', accessKey: 'AKID'), 'topsecret');
  return _Subject(storage.folderFor('Notation Sync'), S3Storage.capabilities,
      () async => S3Storage(await w.settings(), secret: _Secret(), dio: _dio(net)).folderFor('Notation Sync'), net);
}

Future<_Subject> _dropbox(_World w, {bool asShare = false}) async {
  final fake = FakeDrive();
  await fake.start();
  w.closeLater(fake.stop);
  final net = FaultyAdapter();
  Future<CloudFolder> of(String? token) async {
    final s = DropboxStorage(appKey: 'k', store: _Secret(token), dio: _dio(net), apiHost: fake.address, contentHost: fake.address);
    await s.load();
    return asShare ? DropboxShares(s).folderAt(_place) : s.folderFor('Notation Sync');
  }

  return _Subject(await of(_signedIn), DropboxStorage.capabilities, () => of(null), net);
}

/// [shared]: the folder of another account, which Bob reaches through the link Alice made.
Future<_Subject> _oneDrive(_World w, {bool shared = false}) async {
  final fake = FakeGraph()..pageSize = 2;
  await fake.start();
  w.closeLater(fake.stop);
  final net = FaultyAdapter();
  Future<OneDriveStorage> storage(String? user) async {
    final s = OneDriveStorage(clientId: 'c', settings: await w.settings(), store: _Secret(), dio: _dio(net), graphHost: fake.address, tokenUrl: '${fake.address}/token');
    await s.load();
    if (shared) await s.setSharing(true);
    if (user != null) await s.oauth.adopt(fake.refreshTokenOf(user));
    return s;
  }

  if (!shared) {
    return _Subject((await storage('alice')).folderFor('Notation Sync'), OneDriveStorage.capabilities,
        () async => (await storage(null)).folderFor('Notation Sync'), net);
  }
  final alice = OneDriveShares(await storage('alice'));
  final bob = OneDriveShares(await storage('bob'));
  await alice.folderAt(_place).write('share.json', Uint8List.fromList([1]));
  final given = await alice.share(_place, const SharePerson('bob@example.org', 'Bob'), ShareRole.editor);
  final place = (await bob.addLink(given.link!)).place;
  final folder = bob.folderAt(place);
  await folder.delete('share.json');
  return _Subject(folder, bob.capabilities, () async => OneDriveShares(await storage(null)).folderAt(place), net);
}

Future<_Subject> _googleDrive(_World w) async {
  final fake = FakeGoogleDrive()..pageCap = 2;
  final net = FaultyAdapter(fake);
  GoogleDriveStorage storage() => GoogleDriveStorage(
        clientId: '123-abc.apps.googleusercontent.com',
        clientSecret: '',
        store: _Secret(),
        dio: _dio(net),
        tokenUrl: 'https://oauth2.test/token',
        revokeUrl: 'https://oauth2.test/revoke',
        apiHost: 'https://drive.test',
        loopback: false,
        sleep: (_) async {},
      );
  final s = storage();
  await s.oauth.adopt('RT1');
  fake.validToken = 'AT${fake.refreshCalls + 2}';
  // (the calls that were turned away renewed the sign-in: the fake accepts the newest token again)
  return _Subject(s.folderFor('Notation Sync'), GoogleDriveStorage.capabilities, () async => storage().folderFor('Notation Sync'), net,
      accepted: () => fake.validToken = 'AT${fake.refreshCalls + 1}');
}

Future<_Subject> _notationServer(_World w, {bool shared = false}) async {
  const shareId = '11111111-2222-3333-4444-555555555555';
  final fake = FakeNotationServer()
    ..tokens['tok'] = 'alice'
    ..shares[shareId] = _place;
  final net = FaultyAdapter(fake);
  NotationServerStorage storage() => NotationServerStorage(null, secret: _Secret(), dio: _dio(net));
  CloudFolder of(NotationServerStorage s) => shared ? NotationServerShares(s).folderAt(shareId) : s.folderFor('Notation Sync');
  final s = storage();
  await s.save('https://s.example.org', const ServerSession(token: 'tok', username: 'alice', mode: 'transparent', deviceId: 'd1', accountId: 'a1', isAdmin: false));
  return _Subject(of(s), shared ? NotationServerShares(s).capabilities : NotationServerStorage.capabilities, () async => of(storage()), net);
}

/// Every folder backend, and the folder every sharing provider hands out (`NativeShareProvider.folderAt`).
final Map<String, Future<_Subject> Function(_World)> _backends = {
  'Nextcloud': _nextcloud,
  'S3': _s3,
  'Dropbox': _dropbox,
  'OneDrive': _oneDrive,
  'Google Drive': _googleDrive,
  'Notation server': _notationServer,
  'share: Nextcloud': (w) => _nextcloud(w, asShare: true),
  'share: Dropbox': (w) => _dropbox(w, asShare: true),
  'share: OneDrive, of another account': (w) => _oneDrive(w, shared: true),
  'share: Notation server, of another account': (w) => _notationServer(w, shared: true),
};

Uint8List _bytes(List<int> l) => Uint8List.fromList(l);

void main() {
  setUpAll(AppDatabase.initFfi);

  for (final MapEntry(key: name, value: make) in _backends.entries) {
    group(name, () {
      late _World world;
      late _Subject s;
      late CloudFolder f;

      setUp(() async {
        world = _World(await Directory.systemTemp.createTemp('conformance_'));
        s = await make(world);
        f = s.folder;
      });
      tearDown(() async {
        await world.close();
        await deleteTree(world.dir);
      });

      test('put, get and list: a file comes back as written, is replaced by the next write, and a directory lists its own files only', () async {
        final big = _bytes(List.generate(200000, (i) => i % 251));
        await f.write('n/one.bin', _bytes([1, 2, 3]));
        await f.write('n/sub/two.bin', _bytes([4]));
        await f.write('n/big', big);
        expect(await f.read('n/one.bin'), _bytes([1, 2, 3]));
        expect(await f.read('n/big'), big);
        await f.write('n/one.bin', _bytes([9]));
        expect(await f.read('n/one.bin'), _bytes([9]));
        expect((await f.list('n'))..sort(), ['big', 'one.bin']);
        expect(await f.list('n/sub'), ['two.bin']);
      });

      test('delete: the file is gone, and removing it again is no error', () async {
        await f.write('n/one.bin', _bytes([1]));
        await f.write('n/two.bin', _bytes([2]));
        await f.delete('n/one.bin');
        expect(await f.read('n/one.bin'), isNull);
        await f.delete('n/one.bin');
        await f.delete('never/was.bin');
        expect(await f.list('n'), ['two.bin']);
      });

      test('a missing file reads as null, a missing directory lists as empty, and moving nothing is no error', () async {
        expect(await f.read('nowhere/missing'), isNull);
        expect(await f.list('nowhere'), isEmpty);
        await f.write('n/one.bin', _bytes([1]));
        expect(await f.read('n/missing'), isNull);
        await f.move('n/missing', 'n/elsewhere');
        expect(await f.read('n/elsewhere'), isNull);
      });

      test('a listing that comes in pages is read to the end', () async {
        final names = [for (var i = 0; i < 7; i++) 'f$i.bin'];
        for (final n in names) {
          await f.write('p/$n', _bytes([1]));
        }
        expect((await f.list('p'))..sort(), names);
      });

      test('names with spaces, umlauts, an emoji and the signs of URLs', () => namesContract(f));

      test('moving files and directories', () async {
        await moveContract(f);
        await moveDirContract(f);
      });

      test('conditional write: as declared', () async {
        expect(f is ConditionalFolder, s.capabilities.conditionalWrites);
        if (f is! ConditionalFolder) return;
        final c = f as ConditionalFolder;
        await f.write('c/file', _bytes([1]));
        final seen = (await f.stamps('c'))!['file']!;
        await c.writeIfMatch('c/file', _bytes([2]), seen);
        expect(await f.read('c/file'), _bytes([2]));
        await expectLater(c.writeIfMatch('c/file', _bytes([3]), seen), throwsA(isA<CloudWriteConflict>()));
        await expectLater(c.deleteIfMatch('c/file', seen), throwsA(isA<CloudWriteConflict>()));
        expect(await f.read('c/file'), _bytes([2]));
        await c.deleteIfMatch('c/file', (await f.stamps('c'))!['file']!);
        expect(await f.read('c/file'), isNull);
      });

      test('stamps: as declared, and they follow what is below', () async {
        await f.write('s/deep/file', _bytes([1]));
        if (!s.capabilities.changeStamps) {
          expect(await f.stamps(''), isNull);
          expect(await f.stamps('s'), isNull);
          return;
        }
        final before = (await f.stamps(''))!;
        await f.write('s/deep/file', _bytes([2]));
        final after = (await f.stamps(''))!;
        expect(after['s'], isNot(before['s']));
        expect(after[''], isNot(before['']));
        // a file that is called like the directory it is in (at the top: like the folder of the sync) has a stamp of its own
        await f.write('Notation Sync', _bytes([3]));
        final top = (await f.stamps(''))!;
        expect(top.keys.toSet(), {'', 's', 'Notation Sync'});
        expect(top[''], isNot(top['Notation Sync']));
      });

      test('an account the service turns away: every call fails, none answers as if there were nothing', () async {
        await f.write('n/one.bin', _bytes([1]));
        s.net.refuse = true;
        final refused = throwsA(isA<CloudFolderException>().having((e) => e.status, 'status', 401));
        await expectLater(f.list('n'), refused);
        await expectLater(f.read('n/one.bin'), refused);
        await expectLater(f.write('n/one.bin', _bytes([2])), refused);
        await expectLater(f.delete('n/one.bin'), refused);
        await expectLater(f.move('n/one.bin', 'n/two.bin'), refused);
        if (s.capabilities.changeStamps) await expectLater(f.stamps('n'), refused);
        s.net.refuse = false;
        s.accepted?.call();
        expect(await f.read('n/one.bin'), _bytes([1]));
      });

      test('no account on this device: CloudAccountMissing, which ends a run at once', () async {
        final out = await s.signedOut();
        final missing = throwsA(isA<CloudAccountMissing>());
        await expectLater(out.list('n'), missing);
        await expectLater(out.read('n/one.bin'), missing);
        await expectLater(out.write('n/one.bin', _bytes([1])), missing);
        await expectLater(out.delete('n/one.bin'), missing);
      });

      test('a cut-off upload fails, leaves the file as it was, and the next one goes through', () async {
        final big = _bytes(List.generate(200000, (i) => i % 251));
        await f.write('u/file', _bytes([1]));
        s.net.cutUploadsOver = 50000;
        await expectLater(f.write('u/file', big), throwsA(anything));
        expect(s.net.cuts, greaterThan(0));
        s.net.cutUploadsOver = null;
        expect(await f.read('u/file'), _bytes([1]));
        await f.write('u/file', big);
        expect(await f.read('u/file'), big);
      });
    });
  }
}
