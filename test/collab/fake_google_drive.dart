import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// A stand-in for the Google Drive API (files, uploads, permissions) and Google's token addresses, as a Dio adapter: nothing leaves the
/// process. Only what the app uses is there, with the behaviour that matters (ids, duplicate names, pages, resumable sessions).
class FakeGoogleDrive implements HttpClientAdapter {
  /// id -> file. A folder has `mime` = folder, a file has `bytes`.
  final files = <String, FakeDriveFile>{};
  int _ids = 0, _clock = 0;

  /// Every request as "METHOD path" (with `?uploadType=...` for uploads), in order.
  final log = <String>[];

  /// The files a listing gives per page (small, to have pages).
  int pageCap = 1000;

  /// The access token the API accepts; tokens handed out are `AT<n>`.
  String validToken = 'AT1';
  int tokenCalls = 0, refreshCalls = 0;
  final tokenForms = <Map<String, String>>[];
  final revoked = <String>[];

  /// Answers for the next requests that match [when] (a "METHOD path" prefix), in turn: (status, headers).
  final _failures = <(String, int, Map<String, String>)>[];
  void failNext(String when, int status, [Map<String, String> headers = const {}]) => _failures.add((when, status, headers));

  /// Called when something was made, so that a test can put a duplicate there at that very moment.
  void Function(FakeDriveFile made)? onCreate;

  /// The ranges (`bytes a-b/total`) the resumable sessions were sent, in order.
  final ranges = <String>[];
  final permissions = <String, List<Map<String, Object?>>>{};

  /// What was moved to the bin (by id).
  final bin = <String, FakeDriveFile>{};
  final _sessions = <String, _Session>{};

  static const folder = 'application/vnd.google-apps.folder';

  FakeDriveFile add(String name, {String parent = 'root', bool isFolder = false, Uint8List? bytes, String? created}) {
    final f = FakeDriveFile('F${++_ids}', name, parent, isFolder ? folder : 'application/octet-stream', bytes ?? Uint8List(0), created ?? _time());
    files[f.id] = f;
    return f;
  }

  String _time() => '2026-01-01T00:${(_clock ~/ 60).toString().padLeft(2, '0')}:${(_clock++ % 60).toString().padLeft(2, '0')}.000Z';

  List<FakeDriveFile> named(String name, {String? parent}) => [for (final f in files.values) if (f.name == name && (parent == null || f.parent == parent)) f];

  /// The file at a path of names from the top of the Drive, e.g. `Notation/sync/a/one.bin` (the oldest of equal names), or null.
  FakeDriveFile? at(String path) {
    var parent = 'root';
    FakeDriveFile? found;
    for (final n in path.split('/')) {
      final c = [for (final f in files.values) if (f.parent == parent && f.name == n) f]..sort((a, b) => a.created.compareTo(b.created));
      if (c.isEmpty) return null;
      found = c.first;
      parent = found.id;
    }
    return found;
  }

  @override
  void close({bool force = false}) {}

  ResponseBody _json(int status, Object data, [Map<String, List<String>> headers = const {}]) =>
      ResponseBody.fromString(jsonEncode(data), status, headers: {'content-type': ['application/json'], ...headers});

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
    final method = options.method;
    String header(String name) {
      for (final e in options.headers.entries) {
        if (e.key.toLowerCase() == name) return '${e.value}';
      }
      return '';
    }

    final upload = uri.queryParameters['uploadType'];
    final tag = '$method ${uri.path}${upload == null ? '' : '?uploadType=$upload'}';
    log.add(tag);
    for (var i = 0; i < _failures.length; i++) {
      if (tag.startsWith(_failures[i].$1)) {
        final f = _failures.removeAt(i);
        return _json(f.$2, {'error': {'code': f.$2, 'errors': [{'reason': f.$2 == 403 ? 'rateLimitExceeded' : 'x'}]}}, {for (final e in f.$3.entries) e.key.toLowerCase(): [e.value]});
      }
    }

    // ---- Google's sign-in addresses
    if (uri.host == 'oauth2.test' && uri.path == '/token') {
      final form = Uri.splitQueryString(utf8.decode(bytes));
      tokenForms.add(form);
      if (form['grant_type'] == 'refresh_token') {
        refreshCalls++;
        if (form['refresh_token'] != 'RT1') return _json(400, {'error': 'invalid_grant'});
        return _json(200, {'access_token': 'AT${1 + refreshCalls}', 'expires_in': 3600});
      }
      tokenCalls++;
      return _json(200, {'access_token': 'AT1', 'refresh_token': 'RT1', 'expires_in': 3600, 'scope': 'https://www.googleapis.com/auth/drive.file'});
    }
    if (uri.host == 'oauth2.test' && uri.path == '/revoke') {
      revoked.add(Uri.splitQueryString(utf8.decode(bytes))['token']!);
      return _json(200, {});
    }

