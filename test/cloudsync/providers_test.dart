import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/cloud_folder.dart';
import 'package:notes/collab/dropbox_storage.dart';
import 'package:notes/collab/nextcloud_storage.dart';
import 'package:notes/collab/onedrive_storage.dart';
import 'package:notes/collab/s3_storage.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/sync/caldav_service.dart';

import '../collab/fake_nextcloud.dart';
import '../nativeshare/fake_graph.dart';
import 'fake_drive.dart';
import 'fake_s3.dart';
import 'move_contract.dart';
import '../support/temp_dir.dart';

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

Uint8List bytes(List<int> l) => Uint8List.fromList(l);

/// What every cloud folder has to do, whatever the service.
Future<void> contract(CloudFolder f) async {
  expect(await f.read('n/missing'), isNull);
  expect(await f.list('n'), isEmpty);
  await f.write('n/one.bin', bytes([1, 2, 3]));
  await f.write('n/two file.bin', bytes([4, 5]));
  await f.write('f/pic', bytes(List.generate(200000, (i) => i % 251)));
  expect(await f.read('n/one.bin'), bytes([1, 2, 3]));
  expect(await f.read('f/pic'), bytes(List.generate(200000, (i) => i % 251)));
  expect((await f.list('n')).toSet(), {'one.bin', 'two file.bin'});
  expect(await f.list('f'), ['pic']);
  await f.write('n/one.bin', bytes([9])); // replaced
  expect(await f.read('n/one.bin'), bytes([9]));
  await f.delete('n/one.bin');
  expect(await f.read('n/one.bin'), isNull);
  await f.delete('n/one.bin'); // not there: nothing happens
  expect(await f.list('n'), ['two file.bin']);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('providers_'));
  tearDown(() => deleteTree(dir));

  const signedIn = '{"access":"AT","refresh":"RT","expires":9999999999999}';

  test('Nextcloud (WebDAV)', () async {
    final nextcloud = FakeNextcloud();
    await nextcloud.start();
    addTearDown(nextcloud.stop);
    final db = await AppDatabase.open(path: '${dir.path}/n.db');
    addTearDown(db.close);
    final caldav = CalDavService(SettingsRepository(db), TaskRepository(db), secret: _Secret());
    await caldav.save('${nextcloud.address}/remote.php/dav', 'alice', 'app-pw', taskCalendar: null, eventCalendars: {});
    final folder = NextcloudStorage(caldav).folderFor('Notation Sync');
    await contract(folder);
    await moveContract(folder);
    await moveDirContract(folder);
    await namesContract(folder);
    expect(nextcloud.moves, isNotEmpty);
    expect(nextcloud.moves.first, '/Notation Sync/m/one -> /Notation Sync/m/renamed');
    // the wrong password is told
    nextcloud.password = 'changed';
    await expectLater(folder.read('n/x'), throwsA(isA<CloudFolderException>()));
  });

  test('Nextcloud: a write with If-Match replaces the file only while it still has that ETag (412 is a conflict, not tried again)', () async {
    final nextcloud = FakeNextcloud()..etags = true;
    await nextcloud.start();
    addTearDown(nextcloud.stop);
    final db = await AppDatabase.open(path: '${dir.path}/n3.db');
    addTearDown(db.close);
    final caldav = CalDavService(SettingsRepository(db), TaskRepository(db), secret: _Secret());
    await caldav.save('${nextcloud.address}/remote.php/dav', 'alice', 'app-pw', taskCalendar: null, eventCalendars: {});
    final folder = NextcloudStorage(caldav).folderFor('Notation Sync');
    Uint8List b(int v) => Uint8List.fromList([v]);
    await folder.write('Cells.notation', b(1));
    final seen = (await folder.stamps(''))!['Cells.notation']!;
    expect(seen, isNotEmpty);
    final conditional = folder as ConditionalFolder;
    // as scanned: written
    await conditional.writeIfMatch('Cells.notation', b(2), seen);
    expect((await folder.read('Cells.notation'))!.single, 2);
    // the file was edited outside meanwhile: the old ETag does not match any more, nothing is written
    nextcloud.editOutside('/Notation Sync/Cells.notation', b(9));
    await expectLater(conditional.writeIfMatch('Cells.notation', b(3), seen), throwsA(isA<CloudWriteConflict>()));
    expect((await folder.read('Cells.notation'))!.single, 9);
    expect(nextcloud.conflicts, 1);
    // a conflict is no hiccup: the retrying folder asks once
    final retrying = RetryingFolder(folder, delays: const [Duration.zero, Duration.zero]) as ConditionalFolder;
    await expectLater(retrying.writeIfMatch('Cells.notation', b(4), seen), throwsA(isA<CloudWriteConflict>()));
    expect(nextcloud.conflicts, 2);
    // the current ETag works again
    await retrying.writeIfMatch('Cells.notation', b(5), (await folder.stamps(''))!['Cells.notation']!);
    expect((await folder.read('Cells.notation'))!.single, 5);
  });

  test('Nextcloud: files written at once into a directory that is not there yet wait for it, which is made once', () async {
    final nextcloud = FakeNextcloud()
      ..strictParents = true
      ..mkcolDelay = const Duration(milliseconds: 80);
    await nextcloud.start();
    addTearDown(nextcloud.stop);
    final db = await AppDatabase.open(path: '${dir.path}/n2.db');
    addTearDown(db.close);
    final caldav = CalDavService(SettingsRepository(db), TaskRepository(db), secret: _Secret());
    await caldav.save('${nextcloud.address}/remote.php/dav', 'alice', 'app-pw', taskCalendar: null, eventCalendars: {});
    final folder = NextcloudStorage(caldav).folderFor('Notation Sync');
    await Future.wait([for (var i = 0; i < 6; i++) folder.write('dev/n/file$i', Uint8List.fromList([i]))]);
    expect([for (var i = 0; i < 6; i++) (await folder.read('dev/n/file$i'))!.single], [0, 1, 2, 3, 4, 5]);
    expect(nextcloud.mkcolRequests, ['/Notation Sync', '/Notation Sync/dev', '/Notation Sync/dev/n'], reason: 'each directory once');
  });

  test('S3: signed requests, and the listing is signed with its query', () async {
    final s3 = FakeS3();
    await s3.start();
    addTearDown(s3.stop);
    final db = await AppDatabase.open(path: '${dir.path}/s.db');
    addTearDown(db.close);
    final storage = S3Storage(SettingsRepository(db), secret: _Secret());
    await storage.save(S3Config(endpoint: 'http://127.0.0.1:${s3.server.port}', region: 'auto', bucket: 'bucket', accessKey: 'AKID'), 'topsecret');
    final folder = storage.folderFor('Notation Sync');
    await contract(folder);
    await moveContract(folder);
    await moveDirContract(folder);
    await namesContract(folder);
    await caseRenameContract(folder);
    // keys with the signs of URLs and XML, and a folder marker of a console that moves with its folder
    await folder.write('What\'s <new> & "quoted"/100%41 a+b#1 ü😀 (x).bin', bytes([4]));
    expect(await folder.list("What's <new> & \"quoted\""), ['100%41 a+b#1 ü😀 (x).bin']);
    expect(s3.objects.containsKey('Notation Sync/What\'s <new> & "quoted"/100%41 a+b#1 ü😀 (x).bin'), isTrue);
    s3.objects['Notation Sync/Marked/'] = Uint8List(0);
    await folder.write('Marked/one', bytes([1]));
    await folder.move('Marked', 'Moved & Marked');
    expect(s3.objects.keys.where((k) => k.contains('Marked')).toSet(), {'Notation Sync/Moved & Marked/', 'Notation Sync/Moved & Marked/one'});
    expect(s3.copies, greaterThan(5));
    expect(s3.rejected, 0, reason: 'the copy source is signed too');
    expect(s3.objects.keys.every((k) => k.startsWith('Notation Sync/')), isTrue);
  });

  test('Dropbox', () async {
    final drive = FakeDrive();
    await drive.start();
    addTearDown(drive.stop);
    final storage = DropboxStorage(appKey: 'k', store: _Secret(signedIn), apiHost: drive.address, contentHost: drive.address);
    await storage.load();
    final folder = storage.folderFor('Notation Sync');
    await contract(folder);
    await moveContract(folder);
    await moveDirContract(folder);
    await namesContract(folder);
    await caseRenameContract(folder);
    expect(drive.files.keys.every((k) => k.startsWith('/Notation Sync/')), isTrue);
    expect(drive.moves.where((m) => m.contains('.moving-')), isNotEmpty, reason: 'a rename of the case goes through a name of its own');
    // folders on the way are made by the service
    await folder.move('Cases/Dir', 'New/Deeper/Dir');
    expect(await folder.read('New/Deeper/Dir/inner'), bytes([4]));
  });

  test('OneDrive: a move changes the item in place (name and parent folder), makes the folders on the way and replaces a target', () async {
    final graph = FakeGraph();
    await graph.start();
    addTearDown(graph.stop);
    final storage = OneDriveStorage(clientId: 'c', store: _Secret(), graphHost: graph.address, tokenUrl: '${graph.address}/token');
    await storage.load();
    await storage.oauth.adopt(graph.refreshTokenOf('alice'));
    final folder = storage.folderFor('Notation Sync');
    await moveContract(folder);
    await moveDirContract(folder);
    await namesContract(folder);
    await caseRenameContract(folder);
    // a name that is taken is a 409 on a PATCH (nothing promises more): the target is deleted and the move tried again
    final deletes = graph.log.where((l) => l.startsWith('DELETE')).length;
    await folder.write('Over/target', bytes([1]));
    await folder.write('Over/source', bytes([2]));
    await folder.move('Over/source', 'Over/target');
    expect(await folder.read('Over/target'), bytes([2]));
    expect(graph.log.where((l) => l.startsWith('DELETE')).length, deletes + 1);
    await folder.move('Over/gone', 'Over/target'); // nothing at the source: the target stays
    expect(await folder.read('Over/target'), bytes([2]));
    await expectLater(folder.move('Over', 'Over/in/side'), throwsArgumentError);
    expect(graph.log.where((l) => l.startsWith('PATCH')), isNotEmpty);
    expect(graph.log.where((l) => l.startsWith('PUT') && l.contains('top.bin')), hasLength(0), reason: 'nothing was uploaded again');
  });

  test('OneDrive: the file is fetched without passing the sign-in on to where the redirect leads', () async {
    final drive = FakeDrive();
    await drive.start();
    addTearDown(drive.stop);
    final storage = OneDriveStorage(clientId: 'c', store: _Secret(signedIn), graphHost: drive.address, sharesHost: drive.address);
    await storage.load();
    await contract(storage.folderFor('Notation Sync'));
    expect(drive.files.keys.every((k) => k.startsWith('/Notation Sync/')), isTrue);
  });

  test('the Dropbox header holds ASCII only: a folder with umlauts or an emoji is written as escapes that decode to the same path', () {
    final arg = dropboxArg({'path': '/Notizen für Uni 😀/d-1/m', 'mode': 'overwrite'});
    expect(arg.codeUnits.every((u) => u < 0x7f), isTrue);
    expect(jsonDecode(arg), {'path': '/Notizen für Uni 😀/d-1/m', 'mode': 'overwrite'});
  });
}
