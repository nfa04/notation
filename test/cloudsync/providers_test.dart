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

/// Dropbox and OneDrive, as far as the sync uses them.
class _FakeDrive {
  late HttpServer server;
  final files = <String, Uint8List>{};
  final dirs = <String>{}; // Dropbox folders, also the empty ones
  final moves = <String>[];
  String address = '';
  final _uploads = <String, String>{};
  final _pending = <String, BytesBuilder>{};

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    address = 'http://127.0.0.1:${server.port}';
    server.listen((req) async {
      try {
        await _handle(req);
      } catch (e, st) {
        // ignore: avoid_print
        print('FAKE DRIVE: $e\n$st');
        rethrow;
      }
    });
  }

  Future<void> _handle(HttpRequest req) async {
    {
      final body = Uint8List.fromList(await req.fold<List<int>>([], (a, b) => a..addAll(b)));
      void json(int code, Object data) {
        req.response
          ..statusCode = code
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(data));
        req.response.close();
      }

      final path = Uri.decodeFull(req.uri.path);
      if (req.headers.value('authorization') != 'Bearer AT' && !path.startsWith('/dl/') && !path.startsWith('/upload/')) return json(401, {'error_summary': 'expired_access_token'});

      List<String> childrenOf(String dir) => [
            for (final p in files.keys)
              if (p.startsWith('$dir/') && !p.substring(dir.length + 1).contains('/')) p.substring(dir.length + 1),
          ];
      // ---- Dropbox, as its documentation says: paths do not tell upper from lower case, a write or a move makes the folders on the
      // way, a file in the way of a folder is "file_ancestor", an item in the way of the target is "to/conflict/file" or ".../folder".
      String? keyOf(String p) => [for (final k in files.keys) if (k.toLowerCase() == p.toLowerCase()) k].firstOrNull;
      bool isDir(String p) => dirs.any((d) => d.toLowerCase() == p.toLowerCase()) || files.keys.any((k) => k.toLowerCase().startsWith('${p.toLowerCase()}/'));
      String? fileAncestor(String p) {
        final parts = p.split('/');
        for (var i = 2; i < parts.length; i++) {
          final up = parts.sublist(0, i).join('/');
          if (keyOf(up) != null) return up;
        }
        return null;
      }

      void makeDirs(String p) {
        final parts = p.split('/');
        for (var i = 2; i < parts.length; i++) {
          final up = parts.sublist(0, i).join('/');
          if (!isDir(up)) dirs.add(up);
        }
      }

      Map<String, Object?> pathArg() => (jsonDecode(utf8.decode(body)) as Map).cast<String, Object?>();
      List<String> folderNamesOf(String dir) => {
            for (final d in dirs)
              if (d.toLowerCase().startsWith('${dir.toLowerCase()}/') && !d.substring(dir.length + 1).contains('/')) d.substring(dir.length + 1),
            for (final k in files.keys)
              if (k.toLowerCase().startsWith('${dir.toLowerCase()}/') && k.substring(dir.length + 1).contains('/')) k.substring(dir.length + 1).split('/').first,
          }.toList();
      List<Map<String, String>> entriesOf(String dir) => [
            for (final n in childrenOf(keyOf(dir) ?? dir)) {'.tag': 'file', 'name': n},
            for (final n in folderNamesOf(dir)) {'.tag': 'folder', 'name': n},
          ];
      if (path == '/2/files/list_folder') {
        final dir = pathArg()['path'] as String;
        if (dir.isNotEmpty && !isDir(dir)) return json(409, {'error_summary': 'path/not_found/..'});
        final entries = entriesOf(dir);
        return json(200, {'entries': entries.take(2).toList(), 'has_more': entries.length > 2, 'cursor': '$dir|2'});
      }
      if (path == '/2/files/list_folder/continue') {
        final cursor = (pathArg()['cursor'] as String).split('|');
        final entries = entriesOf(cursor[0]).skip(int.parse(cursor[1])).toList();
        return json(200, {'entries': entries.take(2).toList(), 'has_more': entries.length > 2, 'cursor': '${cursor[0]}|${int.parse(cursor[1]) + 2}'});
      }
      if (path == '/2/files/download') {
        final k = keyOf((jsonDecode(req.headers.value('dropbox-api-arg')!) as Map)['path'] as String);
        if (k == null) return json(409, {'error_summary': 'path/not_found/'});
        req.response
          ..statusCode = 200
          ..add(files[k]!);
        return req.response.close();
      }
      if (path == '/2/files/upload') {
        final target = (jsonDecode(req.headers.value('dropbox-api-arg')!) as Map)['path'] as String;
        if (isDir(target)) return json(409, {'error_summary': 'path/conflict/folder/.'});
        if (fileAncestor(target) != null) return json(409, {'error_summary': 'path/conflict/file_ancestor/.'});
        makeDirs(target);
        files.remove(keyOf(target));
        files[target] = body;
        return json(200, {});
      }
      if (path == '/2/files/get_metadata') {
        final p = pathArg()['path'] as String;
        if (keyOf(p) == null && !isDir(p)) return json(409, {'error_summary': 'path/not_found/.'});
        return json(200, {'.tag': keyOf(p) != null ? 'file' : 'folder'});
      }
      if (path == '/2/files/delete_v2') {
        final p = pathArg()['path'] as String;
        if (keyOf(p) == null && !isDir(p)) return json(409, {'error_summary': 'path_lookup/not_found/'});
        files.removeWhere((k, _) => k.toLowerCase() == p.toLowerCase() || k.toLowerCase().startsWith('${p.toLowerCase()}/'));
        dirs.removeWhere((d) => d.toLowerCase() == p.toLowerCase() || d.toLowerCase().startsWith('${p.toLowerCase()}/'));
        return json(200, {'metadata': {}});
      }

      if (path == '/2/files/move_v2') {
        final arg = pathArg();
        final from = arg['from_path'] as String, to = arg['to_path'] as String;
        if (arg['autorename'] != false) return json(500, {'error_summary': 'autorename must be off'});
        moves.add('$from -> $to');
        final fromKey = keyOf(from);
        if (fromKey == null && !isDir(from)) return json(409, {'error_summary': 'from_lookup/not_found/..'});
        if (from.toLowerCase() == to.toLowerCase()) return json(409, {'error_summary': 'to/conflict/${fromKey != null ? 'file' : 'folder'}/..'});
        if (to.toLowerCase().startsWith('${from.toLowerCase()}/')) return json(409, {'error_summary': 'cant_move_folder_into_itself/'});
        if (keyOf(to) != null) return json(409, {'error_summary': 'to/conflict/file/..'});
        if (isDir(to)) return json(409, {'error_summary': 'to/conflict/folder/..'});
        if (fileAncestor(to) != null) return json(409, {'error_summary': 'to/conflict/file_ancestor/..'});
        makeDirs(to);
        if (fromKey != null) {
          files[to] = files.remove(fromKey)!;
        } else {
          for (final k in [for (final k in files.keys) if (k.toLowerCase().startsWith('${from.toLowerCase()}/')) k]) {
            files[to + k.substring(from.length)] = files.remove(k)!;
          }
          final moved = [for (final d in dirs) if (d.toLowerCase() == from.toLowerCase() || d.toLowerCase().startsWith('${from.toLowerCase()}/')) d];
          dirs.removeAll(moved);
          for (final d in moved) {
            dirs.add(to + d.substring(from.length));
          }
          dirs.add(to);
        }
        return json(200, {'metadata': {}});
      }

      // ---- OneDrive
      const root = '/v1.0/me/drive/special/approot:';
      if (path.startsWith(root)) {
        final rest = path.substring(root.length);
        if (req.method == 'GET' && rest.endsWith(':/children')) {
          final dir = rest.substring(0, rest.length - ':/children'.length);
          final skip = int.tryParse(req.uri.queryParameters['skip'] ?? '') ?? 0;
          final names = childrenOf(dir).skip(skip).toList();
          if (childrenOf(dir).isEmpty) return json(404, {'error': {'code': 'itemNotFound'}});
          return json(200, {
            'value': [for (final n in names.take(1)) {'name': n, 'file': {}}],
            if (names.length > 1) '@odata.nextLink': '$address$root${Uri.encodeFull(dir)}:/children?skip=${skip + 1}',
          });
        }
        if (req.method == 'GET' && rest.endsWith(':/content')) {
          final p = rest.substring(0, rest.length - ':/content'.length);
          if (files[p] == null) return json(404, {});
          req.response
            ..statusCode = 302
            ..headers.set('location', '$address/dl${Uri.encodeFull(p)}');
          return req.response.close();
        }
        if (req.method == 'PUT' && rest.endsWith(':/content')) {
          // a small file goes up in one request
          files[rest.substring(0, rest.length - ':/content'.length)] = body;
          return json(201, {'id': 'ITEM-simple'});
        }
        if (req.method == 'POST' && rest.endsWith(':/createUploadSession')) {
          final p = rest.substring(0, rest.length - ':/createUploadSession'.length);
          final id = '${_uploads.length + 1}';
          _uploads[id] = p;
          _pending[id] = BytesBuilder();
          return json(200, {'uploadUrl': '$address/upload/$id'});
        }
        if (req.method == 'DELETE') {
          return files.remove(rest) == null ? json(404, {}) : (req.response..statusCode = 204).close();
        }
      }
      if (path.startsWith('/dl/')) {
        final f = files[path.substring('/dl'.length)];
        if (f == null) return json(404, {});
        if (req.headers.value('authorization') != null) return json(400, {'error': 'the sign-in was passed on'});
        req.response
          ..statusCode = 200
          ..add(f);
        return req.response.close();
      }
      if (path.startsWith('/upload/')) {
        final id = path.substring('/upload/'.length);
        _pending[id]!.add(body);
        final m = RegExp(r'bytes (\d+)-(\d+)/(\d+)').firstMatch(req.headers.value('content-range')!)!;
        if (int.parse(m.group(2)!) + 1 < int.parse(m.group(3)!)) return json(202, {});
        files[_uploads[id]!] = _pending[id]!.toBytes();
        return json(201, {'id': 'ITEM$id'});
      }
      json(404, {});
    }
  }

  Future<void> stop() => server.close(force: true);
}

