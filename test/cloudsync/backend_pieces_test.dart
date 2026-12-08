import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/cloudsync/cloud_folder.dart';
import 'package:notes/cloudsync/folder_sync.dart';
import 'package:notes/collab/dropbox_storage.dart';
import 'package:notes/collab/google_drive_storage.dart';
import 'package:notes/collab/nextcloud_storage.dart';
import 'package:notes/collab/onedrive_storage.dart';
import 'package:notes/collab/s3_storage.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/settings_repository.dart';
import 'package:notes/data/task_repository.dart';
import 'package:notes/devicesync/sync_devices.dart';
import 'package:notes/devicesync/sync_keys.dart';
import 'package:notes/sync/caldav_service.dart';

import '../collab/fake_google_drive.dart';
import '../devicesync/harness.dart';
import '../support/temp_dir.dart';

/// The real folder backends (WebDAV, S3, Dropbox, OneDrive, Google Drive) carrying the pieces of a lecture recording: 4 MB files (sealed:
/// 4194345 bytes), a marker, listings past the page of the service, deletion and retries. Each backend is driven through its own class over
/// a fake HTTP adapter that stands in for the service (nothing is listening anywhere, no server is started) and that holds the limits of
/// the real one; every request is recorded to be looked at.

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

class _Req {
  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final int size;
  const _Req(this.method, this.uri, this.headers, this.size);
  String get tag => '$method ${uri.path}';
  @override
  String toString() => '$tag ($size bytes)';
}

/// Sits in front of a fake service: records every request and can fail the next ones that start with a "METHOD path".
class _Wire implements HttpClientAdapter {
  final HttpClientAdapter inner;
  final log = <_Req>[];
  final _fails = <(String, int)>[];
  _Wire(this.inner);

  void failNext(String when, int status, {int times = 1}) {
    for (var i = 0; i < times; i++) {
      _fails.add((when, status));
    }
  }

  @override
  void close({bool force = false}) => inner.close(force: force);

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final body = BytesBuilder(copy: false);
    if (requestStream != null) {
      await for (final c in requestStream) {
        body.add(c);
      }
    }
    final bytes = body.takeBytes();
    final req = _Req(options.method, options.uri, {for (final e in options.headers.entries) e.key.toLowerCase(): '${e.value}'}, bytes.length);
    log.add(req);
    for (var i = 0; i < _fails.length; i++) {
      if (req.tag.startsWith(_fails[i].$1)) {
        final f = _fails.removeAt(i);
        return ResponseBody.fromString('', f.$2, headers: {if (f.$2 == 429) 'retry-after': ['0']});
      }
    }
    return inner.fetch(options, Stream.value(bytes), cancelFuture);
  }
}

ResponseBody _json(int status, Object data) => ResponseBody.fromString(jsonEncode(data), status, headers: {'content-type': ['application/json']});
ResponseBody _bytes(int status, List<int> data) => ResponseBody.fromBytes(data, status, headers: {'content-type': ['application/octet-stream']});
ResponseBody _empty(int status, [Map<String, List<String>> headers = const {}]) => ResponseBody.fromString('', status, headers: headers);

Dio _dio(HttpClientAdapter adapter) => Dio(BaseOptions(validateStatus: (s) => s != null && s < 500))..httpClientAdapter = adapter;

/// What a request carries in a header (the name in lower case).
String _h(RequestOptions o, String name) {
  for (final e in o.headers.entries) {
    if (e.key.toLowerCase() == name) return '${e.value}';
  }
  return '';
}

// ---- Nextcloud: WebDAV

