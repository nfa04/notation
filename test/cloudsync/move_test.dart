import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/cloud_folder.dart';
import 'package:notes/collab/google_drive_storage.dart';
import 'package:notes/sync/caldav_service.dart';

import '../collab/fake_google_drive.dart';
import '../support/temp_dir.dart';
import 'directory_cloud_folder.dart';
import 'memory_cloud_folder.dart';
import 'move_contract.dart';

class _Secret implements SecretStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> delete() async => value = null;
}

/// A folder that is busy for the first [busy] moves.
class _Busy extends MemoryCloudFolder {
  int busy;
  _Busy(this.busy);

  @override
  Future<void> move(String from, String to) async {
    if (busy-- > 0) throw const CloudFolderException('busy', 503);
    return super.move(from, to);
  }
}

void main() {
  test('the folder in memory moves files and directories', () async {
    final f = MemoryCloudFolder();
    await moveContract(f);
    await moveDirContract(f);
  });

  test('the folder of real files moves files and directories', () async {
    final dir = await Directory.systemTemp.createTemp('move_dir_');
    addTearDown(() => deleteTree(dir));
    final f = DirectoryCloudFolder(dir);
    await moveContract(f);
    await moveDirContract(f);
  });

  test('a folder that is busy is asked again, and a "no" is not', () async {
    final busy = _Busy(2);
    final f = RetryingFolder(busy, delays: const [Duration.zero, Duration.zero]);
    await f.write('a', Uint8List.fromList([1]));
    await f.move('a', 'b');
    expect(await f.read('b'), [1]);
    final tooBusy = RetryingFolder(_Busy(5), delays: const [Duration.zero]);
    await expectLater(tooBusy.move('a', 'b'), throwsA(isA<CloudFolderException>()));
  });

  group('Google Drive', () {
    late FakeGoogleDrive drive;
    late CloudFolder folder;

    setUp(() async {
      drive = FakeGoogleDrive();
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
      drive.validToken = 'AT${drive.refreshCalls + 2}';
      folder = storage.folderFor('library');
    });

    test('files and directories move in place: names and parents change, nothing is uploaded again, and the remembered folders follow', () async {
      await moveContract(folder);
      await moveDirContract(folder);
      expect(drive.log.where((l) => l.startsWith('PATCH')), isNotEmpty);
      expect(drive.log.where((l) => l.contains('uploadType=') && l.startsWith('PATCH')), isEmpty, reason: 'the content was not sent again');
    });

    test('a file at the target goes to the bin and the moved file keeps its id', () async {
      await folder.write('a/one', Uint8List.fromList([1]));
      await folder.write('b/two', Uint8List.fromList([2]));
      final moved = drive.at('Notation/library/a/one')!.id;
      final old = drive.at('Notation/library/b/two')!.id;
      await folder.move('a/one', 'b/two');
      expect(drive.at('Notation/library/b/two')!.id, moved);
      expect(drive.files.containsKey(old), isFalse);
      expect(drive.bin.containsKey(old), isTrue, reason: 'it can be brought back from the bin');
      expect(await folder.read('b/two'), [1]);
    });

    test('a move of nothing makes no folders', () async {
      await folder.write('a/one', Uint8List.fromList([1]));
      final before = drive.files.length;
      await folder.move('a/missing', 'new/dir/x');
      expect(drive.files.length, before);
      await folder.move('nodir/missing', 'new/dir/x');
      expect(drive.files.length, before);
    });
  });
}