/// A key in a listing, escaped as S3 does.
String _xml(String k) => k.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll("'", '&apos;').replaceAll('"', '&quot;');

/// An S3 that checks signatures, with listing.
class _FakeS3 {
  late HttpServer server;
  final objects = <String, Uint8List>{};
  final signer = const SigV4(accessKey: 'AKID', secretKey: 'topsecret', region: 'auto');
  int rejected = 0;
  int copies = 0;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = Uint8List.fromList(await req.fold<List<int>>([], (a, b) => a..addAll(b)));
      final host = '127.0.0.1:${server.port}';
      void reply(int code, [String text = '']) {
        req.response
          ..statusCode = code
          ..write(text);
        req.response.close();
      }

      final auth = req.headers.value('authorization') ?? '';
      final hash = req.headers.value('x-amz-content-sha256') ?? '';
      final signed = RegExp(r'SignedHeaders=([^,]+)').firstMatch(auth)?.group(1)?.split(';') ?? const <String>[];
      final headers = {for (final h in signed) h: h == 'host' ? host : req.headers.value(h) ?? ''};
      final time = req.headers.value('x-amz-date') ?? '20200101T000000Z';
      final when = DateTime.parse('${time.substring(0, 4)}-${time.substring(4, 6)}-${time.substring(6, 8)}T${time.substring(9, 11)}:${time.substring(11, 13)}:${time.substring(13, 15)}Z');
      final expected = signer.sign(method: req.method, path: req.uri.path, headers: headers, payloadHash: hash, now: when, query: req.uri.queryParameters);
      if (expected['Authorization'] != auth || hash != SigV4.sha256Hex(body)) {
        rejected++;
        return reply(403, '<Error><Code>SignatureDoesNotMatch</Code></Error>');
      }
      if (!req.uri.path.startsWith('/bucket')) return reply(404, '<Error><Code>NoSuchBucket</Code></Error>');
      if (req.method == 'GET' && req.uri.queryParameters['list-type'] == '2') {
        final prefix = req.uri.queryParameters['prefix'] ?? '';
        final token = int.tryParse(req.uri.queryParameters['continuation-token'] ?? '') ?? 0;
        final flat = req.uri.queryParameters['delimiter'] == '/';
        final keys = [for (final k in objects.keys) if (k.startsWith(prefix) && (!flat || !k.substring(prefix.length).contains('/'))) k]..sort();
        final page = keys.skip(token).take(2).toList();
        final more = keys.length > token + 2;
        return reply(200, '<ListBucketResult>${[for (final k in page) '<Contents><Key>${_xml(k)}</Key></Contents>'].join()}<IsTruncated>$more</IsTruncated>${more ? '<NextContinuationToken>${token + 2}</NextContinuationToken>' : ''}</ListBucketResult>');
      }
      final key = Uri.decodeFull(req.uri.path.substring('/bucket/'.length));
      switch (req.method) {
        case 'PUT':
          final copy = req.headers.value('x-amz-copy-source');
          if (copy != null) {
            copies++;
            // as documented, the source is URL-encoded (a space, a '#' or a letter with an accent is no header value as it is)
            if (copy != SigV4.encode(Uri.decodeComponent(copy), keepSlash: true)) return reply(400, '<Error><Code>InvalidArgument</Code><Message>x-amz-copy-source must be URL-encoded</Message></Error>');
            if (Uri.decodeComponent(copy) == '/bucket/$key') return reply(400, '<Error><Code>InvalidRequest</Code></Error>'); // (a copy onto itself)
            final source = objects[Uri.decodeComponent(copy).substring('/bucket/'.length)];
            if (source == null) return reply(404, '<Error><Code>NoSuchKey</Code></Error>');
            objects[key] = source;
            return reply(200, '<CopyObjectResult><ETag>x</ETag></CopyObjectResult>');
          }
          objects[key] = body;
          return reply(200);
        case 'GET':
          final o = objects[key];
          if (o == null) return reply(404, '<Error><Code>NoSuchKey</Code></Error>');
          req.response
            ..statusCode = 200
            ..add(o);
          return req.response.close();
        case 'DELETE':
          objects.remove(key);
          return reply(204);
      }
      reply(404);
    });
  }

  Future<void> stop() => server.close(force: true);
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
    final s3 = _FakeS3();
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
    final drive = _FakeDrive();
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
    final drive = _FakeDrive();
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