class _WebDav implements HttpClientAdapter {
  static const base = '/remote.php/dav/files/alice/';
  final files = <String, Uint8List>{};
  final dirs = <String>{};
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final body = BytesBuilder(copy: false);
    if (requestStream != null) {
      await for (final c in requestStream) {
        body.add(c);
      }
    }
    final bytes = body.takeBytes();
    if (_h(options, 'authorization') != 'Basic ${base64Encode(utf8.encode('alice:app-pw'))}') return _empty(401);
    final path = Uri.decodeFull(options.uri.path);
    if (!path.startsWith(base)) return _empty(404);
    final rel = path.substring(base.length).replaceAll(RegExp(r'/+$'), '');
    final parent = rel.contains('/') ? rel.substring(0, rel.lastIndexOf('/')) : '';
    switch (options.method) {
      case 'MKCOL':
        if (dirs.contains(rel)) return _empty(405);
        if (parent.isNotEmpty && !dirs.contains(parent)) return _empty(409);
        dirs.add(rel);
        return _empty(201);
      case 'PUT':
        if (parent.isNotEmpty && !dirs.contains(parent)) return _empty(409);
        if (_h(options, 'content-length') != '${bytes.length}') return _empty(400);
        final fresh = !files.containsKey(rel);
        files[rel] = bytes;
        return _empty(fresh ? 201 : 204);
      case 'GET':
        final f = files[rel];
        return f == null ? _empty(404) : _bytes(200, f);
      case 'DELETE':
        return files.remove(rel) == null ? _empty(404) : _empty(204);
      case 'PROPFIND':
        if (!dirs.contains(rel)) return _empty(404);
        String href(String p, {bool dir = false}) => '<d:href>$base${p.split('/').map(Uri.encodeComponent).join('/')}${dir ? '/' : ''}</d:href>';
        final out = StringBuffer('<?xml version="1.0"?><d:multistatus xmlns:d="DAV:"><d:response>${href(rel, dir: true)}</d:response>');
        for (final p in files.keys) {
          if (p.startsWith('$rel/') && !p.substring(rel.length + 1).contains('/')) out.write('<d:response>${href(p)}</d:response>');
        }
        for (final p in dirs) {
          if (p.startsWith('$rel/') && !p.substring(rel.length + 1).contains('/')) out.write('<d:response>${href(p, dir: true)}</d:response>');
        }
        out.write('</d:multistatus>');
        return ResponseBody.fromString(out.toString(), 207, headers: {'content-type': ['application/xml']});
    }
    return _empty(405);
  }
}

// ---- S3

class _S3 implements HttpClientAdapter {
  final objects = <String, Uint8List>{};
  int page = 10;
  int rejected = 0;
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final body = BytesBuilder(copy: false);
    if (requestStream != null) {
      await for (final c in requestStream) {
        body.add(c);
      }
    }
    final bytes = body.takeBytes();
    final signed = _h(options, 'authorization').startsWith('AWS4-HMAC-SHA256 ') && _h(options, 'x-amz-date').isNotEmpty;
    // (the signature itself is checked in s3_storage_test; here the body has to be the one the signature covers)
    if (!signed || (options.method == 'PUT' && _h(options, 'x-amz-content-sha256') != sha256.convert(bytes).toString())) {
      rejected++;
      return ResponseBody.fromString('<Error><Code>SignatureDoesNotMatch</Code></Error>', 403);
    }
    final uri = options.uri;
    if (!uri.path.startsWith('/bucket')) return ResponseBody.fromString('<Error><Code>NoSuchBucket</Code></Error>', 404);
    if (options.method == 'GET' && uri.queryParameters['list-type'] == '2') {
      final prefix = uri.queryParameters['prefix'] ?? '';
      final from = int.tryParse(uri.queryParameters['continuation-token'] ?? '') ?? 0;
      final keys = [for (final k in objects.keys) if (k.startsWith(prefix) && !k.substring(prefix.length).contains('/')) k]..sort();
      final shown = keys.skip(from).take(page).toList();
      final more = keys.length > from + page;
      return ResponseBody.fromString(
          '<ListBucketResult>${[for (final k in shown) '<Contents><Key>${k.replaceAll('&', '&amp;')}</Key></Contents>'].join()}<IsTruncated>$more</IsTruncated>'
          '${more ? '<NextContinuationToken>${from + page}</NextContinuationToken>' : ''}</ListBucketResult>',
          200);
    }
    final key = Uri.decodeFull(uri.path.substring('/bucket/'.length));
    switch (options.method) {
      case 'PUT':
        if (bytes.length > 5 * 1024 * 1024 * 1024) return ResponseBody.fromString('<Error><Code>EntityTooLarge</Code></Error>', 400);
        objects[key] = bytes;
        return _empty(200);
      case 'GET':
        final o = objects[key];
        return o == null ? ResponseBody.fromString('<Error><Code>NoSuchKey</Code></Error>', 404) : _bytes(200, o);
      case 'DELETE':
        objects.remove(key);
        return _empty(204);
    }
    return _empty(405);
  }
}