    // ---- the Drive
    final auth = header('authorization');
    final isSession = RegExp(r'^/session/').hasMatch(uri.path);
    if (!isSession && auth != 'Bearer $validToken') return _json(401, {'error': {'code': 401, 'message': 'Invalid Credentials'}});

    if (isSession) return _sessionPut(uri, method, header('content-range'), bytes);

    final p = uri.path;
    if (p == '/drive/v3/files' && method == 'GET') return _list(uri);
    if (p == '/drive/v3/files' && method == 'POST') {
      final meta = jsonDecode(utf8.decode(bytes)) as Map;
      if (!_exists((meta['parents'] as List).first as String)) return _json(404, {'error': {'code': 404, 'errors': [{'reason': 'notFound'}]}});
      final f = add(meta['name'] as String, parent: (meta['parents'] as List).first as String, isFolder: meta['mimeType'] == folder);
      onCreate?.call(f);
      return _json(200, {'id': f.id});
    }
    final m = RegExp(r'^/(upload/)?drive/v3/files/([^/]+)(/permissions)?$').firstMatch(p);
    if (m != null) {
      final id = m.group(2)!;
      final f = files[id];
      if (m.group(3) != null && method == 'POST') {
        if (f == null) return _json(404, {'error': {'code': 404}});
        (permissions[id] ??= []).add((jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>());
        return _json(200, {'id': 'perm'});
      }
      if (m.group(1) != null) return _upload(uri, method, id, bytes, header, upload!);
      if (f == null) return _json(404, {'error': {'code': 404, 'errors': [{'reason': 'notFound'}]}});
      if (method == 'GET' && uri.queryParameters['alt'] == 'media') {
        return ResponseBody.fromBytes(f.bytes, 200, headers: {'content-type': ['application/octet-stream']});
      }
      if (method == 'DELETE') {
        files.remove(id);
        return ResponseBody.fromString('', 204);
      }
      if (method == 'PATCH' && (jsonDecode(utf8.decode(bytes)) as Map)['trashed'] == true) {
        bin[id] = files.remove(id)!; // (out of every listing, as the real one: they all ask for trashed = false)
        return _json(200, {'id': id});
      }
      if (method == 'PATCH') {
        // a rename and/or a move between folders (`addParents` / `removeParents`); what is below a folder follows it
        final meta = jsonDecode(utf8.decode(bytes)) as Map;
        final add = uri.queryParameters['addParents'];
        if (add != null && !_exists(add)) return _json(404, {'error': {'code': 404, 'errors': [{'reason': 'notFound'}]}});
        if (add != null && uri.queryParameters['removeParents'] != f.parent) return _json(400, {'error': {'code': 400, 'message': 'removeParents is not the parent'}});
        // a folder cannot go below itself (nor into a folder of its own tree)
        for (var up = add; up != null && up != 'root'; up = files[up]?.parent) {
          if (up == id) return _json(403, {'error': {'code': 403, 'errors': [{'reason': 'cannotAddParent'}]}});
        }
        if (meta['name'] != null) f.name = meta['name'] as String;
        if (add != null) f.parent = add;
        return _json(200, {'id': id});
      }
    }
    if (p == '/upload/drive/v3/files' && method == 'POST') return _upload(uri, method, null, bytes, header, upload!);
    return _json(404, {'error': {'code': 404, 'message': 'no such address in the fake: $tag'}});
  }

  bool _exists(String id) => id == 'root' || files.containsKey(id);

  /// A value of a query as Drive reads it: a backslash makes the next character an ordinary one.
  static String _unq(String s) => s.replaceAllMapped(RegExp(r'\\(.)'), (m) => m.group(1)!);

