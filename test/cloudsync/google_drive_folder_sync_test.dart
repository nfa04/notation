import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/cloud_folder.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/collab/google_drive_storage.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/sync/caldav_service.dart';

import '../collab/fake_google_drive.dart';
import '../devicesync/harness.dart';
import '../support/temp_dir.dart';

class _Secret implements SecretStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

/// Two libraries syncing through a folder of a (fake) Google Drive, each device with its own sign-in, as two real devices would have.
void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Device a, b;
  late FakeGoogleDrive drive;
  late SyncSecret secret;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('drivesync_');
    secret = SyncSecret.create(Random(5));
    drive = FakeGoogleDrive();
    a = await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa');
    b = await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa');
    for (final d in [a, b]) {
      for (final other in [a, b]) {
        await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
      }
    }
  });
  tearDown(() async {
    await a.db.close();
    await b.db.close();
    await deleteTree(root);
  });

  Future<CloudFolder> folderOfNewDevice() async {
    final storage = GoogleDriveStorage(
      clientId: 'id.apps.googleusercontent.com',
      store: _Secret(),
      dio: Dio(BaseOptions(validateStatus: (s) => s != null && s < 500))..httpClientAdapter = drive,
      tokenUrl: 'https://oauth2.test/token',
      apiHost: 'https://drive.test',
      loopback: false,
      sleep: (_) async {},
    );
    await storage.oauth.adopt('RT1');
    drive.validToken = 'AT${drive.refreshCalls + 2}'; // (the token that device is going to be given)
    return RetryingFolder(storage.folderFor('library'), delays: const []);
  }

  Future<FolderSyncResult> run(Device d, CloudFolder folder) async {
    final r = await FolderSync(
      folder: folder,
      library: d.library,
      book: d.book,
      settings: d.settings,
      deviceId: d.identity.id,
      deviceName: d.name,
      key: secret.cloudKey,
      encrypted: true,
    ).run();
    expect(r.problems, isEmpty);
    return r;
  }

  test('a note written on one device reaches the other through the Drive, and a change and a PDF follow', () async {
    final pdf = File('${root.path}/p.pdf')..writeAsBytesSync(List.generate(300 * 1024, (i) => (i * 7919 + i ~/ 13) & 255));
    final id = await a.note('Paper', 'first');
    await a.db.update('notes', {'pdf_name': 'p.pdf', 'pdf_path': pdf.path, 'pdf_page_count': 1}, where: 'id = ?', whereArgs: [id]);
    final fa = await folderOfNewDevice();
    await run(a, fa);
    // (all devices share one sign-in here: the fake takes the token of the last one)
    final fb = await folderOfNewDevice();
    await run(b, fb);
    expect((await b.repo.loadNote(id))!.documentText, 'first');
    expect(File((await b.repo.loadNote(id))!.pdfPath!).readAsBytesSync(), pdf.readAsBytesSync());

    await a.edit(id, 'second');
    await run(a, await folderOfNewDevice());
    await run(b, await folderOfNewDevice());
    expect(await b.text(id), 'second');

    // the library lives in one folder of the Drive, under Notation, and nothing is duplicated
    expect(drive.at('Notation/library'), isNotNull);
    final names = [for (final f in drive.files.values) if (f.mime != FakeGoogleDrive.folder) '${f.parent}/${f.name}'];
    expect(names.toSet().length, names.length, reason: 'no name twice in a folder');
  });
}