// ---- Dropbox

class _Dropbox implements HttpClientAdapter {
  final files = <String, Uint8List>{};
  int page = 10;
  @override
  void close({bool force = false}) {}

  List<String> _children(String dir) => [
        for (final p in files.keys)
          if (p.startsWith('$dir/') && !p.substring(dir.length + 1).contains('/')) p.substring(dir.length + 1),
      ]..sort();

  ResponseBody _page(String dir, int from, int limit) {
    final names = _children(dir);
    if (names.isEmpty) return _json(409, {'error_summary': 'path/not_found/..'});
    final take = min(limit, page);
    return _json(200, {
      'entries': [for (final n in names.skip(from).take(take)) {'.tag': 'file', 'name': n}],
      'has_more': names.length > from + take,
      'cursor': '$dir|${from + take}',
    });
  }

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final body = BytesBuilder(copy: false);
    if (requestStream != null) {
      await for (final c in requestStream) {
        body.add(c);
      }
    }
    final bytes = body.takeBytes();
    if (_h(options, 'authorization') != 'Bearer AT') return _json(401, {'error_summary': 'expired_access_token'});
    final path = options.uri.path;
    Map<String, dynamic> arg() => jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    Map<String, dynamic> header() => jsonDecode(_h(options, 'dropbox-api-arg')) as Map<String, dynamic>;
    switch (path) {
      case '/2/files/list_folder':
        return _page(arg()['path'] as String, 0, arg()['limit'] as int);
      case '/2/files/list_folder/continue':
        final c = (arg()['cursor'] as String).split('|');
        return _page(c[0], int.parse(c[1]), 1000);
      case '/2/files/download':
        final f = files[header()['path']];
        return f == null ? _json(409, {'error_summary': 'path/not_found/'}) : _bytes(200, f);
      case '/2/files/upload':
        if (_h(options, 'content-type') != 'application/octet-stream') return _json(400, {'error_summary': 'content type'});
        if (bytes.length > 150 * 1024 * 1024) return _json(413, {'error_summary': 'too_large'});
        files[header()['path'] as String] = bytes;
        return _json(200, {});
      case '/2/files/delete_v2':
        return files.remove(arg()['path']) == null ? _json(409, {'error_summary': 'path_lookup/not_found/'}) : _json(200, {});
    }
    return _json(404, {});
  }
}

// ---- OneDrive (Microsoft Graph)

class _Graph implements HttpClientAdapter {
  static const root = '/v1.0/me/drive/special/approot:';
  final files = <String, Uint8List>{};
  final _sessions = <String, ({String path, BytesBuilder data})>{};
  int page = 10;