  ResponseBody _list(Uri uri) {
    final q = uri.queryParameters['q']!;
    final m = RegExp(r"^'(.*)' in parents(?: and name = '(.*)')? and mimeType (=|!=) '(.*)' and trashed = false$").firstMatch(q);
    if (m == null) return _json(400, {'error': {'code': 400, 'message': 'bad q: $q'}});
    final parent = _unq(m.group(1)!);
    if (!_exists(parent)) return _json(404, {'error': {'code': 404, 'errors': [{'reason': 'notFound'}]}});
    final name = m.group(2) == null ? null : _unq(m.group(2)!);
    final wantFolders = m.group(3) == '=';
    var found = [
      for (final f in files.values)
        if (f.parent == parent && (name == null || f.name == name) && (f.mime == folder) == wantFolders) f,
    ]..sort((a, b) => a.id.compareTo(b.id));
    final cap = [int.parse(uri.queryParameters['pageSize'] ?? '100'), pageCap].reduce((a, b) => a < b ? a : b);
    final from = int.parse(uri.queryParameters['pageToken'] ?? '0');
    final page = found.skip(from).take(cap).toList();
    final more = from + cap < found.length;
    return _json(200, {
      if (more) 'nextPageToken': '${from + cap}',
      'files': [for (final f in page) {'id': f.id, 'name': f.name, 'createdTime': f.created, 'modifiedTime': f.modified, 'md5Checksum': f.md5, 'version': '${f.version}', 'size': '${f.bytes.length}'}],
    });
  }

  ResponseBody _upload(Uri uri, String method, String? id, Uint8List bytes, String Function(String) header, String type) {
    if (type == 'multipart') {
      final boundary = RegExp(r'boundary=(.*)$').firstMatch(header('content-type'))!.group(1)!;
      final text = latin1.decode(bytes); // (one character per byte, so offsets are byte offsets)
      final first = text.indexOf('--$boundary');
      final metaStart = text.indexOf('\r\n\r\n', first) + 4;
      final metaEnd = text.indexOf('\r\n--$boundary', metaStart);
      final meta = jsonDecode(utf8.decode(bytes.sublist(metaStart, metaEnd))) as Map;
      final bodyStart = text.indexOf('\r\n\r\n', metaEnd) + 4;
      final bodyEnd = text.lastIndexOf('\r\n--$boundary--');
      final data = Uint8List.sublistView(bytes, bodyStart, bodyEnd);
      return _finish(id, meta, Uint8List.fromList(data));
    }
    // resumable: the first request opens a session
    final meta = bytes.isEmpty ? <String, Object?>{} : (jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>();
    final sid = 'S${++_ids}';
    _sessions[sid] = _Session(id, meta, int.parse(header('x-upload-content-length')));
    return ResponseBody.fromString('', 200, headers: {'location': ['https://drive.test/session/$sid']});
  }

  ResponseBody _finish(String? id, Map meta, Uint8List data) {
    FakeDriveFile f;
    if (id == null) {
      if (!_exists((meta['parents'] as List).first as String)) return _json(404, {'error': {'code': 404, 'errors': [{'reason': 'notFound'}]}});
      f = add(meta['name'] as String, parent: (meta['parents'] as List).first as String, bytes: data);
      onCreate?.call(f);
    } else {
      f = files[id]!;
      f.bytes = data;
      f.version++;
    }
    return _json(200, {'id': f.id});
  }

  /// When set, the next chunk is taken but answered with this status (a connection that broke after the data arrived).
  int? dropAnswerOnce;

  ResponseBody _sessionPut(Uri uri, String method, String range, Uint8List chunk) {
    final s = _sessions[uri.pathSegments.last]!;
    ranges.add(range);
    final probe = RegExp(r'^bytes \*/(\d+)$').firstMatch(range);
    if (probe != null) {
      return s.buffer.length == s.total ? _finish(s.fileId, s.meta, s.buffer.takeBytes()) : ResponseBody.fromString('', 308, headers: {if (s.buffer.length > 0) 'range': ['bytes=0-${s.buffer.length - 1}']});
    }
    final m = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(range)!;
    final start = int.parse(m.group(1)!);
    if (start != s.buffer.length) return _json(400, {'error': {'code': 400, 'message': 'chunk does not follow the last: $start vs ${s.buffer.length}'}});
    s.buffer.add(chunk);
    final drop = dropAnswerOnce;
    if (drop != null) {
      dropAnswerOnce = null;
      return _json(drop, {'error': {'code': drop}});
    }
    if (s.buffer.length == s.total) return _finish(s.fileId, s.meta, s.buffer.takeBytes());
    return ResponseBody.fromString('', 308, headers: {'range': ['bytes=0-${s.buffer.length - 1}']});
  }
}

class _Session {
  final String? fileId;
  final Map<String, Object?> meta;
  final int total;
  final buffer = BytesBuilder(copy: false);
  _Session(this.fileId, this.meta, this.total);
}

class FakeDriveFile {
  final String id, mime, created;
  String name, parent;
  Uint8List bytes;
  int version = 1;
  FakeDriveFile(this.id, this.name, this.parent, this.mime, this.bytes, this.created);
  String get modified => created;
  String get md5 => '${bytes.length}-${bytes.fold<int>(0, (a, b) => (a * 31 + b) & 0xffffff)}';
}