  /// What a real service would have refused (the test asserts there is none).
  final violations = <String>[];
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final body = BytesBuilder(copy: false);
    if (requestStream != null) {
      await for (final c in requestStream) {
        body.add(c);
      }
    }
    final bytes = body.takeBytes();
    final uri = options.uri;
    final path = Uri.decodeFull(uri.path);
    if (uri.host == 'dl.graph.test') {
      if (_h(options, 'authorization').isNotEmpty) return _json(400, {'error': 'the sign-in was passed on'});
      final f = files[path.substring('/dl'.length)];
      return f == null ? _json(404, {}) : _bytes(200, f);
    }
    if (uri.host == 'upload.graph.test') {
      final s = _sessions[path.substring('/upload/'.length)];
      if (s == null) return _json(404, {});
      final m = RegExp(r'bytes (\d+)-(\d+)/(\d+)').firstMatch(_h(options, 'content-range'));
      if (m == null) return _json(400, {});
      final from = int.parse(m.group(1)!), to = int.parse(m.group(2)!), total = int.parse(m.group(3)!);
      if (from != s.data.length || to - from + 1 != bytes.length) return _json(416, {});
      final last = to + 1 == total;
      // (a fragment is a multiple of 320 KiB, except the last, and at most 60 MiB)
      if ((!last && bytes.length % (320 * 1024) != 0) || bytes.length > 60 * 1024 * 1024) violations.add('fragment of ${bytes.length} bytes');
      s.data.add(bytes);
      if (!last) return _json(202, {});
      files[s.path] = s.data.toBytes();
      return _json(201, {'id': 'ITEM'});
    }
    if (_h(options, 'authorization') != 'Bearer AT') return _json(401, {'error': {'code': 'InvalidAuthenticationToken'}});
    if (!path.startsWith(root)) return _json(404, {});
    final rest = path.substring(root.length);
    final m = options.method;
    List<String> children(String dir) => [
          for (final p in files.keys)
            if (p.startsWith('$dir/') && !p.substring(dir.length + 1).contains('/')) p.substring(dir.length + 1),
        ]..sort();
    if (m == 'GET' && rest.endsWith(':/children')) {
      final dir = rest.substring(0, rest.length - ':/children'.length);
      final all = children(dir);
      if (all.isEmpty) return _json(404, {'error': {'code': 'itemNotFound'}});
      final from = int.tryParse(uri.queryParameters['skip'] ?? '') ?? 0;
      final take = min(int.tryParse(uri.queryParameters[r'$top'] ?? '') ?? 200, page);
      return _json(200, {
        'value': [for (final n in all.skip(from).take(take)) {'name': n, 'file': {}}],
        if (all.length > from + take) '@odata.nextLink': 'https://graph.test$root${Uri.encodeFull(dir)}:/children?skip=${from + take}&\$top=$take',
      });
    }
    if (m == 'GET' && rest.endsWith(':/content')) {
      final p = rest.substring(0, rest.length - ':/content'.length);
      if (files[p] == null) return _json(404, {});
      return ResponseBody.fromString('', 302, headers: {'location': ['https://dl.graph.test/dl${Uri.encodeFull(p)}']});
    }
    if (m == 'PUT' && rest.endsWith(':/content')) {
      if (bytes.length > 4 * 1024 * 1024) {
        violations.add('simple upload of ${bytes.length} bytes');
        return _json(413, {'error': {'code': 'requestEntityTooLarge'}});
      }
      files[rest.substring(0, rest.length - ':/content'.length)] = bytes;
      return _json(201, {'id': 'ITEM'});
    }
    if (m == 'POST' && rest.endsWith(':/createUploadSession')) {
      final id = '${_sessions.length + 1}';
      _sessions[id] = (path: rest.substring(0, rest.length - ':/createUploadSession'.length), data: BytesBuilder(copy: false));
      return _json(200, {'uploadUrl': 'https://upload.graph.test/upload/$id'});
    }
    if (m == 'DELETE') return files.remove(rest) == null ? _json(404, {}) : _empty(204);
    return _json(404, {});
  }
}

/// A folder of one of the services with what is needed to look at it.
class _Backend {
  final String name;
  final _Wire wire;

  /// A new folder object over the service (what another device would have).
  final Future<CloudFolder> Function() make;

  /// The "METHOD path" a write of a piece starts with (to make it fail).
  final String pieceWrite;

  /// How many entries a listing page of the service holds in the fake (smaller than the real one, to have pages).
  final void Function(int) setPage;

  /// Whatever the service would have refused.
  final List<String> Function() refused;

  /// The largest single file the service takes in one request, and the limit the piece is held against.
  final int pieceLimit;

  /// Whether a listing is paged by the service.
  final bool paged;
  _Backend(this.name, this.wire, this.make, this.pieceWrite, this.setPage, this.refused, this.pieceLimit, {this.paged = true});
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('pieces_'));
  tearDown(() => deleteTree(dir));

  const signedIn = '{"access":"AT","refresh":"RT","expires":9999999999999}';
  // what a sealed piece is: 4 MB and the seal (see FolderSync.audioPieceBytes)
  const pieceSize = FolderSync.audioPieceBytes + 45;

  Future<_Backend> webdav() async {
    final fake = _WebDav();
    final wire = _Wire(fake);
    final db = await AppDatabase.open(path: '${dir.path}/dav.db');
    addTearDown(db.close);
    final caldav = CalDavService(SettingsRepository(db), TaskRepository(db), secret: _Secret());
    await caldav.save('https://cloud.test/remote.php/dav', 'alice', 'app-pw', taskCalendar: null, eventCalendars: {});
    final storage = NextcloudStorage(caldav, dio: _dio(wire));
    return _Backend('Nextcloud (WebDAV)', wire, () async => storage.folderFor('Lib'), 'PUT ${_WebDav.base}Lib/', (_) {}, () => const [], 100 * 1024 * 1024, paged: false);
  }

  Future<_Backend> s3() async {
    final fake = _S3();
    final wire = _Wire(fake);
    final db = await AppDatabase.open(path: '${dir.path}/s3.db');
    addTearDown(db.close);
    final storage = S3Storage(SettingsRepository(db), secret: _Secret(), dio: _dio(wire), now: () => DateTime.utc(2030, 1, 1));
    await storage.save(const S3Config(endpoint: 'https://s3.test', region: 'auto', bucket: 'bucket', accessKey: 'AKID'), 'topsecret');
    return _Backend('S3', wire, () async => storage.folderFor('Lib'), 'PUT /bucket/Lib/', (n) => fake.page = n, () => [if (fake.rejected > 0) '${fake.rejected} rejected'], 5 * 1024 * 1024 * 1024);
  }

  Future<_Backend> dropbox() async {
    final fake = _Dropbox();
    final wire = _Wire(fake);
    final storage = DropboxStorage(appKey: 'k', store: _Secret(signedIn), dio: _dio(wire), apiHost: 'https://api.dropbox.test', contentHost: 'https://content.dropbox.test');
    await storage.load();
    return _Backend('Dropbox', wire, () async => storage.folderFor('Lib'), 'POST /2/files/upload', (n) => fake.page = n, () => const [], 150 * 1024 * 1024);
  }

  Future<_Backend> onedrive() async {
    final fake = _Graph();
    final wire = _Wire(fake);
    final storage = OneDriveStorage(clientId: 'c', store: _Secret(signedIn), dio: _dio(wire), graphHost: 'https://graph.test', sharesHost: 'https://shares.test');
    await storage.load();
    return _Backend('OneDrive', wire, () async => storage.folderFor('Lib'), 'PUT /upload/', (n) => fake.page = n, () => fake.violations, 60 * 1024 * 1024);
  }

  Future<_Backend> drive() async {
    final fake = FakeGoogleDrive();
    final wire = _Wire(fake);
    return _Backend('Google Drive', wire, () async {
      final storage = GoogleDriveStorage(
        clientId: 'id.apps.googleusercontent.com',
        store: _Secret(),
        dio: _dio(wire),
        tokenUrl: 'https://oauth2.test/token',
        apiHost: 'https://drive.test',
        loopback: false,
        sleep: (_) async {},
      );
      await storage.oauth.adopt('RT1');
      fake.validToken = 'AT${fake.refreshCalls + 2}'; // (the token this device is going to be given)
      return storage.folderFor('Lib');
    }, 'POST /upload/drive/v3/files', (n) => fake.pageCap = n, () => const [], GoogleDriveStorage.multipartMax);
  }

  final makers = <String, Future<_Backend> Function()>{'Nextcloud (WebDAV)': webdav, 'S3': s3, 'Dropbox': dropbox, 'OneDrive': onedrive, 'Google Drive': drive};

  final rnd = Random(11);
  final piece = Uint8List.fromList([for (var i = 0; i < pieceSize; i++) rnd.nextInt(256)]);
  const noDelay = [Duration.zero, Duration.zero, Duration.zero];
  const pieceName = 'r-shared/0123456789abcdef01234567';

  test('a sealed piece of a recording is under the biggest single request of every service', () {
    // (Nextcloud: no limit of its own, a proxy in front of it commonly stops at 100 MB; S3: 5 GB for one PUT; Dropbox: 150 MB for
    // files/upload; OneDrive: 4 MB for a simple upload, which is why bigger files go in a session in fragments; Drive: 5 MB for a
    // multipart upload, more in a resumable session)
    for (final limit in [100 * 1024 * 1024, 5 * 1024 * 1024 * 1024, 150 * 1024 * 1024, 5 * 1024 * 1024]) {
      expect(pieceSize + 64 * 1024, lessThan(limit));
    }
    expect(pieceSize, greaterThan(4 * 1024 * 1024), reason: 'with its seal a piece is over the 4 MB of a simple OneDrive upload, so that one goes in a session');
    expect(pieceSize + 64 * 1024, lessThan(GoogleDriveStorage.multipartMax), reason: 'a piece goes up in one multipart request on Drive');
  });

  for (final entry in makers.entries) {
    group(entry.key, () {
      late _Backend b;
      setUp(() async => b = await entry.value());

      test('a piece goes up as a request of its own size, and comes back whole', () async {
        final folder = await b.make();
        b.wire.log.clear();
        await folder.write('$pieceName.0', piece);
        final writes = b.wire.log.where((r) => r.method != 'GET' && r.size > 1024 * 1024).toList();
        switch (b.name) {
          case 'Nextcloud (WebDAV)':
          case 'S3':
            expect(writes.map((r) => r.method), ['PUT']);
            expect(writes.single.size, piece.length);
            expect(writes.single.headers['content-type'], 'application/octet-stream');
            expect(writes.single.headers['content-length'], '${piece.length}');
            expect(Uri.decodeFull(writes.single.uri.path), endsWith('$pieceName.0'));
          case 'Dropbox':
            expect(writes.single.tag, 'POST /2/files/upload');
            expect(writes.single.size, piece.length);
            expect(writes.single.headers['content-type'], 'application/octet-stream');
            expect(jsonDecode(writes.single.headers['dropbox-api-arg']!), {'path': '/Lib/$pieceName.0', 'mode': 'overwrite', 'mute': true});
          case 'OneDrive':
            // a session, then fragments that add up to the piece (3.2 MB each, the last the rest)
            expect(b.wire.log.where((r) => r.tag.endsWith(':/createUploadSession')), hasLength(1));
            expect(writes.every((r) => r.method == 'PUT'), isTrue);
            final all = b.wire.log.where((r) => r.method == 'PUT').toList();
            expect(all.fold<int>(0, (s, r) => s + r.size), piece.length);
            expect(all.length, 2);
            expect(all.first.headers['content-range'], 'bytes 0-${all.first.size - 1}/${piece.length}');
            expect(all.last.headers['content-range'], endsWith('/${piece.length}'));
          case 'Google Drive':
            expect(writes.single.tag, 'POST /upload/drive/v3/files?uploadType=multipart'.split('?').first);
            expect(writes.single.uri.queryParameters['uploadType'], 'multipart');
            expect(writes.single.headers['content-type'], startsWith('multipart/related'));
            expect(writes.single.size, inInclusiveRange(piece.length, piece.length + 4096));
        }
        expect(b.refused(), isEmpty);
        expect(await folder.read('$pieceName.0'), piece);
        // (a marker next to it: a small file, a simple request)
        final marker = Uint8List.fromList(utf8.encode('{"v":1,"sha":"x","b":1,"n":1}'));
        await folder.write('$pieceName.i', marker);
        expect(await folder.read('$pieceName.i'), marker);
        expect(await folder.read('$pieceName.1'), isNull);
        expect(b.refused(), isEmpty);
      });

      test('a listing of more files than a page of the service holds is whole', () async {
        b.setPage(7);
        final folder = await b.make();
        final names = [for (var i = 0; i < 40; i++) '${(i * 7919).toRadixString(16).padLeft(24, '0')}.${i % 3 == 0 ? 'i' : '$i'}'];
        for (final n in names) {
          await folder.write('r-shared/$n', Uint8List.fromList([1, 2, 3]));
        }
        b.wire.log.clear();
        final listed = await folder.list('r-shared');
        expect(listed.toSet(), names.toSet());
        expect(listed.length, names.length, reason: 'no name twice');
        final asks = b.wire.log.where((r) => r.method == 'GET' || r.method == 'PROPFIND' || r.tag.contains('list_folder')).length;
        if (b.paged) {
          expect(asks, greaterThanOrEqualTo(6), reason: '40 names in pages of 7: ${b.wire.log.join(', ')}');
        } else {
          expect(b.wire.log.where((r) => r.method == 'PROPFIND'), hasLength(1), reason: 'WebDAV answers a listing in one');
        }
        expect(await folder.list('r-shared/none'), isEmpty);
        expect(await folder.list('nothing-here'), isEmpty);
      });

      test('deleting takes a piece and its marker away, and a file that is not there is no error', () async {
        final folder = await b.make();
        await folder.write('$pieceName.0', piece);
        await folder.write('$pieceName.i', Uint8List.fromList([1]));
        await folder.delete('$pieceName.i');
        expect(await folder.read('$pieceName.i'), isNull);
        expect(await folder.read('$pieceName.0'), piece);
        await folder.delete('$pieceName.0');
        await folder.delete('$pieceName.0');
        await folder.delete('$pieceName.9');
        expect(await folder.read('$pieceName.0'), isNull);
        expect(await folder.list('r-shared'), isEmpty);
      });

      test('a busy service (503, 429) is waited out for a piece, and a service that says no is not asked again', () async {
        final folder = RetryingFolder(await b.make(), delays: noDelay);
        // (a first piece so that the folders are there, and the retry is of the piece alone)
        await folder.write('$pieceName.1', Uint8List.fromList([1]));
        b.wire.log.clear();
        b.wire.failNext(b.pieceWrite, 503, times: 2);
        await folder.write('$pieceName.0', piece);
        expect(await folder.read('$pieceName.0'), piece);
        expect(b.wire.log.where((r) => r.tag.startsWith(b.pieceWrite)).length, greaterThanOrEqualTo(3), reason: 'two refused, one that went through');

        b.wire.failNext(b.pieceWrite, 429);
        await folder.write('$pieceName.2', piece);
        expect(await folder.read('$pieceName.2'), piece);

        // not transient: a full account is told at once
        b.wire.log.clear();
        b.wire.failNext(b.pieceWrite, 507, times: 5);
        await expectLater(folder.write('$pieceName.3', piece), throwsA(anyOf(isA<CloudFolderException>(), isA<DioException>())));
        expect(b.wire.log.where((r) => r.tag.startsWith(b.pieceWrite)).length, 1, reason: 'not tried again');
        expect(await folder.read('$pieceName.3'), isNull);
      });

      test('a recording of 9 MB goes through the service from one device to the other, once, in the pieces and the marker', () async {
        final root = await Directory.systemTemp.createTemp('piecesync_');
        addTearDown(() => deleteTree(root));
        final secret = SyncSecret.create(Random(5));
        final a = (await Device.create('Laptop', root, profileId: 'aaaaaaaaaaaaaaaa')).withAudio();
        final c = (await Device.create('Tablet', root, profileId: 'aaaaaaaaaaaaaaaa')).withAudio();
        addTearDown(() async {
          await a.db.close();
          await c.db.close();
        });
        for (final d in [a, c]) {
          for (final other in [a, c]) {
            await d.book.add(PairedDevice(id: other.identity.id, name: other.name, publicKey: other.identity.publicKey, addedAt: 1));
          }
        }
        Future<void> run(Device d) async {
          final r = await FolderSync(
            folder: RetryingFolder(await b.make(), delays: noDelay),
            library: d.library,
            book: d.book,
            settings: d.settings,
            deviceId: d.identity.id,
            deviceName: d.name,
            key: secret.cloudKey,
            encrypted: false,
          ).run();
          expect(r.problems, isEmpty);
        }

        final n = await a.note('Lecture', 'text');
        for (final d in [a, c, a, c]) {
          await run(d);
        }
        final sound = Uint8List.fromList([for (var i = 0; i < 9 * 1024 * 1024; i++) (i * 31 + (i >> 8)) & 255]);
        final rec = await a.audio!.add(n, sound, title: 'Long', duration: const Duration(minutes: 9));
        b.wire.log.clear();
        for (final d in [a, c, a, c]) {
          await run(d);
        }
        expect(await (await b.make()).list('r-shared'), hasLength(4), reason: 'three pieces and the marker');
        final onC = (await c.audio!.list(n)).single;
        expect((onC.id, onC.bytes), (rec.id, sound.length));
        expect(await c.audio!.bytesOf(onC), sound);
        // up: one copy (9 MB and the seals), though both devices hold it by now; nothing else in the folder is big
        final up = b.wire.log.where((r) => r.method != 'GET' && r.size > 256 * 1024).fold<int>(0, (s, r) => s + r.size);
        expect(up, inInclusiveRange(sound.length, sound.length + 64 * 1024), reason: 'bytes put up: $up');
        expect(b.refused(), isEmpty);
        // ... and taken away with the recording
        await a.audio!.remove(rec);
        for (final d in [a, c, a, c]) {
          await run(d);
        }
        expect(await c.audio!.list(n), isEmpty);
        expect(await (await b.make()).list('r-shared'), isEmpty);
      });
    });
  }
}
